param([string]$Config, [switch]$CloseObs, [switch]$ForceObs)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
. (Join-Path $PSScriptRoot 'jarvis-common.ps1')
if (-not $Config) { $Config = Join-Path $root 'config.local.json' }
$cfg = if (Test-Path -LiteralPath $Config) { Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json } else { $null }
$pidPath = Resolve-LocalPath $(if ($cfg) { $cfg.pid_path }) 'jarvis.pid'
$obsPidPath = Resolve-LocalPath $(if ($cfg) { $cfg.obs_pid_path }) 'obs.pid'

if ($ForceObs -and -not $CloseObs) {
    Write-Error '-ForceObs requires -CloseObs.' -ErrorAction Continue
    exit 1
}

# Best-effort buffer stop for OBS we verified as ours. No pipes are redirected:
# pythonw is short-lived, and its output must never reach the launcher UI.
function Invoke-BufferStop {
    $scriptPath = Join-Path $root 'jarvis.py'
    $pythonw = if ($cfg) { $cfg.pythonw } else { $null }
    if (-not $pythonw -or -not (Test-Path -LiteralPath $scriptPath)) { return }
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $pythonw
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $quotedScript = '"' + $scriptPath.Replace('"', '\"') + '"'
        $psi.Arguments = "$quotedScript --stop-buffer"
        $proc = [System.Diagnostics.Process]::Start($psi)
        try {
            # jarvis.py caps connect at 2 s and all requests at 7 s (5 s poll
            # plus 2 s headroom). Give it slack so a slow stop is not killed.
            if (-not $proc.WaitForExit(15000)) { $proc.Kill() }
        }
        finally { $proc.Dispose() }
    }
    catch {
        # The optional buffer stop must not prevent OBS from being closed.
    }
}

$helperCode = 0
if (-not (Test-Path -LiteralPath $pidPath)) {
    Write-Output "Helper is not running (no PID file)."
}
else {
    $entry = Read-HelperPidFile $pidPath
    if (-not $entry) {
        Remove-Item -LiteralPath $pidPath -Force
        Write-Output "Stale PID file removed."
    }
    else {
        $helper = Get-HelperProcess -ProcessId $entry.Pid -ExpectedStart $entry.Started
        if (-not $helper) {
            $other = Get-Process -Id $entry.Pid -ErrorAction SilentlyContinue
            if (-not $other) {
                Remove-Item -LiteralPath $pidPath -Force
                Write-Output "Helper was already stopped; stale PID file removed."
            }
            else {
                Write-Output "PID $($entry.Pid) belongs to $($other.ProcessName), not the helper. Nothing stopped."
                $helperCode = 1
            }
        }
        else {
            Stop-Process -Id $helper.Id
            Remove-Item -LiteralPath $pidPath -Force
            if ($CloseObs) { Write-Output "Helper stopped (PID $($helper.Id))." }
            else { Write-Output "Helper stopped (PID $($helper.Id)). OBS was left running." }
        }
    }
}

if (-not $CloseObs) { exit $helperCode }

# Exit 2 is reserved for "OBS needs force". A helper that could not be stopped
# is a partial failure, so the UI must not claim success (exit 3).
$quitCode = if ($helperCode -ne 0) { 3 } else { 0 }

$owner = Get-OwnedProcess -Path $obsPidPath -ProcessNames @('obs64')
if (-not $owner) {
    if (Test-Path -LiteralPath $obsPidPath) { Remove-Item -LiteralPath $obsPidPath -Force }
    Write-Output "OBS was not started by this launcher; left it running."
    exit $quitCode
}

if ($ForceObs) {
    $verify = Get-OwnedProcess -Path $obsPidPath -ProcessNames @('obs64')
    if (-not $verify) {
        if (Test-Path -LiteralPath $obsPidPath) { Remove-Item -LiteralPath $obsPidPath -Force }
        Write-Output "OBS was not started by this launcher; left it running."
        exit $quitCode
    }
    Stop-Process -Id $verify.Id -Force
    Remove-Item -LiteralPath $obsPidPath -Force
    Write-Output "OBS force-closed (PID $($verify.Id))."
    exit $quitCode
}

Invoke-BufferStop
$owner.CloseMainWindow() | Out-Null
$deadline = [DateTime]::UtcNow.AddSeconds(10)
while ([DateTime]::UtcNow -lt $deadline) {
    Start-Sleep -Milliseconds 250
    if (-not (Get-Process -Id $owner.Id -ErrorAction SilentlyContinue)) {
        Remove-Item -LiteralPath $obsPidPath -Force
        Write-Output "OBS closed gracefully (PID $($owner.Id))."
        exit $quitCode
    }
}
Write-Output "OBS did not close within 10 s (PID $($owner.Id))."
exit 2
