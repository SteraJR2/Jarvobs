$failed = 0
function Check([string]$name, [bool]$ok, [string]$detail = "") {
    if ($ok) { Write-Output "PASS  $name" }
    else { Write-Output "FAIL  $name  [$detail]"; $script:failed++ }
}

$tmp = Join-Path $env:TEMP ("jarvis-launcher-test-" + [guid]::NewGuid().ToString("N"))
$scriptsDir = Join-Path $tmp "scripts"
New-Item -ItemType Directory -Path $scriptsDir | Out-Null
$root = Split-Path -Parent $PSScriptRoot
Copy-Item -LiteralPath (Join-Path $root "jarvis.ps1") -Destination (Join-Path $scriptsDir "jarvis.ps1")
Copy-Item -LiteralPath (Join-Path $root "stop_jarvis.ps1") -Destination (Join-Path $scriptsDir "stop_jarvis.ps1")

function Write-Cfg([hashtable]$overrides = @{}) {
    $cfg = @{
        obs_exe = "C:\Program Files\OBS\obs64.exe"
        obs_workdir = "C:\Program Files\OBS"
        pythonw = "C:\Program Files\Python\pythonw.exe"
        launcher_stdout = "jarvis.log"
        launcher_stderr = "jarvis.err.log"
        pid_path = "jarvis.pid"
        obs_wait_seconds = 60
    }
    foreach ($key in $overrides.Keys) { $cfg[$key] = $overrides[$key] }
    $path = Join-Path $scriptsDir "config.local.json"
    [IO.File]::WriteAllText($path, ($cfg | ConvertTo-Json))
    return $path
}

function Run-Dry {
    $script:dryOut = & (Join-Path $scriptsDir "jarvis.ps1") -DryRun 2>&1 | Out-String
    $script:dryCode = $LASTEXITCODE
}

$cfgPath = Write-Cfg
Run-Dry
Check "dry run names the OBS replay-buffer flag" ($dryOut -match "--startreplaybuffer") $dryOut
Check "dry run names the hidden helper" ($dryOut -match "pythonw") $dryOut
Check "dry run accepts paths containing spaces" ($dryCode -eq 0 -and $dryOut -match "Program Files") $dryOut
$noPid = -not (Test-Path -LiteralPath (Join-Path $scriptsDir "jarvis.pid"))
Check "dry run starts no processes" $noPid $dryOut
Check "launcher finds config beside its own script" ($dryOut -match "--startreplaybuffer") $dryOut

Write-Cfg @{ obs_wait_seconds = "60 --inject" }
Run-Dry
Check "rejects non-integer obs_wait_seconds" ($dryCode -eq 1 -and $dryOut -match "obs_wait_seconds") $dryOut
Check "config cannot inject extra arguments" ($dryOut -notmatch "--inject") $dryOut

foreach ($bad in @(4, 301)) {
    Write-Cfg @{ obs_wait_seconds = $bad }
    Run-Dry
    Check "rejects obs_wait_seconds=$bad (allowed 5-300)" ($dryCode -eq 1 -and $dryOut -match "5-300") $dryOut
}
foreach ($good in @(5, 300)) {
    Write-Cfg @{ obs_wait_seconds = $good }
    Run-Dry
    Check "accepts obs_wait_seconds=$good" ($dryCode -eq 0 -and $dryOut -match "--wait-obs $good") $dryOut
}

Write-Cfg @{ launcher_stdout = "transcript.txt" }
Run-Dry
Check "rejects non-.log stdout path" ($dryCode -eq 1 -and $dryOut -match "\.log") $dryOut

$missing = Join-Path $tmp "missing.json"
$missingOut = & (Join-Path $scriptsDir "jarvis.ps1") -Config $missing -DryRun 2>&1 | Out-String
$missingCode = $LASTEXITCODE
Check "missing config exits 1" ($missingCode -eq 1 -and $missingOut -match "Missing") "$missingCode $missingOut"

Write-Cfg
[IO.File]::WriteAllText((Join-Path $scriptsDir "jarvis.pid"), [string]$PID)
$out3 = & (Join-Path $scriptsDir "stop_jarvis.ps1") 2>&1 | Out-String
Check "stop script finds PID beside its own script" ($out3 -match "not the helper") $out3

Remove-Item -LiteralPath $tmp -Recurse -Force
if ($failed) { exit 1 }
Write-Output "0 failures"
