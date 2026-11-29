$failed = 0
function Check([string]$name, [bool]$ok, [string]$detail = "") {
    if ($ok) { Write-Output "PASS  $name" }
    else { Write-Output "FAIL  $name  [$detail]"; $script:failed++ }
}

$tmp = Join-Path $env:TEMP ("jarvis-launcher-test-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $tmp | Out-Null
$cfg = @{
    obs_exe = "C:\fake\obs64.exe"
    obs_workdir = "C:\fake"
    pythonw = "C:\fake\pythonw.exe"
    launcher_stdout = "jarvis.log"
    launcher_stderr = "jarvis.err.log"
    pid_path = "jarvis.pid"
    obs_wait_seconds = 60
} | ConvertTo-Json
$scriptsDir = Join-Path $tmp "scripts"
New-Item -ItemType Directory -Path $scriptsDir | Out-Null
$cfgPath = Join-Path $scriptsDir "config.local.json"
[IO.File]::WriteAllText($cfgPath, $cfg)

$root = Split-Path -Parent $PSScriptRoot
$out = & (Join-Path $root "jarvis.ps1") -Config $cfgPath -DryRun 2>&1 | Out-String
Check "dry run names the OBS replay-buffer flag" ($out -match "--startreplaybuffer") $out
Check "dry run names the hidden helper" ($out -match "pythonw") $out
Check "dry run starts no processes" (-not (Test-Path (Join-Path $tmp "jarvis.pid"))) $out

# The production scripts live in the repo root. A copy must find its own
# sibling config/PID file, not one in the parent directory.
Copy-Item -LiteralPath (Join-Path $root "jarvis.ps1") -Destination (Join-Path $scriptsDir "jarvis.ps1")
Copy-Item -LiteralPath (Join-Path $root "stop_jarvis.ps1") -Destination (Join-Path $scriptsDir "stop_jarvis.ps1")
$out2 = & (Join-Path $scriptsDir "jarvis.ps1") -DryRun 2>&1 | Out-String
Check "launcher finds config beside its own script" ($out2 -match "--startreplaybuffer") $out2
[IO.File]::WriteAllText((Join-Path $scriptsDir "jarvis.pid"), [string]$PID)
$out3 = & (Join-Path $scriptsDir "stop_jarvis.ps1") 2>&1 | Out-String
Check "stop script finds PID beside its own script" ($out3 -match "not the helper") $out3

Remove-Item -LiteralPath $tmp -Recurse -Force
if ($failed) { exit 1 }
Write-Output "0 failures"
