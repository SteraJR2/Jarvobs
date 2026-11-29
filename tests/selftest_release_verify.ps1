# Tests for scripts/verify-release.ps1 (synthetic data only; no personal terms).
#   powershell -ExecutionPolicy Bypass -File tests\selftest_release_verify.ps1

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$here = $PSScriptRoot
$root = Split-Path -Parent $here
$script = Join-Path $root 'scripts\verify-release.ps1'
$failures = 0

function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) {
        Write-Output "PASS  $Name"
    }
    else {
        $script:failures++
        Write-Output "FAIL  $Name  [$Detail]"
    }
}

function Invoke-Verify {
    param([string]$Zip, [string]$Terms)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if ($Terms) {
            $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $script -Zip $Zip -TermsFile $Terms 2>&1 | Out-String
        }
        else {
            $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $script -Zip $Zip 2>&1 | Out-String
        }
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previous
    }
    return @{ Code = $code; Text = $output }
}

$expected = @(
    'JarvisLauncher.exe', 'jarvis.ps1', 'stop_jarvis.ps1', 'jarvis-common.ps1',
    'jarvis-status.ps1', 'jarvis.py', 'listen.py', 'obs_ws.py', 'speech.py',
    'save_clip.py', 'requirements.txt', 'config.example.json', 'config.json',
    'README.md', 'LICENSE', 'jarvis.bat', 'stop_jarvis.bat', 'BUILD_INFO.txt',
    'DOTNET-LICENSE.txt', 'DOTNET-THIRD-PARTY-NOTICES.txt'
)
$realScripts = @('jarvis.ps1', 'stop_jarvis.ps1', 'jarvis-common.ps1', 'jarvis-status.ps1',
                 'jarvis.py', 'obs_ws.py', 'config.example.json')

function New-Zip([string]$Folder, [string]$Secret) {
    $stage = Join-Path $Folder 'stage'
    New-Item -ItemType Directory -Path $stage | Out-Null
    foreach ($name in $expected) {
        $target = Join-Path $stage $name
        if ($realScripts -contains $name) {
            Copy-Item -LiteralPath (Join-Path $root $name) -Destination $target
        }
        elseif ($name -eq 'JarvisLauncher.exe') {
            [IO.File]::WriteAllBytes($target, [Text.Encoding]::Unicode.GetBytes("binary marker $Secret"))
        }
        else {
            Set-Content -LiteralPath $target -Value 'synthetic release file'
        }
    }
    $zip = Join-Path $Folder 'Jarvobs-v0.1.0-win-x64.zip'
    [System.IO.Compression.ZipFile]::CreateFromDirectory($stage, $zip,
        [System.IO.Compression.CompressionLevel]::Optimal, $false)
    $hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
    Set-Content -LiteralPath "$zip.sha256" -Value $hash -Encoding ASCII
    return $zip
}

if (-not (Test-Path -LiteralPath $script)) {
    Check 'verify script exists' $false "missing $script"
    Write-Output "$failures failures"
    exit 1
}

$work = Join-Path ([IO.Path]::GetTempPath()) ('jarvis verify harness ' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
try {
    $token = 'synthetic-secret-' + [guid]::NewGuid().ToString('N')
    $goodZip = New-Zip (Join-Path $work 'good') $token
    $good = Invoke-Verify $goodZip ''
    Check 'good zip passes with spaced extraction and smoke test' `
        ($good.Code -eq 0 -and $good.Text -match 'space' -and $good.Text -match 'smoke') `
        "code=$($good.Code) tail=$($good.Text.Substring([Math]::Max(0, $good.Text.Length - 200)))"

    $extraFolder = Join-Path $work 'extra'
    New-Item -ItemType Directory -Path $extraFolder | Out-Null
    $extraZip = New-Zip $extraFolder $token
    [IO.File]::WriteAllText((Join-Path (Join-Path $extraFolder 'stage') 'config.local.json'), '{}')
    $extraZip = Join-Path $extraFolder 'Jarvobs-v0.1.0-win-x64.zip'
    Remove-Item -LiteralPath $extraZip -Force
    [System.IO.Compression.ZipFile]::CreateFromDirectory((Join-Path $extraFolder 'stage'), $extraZip,
        [System.IO.Compression.CompressionLevel]::Optimal, $false)
    Set-Content -LiteralPath "$extraZip.sha256" -Value ((Get-FileHash -LiteralPath $extraZip -Algorithm SHA256).Hash)
    $extra = Invoke-Verify $extraZip ''
    Check 'unexpected local config is rejected by exact layout' `
        ($extra.Code -ne 0 -and $extra.Text -match 'config.local.json') `
        "code=$($extra.Code) tail=$($extra.Text.Substring([Math]::Max(0, $extra.Text.Length - 200)))"

    $badHashFolder = Join-Path $work 'badhash'
    New-Item -ItemType Directory -Path $badHashFolder | Out-Null
    $badHashZip = New-Zip $badHashFolder $token
    Set-Content -LiteralPath "$badHashZip.sha256" -Value ('0' * 64)
    $badHash = Invoke-Verify $badHashZip ''
    Check 'hash mismatch is rejected' ($badHash.Code -ne 0 -and $badHash.Text -match 'SHA-256') `
        "code=$($badHash.Code)"

    $termsFolder = Join-Path $work 'terms'
    New-Item -ItemType Directory -Path $termsFolder | Out-Null
    $termsZip = New-Zip $termsFolder $token
    $termsFile = Join-Path $work 'scan-terms.local.txt'
    Set-Content -LiteralPath $termsFile -Value $token -Encoding ASCII
    $termsRun = Invoke-Verify $termsZip $termsFile
    Check 'terms file match reports file and count but never the term' `
        ($termsRun.Code -ne 0 -and $termsRun.Text -match 'JarvisLauncher.exe' -and
         $termsRun.Text -match 'matches' -and $termsRun.Text -notmatch [regex]::Escape($token)) `
        "code=$($termsRun.Code) tail=$($termsRun.Text.Substring([Math]::Max(0, $termsRun.Text.Length - 200)))"
}
finally {
    if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}

Write-Output "$failures failures"
exit $(if ($failures -eq 0) { 0 } else { 1 })
