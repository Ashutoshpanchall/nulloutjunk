# Shared by scan_drive.ps1 and safe_clean.ps1. Dot-source only.
# Windows PowerShell 5.1 compatible: no ternary, no ??, no $IsWindows. Keep this file ASCII.

$script:Sep = [IO.Path]::DirectorySeparatorChar
$script:OnWindows = ($script:Sep -eq '\')
if ($script:OnWindows) { $script:PathCompare = [StringComparison]::OrdinalIgnoreCase }
else { $script:PathCompare = [StringComparison]::Ordinal }

function Get-EnvValue([string]$Name) {
    $v = [Environment]::GetEnvironmentVariable($Name)
    if ([string]::IsNullOrWhiteSpace($v)) { return $null }
    return $v.Trim()
}

function Test-FullyQualified([string]$Path) {
    if ($script:OnWindows) { return ($Path -match '^[A-Za-z]:[\\/]') }
    return $Path.StartsWith('/')
}

# Full path, long (not 8.3) names, no trailing separator except on a root.
function Get-NormalPath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    if ($script:OnWindows -and $Path -match '^[A-Za-z]:$') { $Path = $Path + '\' }
    if (-not (Test-FullyQualified $Path)) { return $null }
    try { $full = [IO.Path]::GetFullPath($Path) } catch { return $null }
    $root = [IO.Path]::GetPathRoot($full)
    if ($script:OnWindows -and $full.Contains('~')) {
        $cur = $root
        foreach ($seg in $full.Substring($root.Length).Split($script:Sep)) {
            if (-not $seg) { continue }
            $next = [IO.Path]::Combine($cur, $seg)
            if ($seg.Contains('~')) {
                try {
                    $hit = [IO.Directory]::GetFileSystemEntries($cur, $seg)
                    if ($hit.Length -eq 1) { $next = $hit[0] }
                } catch {}
            }
            $cur = $next
        }
        $full = $cur
    }
    if ($full.Length -gt $root.Length) { $full = $full.TrimEnd($script:Sep) }
    return $full
}

function Test-SamePath([string]$A, [string]$B) { return [string]::Equals($A, $B, $script:PathCompare) }

function Test-Under([string]$Child, [string]$Parent) {
    if (-not $Child -or -not $Parent) { return $false }
    $p = $Parent.TrimEnd($script:Sep) + $script:Sep
    return $Child.StartsWith($p, $script:PathCompare)
}

function Join-Parts([string]$Base, [string[]]$Parts) {
    $p = $Base
    foreach ($x in $Parts) { if ($x) { $p = [IO.Path]::Combine($p, $x) } }
    return $p
}

# First link (junction, symlink, mount point, cloud folder) on the path or above it.
function Get-LinkAncestor([string]$Path) {
    $cur = $Path
    $root = [IO.Path]::GetPathRoot($Path)
    while ($cur -and -not (Test-SamePath $cur $root) -and $cur.Length -gt $root.Length) {
        try {
            $attr = [IO.File]::GetAttributes($cur)
            if (($attr -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $cur }
        } catch {}
        $cur = [IO.Path]::GetDirectoryName($cur)
    }
    return $null
}

function Get-Catalog {
    $file = Join-Path $PSScriptRoot 'targets.json'
    return (Get-Content -LiteralPath $file -Raw | ConvertFrom-Json).targets
}

# '%VAR%/a/b*' -> list of existing paths. Unset variable -> nothing (never expands to empty).
function Expand-Pattern([string]$Pattern) {
    $parts = $Pattern -split '/'
    $head = $parts[0]
    if ($head -notmatch '^%(.+)%$') { return @() }
    $base = Get-EnvValue $Matches[1]
    if (-not $base) { return @() }
    $base = Get-NormalPath $base
    if (-not $base) { return @() }
    $current = @($base)
    for ($i = 1; $i -lt $parts.Length; $i++) {
        $seg = $parts[$i]
        $next = @()
        foreach ($c in $current) {
            if ($seg.Contains('*')) {
                if (-not [IO.Directory]::Exists($c)) { continue }
                try {
                    foreach ($d in [IO.Directory]::GetDirectories($c, $seg)) {
                        $a = [IO.File]::GetAttributes($d)
                        if (($a -band [IO.FileAttributes]::ReparsePoint) -eq 0) { $next += $d }
                    }
                } catch {}
            } else {
                $next += [IO.Path]::Combine($c, $seg)
            }
        }
        $current = $next
    }
    return @($current | Where-Object { [IO.Directory]::Exists($_) -or [IO.File]::Exists($_) })
}

function Get-TargetRoots($Target) {
    if ($Target.env) {
        $v = Get-EnvValue $Target.env.var
        if ($v) {
            $v = Get-NormalPath $v
            if ($v) {
                $p = Join-Parts $v @($Target.env.sub)
                if ([IO.Directory]::Exists($p)) { return @($p) }
                return @()
            }
        }
    }
    $found = @()
    foreach ($pattern in @($Target.paths)) {
        $hits = @(Expand-Pattern $pattern)
        foreach ($h in $hits) {
            $n = Get-NormalPath $h
            if ($n -and ($found -notcontains $n)) { $found += $n }
        }
        if ($Target.firstExisting -and $found.Count -gt 0) { break }
    }
    return @($found)
}

function Get-ProtectedSet {
    $exact = @()      # the target may not be one of these, or contain one
    $inside = @()     # the target may not be anywhere inside these
    $personal = @()   # catalog targets may not be inside these
    $cloud = @()      # nothing may be inside these

    $profileDir = Get-NormalPath (Get-EnvValue 'USERPROFILE')
    $sysRoot = Get-NormalPath (Get-EnvValue 'SystemRoot')
    foreach ($n in 'SystemDrive', 'SystemRoot', 'USERPROFILE', 'APPDATA', 'LOCALAPPDATA', 'ProgramData', 'ProgramFiles', 'ProgramFiles(x86)', 'ProgramW6432', 'PUBLIC') {
        $p = Get-NormalPath (Get-EnvValue $n)
        if ($p) { $exact += $p }
    }
    if ($profileDir) {
        $exact += (Join-Parts $profileDir @('AppData'))
        $exact += (Join-Parts $profileDir @('AppData', 'Local'))
        $exact += (Join-Parts $profileDir @('AppData', 'Roaming'))
        $exact += (Join-Parts $profileDir @('AppData', 'LocalLow'))
        foreach ($f in 'Desktop', 'Documents', 'Pictures', 'Videos', 'Music', 'Downloads') {
            $personal += (Join-Parts $profileDir @($f))
        }
    }
    # Known folders can be moved (e.g. Documents on D:), so ask Windows too.
    foreach ($k in 'Desktop', 'MyDocuments', 'MyPictures', 'MyVideos', 'MyMusic') {
        $p = Get-NormalPath ([Environment]::GetFolderPath($k))
        if ($p -and -not ($profileDir -and (Test-SamePath $p $profileDir))) { $personal += $p }
    }
    foreach ($n in 'OneDrive', 'OneDriveConsumer', 'OneDriveCommercial') {
        $p = Get-NormalPath (Get-EnvValue $n)
        if ($p) { $cloud += $p }
    }
    if ($sysRoot) {
        foreach ($s in 'WinSxS', 'System32', 'SysWOW64', 'Installer', 'assembly', 'Prefetch', 'servicing') {
            $inside += (Join-Parts $sysRoot @($s))
        }
    }
    foreach ($n in 'ProgramFiles', 'ProgramFiles(x86)', 'ProgramW6432') {
        $p = Get-NormalPath (Get-EnvValue $n)
        if ($p) { $inside += $p }
    }
    $pd = Get-NormalPath (Get-EnvValue 'ProgramData')
    if ($pd) { $inside += (Join-Parts $pd @('Package Cache')) }

    return @{ Exact = $exact + $personal + $cloud; Inside = $inside; Personal = $personal; Cloud = $cloud; Profile = $profileDir }
}

# Returns $null when the path may be cleaned, otherwise why not.
function Get-ProtectionReason {
    param([string]$Path, $Protected, [switch]$AllowPersonal, [switch]$FilesDirectlyInRoot)

    $n = Get-NormalPath $Path
    if (-not $n) { return 'not a full local path' }
    $root = [IO.Path]::GetPathRoot($n)
    if (Test-SamePath $n $root) { return 'is a drive root' }
    foreach ($seg in $n.Split($script:Sep)) {
        if ($seg -eq 'System Volume Information' -or $seg -eq '$Recycle.Bin') { return "is inside $seg" }
    }
    if (-not $FilesDirectlyInRoot) {
        foreach ($p in $Protected.Exact) {
            if ((Test-SamePath $n $p) -or (Test-Under $p $n)) { return "is, or contains, the protected folder $p" }
        }
    }
    foreach ($p in $Protected.Inside) {
        if ((Test-SamePath $n $p) -or (Test-Under $n $p)) { return "is inside the protected folder $p" }
    }
    foreach ($p in $Protected.Cloud) {
        if (Test-Under $n $p) { return "is inside cloud-synced folder $p" }
    }
    foreach ($seg in $n.Split($script:Sep)) {
        if ($seg -match '^OneDrive($| - )') { return 'is inside a OneDrive folder' }
    }
    if (-not $AllowPersonal) {
        foreach ($p in $Protected.Personal) {
            if (Test-Under $n $p) { return "is inside the personal folder $p" }
        }
    }
    if ($Protected.Profile) {
        $users = [IO.Path]::GetDirectoryName($Protected.Profile)
        if ($users -and -not (Test-SamePath $users $root) -and (Test-Under $n $users) -and
            -not (Test-SamePath $n $Protected.Profile) -and -not (Test-Under $n $Protected.Profile)) {
            return "is in another user's profile area ($users)"
        }
    }
    $link = Get-LinkAncestor $n
    if ($link) { return "goes through a link or junction at $link" }
    return $null
}

function Get-NewestTicks($Item) {
    $t = $Item.LastWriteTimeUtc.Ticks
    # Creation time matters on Windows: extracted files keep old write times.
    if ($script:OnWindows -and $Item.CreationTimeUtc.Ticks -gt $t) { $t = $Item.CreationTimeUtc.Ticks }
    return $t
}

# Walks a folder without ever entering a link.
function Get-Tree([string]$Dir) {
    $files = New-Object 'System.Collections.Generic.List[object]'
    $dirs = New-Object 'System.Collections.Generic.List[string]'
    $links = New-Object 'System.Collections.Generic.List[object]'
    $newest = 0L
    $unreadable = 0
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($Dir)
    while ($stack.Count -gt 0) {
        $cur = $stack.Pop()
        try {
            $info = New-Object IO.DirectoryInfo($cur)
            $t = Get-NewestTicks $info
            if ($t -gt $newest) { $newest = $t }
            $dirs.Add($cur)
            foreach ($e in $info.EnumerateFileSystemInfos()) {
                if (($e.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { $links.Add($e); continue }
                if ($e -is [IO.DirectoryInfo]) { $stack.Push($e.FullName); continue }
                $t = Get-NewestTicks $e
                if ($t -gt $newest) { $newest = $t }
                $files.Add($e)
            }
        } catch {
            $unreadable++
        }
    }
    return @{ Files = $files; Dirs = $dirs; Links = $links; Newest = $newest; Unreadable = $unreadable }
}

# Decides what would be deleted. The scan and the cleaner both call this, so sizes match.
function Get-Selection([string]$Root, $Target) {
    $sel = @{
        Root = $Root; Files = (New-Object 'System.Collections.Generic.List[object]'); Dirs = (New-Object 'System.Collections.Generic.List[string]')
        Bytes = 0L; TotalBytes = 0L; KeptRecent = 0; Links = 0; Unreadable = 0
    }
    $minAge = 0
    if ($Target.minAgeHours) { $minAge = [int]$Target.minAgeHours }
    $cutoff = [DateTime]::UtcNow.AddHours(-$minAge).Ticks
    $include = @($Target.include | Where-Object { $_ })
    $recurse = -not ($Target.recurse -eq $false)

    if ($include.Count -gt 0) {
        $candidates = @()
        if ($recurse) {
            $tree = Get-Tree $Root
            $candidates = $tree.Files
            $sel.Links = $tree.Links.Count
            $sel.Unreadable = $tree.Unreadable
        } else {
            try {
                $candidates = @((New-Object IO.DirectoryInfo($Root)).EnumerateFiles() |
                    Where-Object { ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0 })
            } catch { $sel.Unreadable = 1 }
        }
        foreach ($f in $candidates) {
            $match = $false
            foreach ($pat in $include) { if ($f.Name -like $pat) { $match = $true; break } }
            if (-not $match) { continue }
            $sel.TotalBytes += $f.Length
            if ($minAge -gt 0 -and (Get-NewestTicks $f) -ge $cutoff) { $sel.KeptRecent++; continue }
            $sel.Files.Add($f)
            $sel.Bytes += $f.Length
        }
        return $sel
    }

    try { $children = @((New-Object IO.DirectoryInfo($Root)).EnumerateFileSystemInfos()) }
    catch { $sel.Unreadable = 1; return $sel }

    # Each direct child is one unit: if anything inside it is recent, keep all of it.
    foreach ($c in $children) {
        if (($c.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { $sel.Links++; continue }
        if ($c -is [IO.DirectoryInfo]) {
            $tree = Get-Tree $c.FullName
            $size = 0L
            foreach ($f in $tree.Files) { $size += $f.Length }
            $sel.TotalBytes += $size
            $sel.Links += $tree.Links.Count
            $sel.Unreadable += $tree.Unreadable
            if ($minAge -gt 0 -and ($tree.Unreadable -gt 0 -or $tree.Newest -ge $cutoff)) { $sel.KeptRecent++; continue }
            foreach ($f in $tree.Files) { $sel.Files.Add($f) }
            foreach ($d in $tree.Dirs) { $sel.Dirs.Add($d) }
            $sel.Bytes += $size
        } else {
            $sel.TotalBytes += $c.Length
            if ($minAge -gt 0 -and (Get-NewestTicks $c) -ge $cutoff) { $sel.KeptRecent++; continue }
            $sel.Files.Add($c)
            $sel.Bytes += $c.Length
        }
    }
    return $sel
}

# Deletes one file at a time and empty folders bottom-up. Never a recursive delete.
function Remove-Selection($Sel, $Log) {
    $r = @{ Bytes = 0L; Files = 0; Failed = 0; FirstError = $null }
    foreach ($f in $Sel.Files) {
        try {
            $len = $f.Length
            if ($f.IsReadOnly) { $f.IsReadOnly = $false }
            [IO.File]::Delete($f.FullName)
            $r.Files++
            $r.Bytes += $len
            if ($Log) { $Log.WriteLine("file`t$len`t$($f.FullName)") }
        } catch {
            $r.Failed++
            if (-not $r.FirstError) { $r.FirstError = $_.Exception.GetBaseException().Message }
        }
    }
    foreach ($d in @($Sel.Dirs | Sort-Object { $_.Length } -Descending)) {
        try { [IO.Directory]::Delete($d, $false) } catch {}
    }
    return $r
}

$script:CachedCimProcesses = $null
function Get-CimProcessesCached {
    if ($null -eq $script:CachedCimProcesses) {
        $script:CachedCimProcesses = @(Get-CimInstance Win32_Process -ErrorAction Stop | Select-Object Name, ProcessId, CommandLine)
    }
    return $script:CachedCimProcesses
}

function Get-ProcessBlockers($Target) {
    $blockers = @()
    $names = @($Target.processes | Where-Object { $_ })
    if ($names.Count -gt 0) {
        $blockers += @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $names -contains $_.ProcessName } |
            Select-Object -ExpandProperty ProcessName -Unique)
    }
    if ($Target.cmdline -and $script:OnWindows) {
        try {
            $procs = Get-CimProcessesCached
            $hit = @($procs | Where-Object {
                $_.Name -match $Target.cmdline.process -and ($null -eq $_.CommandLine -or $_.CommandLine -match $Target.cmdline.match)
            })
            if ($hit.Count -gt 0) { $blockers += "$($hit[0].Name) (PID $($hit[0].ProcessId))" }
        } catch {
            $blockers += 'unknown (could not read process command lines)'
        }
    }
    return @($blockers)
}

function Test-IsAdmin {
    if (-not $script:OnWindows) { return $false }
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Format-Size([double]$Bytes) {
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    return ('{0:N0} KB' -f ($Bytes / 1KB))
}

function Get-FixedDrives {
    return @([IO.DriveInfo]::GetDrives() | Where-Object { $_.IsReady -and $_.DriveType -eq 'Fixed' })
}

# ---------------------------------------------------------------- project build folders
# folder name -> files that must sit next to it to prove it is generated
$script:ArtifactMarkers = @{
    'node_modules'  = @('package.json')
    '.next'         = @('package.json')
    '.nuxt'         = @('package.json')
    '.turbo'        = @('package.json')
    '.parcel-cache' = @('package.json')
    'dist'          = @('package.json')
    'target'        = @('Cargo.toml', 'pom.xml')
    'build'         = @('build.gradle', 'build.gradle.kts')
    '.cxx'          = @('build.gradle', 'build.gradle.kts')
    '.gradle'       = @('settings.gradle', 'settings.gradle.kts', 'build.gradle', 'build.gradle.kts')
    'bin'           = @('*.csproj', '*.fsproj', '*.vbproj')
    'obj'           = @('*.csproj', '*.fsproj', '*.vbproj')
}
$script:SelfEvidentArtifacts = @('__pycache__', '.pytest_cache', '.mypy_cache', '.ruff_cache')
$script:VenvNames = @('.venv', 'venv')

# Returns $null when a build or dependency folder may be removed, otherwise why not.
function Get-ArtifactReason([string]$Path, $protected) {
    if (-not $Path) { return 'not a full local path' }
    if (-not [IO.Directory]::Exists($Path)) { return 'folder not found' }
    $why = Get-ProtectionReason -Path $Path -Protected $protected -AllowPersonal
    if ($why) { return $why }

    $leaf = [IO.Path]::GetFileName($Path)
    $parent = [IO.Path]::GetDirectoryName($Path)

    foreach ($v in 'APPDATA', 'LOCALAPPDATA', 'ProgramData', 'SystemRoot') {
        $p = Get-NormalPath (Get-EnvValue $v)
        if ($p -and (Test-Under $Path $p)) { return "is inside %$v%, where installed apps live, not projects" }
    }
    if ($protected.Profile) {
        $appData = Join-Parts $protected.Profile @('AppData')
        if (Test-Under $Path $appData) { return 'is inside AppData, where installed apps live, not projects' }
        if (Test-Under $parent $protected.Profile) {
            $rel = $parent.Substring($protected.Profile.Length)
            if (@($rel.Split($script:Sep) | Where-Object { $_.StartsWith('.') }).Count -gt 0) {
                return "is inside a tool's own dot-folder (for example editor extensions)"
            }
        }
    }
    $flat = $parent.Replace('\', '/')
    if ($flat -match '(^|/)node_modules(/|$)') { return 'is nested inside node_modules; target the project folder only' }
    if ($flat -match '(^|/)resources/app(/|$)') { return 'is part of an installed Electron app' }
    if ($flat -match '(^|/)scoop/apps(/|$)') { return 'is part of a Scoop-installed app' }

    if ($script:VenvNames -contains $leaf) {
        if (-not [IO.File]::Exists((Join-Path $Path 'pyvenv.cfg'))) { return 'no pyvenv.cfg inside, so not proven to be a virtual environment' }
    } elseif ($script:ArtifactMarkers.ContainsKey($leaf)) {
        $found = $false
        foreach ($m in $script:ArtifactMarkers[$leaf]) {
            try { if ([IO.Directory]::GetFiles($parent, $m).Length -gt 0) { $found = $true } } catch {}
        }
        if (-not $found) { return "no $($script:ArtifactMarkers[$leaf] -join ' / ') next to it, so it may not be generated" }
    } elseif ($script:SelfEvidentArtifacts -notcontains $leaf) {
        return "'$leaf' is not a recognised build or dependency folder"
    }

    # Never delete anything git tracks.
    $cur = $parent
    $repo = $false
    while ($cur) {
        $g = [IO.Path]::Combine($cur, '.git')
        if ([IO.Directory]::Exists($g) -or [IO.File]::Exists($g)) { $repo = $true; break }
        $cur = [IO.Path]::GetDirectoryName($cur)
    }
    if ($repo) {
        $git = Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $git) { return 'is in a git repository but git is not available to check for tracked files' }
        $global:LASTEXITCODE = 0
        # icase: the path may be typed in a different case from the one git recorded.
        $tracked = @(& $git -C $parent ls-files -- ":(icase,literal)$leaf" 2>$null)
        if ($LASTEXITCODE -ne 0) { return 'git could not check this repository for tracked files' }
        if ($tracked.Count -gt 0) { return "holds $($tracked.Count) file(s) tracked by git, e.g. $($tracked[0])" }
    }

    if ($script:OnWindows) {
        try {
            $pattern = [regex]::Escape($parent) + '([\\/''"\s]|$)'
            $procs = Get-CimProcessesCached
            $busy = @($procs | Where-Object {
                $_.Name -match '^(node|java|javaw|python|pythonw|dotnet|cargo|rustc|deno|bun)\.exe$' -and
                $_.CommandLine -and ($_.CommandLine.Replace('/', '\') -match $pattern)
            })
            if ($busy.Count -gt 0) { return "a running $($busy[0].Name) (PID $($busy[0].ProcessId)) is using this project" }
        } catch { return 'could not check which processes are using this project' }
    }
    return $null
}
