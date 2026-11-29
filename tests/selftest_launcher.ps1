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
Copy-Item -LiteralPath (Join-Path $root "jarvis.py") -Destination (Join-Path $scriptsDir "jarvis.py")
Copy-Item -LiteralPath (Join-Path $root "stop_jarvis.ps1") -Destination (Join-Path $scriptsDir "stop_jarvis.ps1")
Copy-Item -LiteralPath (Join-Path $root "jarvis-common.ps1") -Destination (Join-Path $scriptsDir "jarvis-common.ps1") -ErrorAction SilentlyContinue

$bufferStopMarker = Join-Path $tmp "buffer-stop-called.txt"
$fakePythonw = Join-Path $tmp "fake-pythonw.cmd"
[IO.File]::WriteAllText($fakePythonw, "@echo off`necho %* > `"$bufferStopMarker`"")
function Clear-BufferStopMarker {
    if (Test-Path -LiteralPath $bufferStopMarker) { Remove-Item -LiteralPath $bufferStopMarker -Force }
}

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
Write-Cfg @{ pythonw = $fakePythonw }
Clear-BufferStopMarker
$stopOut = & (Join-Path $scriptsDir "stop_jarvis.ps1") 2>&1 | Out-String
$stopCode = $LASTEXITCODE
$stillAlive = @(Get-Process -Id $fake.Id -ErrorAction SilentlyContinue).Count -eq 1
Check "stop script refuses python process without jarvis.py" ($stopCode -eq 1 -and $stillAlive) "$stopCode $stopOut"
Check "quit without -CloseObs never stops the buffer" (-not (Test-Path -LiteralPath $bufferStopMarker)) "marker was created"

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

# OBS ownership is reported on dry run and recorded only for OBS we start.
Write-Cfg
$ownedPid = Join-Path $scriptsDir "obs.pid"
if (Test-Path -LiteralPath $ownedPid) { Remove-Item -LiteralPath $ownedPid -Force }
$ownedObs = Start-Process -FilePath (Join-Path $tmp "obs64.exe") -ArgumentList '-c "import time; time.sleep(20)"' -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 300
Write-OwnedPidFile $ownedPid $ownedObs
Run-Dry
Check "launcher reports an owned OBS already running" ($dryOut -match "OBS already running and owned") $dryOut

[IO.File]::WriteAllText($ownedPid, "$($ownedObs.Id)`n2000-01-01T00:00:00.0000000Z")
Run-Dry
Check "launcher does not claim a stale owner file" ($dryOut -notmatch "owned by this launcher" -and $dryOut -match "not taking ownership" -and (Test-Path -LiteralPath $ownedPid)) $dryOut
[IO.File]::WriteAllText($ownedPid, [string]$ownedObs.Id)
Check "owner file without start time is rejected" ($null -eq (Get-OwnedProcess $ownedPid @("obs64"))) "one-line owner accepted"
Stop-Process -Id $ownedObs.Id -ErrorAction SilentlyContinue

# A fake OBS exe that ignores arguments and stays alive, so a real start can be tested.
$stubDir = Join-Path $tmp "obs-stub"
New-Item -ItemType Directory -Path $stubDir | Out-Null
$csc = Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$stubSource = Join-Path $stubDir "obs64.cs"
$stubExe = Join-Path $stubDir "obs64.exe"
[IO.File]::WriteAllText($stubSource, "using System.Threading;`npublic class ObsStub { public static void Main(string[] args) { Thread.Sleep(20000); } }`n")
& $csc /nologo /target:exe "/out:$stubExe" $stubSource | Out-Null
Check "fake OBS exe compiled" ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $stubExe)) "csc=$LASTEXITCODE"
Write-Cfg @{ obs_exe = $stubExe; obs_workdir = $stubDir; pythonw = $pythonExe }
$startOut = & (Join-Path $scriptsDir "jarvis.ps1") 2>&1 | Out-String
$startCode = $LASTEXITCODE
$startedOwner = Get-OwnedProcess $ownedPid @("obs64")
Check "real start records ownership of OBS it started" ($startCode -eq 0 -and $null -ne $startedOwner -and $startOut -match "OBS started") "$startCode $startOut"
if ($startedOwner) { Stop-Process -Id $startedOwner.Id -ErrorAction SilentlyContinue }

$unownedObs = Start-Process -FilePath $stubExe -ArgumentList '--startreplaybuffer' -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 300
[IO.File]::WriteAllText($ownedPid, "$($unownedObs.Id)`n2000-01-01T00:00:00.0000000Z")
$unownedStartOut = & (Join-Path $scriptsDir "jarvis.ps1") 2>&1 | Out-String
Check "real start leaves unowned OBS and clears stale owner" ((@(Get-Process -Id $unownedObs.Id -ErrorAction SilentlyContinue).Count -eq 1) -and -not (Test-Path -LiteralPath $ownedPid) -and $unownedStartOut -match "not taking ownership") $unownedStartOut
Stop-Process -Id $unownedObs.Id -ErrorAction SilentlyContinue

# Quit closes only OBS started by this launcher; the fake OBS ignores close requests.
Write-Cfg @{ pythonw = $fakePythonw }
$stopScript = Join-Path $scriptsDir "stop_jarvis.ps1"
if (Test-Path -LiteralPath $ownedPid) { Remove-Item -LiteralPath $ownedPid -Force }
$badFlagsOut = & $stopScript -ForceObs 2>&1 | Out-String
Check "force without close is rejected" ($LASTEXITCODE -eq 1 -and $badFlagsOut -match "requires -CloseObs") $badFlagsOut

$unownedQuit = Start-Process -FilePath $stubExe -ArgumentList '--startreplaybuffer' -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 300
Clear-BufferStopMarker
$unownedOut = & $stopScript -CloseObs 2>&1 | Out-String
$unownedCode = $LASTEXITCODE
Check "quit leaves unowned OBS running" ((@(Get-Process -Id $unownedQuit.Id -ErrorAction SilentlyContinue).Count -eq 1) -and $unownedCode -eq 0 -and $unownedOut -match "not started by this launcher") "$unownedCode $unownedOut"
Check "quit never stops the buffer of unowned OBS" (-not (Test-Path -LiteralPath $bufferStopMarker)) "marker was created"

$bufferObs = Start-Process -FilePath $stubExe -ArgumentList '--startreplaybuffer' -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 300
Write-OwnedPidFile $ownedPid $bufferObs
Clear-BufferStopMarker
$bufferOut = & $stopScript -CloseObs 2>&1 | Out-String
$bufferCode = $LASTEXITCODE
Check "quit with replay buffer active needs force when close is ignored" ($bufferCode -eq 2 -and $bufferOut -match "did not close within 10 s" -and (Test-Path -LiteralPath $ownedPid) -and (@(Get-Process -Id $bufferObs.Id -ErrorAction SilentlyContinue).Count -eq 1)) "$bufferCode $bufferOut"
Check "quit stops the buffer of owned OBS before closing" ((Test-Path -LiteralPath $bufferStopMarker) -and ((Get-Content -LiteralPath $bufferStopMarker -Raw) -match "--stop-buffer")) (Get-Content -LiteralPath $bufferStopMarker -Raw -ErrorAction SilentlyContinue)
Clear-BufferStopMarker
$forceOut = & $stopScript -CloseObs -ForceObs 2>&1 | Out-String
$forceCode = $LASTEXITCODE
Wait-Process -Id $bufferObs.Id -Timeout 5 -ErrorAction SilentlyContinue
Check "force closes verified OBS and clears ownership" ($forceCode -eq 0 -and $forceOut -match "force-closed" -and -not (Test-Path -LiteralPath $ownedPid) -and (@(Get-Process -Id $bufferObs.Id -ErrorAction SilentlyContinue).Count -eq 0)) "$forceCode $forceOut"
Check "force quit never stops the buffer" (-not (Test-Path -LiteralPath $bufferStopMarker)) "marker was created"
Check "quit output contains no local paths" (($unownedOut + $bufferOut + $forceOut) -notmatch [regex]::Escape($tmp)) "$unownedOut $bufferOut $forceOut"

$recordObs = Start-Process -FilePath $stubExe -ArgumentList '--startreplaybuffer' -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 300
Write-OwnedPidFile $ownedPid $recordObs
$recordOut = & $stopScript -CloseObs 2>&1 | Out-String
$recordCode = $LASTEXITCODE
Check "quit while recording needs force when close is ignored" ($recordCode -eq 2 -and $recordOut -match "did not close within 10 s" -and (Test-Path -LiteralPath $ownedPid) -and (@(Get-Process -Id $recordObs.Id -ErrorAction SilentlyContinue).Count -eq 1)) "$recordCode $recordOut"
$forceRecordOut = & $stopScript -CloseObs -ForceObs 2>&1 | Out-String
Wait-Process -Id $recordObs.Id -Timeout 5 -ErrorAction SilentlyContinue
Check "force closes owned OBS after recording" ($LASTEXITCODE -eq 0 -and $forceRecordOut -match "force-closed" -and (@(Get-Process -Id $recordObs.Id -ErrorAction SilentlyContinue).Count -eq 0)) $forceRecordOut

$staleQuit = Start-Process -FilePath $stubExe -ArgumentList '--startreplaybuffer' -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 300
[IO.File]::WriteAllText($ownedPid, "$($staleQuit.Id)`n2000-01-01T00:00:00.0000000Z")
$staleOut = & $stopScript -CloseObs -ForceObs 2>&1 | Out-String
Check "stale owner file is ignored" ((@(Get-Process -Id $staleQuit.Id -ErrorAction SilentlyContinue).Count -eq 1) -and $staleOut -match "not started by this launcher" -and -not (Test-Path -LiteralPath $ownedPid)) $staleOut
# Quit must not report success when the helper PID belongs to another process.
$foreignHelper = Start-Process -FilePath $pythonExe -ArgumentList '-c "import time; time.sleep(20)"' -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 300
Write-HelperPidFile $pidFile $foreignHelper
$foreignObs = Start-Process -FilePath $stubExe -ArgumentList '--startreplaybuffer' -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 300
if (Test-Path -LiteralPath $ownedPid) { Remove-Item -LiteralPath $ownedPid -Force }
$foreignOut = & $stopScript -CloseObs 2>&1 | Out-String
$foreignCode = $LASTEXITCODE
Check "quit reports helper failure instead of success" (
    $foreignCode -eq 3 -and $foreignOut -match "not the helper" -and
    (@(Get-Process -Id $foreignHelper.Id -ErrorAction SilentlyContinue).Count -eq 1) -and
    (@(Get-Process -Id $foreignObs.Id -ErrorAction SilentlyContinue).Count -eq 1)
) "$foreignCode $foreignOut"

$forceForeignObs = Start-Process -FilePath $stubExe -ArgumentList '--startreplaybuffer' -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 300
Write-OwnedPidFile $ownedPid $forceForeignObs
$forceForeignOut = & $stopScript -CloseObs -ForceObs 2>&1 | Out-String
$forceForeignCode = $LASTEXITCODE
Wait-Process -Id $forceForeignObs.Id -Timeout 5 -ErrorAction SilentlyContinue
Check "force quit reports helper failure after closing owned obs" (
    $forceForeignCode -eq 3 -and $forceForeignOut -match "force-closed" -and
    -not (Test-Path -LiteralPath $ownedPid) -and
    (@(Get-Process -Id $forceForeignObs.Id -ErrorAction SilentlyContinue).Count -eq 0) -and
    (@(Get-Process -Id $foreignHelper.Id -ErrorAction SilentlyContinue).Count -eq 1)
) "$forceForeignCode $forceForeignOut"

foreach ($procId in @($unownedQuit.Id, $bufferObs.Id, $recordObs.Id, $staleQuit.Id,
                     $foreignHelper.Id, $foreignObs.Id, $forceForeignObs.Id)) {
    Stop-Process -Id $procId -ErrorAction SilentlyContinue
}
Write-Cfg

# Status aggregation emits only redacted boolean state.
Copy-Item -LiteralPath (Join-Path $root "jarvis.py") -Destination (Join-Path $scriptsDir "jarvis.py") -Force
Copy-Item -LiteralPath (Join-Path $root "jarvis-status.ps1") -Destination (Join-Path $scriptsDir "jarvis-status.ps1") -Force
$fakePythonDir = Join-Path $tmp "fake-python"
New-Item -ItemType Directory -Path $fakePythonDir | Out-Null
[IO.File]::WriteAllText((Join-Path $fakePythonDir "python.cmd"), "@echo off`necho {`"reachable`":true,`"replay_buffer_active`":true}")
$oldPath = $env:PATH
$env:PATH = "$fakePythonDir;$oldPath"
Write-Cfg
$statusOut = & (Join-Path $scriptsDir "jarvis-status.ps1") 2>&1 | Out-String
$env:PATH = $oldPath
$statusJson = ($statusOut.Trim() | ConvertFrom-Json)
Check "status script reports all four states" (
    $null -ne $statusJson.obsRunning -and $null -ne $statusJson.obsOwned -and
    $null -ne $statusJson.helperRunning -and $statusJson.websocketReachable -eq $true -and
    $statusJson.replayBufferActive -eq $true
) $statusOut
Check "status output contains no local paths" ($statusOut -notmatch [regex]::Escape($tmp) -and $statusOut -notmatch "config.local") $statusOut

[IO.File]::WriteAllText((Join-Path $fakePythonDir "python.cmd"), "@echo off`necho PII_TOKEN $tmp")
$env:PATH = "$fakePythonDir;$oldPath"
$statusFailOut = & (Join-Path $scriptsDir "jarvis-status.ps1") 2>&1 | Out-String
$statusFailCode = $LASTEXITCODE
$env:PATH = $oldPath
Check "status failure is redacted" ($statusFailOut -match "status unavailable" -and $statusFailOut -notmatch "PII_TOKEN" -and $statusFailOut -notmatch [regex]::Escape($tmp)) $statusFailOut
Check "status failure exits nonzero for the ui" ($statusFailCode -ne 0) "exit=$statusFailCode $statusFailOut"

for ($i = 0; $i -lt 10 -and (Test-Path -LiteralPath $tmp); $i++) {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 200
}
if ($failed) { exit 1 }
Write-Output "0 failures"
