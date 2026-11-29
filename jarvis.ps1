param(
    [string]$Config,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
if (-not $Config) { $Config = Join-Path $root 'config.local.json' }

if (-not (Test-Path -LiteralPath $Config)) {
    Write-Error "Missing $Config. Copy config.example.json to config.local.json and fill in your paths."
    exit 1
}
$cfg = Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json
foreach ($key in @('obs_exe', 'obs_workdir', 'pythonw')) {
    if (-not $cfg.$key) { Write-Error "config.local.json needs a '$key' value."; exit 1 }
}

$pidPath = if ($cfg.pid_path) { Join-Path $root $cfg.pid_path } else { Join-Path $root 'jarvis.pid' }
$stdoutPath = Join-Path $root ($(if ($cfg.launcher_stdout) { $cfg.launcher_stdout } else { 'jarvis.log' }))
$stderrPath = Join-Path $root ($(if ($cfg.launcher_stderr) { $cfg.launcher_stderr } else { 'jarvis.err.log' }))
$wait = if ($cfg.obs_wait_seconds) { $cfg.obs_wait_seconds } else { 60 }

$obsRunning = @(Get-Process -Name obs64 -ErrorAction SilentlyContinue).Count -gt 0
$helperRunning = $false
if (Test-Path -LiteralPath $pidPath) {
    $oldPid = 0
    if ([int]::TryParse((Get-Content -LiteralPath $pidPath -Raw).Trim(), [ref]$oldPid)) {
        $old = Get-Process -Id $oldPid -ErrorAction SilentlyContinue
        if ($old -and $old.ProcessName -in @('pythonw', 'python')) { $helperRunning = $true }
        elseif ($old) { Remove-Item -LiteralPath $pidPath -Force }
    }
    else { Remove-Item -LiteralPath $pidPath -Force }
}

if ($DryRun) {
    if ($obsRunning) { Write-Output "dry run: OBS already running (skip start)" }
    else { Write-Output "dry run: start '$($cfg.obs_exe)' in '$($cfg.obs_workdir)' with --startreplaybuffer" }
    if ($helperRunning) { Write-Output "dry run: helper already running (skip start)" }
    else { Write-Output "dry run: start '$($cfg.pythonw)' with jarvis.py --wait-obs $wait, hidden, stdout=$stdoutPath" }
    exit 0
}

if (-not $obsRunning) {
    Start-Process -FilePath $cfg.obs_exe -WorkingDirectory $cfg.obs_workdir -ArgumentList '--startreplaybuffer' | Out-Null
    Write-Output "OBS started with the replay buffer flag."
}
else { Write-Output "OBS already running; not starting a second copy." }

if (-not $helperRunning) {
    $proc = Start-Process -FilePath $cfg.pythonw `
        -ArgumentList @('jarvis.py', '--wait-obs', [string]$wait) `
        -WorkingDirectory $root -WindowStyle Hidden `
        -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -PassThru
    [IO.File]::WriteAllText($pidPath, [string]$proc.Id)
    Write-Output "Helper started hidden (PID $($proc.Id))."
}
else { Write-Output "Helper already running; not starting a second copy." }
