param([string]$Config)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
. (Join-Path $PSScriptRoot 'jarvis-common.ps1')
if (-not $Config) { $Config = Join-Path $root 'config.local.json' }
$cfg = if (Test-Path -LiteralPath $Config) { Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json } else { $null }
$pidPath = if ($cfg -and $cfg.pid_path) { Join-Path $root $cfg.pid_path } else { Join-Path $root 'jarvis.pid' }

if (-not (Test-Path -LiteralPath $pidPath)) {
    Write-Output "Helper is not running (no PID file)."
    exit 0
}
$entry = Read-HelperPidFile $pidPath
if (-not $entry) {
    Remove-Item -LiteralPath $pidPath -Force
    Write-Output "Stale PID file removed."
    exit 0
}
$helper = Get-HelperProcess -ProcessId $entry.Pid -ExpectedStart $entry.Started
if (-not $helper) {
    $other = Get-Process -Id $entry.Pid -ErrorAction SilentlyContinue
    if (-not $other) {
        Remove-Item -LiteralPath $pidPath -Force
        Write-Output "Helper was already stopped; stale PID file removed."
        exit 0
    }
    Write-Output "PID $($entry.Pid) belongs to $($other.ProcessName), not the helper. Nothing stopped."
    exit 1
}
Stop-Process -Id $helper.Id
Remove-Item -LiteralPath $pidPath -Force
Write-Output "Helper stopped (PID $($helper.Id)). OBS was left running."
