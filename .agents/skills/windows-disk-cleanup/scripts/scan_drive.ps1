<#
.SYNOPSIS
Read-only disk report. Deletes and changes nothing (writes only the file named by -JsonOut).

.DESCRIPTION
  -Drive D        Drive letter or folder to walk (repeat as "C,D"). Default: system drive.
  -AllDrives      Walk every fixed drive.
  -Quick          Only drives and known targets; skip the full walk.
  -Top 20         Rows per section.
  -JsonOut <file> Also save the results as JSON.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string[]]$Drive,
    [switch]$AllDrives,
    [switch]$Quick,
    [int]$Top = 20,
    [string]$JsonOut
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

# C# 5 only: Windows PowerShell 5.1 compiles this with the old compiler.
$code = @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Threading;
using System.Threading.Tasks;

public class HygieneNode { public string Path; public long Bytes; public int Depth; }
public class HygieneArtifact { public string Path; public long Bytes; public long ProjectNewestTicks; }

public class HygieneScanner {
    public ConcurrentBag<HygieneNode> Dirs = new ConcurrentBag<HygieneNode>();
    public ConcurrentBag<HygieneNode> Files = new ConcurrentBag<HygieneNode>();
    public ConcurrentBag<HygieneArtifact> Artifacts = new ConcurrentBag<HygieneArtifact>();
    public long FileCount;
    public long CloudOnlyBytes;
    public long Denied;
    public long TooLong;
    public long LinksSkipped;
    public long BigFile = 500L * 1024 * 1024;
    public long BigDir = 1024L * 1024 * 1024;
    public long MinArtifact = 50L * 1024 * 1024;
    private Dictionary<string, string[]> markers = new Dictionary<string, string[]>(StringComparer.OrdinalIgnoreCase);

    public void AddArtifactRule(string name, string[] patterns) { markers[name] = patterns; }

    private struct Result { public long Bytes; public long Newest; }

    private static bool CloudOnly(FileSystemInfo f) {
        int a = (int)f.Attributes;
        return (a & 0x400000) != 0 || (a & 0x1000) != 0;
    }

    private static bool IsLink(FileSystemInfo f) { return (f.Attributes & FileAttributes.ReparsePoint) != 0; }

    public long Scan(string root) { return Walk(new DirectoryInfo(root), 0, false).Bytes; }

    public static long SizeOf(string path) {
        try {
            if (File.Exists(path)) return new FileInfo(path).Length;
            if (!Directory.Exists(path)) return 0;
        } catch { return 0; }
        long sum = 0;
        Stack<DirectoryInfo> stack = new Stack<DirectoryInfo>();
        stack.Push(new DirectoryInfo(path));
        while (stack.Count > 0) {
            DirectoryInfo d = stack.Pop();
            try {
                foreach (FileSystemInfo e in d.EnumerateFileSystemInfos()) {
                    DirectoryInfo sub = e as DirectoryInfo;
                    if (sub != null) { if (!IsLink(sub)) stack.Push(sub); }
                    else if (!CloudOnly(e) && !IsLink(e)) sum += ((FileInfo)e).Length;
                }
            } catch (Exception) { }
        }
        return sum;
    }

    private bool IsArtifact(DirectoryInfo sub, List<string> siblingFiles) {
        string[] patterns;
        if (!markers.TryGetValue(sub.Name, out patterns)) return false;
        if (patterns.Length == 0) return true;
        if (patterns[0] == "<venv>") {
            try { return File.Exists(Path.Combine(sub.FullName, "pyvenv.cfg")); } catch { return false; }
        }
        foreach (string p in patterns) {
            foreach (string name in siblingFiles) {
                if (p.StartsWith("*")) { if (name.EndsWith(p.Substring(1), StringComparison.OrdinalIgnoreCase)) return true; }
                else if (string.Equals(name, p, StringComparison.OrdinalIgnoreCase)) return true;
            }
        }
        return false;
    }

    private Result Walk(DirectoryInfo dir, int depth, bool insideArtifact) {
        Result res = new Result();
        List<DirectoryInfo> subs = new List<DirectoryInfo>();
        List<string> names = new List<string>();
        try {
            foreach (FileSystemInfo e in dir.EnumerateFileSystemInfos()) {
                DirectoryInfo sd = e as DirectoryInfo;
                if (sd != null) {
                    if (IsLink(sd)) Interlocked.Increment(ref LinksSkipped); else subs.Add(sd);
                    continue;
                }
                FileInfo f = (FileInfo)e;
                try {
                    if (CloudOnly(f)) { Interlocked.Add(ref CloudOnlyBytes, f.Length); continue; }
                    if (IsLink(f) && f.Length == 0) { Interlocked.Increment(ref LinksSkipped); continue; }
                    long len = f.Length;
                    res.Bytes += len;
                    names.Add(f.Name);
                    long t = f.LastWriteTimeUtc.Ticks;
                    if (t > res.Newest) res.Newest = t;
                    Interlocked.Increment(ref FileCount);
                    if (len >= BigFile) Files.Add(new HygieneNode { Path = f.FullName, Bytes = len, Depth = depth + 1 });
                } catch (Exception) { Interlocked.Increment(ref Denied); }
            }
        } catch (PathTooLongException) { Interlocked.Increment(ref TooLong); }
        catch (Exception) { Interlocked.Increment(ref Denied); }

        bool[] art = new bool[subs.Count];
        Result[] results = new Result[subs.Count];
        for (int i = 0; i < subs.Count; i++) art[i] = !insideArtifact && IsArtifact(subs[i], names);
        if (depth <= 1) {
            Parallel.For(0, subs.Count, delegate(int i) { results[i] = Walk(subs[i], depth + 1, insideArtifact || art[i]); });
        } else {
            for (int i = 0; i < subs.Count; i++) results[i] = Walk(subs[i], depth + 1, insideArtifact || art[i]);
        }
        for (int i = 0; i < subs.Count; i++) {
            res.Bytes += results[i].Bytes;
            if (!art[i] && results[i].Newest > res.Newest) res.Newest = results[i].Newest;
        }
        for (int i = 0; i < subs.Count; i++) {
            if (art[i] && results[i].Bytes >= MinArtifact)
                Artifacts.Add(new HygieneArtifact { Path = subs[i].FullName, Bytes = results[i].Bytes, ProjectNewestTicks = res.Newest });
        }
        if (depth == 1 || (depth >= 2 && depth <= 6 && res.Bytes >= BigDir))
            Dirs.Add(new HygieneNode { Path = dir.FullName, Bytes = res.Bytes, Depth = depth });
        return res;
    }
}
'@

try { Add-Type -TypeDefinition $code -Language CSharp -ErrorAction Stop }
catch {
    Write-Output "ERROR: could not compile the scanner (constrained language mode or security software can block Add-Type): $($_.Exception.Message)"
    exit 1
}

$protected = Get-ProtectedSet
$isAdmin = Test-IsAdmin
$catalog = @(Get-Catalog)
$report = [ordered]@{ generated = (Get-Date).ToString('s'); isAdmin = $isAdmin; drives = @(); targets = @(); folders = @(); largeFiles = @(); projects = @(); virtualDisks = @() }

Write-Output '=== ENVIRONMENT ==='
Write-Output "User: $([Environment]::UserName) | Profile: $(Get-EnvValue 'USERPROFILE') | Admin: $isAdmin | PowerShell $($PSVersionTable.PSVersion)"

$fixed = Get-FixedDrives
Write-Output "`n=== DRIVES ==="
foreach ($d in $fixed) {
    $used = $d.TotalSize - $d.AvailableFreeSpace
    $pct = 0
    if ($d.TotalSize -gt 0) { $pct = 100.0 * $d.AvailableFreeSpace / $d.TotalSize }
    Write-Output ('{0}  total {1} | used {2} | free {3} ({4:N0}%)' -f $d.Name, (Format-Size $d.TotalSize), (Format-Size $used), (Format-Size $d.AvailableFreeSpace), $pct)
    $report.drives += @{ name = $d.Name; total = $d.TotalSize; free = $d.AvailableFreeSpace }
}

# ---------------------------------------------------------------- known targets
$rows = @()
foreach ($t in $catalog) {
    $notes = @()
    $total = 0L
    $now = 0L
    if ($t.action -eq 'recyclebin') {
        foreach ($d in $fixed) { $total += [HygieneScanner]::SizeOf((Join-Path $d.Name '$Recycle.Bin')) }
        $now = $total
    } else {
        $roots = @(Get-TargetRoots $t)
        if ($roots.Count -eq 0) { continue }
        foreach ($root in $roots) {
            if ($t.action -eq 'files' -and ($t.tier -eq 'safe' -or $t.tier -eq 'redownload' -or $t.include)) {
                $why = Get-ProtectionReason -Path $root -Protected $protected -FilesDirectlyInRoot:($t.recurse -eq $false)
                if ($why) { $notes += "refused: $root $why"; continue }
                $sel = Get-Selection $root $t
                $total += $sel.TotalBytes
                $now += $sel.Bytes
            } else {
                $size = [HygieneScanner]::SizeOf($root)
                $total += $size
                if ($t.action -ne 'manual') { $now += $size }
            }
        }
    }
    if ($total -lt 10MB -and $notes.Count -eq 0) { continue }
    if ($t.requiresAdmin -and -not $isAdmin) { $notes += 'needs admin' }
    $b = @(Get-ProcessBlockers $t)
    if ($b.Count -gt 0) { $notes += "close first: $($b -join ', ')" }
    if ($t.action -eq 'command') { $notes += 'upper bound' }
    if ($t.action -eq 'manual') { $notes += 'manual' }
    if ($t.optIn) { $notes += 'not part of -Tier; name it with -Id' }
    $rows += [PSCustomObject]@{ id = $t.id; tier = $t.tier; reclaimable = $now; total = $total; notes = ($notes -join '; '); label = $t.label }
}
Write-Output "`n=== CLEANUP TARGETS (10 MB+) ==="
Write-Output ('{0,-24} {1,-10} {2,11} {3,11}  {4}' -f 'id', 'tier', 'reclaimable', 'on disk', 'notes')
foreach ($r in @($rows | Sort-Object total -Descending)) {
    Write-Output ('{0,-24} {1,-10} {2,11} {3,11}  {4}' -f $r.id, $r.tier, (Format-Size $r.reclaimable), (Format-Size $r.total), $r.notes)
}
$report.targets = @($rows)
Write-Output 'uv-prune/uv-clean share one cache: count it once.'

# ---------------------------------------------------------------- full walk
if (-not $Quick) {
    $roots = @()
    if ($AllDrives) { $roots = @($fixed | ForEach-Object { $_.Name }) }
    elseif ($Drive) {
        foreach ($entry in @($Drive | ForEach-Object { "$_" -split ',' })) {
            $e = $entry.Trim()
            if ($e -match '^[A-Za-z]:?\\?$') { $roots += ($e.Substring(0, 1).ToUpperInvariant() + ':\') }
            elseif ($e) { $roots += (Resolve-Path -LiteralPath $e -ErrorAction SilentlyContinue).ProviderPath }
        }
    } else {
        $sd = Get-EnvValue 'SystemDrive'
        if ($sd) { $roots = @($sd + '\') }
    }
    $roots = @($roots | Where-Object { $_ -and [IO.Directory]::Exists($_) })
    if ($roots.Count -eq 0) { Write-Output "`nNo folder to walk (check -Drive)." }

    $allArtifacts = @()
    foreach ($root in $roots) {
        $scanner = New-Object HygieneScanner
        foreach ($k in $script:ArtifactMarkers.Keys) { $scanner.AddArtifactRule($k, [string[]]$script:ArtifactMarkers[$k]) }
        foreach ($k in $script:SelfEvidentArtifacts) { $scanner.AddArtifactRule($k, [string[]]@()) }
        foreach ($k in $script:VenvNames) { $scanner.AddArtifactRule($k, [string[]]@('<venv>')) }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $bytes = $scanner.Scan($root)
        $sw.Stop()

        Write-Output ("`n=== WALK {0} | {1:N0}s | {2:N0} files | {3} ===" -f $root, $sw.Elapsed.TotalSeconds, $scanner.FileCount, (Format-Size $bytes))
        Write-Output '-- top level'
        foreach ($n in @($scanner.Dirs | Where-Object { $_.Depth -eq 1 -and $_.Bytes -ge 100MB } | Sort-Object Bytes -Descending | Select-Object -First $Top)) {
            Write-Output ('{0,11}  {1}' -f (Format-Size $n.Bytes), $n.Path)
        }
        Write-Output '-- deeper folders of 1 GB+ (parents include children; do not add them up)'
        $deep = @($scanner.Dirs | Where-Object { $_.Depth -ge 2 } | Sort-Object Bytes -Descending | Select-Object -First ($Top * 2))
        foreach ($n in $deep) { Write-Output ('{0,11}  {1}' -f (Format-Size $n.Bytes), $n.Path) }
        Write-Output '-- files of 500 MB+'
        $big = @($scanner.Files | Sort-Object Bytes -Descending | Select-Object -First $Top)
        foreach ($n in $big) { Write-Output ('{0,11}  {1}' -f (Format-Size $n.Bytes), $n.Path) }

        $report.folders += @($scanner.Dirs | Where-Object { $_.Depth -eq 1 -or $_.Bytes -ge 1GB } | ForEach-Object { @{ path = $_.Path; bytes = $_.Bytes } })
        $report.largeFiles += @($big | ForEach-Object { @{ path = $_.Path; bytes = $_.Bytes } })
        $allArtifacts += @($scanner.Artifacts)

        $notes = @("$($scanner.Denied) folders unreadable", "$($scanner.LinksSkipped) links/junctions/cloud folders not followed")
        if ($scanner.TooLong) { $notes += "$($scanner.TooLong) paths too long (rerun with PowerShell 7)" }
        if ($scanner.CloudOnlyBytes) { $notes += "$(Format-Size $scanner.CloudOnlyBytes) online-only cloud files not counted" }
        Write-Output "-- coverage: $($notes -join '; ')"
        if ($root -match '^[A-Za-z]:\\$') {
            $info = New-Object IO.DriveInfo($root)
            $gap = ($info.TotalSize - $info.AvailableFreeSpace) - $bytes
            if ($gap -gt 1GB) {
                Write-Output "-- NOT VISIBLE TO THIS WALK: $(Format-Size $gap) (restore points, NTFS metadata, reserved storage, unreadable folders). Run elevated to narrow it."
            } elseif ($gap -lt -1GB) {
                Write-Output "-- The walk counts $(Format-Size (-$gap)) more than the drive uses: hard links (WinSxS, pnpm, uv) or compression."
            }
        }
    }

    # Project folders, judged by the same rules the cleaner applies.
    $shown = 0
    $lines = @()
    foreach ($a in @($allArtifacts | Sort-Object Bytes -Descending)) {
        if ($shown -ge $Top) { break }
        $why = Get-ArtifactReason $a.Path $protected
        if ($why -match '^(is inside (AppData|%|a tool|the protected)|is part of|is nested|is in another|is inside \$)') { continue }
        $idle = 'unknown'
        if ($a.ProjectNewestTicks -gt 0) { $idle = [string][int]([DateTime]::UtcNow - (New-Object DateTime($a.ProjectNewestTicks, [DateTimeKind]::Utc))).TotalDays }
        $line = '{0,11}  idle {1,4} d  {2}' -f (Format-Size $a.Bytes), $idle, $a.Path
        if ($why) { $line += "  [blocked: $why]" }
        $lines += $line
        $report.projects += @{ path = $a.Path; bytes = $a.Bytes; idleDays = $idle; blocked = $why }
        $shown++
    }
    if ($lines.Count -gt 0) {
        Write-Output "`n=== PROJECT BUILD AND DEPENDENCY FOLDERS (50 MB+; idle = days since a source file changed) ==="
        $lines | ForEach-Object { Write-Output $_ }
    }
}

# ---------------------------------------------------------------- Android SDK breakdown
$sdk = Get-EnvValue 'ANDROID_HOME'
if (-not $sdk -and (Get-EnvValue 'LOCALAPPDATA')) { $sdk = Join-Parts (Get-EnvValue 'LOCALAPPDATA') @('Android', 'Sdk') }
if ($sdk -and [IO.Directory]::Exists($sdk)) {
    $parts = @()
    foreach ($spec in @(@('system-images', 3), @('ndk', 1), @('build-tools', 1), @('platforms', 1))) {
        $level = @(Join-Path $sdk $spec[0])
        if (-not [IO.Directory]::Exists($level[0])) { continue }
        for ($i = 0; $i -lt $spec[1]; $i++) { $level = @($level | ForEach-Object { [IO.Directory]::GetDirectories($_) }) }
        foreach ($p in $level) { $parts += [PSCustomObject]@{ path = $p; bytes = [HygieneScanner]::SizeOf($p) } }
    }
    if ($parts.Count -gt 0) {
        Write-Output "`n=== ANDROID SDK ($sdk) ==="
        foreach ($p in @($parts | Sort-Object bytes -Descending | Select-Object -First $Top)) {
            Write-Output ('{0,11}  {1}' -f (Format-Size $p.bytes), $p.path.Substring($sdk.TrimEnd($script:Sep).Length + 1))
        }
    }
}

# ---------------------------------------------------------------- virtual disks
$disks = @()
if ($script:OnWindows) {
    foreach ($key in @(Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction SilentlyContinue)) {
        $base = [string]$key.GetValue('BasePath')
        $base = $base -replace '^\\\\\?\\', ''
        if ($base) {
            $vhd = Join-Path $base 'ext4.vhdx'
            if ([IO.File]::Exists($vhd)) { $disks += [PSCustomObject]@{ name = "WSL: $($key.GetValue('DistributionName'))"; path = $vhd } }
        }
    }
    $local = Get-EnvValue 'LOCALAPPDATA'
    if ($local) {
        foreach ($rel in 'Docker\wsl\disk\docker_data.vhdx', 'Docker\wsl\data\ext4.vhdx', 'Docker\wsl\distro\ext4.vhdx', 'Docker\wsl\main\ext4.vhdx') {
            $vhd = Join-Path $local $rel
            if ([IO.File]::Exists($vhd) -and (@($disks | ForEach-Object { $_.path }) -notcontains $vhd)) { $disks += [PSCustomObject]@{ name = 'Docker Desktop'; path = $vhd } }
        }
    }
}
if ($disks.Count -gt 0) {
    Write-Output "`n=== VIRTUAL DISKS (compact, never delete; custom Docker locations are in Docker settings) ==="
    foreach ($d in $disks) {
        $len = (New-Object IO.FileInfo($d.path)).Length
        Write-Output ('{0,11}  {1}  {2}' -f (Format-Size $len), $d.name, $d.path)
        $report.virtualDisks += @{ name = $d.name; path = $d.path; bytes = $len }
    }
}

if ($script:OnWindows -and $isAdmin) {
    Write-Output "`n=== RESTORE POINT STORAGE (vssadmin) ==="
    & vssadmin.exe list shadowstorage 2>&1 | ForEach-Object { "$_" } | Where-Object { $_.Trim() }
}

if ($JsonOut) {
    try {
        $report | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $JsonOut -Encoding UTF8 -ErrorAction Stop
        Write-Output "`nJSON saved to $JsonOut"
    } catch { Write-Output "`nCould not save JSON: $($_.Exception.Message)" }
}
