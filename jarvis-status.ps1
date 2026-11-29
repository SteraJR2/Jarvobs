param([string]$Config)

# One compact JSON line for the launcher UI. Only fixed booleans and a generic
# error string are emitted: no paths, config values, or passwords can leak.
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
. (Join-Path $root 'jarvis-common.ps1')
if (-not $Config) { $Config = Join-Path $root 'config.local.json' }

$obsRunning = $false
$obsOwned = $false
$helperRunning = $false
$websocketReachable = $false
$replayBufferActive = $null
$statusError = $null

try {
    $cfg = if (Test-Path -LiteralPath $Config) { Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json } else { $null }
    $pidPath = Resolve-LocalPath $(if ($cfg) { $cfg.pid_path }) 'jarvis.pid'
    $obsPidPath = Resolve-LocalPath $(if ($cfg) { $cfg.obs_pid_path }) 'obs.pid'

    $obsRunning = @(Get-Process -Name obs64 -ErrorAction SilentlyContinue).Count -gt 0
    $obsOwned = [bool](Get-OwnedProcess -Path $obsPidPath -ProcessNames @('obs64'))
    $entry = Read-HelperPidFile $pidPath
    $helperRunning = [bool]($entry -and (Get-HelperProcess -ProcessId $entry.Pid -ExpectedStart $entry.Started))

    $raw = & python (Join-Path $root 'jarvis.py') --status-json 2>&1 | Out-String
    $state = ($raw.Trim() | ConvertFrom-Json)
    $websocketReachable = [bool]$state.reachable
    if ($null -ne $state.replay_buffer_active) {
        $replayBufferActive = [bool]$state.replay_buffer_active
    }
}
catch {
    $obsRunning = $false
    $obsOwned = $false
    $helperRunning = $false
    $websocketReachable = $false
    $replayBufferActive = $null
    $statusError = 'status unavailable'
}

$data = [ordered]@{
    obsRunning = $obsRunning
    obsOwned = $obsOwned
    helperRunning = $helperRunning
    websocketReachable = $websocketReachable
    replayBufferActive = $replayBufferActive
    error = $statusError
}
Write-Output ($data | ConvertTo-Json -Compress)
if ($statusError) { exit 1 }
