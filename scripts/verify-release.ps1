# Verify a Jarvis release zip: exact layout, hash, leak scan and status smoke test.
#   powershell -ExecutionPolicy Bypass -File scripts\verify-release.ps1 -Zip <path> [-TermsFile <path>]

param(
    [Parameter(Mandatory = $true)][string]$Zip,
    [string]$TermsFile
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'release-allowlist.ps1')
Add-Type -AssemblyName System.IO.Compression.FileSystem

if (-not (Test-Path -LiteralPath $Zip)) { throw 'Zip not found.' }
$shaFile = "$Zip.sha256"
if (-not (Test-Path -LiteralPath $shaFile)) { throw 'SHA-256 file not found.' }
$want = (Get-Content -LiteralPath $shaFile -TotalCount 1).Trim()
$got = (Get-FileHash -LiteralPath $Zip -Algorithm SHA256).Hash
if ($want -ne $got) { throw 'SHA-256 mismatch.' }

$terms = @()
if ($TermsFile) {
    if (-not (Test-Path -LiteralPath $TermsFile)) { throw 'Terms file not found.' }
    $terms = @(Get-Content -LiteralPath $TermsFile | ForEach-Object { $_.Trim() } |
        Where-Object { $_.Length -gt 0 })
}

function Count-Literal([string]$Text, [string]$Value, [bool]$IgnoreCase = $true) {
    $comparison = if ($IgnoreCase) { [StringComparison]::OrdinalIgnoreCase }
                  else { [StringComparison]::Ordinal }
    $n = 0
    $i = 0
    while (($i = $Text.IndexOf($Value, $i, $comparison)) -ge 0) {
        $n++
        $i += $Value.Length
    }
    return $n
}

$extract = Join-Path ([IO.Path]::GetTempPath()) ('jarvis release verify ' + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Path $extract | Out-Null
    [System.IO.Compression.ZipFile]::ExtractToDirectory($Zip, $extract)
    Write-Output 'EXTRACT  temporary folder name contains a space'

    $expected = @(Get-ReleaseAllowlist | Sort-Object)
    $dirs = @(Get-ChildItem -LiteralPath $extract -Recurse -Directory)
    if ($dirs.Count -gt 0) {
        $names = @($dirs | ForEach-Object { $_.FullName.Substring($extract.Length + 1) } | Sort-Object)
        throw "Unexpected directories in archive: $($names -join ', ')"
    }
    $actual = @(Get-ChildItem -LiteralPath $extract -Recurse -File | ForEach-Object {
        $_.FullName.Substring($extract.Length + 1).Replace('\', '/')
    } | Sort-Object)
    $diff = @(Compare-Object -ReferenceObject $expected -DifferenceObject $actual)
    if ($diff.Count -gt 0) {
        $names = @($diff | ForEach-Object { $_.InputObject } | Sort-Object)
        throw "Archive file list differs from allowlist: $($names -join ', ')"
    }

    # Only path-shaped AppData is treated as personal data: bare "AppData"
    # resource names and the APPDATA environment variable are legitimate.
    # The public contact address in Microsoft's third-party notice is the sole
    # pattern/file exemption. User-supplied terms are never exempt.
    $benign = @(
        @{ File = 'DOTNET-THIRD-PARTY-NOTICES.txt'; Name = 'gmail' }
    )
    $generic = @(
        @{ Name = 'users path'; Pattern = '[A-Z]:\\Users\\'; Regex = $true },
        @{ Name = 'AppData path'; Pattern = '(?:[\\/]AppData(?=[\\/])|(?<![A-Za-z0-9_])AppData[\\/])'; Regex = $true },
        @{ Name = 'gmail'; Pattern = '@gmail'; Regex = $false },
        @{ Name = 'noreply'; Pattern = '@users.noreply'; Regex = $false }
    )
    $ignoreCase = [Text.RegularExpressions.RegexOptions]::IgnoreCase
    $leakTotal = 0
    foreach ($file in Get-ChildItem -LiteralPath $extract -Recurse -File) {
        $relative = $file.FullName.Substring($extract.Length + 1)
        $bytes = [IO.File]::ReadAllBytes($file.FullName)
        $count = 0
        foreach ($text in @([Text.Encoding]::ASCII.GetString($bytes),
                            [Text.Encoding]::Unicode.GetString($bytes))) {
            foreach ($pattern in $generic) {
                $exempt = $false
                foreach ($entry in $benign) {
                    if ($entry.File -eq $relative -and $entry.Name -eq $pattern.Name) {
                        $exempt = $true
                    }
                }
                if ($exempt) { continue }
                if ($pattern.Regex) {
                    $count += [regex]::Matches($text, $pattern.Pattern, $ignoreCase).Count
                }
                else {
                    $count += Count-Literal $text $pattern.Pattern
                }
            }
            foreach ($term in $terms) { $count += Count-Literal $text $term }
        }
        if ($count -gt 0) {
            Write-Output "LEAK  $relative  matches=$count"
            $leakTotal += $count
        }
    }
    if ($leakTotal -gt 0) { throw "Leak scan found $leakTotal matches." }
    Write-Output 'SCAN  no leak matches in text files or the exe scanned as binary'

    $fakeConfig = Join-Path $extract 'config.local.json'
    Set-Content -LiteralPath $fakeConfig -Encoding ASCII -Value (
        '{"password":"SMOKE_TEST_SECRET","obs_exe":"SMOKE_TEST_OBS"}'
    )
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $statusOut = & powershell -NoProfile -ExecutionPolicy Bypass -File (
            Join-Path $extract 'jarvis-status.ps1') 2>&1 | Out-String
        $statusCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previous
    }
    $parsed = $null
    try { $parsed = $statusOut | ConvertFrom-Json } catch { }
    $fields = @('obsRunning', 'obsOwned', 'helperRunning', 'websocketReachable',
                'replayBufferActive', 'error')
    $hasFields = ($null -ne $parsed)
    if ($hasFields) {
        foreach ($field in $fields) {
            if ($null -eq $parsed.PSObject.Properties[$field]) { $hasFields = $false }
        }
    }
    $statusLeak = ($statusOut -match '[A-Z]:\\') -or
                  ($statusOut -match 'AppData') -or
                  ($statusOut -match 'SMOKE_TEST_SECRET') -or
                  ($statusOut -match 'SMOKE_TEST_OBS') -or
                  ($statusOut -match 'Users') -or
                  ($statusOut -match '@gmail') -or
                  ($statusOut -match '@users\.noreply')
    $reasons = @()
    if ($statusCode -ne 0) { $reasons += 'nonzero exit' }
    if (-not $hasFields) { $reasons += 'invalid JSON' }
    if (($null -ne $parsed) -and ($parsed.error -ne $null)) { $reasons += 'helper error' }
    if ($statusLeak) { $reasons += 'redacted output leak' }
    if ($reasons.Count -gt 0) {
        throw "Status smoke test failed (status exit=$statusCode; $($reasons -join ', '))."
    }
    Write-Output 'SMOKE  jarvis-status.ps1 ran; output has no paths or passwords'

    Write-Output 'OK  layout, SHA-256, leak scan and smoke test passed'
}
finally {
    if (Test-Path -LiteralPath $extract) { Remove-Item -LiteralPath $extract -Recurse -Force }
}
