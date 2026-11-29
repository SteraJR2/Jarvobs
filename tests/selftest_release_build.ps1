# Tests for scripts/build-release.ps1 (no personal data or real release version).
#   powershell -ExecutionPolicy Bypass -File tests\selftest_release_build.ps1

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$root = Split-Path -Parent $here
$script = Join-Path $root 'scripts\build-release.ps1'
$dist = Join-Path $root 'dist'
$failures = 0

function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) {
        Write-Output "PASS  $Name"
    }
    else {
        $script:failures++
        Write-Output "FAIL  $Name  [$Detail]"
    }
}

function Invoke-Build {
    param([string[]]$BuildArgs)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $script @BuildArgs 2>&1 | Out-String
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previous
    }
    return @{ Code = $code; Text = $output }
}

$expected = @(
    'JarvisLauncher.exe', 'jarvis.ps1', 'stop_jarvis.ps1', 'jarvis-common.ps1',
    'jarvis-status.ps1', 'jarvis.py', 'listen.py', 'obs_ws.py', 'speech.py',
    'save_clip.py', 'requirements.txt', 'config.example.json', 'config.json',
    'README.md', 'LICENSE', 'jarvis.bat', 'stop_jarvis.bat', 'BUILD_INFO.txt',
    'DOTNET-LICENSE.txt', 'DOTNET-THIRD-PARTY-NOTICES.txt'
)

if (-not (Test-Path -LiteralPath $script)) {
    Check 'build script exists' $false "missing $script"
    Write-Output "$failures failures"
    exit 1
}

$dirtyMarker = Join-Path $root 'release-selftest-dirty.tmp'
try {
    Set-Content -LiteralPath $dirtyMarker -Value 'temporary test marker'
    $dirty = Invoke-Build @('-Version', '9.9.9')
    $ok = ([int]$dirty.Code -ne 0) -and ([string]$dirty.Text -match 'working tree')
    Check 'dirty tree is refused' $ok "code=$($dirty.Code)"
}
finally {
    if (Test-Path -LiteralPath $dirtyMarker) { Remove-Item -LiteralPath $dirtyMarker -Force }
}

$invalid = Invoke-Build @('-Version', '0.1.0_bad')
$ok = ([int]$invalid.Code -ne 0) -and ([string]$invalid.Text -match 'invalid version')
Check 'unsafe version override is refused' $ok "code=$($invalid.Code)"

$good = Invoke-Build @()
$ok = ([int]$good.Code -eq 0)
$tail = $good.Text.Substring([Math]::Max(0, $good.Text.Length - 240))
Check 'default version build succeeds' $ok "code=$($good.Code) tail=$tail"

$stageName = 'Jarvobs-v0.1.0-win-x64'
$stage = Join-Path $dist $stageName
$zip = Join-Path $dist "$stageName.zip"
if (Test-Path -LiteralPath $stage) {
    $actual = @(Get-ChildItem -LiteralPath $stage -Recurse -File | ForEach-Object {
        $_.FullName.Substring($stage.Length + 1).Replace('\', '/')
    } | Sort-Object)
    $diff = @(Compare-Object -ReferenceObject ($expected | Sort-Object) -DifferenceObject $actual)
    Check 'staged files match the allowlist exactly' ($diff.Count -eq 0) ($actual -join ', ')
}
else {
    Check 'staged files match the allowlist exactly' $false 'stage folder missing'
}

$infoPath = Join-Path $stage 'BUILD_INFO.txt'
if (Test-Path -LiteralPath $infoPath) {
    $info = Get-Content -LiteralPath $infoPath -Raw
    $flat = $info -replace "`r?`n", ' | '
    $ok = ($info -match 'version=0\.1\.0') -and
          ($info -match 'commit=[0-9a-f]{40}') -and
          ($info -match 'utc=\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z') -and
          ($info -match 'dotnet_sdk=\d+\.\d+\.\d+')
    Check 'build info has version, commit, UTC date and SDK' $ok $flat
    $ok = ($info -notmatch '[A-Z]:\\Users\\') -and
          ($info -notmatch 'AppData') -and ($info -notmatch '@')
    Check 'build info has no local paths or usernames' $ok $flat
}
else {
    Check 'build info has version, commit, UTC date and SDK' $false 'BUILD_INFO.txt missing'
}

if (Test-Path -LiteralPath $zip) {
    $want = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
    $got = (Get-Content -LiteralPath "$zip.sha256" -TotalCount 1).Trim()
    Check 'sha256 file matches the zip' ($got -eq $want) "want=$want got=$got"
    $notes = Get-Content -LiteralPath (Join-Path $dist 'release-notes.md') -Raw
    $ok = ($notes -match $want) -and ($notes -match '[0-9a-f]{40}') -and
          ($notes -match 'unsigned') -and ($notes -match 'source')
    Check 'release notes carry hash, commit and warnings' $ok 'release-notes.md missing required text'
}
else {
    Check 'sha256 file matches the zip' $false 'zip missing'
}

Write-Output "$failures failures"
exit $(if ($failures -eq 0) { 0 } else { 1 })
