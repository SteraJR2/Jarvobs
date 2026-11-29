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
            $ascii = [Text.Encoding]::ASCII.GetBytes("binary marker $Secret AppData")
            $utf16 = [Text.Encoding]::Unicode.GetBytes("binary marker $Secret")
            [IO.File]::WriteAllBytes($target, ($ascii + $utf16))
        }
        elseif ($name -eq 'DOTNET-THIRD-PARTY-NOTICES.txt') {
            Set-Content -LiteralPath $target -Value 'synthetic notice contact synthetic@gmail.com'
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

function Update-Zip([string]$Folder, [string]$ZipName) {
    $zipPath = Join-Path $Folder $ZipName
    Remove-Item -LiteralPath $zipPath -Force
    [System.IO.Compression.ZipFile]::CreateFromDirectory((Join-Path $Folder 'stage'), $zipPath,
        [System.IO.Compression.CompressionLevel]::Optimal, $false)
    Set-Content -LiteralPath "$zipPath.sha256" -Value ((Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash)
    return $zipPath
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

    $obsTokenFolder = Join-Path $work 'obstokenleak'
    New-Item -ItemType Directory -Path $obsTokenFolder | Out-Null
    $obsTokenZip = New-Zip $obsTokenFolder $token
    Set-Content -LiteralPath (Join-Path (Join-Path $obsTokenFolder 'stage') 'jarvis-status.ps1') -Value `
        'Write-Output ''{"obsRunning":false,"obsOwned":false,"helperRunning":false,"websocketReachable":false,"replayBufferActive":false,"error":null,"leaked":"SMOKE_TEST_OBS"}'''
    $obsTokenZip = Update-Zip $obsTokenFolder 'Jarvobs-v0.1.0-win-x64.zip'
    $obsTokenRun = Invoke-Verify $obsTokenZip ''
    Check 'smoke test rejects a leaked obs path token' `
        ($obsTokenRun.Code -ne 0 -and $obsTokenRun.Text -notmatch 'SMOKE_TEST_OBS') `
        "code=$($obsTokenRun.Code)"

    $statusFailFolder = Join-Path $work 'statusfail'
    New-Item -ItemType Directory -Path $statusFailFolder | Out-Null
    $statusFailZip = New-Zip $statusFailFolder $token
    Set-Content -LiteralPath (Join-Path (Join-Path $statusFailFolder 'stage') 'jarvis-status.ps1') -Value @(
        "Write-Output 'jarvis-status synthetic failure'",
        'exit 7'
    )
    $statusFailZip = Update-Zip $statusFailFolder 'Jarvobs-v0.1.0-win-x64.zip'
    $statusFailRun = Invoke-Verify $statusFailZip ''
    Check 'smoke test failure reports exit code without echoing config values' `
        ($statusFailRun.Code -ne 0 -and $statusFailRun.Text -match 'status exit=7' -and
         $statusFailRun.Text -notmatch 'SMOKE_TEST_SECRET') `
        "code=$($statusFailRun.Code) tail=$($statusFailRun.Text.Substring([Math]::Max(0, $statusFailRun.Text.Length - 200)))"

    $pathFolder = Join-Path $work 'pathleak'
    New-Item -ItemType Directory -Path $pathFolder | Out-Null
    $pathZip = New-Zip $pathFolder $token
    [IO.File]::WriteAllBytes((Join-Path (Join-Path $pathFolder 'stage') 'JarvisLauncher.exe'),
        [Text.Encoding]::ASCII.GetBytes('C:\Users\SyntheticUser\AppData\Local\marker'))
    $pathZip = Update-Zip $pathFolder 'Jarvobs-v0.1.0-win-x64.zip'
    $pathRun = Invoke-Verify $pathZip ''
    Check 'personal path in the exe binary is still detected' `
        ($pathRun.Code -ne 0 -and $pathRun.Text -match 'JarvisLauncher.exe') `
        "code=$($pathRun.Code)"

    $utf16Folder = Join-Path $work 'utf16leak'
    New-Item -ItemType Directory -Path $utf16Folder | Out-Null
    $utf16Zip = New-Zip $utf16Folder $token
    [IO.File]::WriteAllBytes((Join-Path (Join-Path $utf16Folder 'stage') 'JarvisLauncher.exe'),
        [Text.Encoding]::Unicode.GetBytes('c:\users\SyntheticUser\AppData\Local\marker'))
    $utf16Zip = Update-Zip $utf16Folder 'Jarvobs-v0.1.0-win-x64.zip'
    $utf16Run = Invoke-Verify $utf16Zip ''
    Check 'lowercase UTF-16LE path in the exe is detected' `
        ($utf16Run.Code -ne 0 -and $utf16Run.Text -match 'JarvisLauncher.exe') `
        "code=$($utf16Run.Code)"

    $mailFolder = Join-Path $work 'mailleak'
    New-Item -ItemType Directory -Path $mailFolder | Out-Null
    $mailZip = New-Zip $mailFolder $token
    Set-Content -LiteralPath (Join-Path (Join-Path $mailFolder 'stage') 'BUILD_INFO.txt') `
        -Value 'owner synthetic@gmail.com'
    $mailZip = Update-Zip $mailFolder 'Jarvobs-v0.1.0-win-x64.zip'
    $mailRun = Invoke-Verify $mailZip ''
    Check 'gmail address in a non-notice file is still detected' `
        ($mailRun.Code -ne 0 -and $mailRun.Text -match 'BUILD_INFO.txt') `
        "code=$($mailRun.Code)"

    $caseFolder = Join-Path $work 'caseleak'
    New-Item -ItemType Directory -Path $caseFolder | Out-Null
    $caseZip = New-Zip $caseFolder $token
    Set-Content -LiteralPath (Join-Path (Join-Path $caseFolder 'stage') 'BUILD_INFO.txt') `
        -Value 'owner synthetic@GMAIL.com synthetic@USERS.NOREPLY.github.com'
    $caseZip = Update-Zip $caseFolder 'Jarvobs-v0.1.0-win-x64.zip'
    $caseRun = Invoke-Verify $caseZip ''
    Check 'uppercase email aliases are detected' `
        ($caseRun.Code -ne 0 -and $caseRun.Text -match 'BUILD_INFO.txt') `
        "code=$($caseRun.Code)"

    $appFolder = Join-Path $work 'appleak'
    New-Item -ItemType Directory -Path $appFolder | Out-Null
    $appZip = New-Zip $appFolder $token
    Set-Content -LiteralPath (Join-Path (Join-Path $appFolder 'stage') 'BUILD_INFO.txt') `
        -Value 'profile ~\AppData\Local\marker'
    $appZip = Update-Zip $appFolder 'Jarvobs-v0.1.0-win-x64.zip'
    $appRun = Invoke-Verify $appZip ''
    Check 'path-shaped AppData outside the exe is detected' `
        ($appRun.Code -ne 0 -and $appRun.Text -match 'BUILD_INFO.txt') `
        "code=$($appRun.Code)"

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
