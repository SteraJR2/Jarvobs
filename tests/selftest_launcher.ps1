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
Copy-Item -LiteralPath (Join-Path $root "jarvis-common.ps1") -Destination (Join-Path $scriptsDir "jarvis-common.ps1") -ErrorAction SilentlyContinue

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

Write-Cfg @{ obs_wait_seconds = 0 }
Run-Dry
Check "rejects obs_wait_seconds=0" ($dryCode -eq 1 -and $dryOut -match "5-300") $dryOut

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

# A live python process that is NOT the helper must not block startup or be stopped.
$pythonExe = (Get-Command python).Source
$fake = Start-Process -FilePath $pythonExe -ArgumentList '-c "import time; time.sleep(20)"' -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 300
$pidFile = Join-Path $scriptsDir "jarvis.pid"
Write-Cfg
[IO.File]::WriteAllText($pidFile, [string]$fake.Id)
Run-Dry
Check "launcher ignores python process without jarvis.py" ($dryCode -eq 0 -and $dryOut -match "start .*pythonw" -and $dryOut -notmatch "helper already running") $dryOut

[IO.File]::WriteAllText($pidFile, [string]$fake.Id)
$stopOut = & (Join-Path $scriptsDir "stop_jarvis.ps1") 2>&1 | Out-String
$stopCode = $LASTEXITCODE
$stillAlive = @(Get-Process -Id $fake.Id -ErrorAction SilentlyContinue).Count -eq 1
Check "stop script refuses python process without jarvis.py" ($stopCode -eq 1 -and $stillAlive) "$stopCode $stopOut"

. (Join-Path $scriptsDir "jarvis-common.ps1")
Write-HelperPidFile $pidFile $fake
$pidLines = @(Get-Content -LiteralPath $pidFile)
Check "pid file stores process start time" ($pidLines.Count -ge 2 -and $pidLines[0] -eq [string]$fake.Id -and $pidLines[1] -match "^\d{4}-") ($pidLines -join " | ")
$wrongStart = @([string]$fake.Id, "2000-01-01T00:00:00.0000000Z")
[IO.File]::WriteAllText($pidFile, ($wrongStart -join "`n"))
Run-Dry
Check "launcher rejects mismatched start time" ($dryCode -eq 0 -and $dryOut -match "start .*pythonw" -and $dryOut -notmatch "helper already running") $dryOut

$fakeHelper = Start-Process -FilePath $pythonExe -ArgumentList '-c "import time; time.sleep(20) # jarvis.py"' -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 300
Write-HelperPidFile $pidFile $fakeHelper
Run-Dry
Check "launcher recognizes jarvis.py helper" ($dryCode -eq 0 -and $dryOut -match "helper already running") $dryOut

$absolutePid = Join-Path $tmp "absolute.pid"
Write-Cfg @{ pid_path = $absolutePid }
[IO.File]::WriteAllText($absolutePid, [string]$fake.Id)
$absOut = & (Join-Path $scriptsDir "stop_jarvis.ps1") 2>&1 | Out-String
Check "stop script uses absolute pid_path" ($absOut -match "not the helper") "$absOut"

Stop-Process -Id $fake.Id -ErrorAction SilentlyContinue
Stop-Process -Id $fakeHelper.Id -ErrorAction SilentlyContinue

Write-Cfg
[IO.File]::WriteAllText((Join-Path $scriptsDir "jarvis.pid"), [string]$PID)
$out3 = & (Join-Path $scriptsDir "stop_jarvis.ps1") 2>&1 | Out-String
Check "stop script finds PID beside its own script" ($out3 -match "not the helper") $out3

$fakeObs = Start-Process -FilePath $pythonExe -ArgumentList '-c "import time; time.sleep(20)"' -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 300
$ownerPid = Join-Path $tmp "owned.pid"
Write-OwnedPidFile $ownerPid $fakeObs
$ownerLines = @(Get-Content -LiteralPath $ownerPid)
Check "owner file stores process start time" ($ownerLines.Count -eq 2 -and $ownerLines[0] -eq [string]$fakeObs.Id -and $ownerLines[1] -match "^\d{4}-") ($ownerLines -join " | ")

Copy-Item -LiteralPath $pythonExe -Destination (Join-Path $tmp "obs64.exe") -Force
$obsLike = Start-Process -FilePath (Join-Path $tmp "obs64.exe") -ArgumentList '-c "import time; time.sleep(20)"' -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 300
Write-OwnedPidFile $ownerPid $obsLike
$owned = Get-OwnedProcess $ownerPid @("obs64")
Check "owned process is verified" ($null -ne $owned -and $owned.Id -eq $obsLike.Id) ("owned=$owned")

[IO.File]::WriteAllText($ownerPid, "$($obsLike.Id)`n2000-01-01T00:00:00.0000000Z")
Check "mismatched start time is rejected" ($null -eq (Get-OwnedProcess $ownerPid @("obs64"))) "stale start accepted"
Stop-Process -Id $fakeObs.Id -ErrorAction SilentlyContinue
Stop-Process -Id $obsLike.Id -ErrorAction SilentlyContinue

Remove-Item -LiteralPath $tmp -Recurse -Force
if ($failed) { exit 1 }
Write-Output "0 failures"
