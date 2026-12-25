<#
.SYNOPSIS
Cleans named targets from targets.json, or project build folders it can verify. Dry run unless -Execute.

.DESCRIPTION
There is deliberately no free-form "delete this path" parameter.

  -Id <a,b>                Target ids from targets.json (see -List).
  -Tier safe|redownload    Every non-manual target in that tier.
  -ProjectArtifact <p;q>   node_modules, .venv, target, build, ... verified by marker files and git.
  -AllowAsk                Required for tier "ask" targets. Pass only after the user agreed to that item.
  -IncludeBuildOutputs     Allow deleting a build folder that holds APK/AAB files or R8 mappings.
  -Execute                 Actually delete. Without it nothing changes.

Exit code: 0 ok, 1 bad arguments (nothing done), 2 something was refused, failed or only partly removed.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string[]]$Id,
    [string[]]$Tier,
    [string[]]$ProjectArtifact,
    [switch]$Execute,
    [switch]$AllowAsk,
    [switch]$IncludeBuildOutputs,
    [switch]$List,
    [string]$LogDir
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

$catalog = @(Get-Catalog)

if ($List) {
    foreach ($t in $catalog) { '{0,-24} {1,-10} {2}' -f $t.id, $t.tier, $t.label }
    exit 0
}

# "powershell -File" passes a list as one string, so split here.
$ids = @($Id | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$tiers = @($Tier | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
$artifacts = @($ProjectArtifact | ForEach-Object { "$_" -split ';' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

foreach ($t in $tiers) {
    if ($t -ne 'safe' -and $t -ne 'redownload') {
        Write-Output "ERROR: -Tier accepts only 'safe' or 'redownload'. Name other targets one by one with -Id."
        exit 1
    }
    $ids += @($catalog | Where-Object { $_.tier -eq $t -and $_.action -ne 'manual' -and -not $_.optIn } | ForEach-Object { $_.id })
}
$ids = @($ids | Select-Object -Unique)
$unknown = @($ids | Where-Object { @($catalog | ForEach-Object { $_.id }) -notcontains $_ })
if ($unknown.Count -gt 0) {
    Write-Output "ERROR: unknown target id(s): $($unknown -join ', '). Run with -List."
    exit 1
}
if ($ids.Count -eq 0 -and $artifacts.Count -eq 0) {
    Write-Output 'ERROR: nothing selected. Use -Id, -Tier or -ProjectArtifact (-List shows ids).'
    exit 1
}

$protected = Get-ProtectedSet
$isAdmin = Test-IsAdmin
$results = New-Object 'System.Collections.Generic.List[object]'
$drives = @{}
$log = $null

function Add-Result($Name, $Status, [double]$Bytes, $Note) {
    $results.Add([PSCustomObject]@{ Name = $Name; Status = $Status; Bytes = $Bytes; Note = $Note })
}

function Watch-Drive($Path) {
    $root = [IO.Path]::GetPathRoot($Path)
    if ($root -and -not $drives.ContainsKey($root)) {
        try { $drives[$root] = (New-Object IO.DriveInfo($root)).AvailableFreeSpace } catch {}
    }
}

function Get-RootsSize($Roots) {
    $sum = 0L
    foreach ($r in $Roots) {
        if ([IO.Directory]::Exists($r)) { foreach ($f in (Get-Tree $r).Files) { $sum += $f.Length } }
    }
    return $sum
}

if ($Execute) {
    if (-not $LogDir) {
        $base = Get-EnvValue 'USERPROFILE'
        if (-not $base) { $base = [IO.Path]::GetTempPath() }
        $LogDir = Join-Path $base 'disk-cleanup-logs'
    }
    try {
        [void][IO.Directory]::CreateDirectory($LogDir)
        $logFile = Join-Path $LogDir ('cleanup-{0:yyyyMMdd-HHmmss}-{1}.log' -f (Get-Date), $PID)
        $log = New-Object IO.StreamWriter($logFile, $false, [Text.Encoding]::UTF8)
        $log.AutoFlush = $true
    } catch {
        Write-Output "ERROR: cannot write a log in '$LogDir', so nothing was deleted. $($_.Exception.Message)"
        exit 1
    }
}

try {
if ($Execute) { Write-Output 'MODE: EXECUTE' } else { Write-Output 'MODE: DRY RUN (nothing is deleted; add -Execute to apply)' }

# ---------------------------------------------------------------- catalog targets
foreach ($name in $ids) {
    $t = $catalog | Where-Object { $_.id -eq $name }

    if ($t.action -eq 'manual') { Add-Result $name 'MANUAL' 0 $t.how; continue }
    if ($t.tier -eq 'ask' -and -not $AllowAsk) { Add-Result $name 'REFUSED' 0 "needs the user's approval, then -AllowAsk. Cost: $($t.cost)"; continue }
    if ($t.requiresAdmin -and -not $isAdmin) { Add-Result $name 'SKIPPED' 0 'needs an elevated (Run as administrator) shell'; continue }
    $blockers = @(Get-ProcessBlockers $t)
    if ($blockers.Count -gt 0) { Add-Result $name 'SKIPPED' 0 "in use, close first: $($blockers -join ', ')"; continue }

    if ($t.action -eq 'recyclebin') {
        if (-not $script:OnWindows) { Add-Result $name 'SKIPPED' 0 'Windows only'; continue }
        $bins = @(Get-FixedDrives | ForEach-Object { Join-Path $_.Name '$Recycle.Bin' })
        $size = Get-RootsSize $bins
        foreach ($b in $bins) { Watch-Drive $b }
        if (-not $Execute) { Add-Result $name 'WOULD CLEAN' $size "permanent. $($t.cost)"; continue }
        try {
            Clear-RecycleBin -Force -ErrorAction Stop
            $log.WriteLine("recyclebin`t$size")
            Add-Result $name 'DONE' $size 'emptied'
        } catch { Add-Result $name 'FAILED' 0 $_.Exception.Message }
        continue
    }

    $roots = @(Get-TargetRoots $t)

    if ($t.action -eq 'command') {
        $exe = $t.command[0]
        $rest = @($t.command | Select-Object -Skip 1)
        $cmd = Get-Command $exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $cmd) { $cmd = Get-Command $exe -ErrorAction SilentlyContinue | Select-Object -First 1 }
        if (-not $cmd) { Add-Result $name 'SKIPPED' 0 "$exe is not installed or not on PATH"; continue }
        $before = Get-RootsSize $roots
        foreach ($r in $roots) { Watch-Drive $r }
        $line = $t.command -join ' '
        if (-not $Execute) {
            $note = "would run: $line (size shown is the whole cache; the tool may keep part of it)"
            if ($t.linked) { $note += ' Hard-linked files may free less.' }
            Add-Result $name 'WOULD RUN' $before $note
            continue
        }
        $global:LASTEXITCODE = 0
        try {
            if ($cmd.CommandType -eq 'Application') {
                # Judge native tools by exit code only; many write warnings to stderr.
                $out = & $cmd @rest 2>&1
                $ok = ($LASTEXITCODE -eq 0)
            } else {
                # Splatting an array would pass '-Force' as text, so build switches for cmdlets.
                $switches = @{}
                foreach ($a in $rest) { $switches[$a.TrimStart('-')] = $true }
                $out = & $cmd @switches -ErrorAction Stop 2>&1
                $ok = $true
            }
        } catch { $ok = $false; $out = $_.Exception.Message }
        $after = Get-RootsSize $roots
        $log.WriteLine("command`t$line`texit=$LASTEXITCODE`t$before->$after")
        if ($ok) { Add-Result $name 'DONE' ([Math]::Max(0, $before - $after)) "ran: $line" }
        else { Add-Result $name 'FAILED' ([Math]::Max(0, $before - $after)) (($out | Select-Object -Last 3) -join ' | ') }
        continue
    }

    if ($roots.Count -eq 0) { Add-Result $name 'NOT FOUND' 0 ''; continue }
    foreach ($root in $roots) {
        $direct = ($t.recurse -eq $false)
        $why = Get-ProtectionReason -Path $root -Protected $protected -FilesDirectlyInRoot:$direct
        if (-not $why -and $t.requireSegment) {
            if (@($root.Split($script:Sep) | Where-Object { $_ -match $t.requireSegment }).Count -eq 0) {
                $why = "does not look like a temp folder; check the environment variable"
            }
        }
        if ($why) { Add-Result $name 'REFUSED' 0 "$root $why"; continue }

        $sel = Get-Selection $root $t
        Watch-Drive $root
        $info = @("$($sel.Files.Count) files")
        if ($sel.KeptRecent) { $info += "$($sel.KeptRecent) recent items kept" }
        if ($sel.Links) { $info += "$($sel.Links) links left alone" }
        if ($sel.Unreadable) { $info += "$($sel.Unreadable) folders unreadable" }

        if (-not $Execute) {
            Add-Result $name 'WOULD CLEAN' $sel.Bytes "$root ($($info -join ', '))"
            continue
        }
        $log.WriteLine("target`t$name`t$root")
        $r = Remove-Selection $sel $log
        $status = 'DONE'
        $note = "$root ($($r.Files) files removed)"
        if ($r.Failed -gt 0) { $status = 'PARTIAL'; $note = "$root ($($r.Files) removed, $($r.Failed) in use or denied: $($r.FirstError))" }
        Add-Result $name $status $r.Bytes $note
    }
}

# ---------------------------------------------------------------- project build folders
foreach ($raw in $artifacts) {
    $path = Get-NormalPath $raw
    $why = Get-ArtifactReason $path $protected
    if ($why) { Add-Result 'artifact' 'REFUSED' 0 "$raw $why"; continue }

    $tree = Get-Tree $path
    $size = 0L
    $precious = @()
    $outputs = @()
    # Dependency folders ship sample keystores and APKs (React Native does), so only check build output.
    $leaf = [IO.Path]::GetFileName($path)
    $isBuildOutput = ($leaf -ne 'node_modules' -and $script:VenvNames -notcontains $leaf)
    foreach ($f in $tree.Files) {
        $size += $f.Length
        if (-not $isBuildOutput) { continue }
        if ($f.Extension -eq '.jks' -or $f.Extension -eq '.keystore') { $precious += $f.FullName }
        elseif ($f.Extension -eq '.apk' -or $f.Extension -eq '.aab' -or $f.FullName.Replace('\', '/') -match '/outputs/mapping/') { $outputs += $f.FullName }
    }
    if ($precious.Count -gt 0) {
        Add-Result 'artifact' 'REFUSED' 0 "$path holds a signing keystore ($($precious[0])). Move it somewhere safe first."
        continue
    }
    if ($outputs.Count -gt 0 -and -not $IncludeBuildOutputs) {
        Add-Result 'artifact' 'REFUSED' 0 "$path holds $($outputs.Count) release output(s) or R8 mapping(s), e.g. $($outputs[0]). Without the mapping, crash traces from a shipped build cannot be decoded. Copy what matters, then add -IncludeBuildOutputs."
        continue
    }
    Watch-Drive $path
    if (-not $Execute) {
        Add-Result 'artifact' 'WOULD CLEAN' $size "$path ($($tree.Files.Count) files)"
        continue
    }

    # Unlink junctions/symlinks first (pnpm uses them). Delete($false) removes the link, not its target.
    foreach ($l in $tree.Links) {
        $lt = $null
        if ($l.PSObject.Properties['LinkType']) { $lt = $l.LinkType }
        $isReparse = (($l.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
        if ($lt -eq 'Junction' -or $lt -eq 'SymbolicLink' -or (-not $lt -and $isReparse)) {
            try {
                if ($l -is [IO.DirectoryInfo]) { [IO.Directory]::Delete($l.FullName, $false) }
                else { [IO.File]::Delete($l.FullName) }
            } catch {}
        }
    }
    $sel = @{ Files = $tree.Files; Dirs = $tree.Dirs }
    $r = Remove-Selection $sel $null
    $log.WriteLine("artifact`t$($r.Bytes)`t$path")
    if ([IO.Directory]::Exists($path)) {
        Add-Result 'artifact' 'PARTIAL' $r.Bytes "$path ($($r.Failed) files in use or denied; some entries remain. $($r.FirstError))"
    } else {
        Add-Result 'artifact' 'DONE' $r.Bytes $path
    }
}

# ---------------------------------------------------------------- report
Write-Output ''
foreach ($r in $results) {
    Write-Output ('[{0,-11}] {1,-22} {2,10}  {3}' -f $r.Status, $r.Name, (Format-Size $r.Bytes), $r.Note)
}
$total = 0.0
foreach ($r in $results) {
    if ('WOULD CLEAN', 'WOULD RUN', 'DONE', 'PARTIAL', 'FAILED' -contains $r.Status) { $total += $r.Bytes }
}
Write-Output ''
if ($Execute) {
    Write-Output "Removed (sum of file sizes): $(Format-Size $total)"
    foreach ($d in $drives.Keys) {
        $now = New-Object IO.DriveInfo($d)
        $delta = $now.AvailableFreeSpace - $drives[$d]
        $sign = ''
        if ($delta -lt 0) { $sign = '-' }
        Write-Output ('Drive {0}: free space change {1}{2} | now free {3} of {4}' -f $d, $sign, (Format-Size ([Math]::Abs($delta))), (Format-Size $now.AvailableFreeSpace), (Format-Size $now.TotalSize))
    }
    Write-Output "Log: $logFile"
} else {
    Write-Output "Could free up to: $(Format-Size $total) (upper bound: command targets may keep part of their cache)"
}
} finally {
    if ($log) { $log.Dispose() }
}

if (@($results | Where-Object { 'REFUSED', 'FAILED', 'PARTIAL' -contains $_.Status }).Count -gt 0) { exit 2 }
exit 0
