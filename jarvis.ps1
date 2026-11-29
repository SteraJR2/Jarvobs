param(
    [string]$Config,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
if (-not $Config) { $Config = Join-Path $root 'config.local.json' }

function Fail([string]$message) {
    Write-Error $message -ErrorAction Continue
    exit 1
}

function Resolve-LocalPath([string]$value, [string]$fallback) {
    if (-not $value) { $value = $fallback }
    if ([IO.Path]::IsPathRooted($value)) { return $value }
    return Join-Path $root $value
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
if ($cfg.obs_wait_seconds) {
    $parsedWait = 0
    if (-not [int]::TryParse([string]$cfg.obs_wait_seconds, [ref]$parsedWait) -or
        $parsedWait -lt 5 -or $parsedWait -gt 300) {
        Fail "config.local.json: obs_wait_seconds must be an integer in 5-300."
    }
    $wait = $parsedWait
}

$pidPath = Resolve-LocalPath $cfg.pid_path 'jarvis.pid'
$stdoutPath = Resolve-LocalPath $cfg.launcher_stdout 'jarvis.log'
$stderrPath = Resolve-LocalPath $cfg.launcher_stderr 'jarvis.err.log'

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
    if ($obsRunning) { Write-Output "dry run: OBS already running (skip start; its flag is --startreplaybuffer)" }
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
