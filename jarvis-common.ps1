# Shared PID-file helpers for jarvis.ps1 and stop_jarvis.ps1.
# A PID alone is not an identity: Windows reuses PIDs, so we also store the
# process start time and require the command line to mention jarvis.py.

function Get-MatchingProcess {
    param([int]$ProcessId, [string]$ExpectedStart, [string[]]$ProcessNames, [string]$CommandLinePattern)

    $proc = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if (-not $proc -or $proc.ProcessName -notin $ProcessNames) { return $null }
    try {
        if ($CommandLinePattern) {
            $info = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $ProcessId" -ErrorAction SilentlyContinue
            if (-not $info -or $info.CommandLine -notmatch $CommandLinePattern) { return $null }
        }
        if ($ExpectedStart) {
            $when = [datetime]::Parse(
                $ExpectedStart,
                [cultureinfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::RoundtripKind
            )
            if ([math]::Abs(($proc.StartTime - $when).TotalSeconds) -gt 2) { return $null }
        }
    } catch {
        return $null
    }
    return $proc
}

function Get-HelperProcess {
    param([int]$ProcessId, [string]$ExpectedStart = $null)

    return Get-MatchingProcess -ProcessId $ProcessId -ExpectedStart $ExpectedStart `
        -ProcessNames @('pythonw', 'python') -CommandLinePattern 'jarvis\.py'
}

function Get-OwnedProcess {
    param([string]$Path, [string[]]$ProcessNames, [string]$CommandLinePattern = $null)

    $entry = Read-HelperPidFile -Path $Path
    if (-not $entry -or -not $entry.Started) { return $null }
    return Get-MatchingProcess -ProcessId $entry.Pid -ExpectedStart $entry.Started `
        -ProcessNames $ProcessNames -CommandLinePattern $CommandLinePattern
}

function Resolve-LocalPath {
    param([string]$Value, [string]$Fallback)
    if (-not $Value) { $Value = $Fallback }
    if ([IO.Path]::IsPathRooted($Value)) { return $Value }
    return Join-Path $root $Value
}

function Read-HelperPidFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $lines = @(Get-Content -LiteralPath $Path)
    $number = 0
    if ($lines.Count -lt 1 -or -not [int]::TryParse($lines[0].Trim(), [ref]$number)) { return $null }
    $started = if ($lines.Count -ge 2) { $lines[1].Trim() } else { $null }
    return @{ Pid = $number; Started = $started }
}

function Write-OwnedPidFile {
    param([string]$Path, $Process)
    [IO.File]::WriteAllText($Path, "$($Process.Id)`n$($Process.StartTime.ToString('o'))")
}

function Write-HelperPidFile {
    param([string]$Path, $Process)
    Write-OwnedPidFile -Path $Path -Process $Process
}
