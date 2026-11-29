param(
    [string]$Config,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
. (Join-Path $PSScriptRoot 'jarvis-common.ps1')
if (-not $Config) { $Config = Join-Path $root 'config.local.json' }

function Fail([string]$message) {
    Write-Error $message -ErrorAction Continue
    exit 1
}

if (-not (Test-Path -LiteralPath $Config)) {
    Fail "Missing $Config. Copy config.example.json to config.local.json and fill in your paths."
}
$cfg = Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json
foreach ($key in @('obs_exe', 'obs_workdir', 'pythonw')) {
    if (-not $cfg.$key) { Fail "config.local.json needs a '$key' value." }
}
foreach ($key in @('launcher_stdout', 'launcher_stderr')) {
    if ($cfg.$key -and $cfg.$key -notmatch '\.log$') {
        Fail "config.local.json: $key must end in .log so git ignores the debug output."
    }
}

$wait = 60
if ($null -ne $cfg.obs_wait_seconds) {
    $parsedWait = 0
    if (-not [int]::TryParse([string]$cfg.obs_wait_seconds, [ref]$parsedWait) -or
        $parsedWait -lt 5 -or $parsedWait -gt 300) {
        Fail "config.local.json: obs_wait_seconds must be an integer in 5-300."
    }
    $wait = $parsedWait
}

$pidPath = Resolve-LocalPath $cfg.pid_path 'jarvis.pid'
$obsPidPath = Resolve-LocalPath $cfg.obs_pid_path 'obs.pid'
$stdoutPath = Resolve-LocalPath $cfg.launcher_stdout 'jarvis.log'
$stderrPath = Resolve-LocalPath $cfg.launcher_stderr 'jarvis.err.log'

$obsRunning = @(Get-Process -Name obs64 -ErrorAction SilentlyContinue).Count -gt 0
$obsOwner = Get-OwnedProcess -Path $obsPidPath -ProcessNames @('obs64')
$obsOwned = [bool]$obsOwner
$entry = Read-HelperPidFile $pidPath
$helperRunning = [bool]($entry -and (Get-HelperProcess -ProcessId $entry.Pid -ExpectedStart $entry.Started))
if (-not $helperRunning -and (Test-Path -LiteralPath $pidPath)) {
    Remove-Item -LiteralPath $pidPath -Force
}

if ($DryRun) {
    if ($obsRunning -and $obsOwned) { Write-Output "dry run: OBS already running and owned by this launcher" }
    elseif ($obsRunning) { Write-Output "dry run: OBS already running; not taking ownership (not started by this launcher)" }
    else { Write-Output "dry run: start '$($cfg.obs_exe)' in '$($cfg.obs_workdir)' with --startreplaybuffer" }
    if ($helperRunning) { Write-Output "dry run: helper already running (skip start)" }
    else { Write-Output "dry run: start '$($cfg.pythonw)' with jarvis.py --wait-obs $wait, hidden, stdout=$stdoutPath" }
    exit 0
}

if (-not $obsRunning) {
    $obsProc = Start-Process -FilePath $cfg.obs_exe -WorkingDirectory $cfg.obs_workdir -ArgumentList '--startreplaybuffer' -PassThru
    Write-OwnedPidFile $obsPidPath $obsProc
    Write-Output "OBS started with the replay buffer flag."
}
elseif ($obsOwned) {
    Write-Output "OBS already running and owned by this launcher; not starting a second copy."
}
else {
    if (Test-Path -LiteralPath $obsPidPath) { Remove-Item -LiteralPath $obsPidPath -Force }
    Write-Output "OBS already running; not taking ownership (not started by this launcher)."
}

if (-not $helperRunning) {
    $proc = Start-Process -FilePath $cfg.pythonw `
        -ArgumentList @('jarvis.py', '--wait-obs', [string]$wait) `
        -WorkingDirectory $root -WindowStyle Hidden `
        -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -PassThru
    Write-HelperPidFile $pidPath $proc
    Write-Output "Helper started hidden (PID $($proc.Id))."
}
else { Write-Output "Helper already running; not starting a second copy." }
