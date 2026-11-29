# Tests for release runtime-pack selection (synthetic version folders only).
#   powershell -ExecutionPolicy Bypass -File tests\selftest_release_runtime_pack.ps1

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$module = Join-Path $root 'scripts\release-runtime.ps1'
$failures = 0

function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { Write-Output "PASS  $Name" }
    else {
        $script:failures++
        Write-Output "FAIL  $Name  [$Detail]"
    }
}

if (-not (Test-Path -LiteralPath $module)) {
    Check 'runtime pack module exists' $false "missing $module"
    Write-Output "$failures failures"
    exit 1
}

. $module
$work = Join-Path ([IO.Path]::GetTempPath()) ('jarvis runtime pack test ' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
try {
    foreach ($name in @('10.0.0', '10.0.9', '10.0.10', 'preview')) {
        New-Item -ItemType Directory -Path (Join-Path $work $name) | Out-Null
    }
    $pack = Get-LatestRuntimePack $work
    Check 'latest runtime pack is chosen numerically' ($pack.Name -eq '10.0.10') $pack.Name
}
finally {
    if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}

Write-Output "$failures failures"
exit $(if ($failures -eq 0) { 0 } else { 1 })
