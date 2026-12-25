# Proves the cleaner's guards on a throwaway fake profile. Safe to run on a real machine:
# it only passes target ids whose paths come from the faked variables below, and never uses -Tier.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
$clean = Join-Path $PSScriptRoot 'safe_clean.ps1'

$fx = Get-NormalPath (Join-Path ([IO.Path]::GetTempPath()) ('hygiene-selftest-' + [Guid]::NewGuid().ToString('N').Substring(0, 8)))
$me = Join-Parts $fx @('Users', 'me')
$local = Join-Parts $me @('AppData', 'Local')
$temp = Join-Parts $local @('Temp')
$logs = Join-Parts $fx @('logs')
$old = [DateTime]::UtcNow.AddDays(-10)
$script:failures = 0
$script:passes = 0
$script:out = ''
$script:code = 0

function New-File([string]$Path, [switch]$Recent) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, 'data')
    if (-not $Recent) {
        [IO.File]::SetCreationTimeUtc($Path, $old)
        [IO.File]::SetLastWriteTimeUtc($Path, $old)
    }
}
function Set-Old([string]$Dir) {
    [IO.Directory]::SetCreationTimeUtc($Dir, $old)
    [IO.Directory]::SetLastWriteTimeUtc($Dir, $old)
}
function New-Link([string]$Link, [string]$Target) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Link))
    $type = 'SymbolicLink'
    if ($script:OnWindows) { $type = 'Junction' }
    [void](New-Item -ItemType $type -Path $Link -Target $Target)
}
function Invoke-Clean([hashtable]$Params) {
    $Params['LogDir'] = $logs
    $global:LASTEXITCODE = 0
    try { $script:out = (& $clean @Params 2>&1 | Out-String); $script:code = $LASTEXITCODE }
    catch { $script:out = $_.Exception.Message; $script:code = -1 }
}
function Check([string]$Name, [bool]$Ok) {
    if ($Ok) { $script:passes++; Write-Output "PASS  $Name" }
    else { $script:failures++; Write-Output "FAIL  $Name"; Write-Output ($script:out -replace '(?m)^', '      ') }
}
function Has([string]$Path) { return ([IO.File]::Exists($Path) -or [IO.Directory]::Exists($Path)) }

$names = 'USERPROFILE', 'APPDATA', 'LOCALAPPDATA', 'TEMP', 'TMP', 'GRADLE_USER_HOME', 'OneDrive'
$saved = @{}
foreach ($n in $names) { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
$dummy = $null

try {
    $env:USERPROFILE = $me
    $env:APPDATA = Join-Parts $me @('AppData', 'Roaming')
    $env:LOCALAPPDATA = $local
    $env:GRADLE_USER_HOME = $null
    $env:OneDrive = $null
    [void][IO.Directory]::CreateDirectory($temp)
    [void][IO.Directory]::CreateDirectory($env:APPDATA)
    $env:TEMP = $temp
    $env:TMP = $temp

    $canary = Join-Parts $fx @('canary', 'precious.txt')
    New-File $canary
    $canaryDir = [IO.Path]::GetDirectoryName($canary)

    # --- temp: age rule, unit rule, links
    $oldFile = Join-Parts $temp @('old.tmp'); New-File $oldFile
    $newFile = Join-Parts $temp @('new.tmp'); New-File $newFile -Recent
    $oldDirFile = Join-Parts $temp @('olddir', 'a.bin'); New-File $oldDirFile
    New-Link (Join-Parts $temp @('olddir', 'link')) $canaryDir
    Set-Old (Join-Parts $temp @('olddir'))
    $mixedOld = Join-Parts $temp @('mixed', 'old.bin'); New-File $mixedOld
    New-File (Join-Parts $temp @('mixed', 'deep', 'new.bin')) -Recent
    New-Link (Join-Parts $temp @('toplink')) $canaryDir

    Invoke-Clean @{ Id = 'temp' }
    Check 'dry run deletes nothing' ((Has $oldFile) -and (Has $oldDirFile) -and $script:code -eq 0)
    Invoke-Clean @{ Id = 'temp'; Execute = $true }
    Check 'old temp files removed' (-not (Has $oldFile) -and -not (Has $oldDirFile))
    Check 'recent temp file kept' (Has $newFile)
    Check 'folder with any recent file kept whole' (Has $mixedOld)
    Check 'links inside temp not followed' (Has $canary)

    # --- TEMP pointing somewhere dangerous
    # Every -Execute case stays inside the fixture, so a broken guard could only damage fake files.
    # The drive root is therefore only asked about, never cleaned.
    $script:out = ''
    Check 'drive root is refused' ([bool](Get-ProtectionReason -Path ([IO.Path]::GetPathRoot($fx)) -Protected (Get-ProtectedSet)))
    $doc = Join-Parts $me @('Documents', 'temp', 'thesis.docx'); New-File $doc
    $rootFile = Join-Parts $me @('notes.txt'); New-File $rootFile
    foreach ($bad in @($me, (Join-Parts $me @('Documents', 'temp')), $local)) {
        $env:TEMP = $bad
        Invoke-Clean @{ Id = 'temp'; Execute = $true }
        Check "TEMP=$bad is refused" ($script:code -eq 2 -and (Has $doc) -and (Has $rootFile))
    }
    $env:TEMP = $temp

    # --- ask tier and name filter
    $dump = Join-Parts $me @('java_pid1.hprof'); New-File $dump
    $nested = Join-Parts $me @('project', 'keep.hprof'); New-File $nested
    Invoke-Clean @{ Id = 'heap-dumps'; Execute = $true }
    Check 'ask tier refused without -AllowAsk' ($script:code -eq 2 -and (Has $dump))
    Invoke-Clean @{ Id = 'heap-dumps'; Execute = $true; AllowAsk = $true }
    Check 'name filter removes only matching files in that folder' (-not (Has $dump) -and (Has $nested) -and (Has $rootFile))

    # --- a cache folder that is really a junction to something else
    $rpiParent = Join-Parts $local @('Raspberry Pi', 'Raspberry Pi Imager')
    New-Link (Join-Parts $rpiParent @('cache')) $canaryDir
    Invoke-Clean @{ Id = 'rpi-imager-cache'; Execute = $true }
    Check 'target that is a link is refused' ($script:code -eq 2 -and (Has $canary))
    [IO.Directory]::Delete((Join-Parts $rpiParent @('cache')), $false)

    # --- running process guard
    $img = Join-Parts $rpiParent @('cache', 'os.img'); New-File $img
    if ($script:OnWindows) {
        $exe = Join-Path $fx 'rpi-imager.exe'
        [IO.File]::Copy((Join-Path $env:SystemRoot 'System32\PING.EXE'), $exe)
        $dummy = Start-Process -FilePath $exe -ArgumentList '-n 120 127.0.0.1' -PassThru -WindowStyle Hidden
    } else {
        $exe = Join-Path $fx 'rpi-imager'
        [IO.File]::Copy('/bin/sleep', $exe)
        & chmod +x $exe
        $dummy = Start-Process -FilePath $exe -ArgumentList '120' -PassThru
    }
    Start-Sleep -Milliseconds 700
    Invoke-Clean @{ Id = 'rpi-imager-cache'; Execute = $true }
    Check 'running app blocks its cache' ((Has $img) -and $script:out -match 'SKIPPED')
    Stop-Process -Id $dummy.Id -Force
    $dummy.WaitForExit()
    $dummy = $null
    Invoke-Clean @{ Id = 'rpi-imager-cache'; Execute = $true }
    Check 'cache cleaned once app is closed' (-not (Has $img))

    # --- arguments
    Invoke-Clean @{ Id = 'no-such-target'; Execute = $true }
    Check 'unknown id does nothing' ($script:code -eq 1)
    Invoke-Clean @{ Paths = $me; Execute = $true }
    Check 'there is no free-form path parameter' ($script:code -ne 0 -and (Has $rootFile))

    # --- project artifacts
    $proj = Join-Parts $me @('Documents', 'app')
    New-File (Join-Parts $proj @('package.json'))
    New-File (Join-Parts $proj @('node_modules', 'dep', 'index.js'))
    New-Link (Join-Parts $proj @('node_modules', 'linked')) $canaryDir
    $nm = Join-Parts $proj @('node_modules')
    Invoke-Clean @{ ProjectArtifact = $nm }
    Check 'artifact dry run deletes nothing' ((Has $nm) -and $script:code -eq 0)
    Invoke-Clean @{ ProjectArtifact = $nm; Execute = $true }
    Check 'verified node_modules removed' (-not (Has $nm) -and $script:code -eq 0)
    Check 'link inside node_modules unlinked, target intact' (Has $canary)

    $stray = Join-Parts $me @('Documents', 'stray', 'node_modules', 'x.js'); New-File $stray
    Invoke-Clean @{ ProjectArtifact = [IO.Path]::GetDirectoryName($stray); Execute = $true }
    Check 'no marker file, refused' ((Has $stray) -and $script:code -eq 2)

    $android = Join-Parts $me @('Documents', 'droid', 'app')
    New-File (Join-Parts $android @('build.gradle.kts'))
    $mapping = Join-Parts $android @('build', 'outputs', 'mapping', 'release', 'mapping.txt'); New-File $mapping
    $build = Join-Parts $android @('build')
    Invoke-Clean @{ ProjectArtifact = $build; Execute = $true }
    Check 'build with R8 mapping refused' (Has $mapping)
    $ks = Join-Parts $build @('release.jks'); New-File $ks
    Invoke-Clean @{ ProjectArtifact = $build; Execute = $true; IncludeBuildOutputs = $true }
    Check 'build holding a keystore refused even with -IncludeBuildOutputs' (Has $ks)
    [IO.File]::Delete($ks)
    Invoke-Clean @{ ProjectArtifact = $build; Execute = $true; IncludeBuildOutputs = $true }
    Check 'build removed after explicit opt-in' (-not (Has $build))

    $ext = Join-Parts $me @('.vscode', 'extensions', 'e', 'node_modules', 'x.js'); New-File $ext
    New-File (Join-Parts $me @('.vscode', 'extensions', 'e', 'package.json'))
    Invoke-Clean @{ ProjectArtifact = [IO.Path]::GetDirectoryName($ext); Execute = $true }
    Check 'editor extension internals refused' (Has $ext)

    $inApp = Join-Parts $local @('Programs', 'tool', 'node_modules', 'x.js'); New-File $inApp
    New-File (Join-Parts $local @('Programs', 'tool', 'package.json'))
    Invoke-Clean @{ ProjectArtifact = [IO.Path]::GetDirectoryName($inApp); Execute = $true }
    Check 'installed app under AppData refused' (Has $inApp)

    $sync = Join-Parts $me @('OneDrive', 'p', 'node_modules', 'x.js'); New-File $sync
    New-File (Join-Parts $me @('OneDrive', 'p', 'package.json'))
    Invoke-Clean @{ ProjectArtifact = [IO.Path]::GetDirectoryName($sync); Execute = $true }
    Check 'OneDrive project refused' (Has $sync)

    Invoke-Clean @{ ProjectArtifact = 'node_modules' }
    Check 'relative path refused' ($script:code -eq 2)

    if (Get-Command git -CommandType Application -ErrorAction SilentlyContinue) {
        $repo = Join-Parts $me @('Documents', 'repo')
        New-File (Join-Parts $repo @('package.json'))
        $tracked = Join-Parts $repo @('dist', 'handmade.js'); New-File $tracked
        $ErrorActionPreference = 'Continue'
        & git -C $repo init -q 2>$null
        & git -C $repo add -f dist/handmade.js 2>$null
        $ErrorActionPreference = 'Stop'
        Invoke-Clean @{ ProjectArtifact = (Join-Parts $repo @('dist')); Execute = $true }
        Check 'folder with git-tracked files refused' ((Has $tracked) -and $script:out -match 'tracked by git')
    } else {
        Write-Output 'SKIP  git not installed'
    }

    Check 'canary untouched at the end' (Has $canary)
}
finally {
    if ($dummy) { Stop-Process -Id $dummy.Id -Force -ErrorAction SilentlyContinue }
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    # Remove the fixture without following any link.
    if ([IO.Directory]::Exists($fx)) {
        $tree = Get-Tree $fx
        foreach ($l in $tree.Links) {
            try {
                if ($l -is [IO.DirectoryInfo]) { [IO.Directory]::Delete($l.FullName, $false) } else { [IO.File]::Delete($l.FullName) }
            } catch {}
        }
        foreach ($f in (Get-Tree $fx).Files) { try { $f.IsReadOnly = $false; [IO.File]::Delete($f.FullName) } catch {} }
        foreach ($d in @((Get-Tree $fx).Dirs | Sort-Object { $_.Length } -Descending)) { try { [IO.Directory]::Delete($d, $false) } catch {} }
    }
}

Write-Output ''
Write-Output "$script:passes passed, $script:failures failed"
if ($script:failures -gt 0) { exit 1 }
exit 0
