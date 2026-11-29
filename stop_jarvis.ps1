param([string]$Config)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
if (-not $Config) { $Config = Join-Path $root 'config.local.json' }
$cfg = if (Test-Path -LiteralPath $Config) { Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json } else { $null }
$pidPath = if ($cfg -and $cfg.pid_path) { Join-Path $root $cfg.pid_path } else { Join-Path $root 'jarvis.pid' }

if (-not (Test-Path -LiteralPath $pidPath)) {
    Write-Output "Helper is not running (no PID file)."
    exit 0
}
$pidValue = 0
if (-not [int]::TryParse((Get-Content -LiteralPath $pidPath -Raw).Trim(), [ref]$pidValue)) {
    Remove-Item -LiteralPath $pidPath -Force
    Write-Output "Stale PID file removed."
    exit 0
}
$proc = Get-Process -Id $pidValue -ErrorAction SilentlyContinue
if (-not $proc) {
    Remove-Item -LiteralPath $pidPath -Force
    Write-Output "Helper was already stopped; stale PID file removed."
    exit 0
}
if ($proc.ProcessName -notin @('pythonw', 'python')) {
    Write-Output "PID $pidValue belongs to $($proc.ProcessName), not the helper. Nothing stopped."
    exit 1
}
Stop-Process -Id $pidValue
Remove-Item -LiteralPath $pidPath -Force
Write-Output "Helper stopped (PID $pidValue). OBS was left running."
