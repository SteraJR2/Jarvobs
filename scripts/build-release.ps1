# Build one allowlist-only Jarvis release zip.
#   powershell -ExecutionPolicy Bypass -File scripts\build-release.ps1 [-Version 0.1.0]

param([string]$Version)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'release-allowlist.ps1')
$root = Split-Path -Parent $PSScriptRoot
$project = Join-Path $root 'src\JarvisLauncher\JarvisLauncher.csproj'
$dist = Join-Path $root 'dist'

$dirty = @(& git -C $root status --porcelain 2>$null)
if ($dirty.Count -gt 0) {
    throw 'Refusing to build: working tree is not clean.'
}

if (-not $Version) {
    [xml]$csproj = Get-Content -LiteralPath $project -Raw
    $Version = [string]$csproj.Project.PropertyGroup.Version
}
if (-not $Version) { throw 'No version found in the csproj; pass -Version.' }
if ($Version -notmatch '^\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?$') {
    throw "Invalid version '$Version'; use digits and dots with an optional -/+ suffix."
}

$publish = Join-Path ([IO.Path]::GetTempPath()) ('jarvis-release-publish-' + [guid]::NewGuid().ToString('N'))
try {
    & dotnet publish $project -c Release -r win-x64 --self-contained true `
        -p:PublishSingleFile=true -p:DebugType=none -p:ContinuousIntegrationBuild=true `
        -o $publish
    if ($LASTEXITCODE -ne 0) { throw 'dotnet publish failed.' }

    if (-not (Test-Path -LiteralPath $dist)) { New-Item -ItemType Directory -Path $dist | Out-Null }
    Get-ChildItem -LiteralPath $dist -Filter 'Jarvobs-v*-win-x64*' -Force | Remove-Item -Recurse -Force

    $stageName = "Jarvobs-v$Version-win-x64"
    $stage = Join-Path $dist $stageName
    New-Item -ItemType Directory -Path $stage | Out-Null

    $generated = @('JarvisLauncher.exe', 'BUILD_INFO.txt', 'DOTNET-LICENSE.txt',
                   'DOTNET-THIRD-PARTY-NOTICES.txt')
    $rootFiles = @(Get-ReleaseAllowlist | Where-Object { $_ -notin $generated })
    foreach ($name in $rootFiles) {
        Copy-Item -LiteralPath (Join-Path $root $name) -Destination (Join-Path $stage $name)
    }
    Copy-Item -LiteralPath (Join-Path $publish 'JarvisLauncher.exe') -Destination (Join-Path $stage 'JarvisLauncher.exe')

    $packagesLine = (& dotnet nuget locals global-packages --list |
        Select-String '^global-packages:\s*(.+)$').Line
    $packages = [regex]::Match($packagesLine, '^global-packages:\s*(.+)$').Groups[1].Value.Trim()
    $runtimeRoot = Join-Path $packages 'microsoft.netcore.app.runtime.win-x64'
    $pack = Get-ChildItem -LiteralPath $runtimeRoot -Directory | Sort-Object Name -Descending | Select-Object -First 1
    if (-not $pack) { throw 'The .NET runtime pack with license notices was not found.' }
    $mit = Get-ChildItem -LiteralPath $pack.FullName -Recurse -File -Filter 'LICENSE.TXT' | Select-Object -First 1
    $third = Get-ChildItem -LiteralPath $pack.FullName -Recurse -File -Filter 'THIRD-PARTY-NOTICES.TXT' | Select-Object -First 1
    if (-not $mit -or -not $third) { throw 'The .NET runtime license notices were not found.' }
    Copy-Item -LiteralPath $mit.FullName -Destination (Join-Path $stage 'DOTNET-LICENSE.txt')
    Copy-Item -LiteralPath $third.FullName -Destination (Join-Path $stage 'DOTNET-THIRD-PARTY-NOTICES.txt')

    $commit = (& git -C $root rev-parse HEAD).Trim()
    $sdk = (& dotnet --version).Trim()
    $utc = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    Set-Content -LiteralPath (Join-Path $stage 'BUILD_INFO.txt') -Encoding UTF8 -Value @(
        "version=$Version", "commit=$commit", "utc=$utc", "dotnet_sdk=$sdk"
    )

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = Join-Path $dist "$stageName.zip"
    [System.IO.Compression.ZipFile]::CreateFromDirectory($stage, $zip,
        [System.IO.Compression.CompressionLevel]::Optimal, $false)
    $hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
    Set-Content -LiteralPath "$zip.sha256" -Encoding ASCII -Value $hash

    Set-Content -LiteralPath (Join-Path $dist 'release-notes.md') -Encoding UTF8 -Value @(
        "# Jarvobs v$Version (win-x64)",
        '',
        'Inside: JarvisLauncher.exe, PowerShell and Python helpers, config templates,',
        'README, LICENSE, BUILD_INFO.txt and the .NET runtime license notices.',
        'Requirements: Windows 10/11, Python 3.11, OBS 28+ with obs-websocket v5, a Vosk model.',
        "SHA-256: $hash",
        "Commit: $commit",
        '',
        'JarvisLauncher.exe is unsigned: Windows SmartScreen may warn on first run.',
        'To build from source, clone the repository and run scripts\build-release.ps1.'
    )
    Write-Output "Built $stageName.zip"
    Write-Output "SHA-256: $hash"
}
finally {
    if (Test-Path -LiteralPath $publish) { Remove-Item -LiteralPath $publish -Recurse -Force }
}
