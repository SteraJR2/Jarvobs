# Pick the newest installed .NET runtime pack folder by numeric version.

function Get-LatestRuntimePack([string]$Root) {
    if (-not (Test-Path -LiteralPath $Root)) { return $null }
    return Get-ChildItem -LiteralPath $Root -Directory |
        Where-Object { $_.Name -match '^\d+\.\d+\.\d+' } |
        Sort-Object -Property {
            [version]([regex]::Match($_.Name, '^\d+\.\d+\.\d+').Value)
        } -Descending |
        Select-Object -First 1
}
