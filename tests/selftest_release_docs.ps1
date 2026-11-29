# Checks README install steps against the shipped release layout.
#   powershell -ExecutionPolicy Bypass -File tests\selftest_release_docs.ps1

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$readme = Get-Content -LiteralPath (Join-Path $root 'README.md') -Raw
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

$install = @(
    '## Install from a release', 'Get-FileHash', 'normal user folder',
    'Python 3.11', 'python -m venv', 'pip install -r requirements.txt',
    'vosk-model-small-it-0.22.zip', 'config.example.json', 'config.local.json',
    'pythonw.exe', 'WebSocket', 'JarvisLauncher.exe', 'SmartScreen', 'unsigned'
)
foreach ($item in $install) {
    Check "README install mentions $item" ($readme -match [regex]::Escape($item)) $item
}
Check 'README accuracy section states synthetic tests and 0.7 threshold' `
    ($readme -match '## Accuracy' -and $readme -match 'synthetic' -and
     $readme -match '0\.7' -and $readme -match 'false.trigger' -and
     $readme -match 'real voices') 'accuracy section incomplete'
Check 'source setup uses the same venv commands' `
    ($readme -match 'python -m venv \.venv' -and
     $readme -match [regex]::Escape('.\.venv\Scripts\python.exe -m pip install')) 'setup section drifted'
Check 'README still documents both bat wrappers' `
    ($readme -match 'jarvis\.bat' -and $readme -match 'stop_jarvis\.bat') 'bat docs missing'
Check 'README points to the release build and verify scripts' `
    ($readme -match 'build-release\.ps1' -and $readme -match 'verify-release\.ps1') 'release scripts undocumented'
Check 'README does not promise ignored design docs to release users' `
    ($readme -notmatch 'kept in the repository as documentation') 'stale docs claim'
Check 'README notes Python on PATH for verification' `
    ($readme -match 'Python\s+3\.11 must be on `PATH`') 'PATH prerequisite missing'

Write-Output "$failures failures"
exit $(if ($failures -eq 0) { 0 } else { 1 })
