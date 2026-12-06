# Regression tests for CLI fixes. Runs in a temporary profile store with a
# throwaway credential entry; never touches real profiles or the real login.
$ErrorActionPreference = "Continue"

$mgScript = Join-Path (Split-Path -Parent $PSScriptRoot) "multigravity.ps1"
$psExe = (Get-Process -Id $PID).Path
$testHome = Join-Path ([System.IO.Path]::GetTempPath()) "multigravity_cli_test_$(Get-Random)"
New-Item -ItemType Directory -Path $testHome -Force | Out-Null
$env:MULTIGRAVITY_HOME = $testHome
$env:MULTIGRAVITY_TEST_CRED_TARGET = "multigravity-test:cli-$(Get-Random)"

$failures = 0
$checks = 0
function Assert-Check($condition, $message) {
    $script:checks++
    if ($condition) { Write-Host "[PASS] $message" -ForegroundColor Green }
    else { Write-Host "[FAIL] $message" -ForegroundColor Red; $script:failures++ }
}
function Invoke-Mg {
    & $psExe -NoProfile -File $mgScript @args 2>&1 | Out-String -Width 300
}

try {
    New-Item -ItemType Directory -Path "$testHome\probe" -Force | Out-Null

    # Forwarded short flags must reach the code instead of binding to script parameters.
    foreach ($flag in "-c", "-a") {
        $out = Invoke-Mg agy nosuch $flag
        Assert-Check ($out -match "does not exist" -and $out -notmatch "parameter") "agy forwards '$flag' instead of failing parameter binding"
    }
    $out = Invoke-Mg auth save probe -f
    Assert-Check ($out -match "no active Antigravity session" -and $out -notmatch "parameter 'ForwardArgs'") "'auth save -f' reaches the save guard"

    # Positional dispatch still works.
    Invoke-Mg auth bind probe bound@example.test | Out-Null
    $marker = "$testHome\probe\.designated_account"
    Assert-Check ((Test-Path $marker) -and (Get-Content $marker -Raw).Trim() -eq "bound@example.test") "positional 'auth bind <profile> <email>' still binds"
}
finally {
    Remove-Item -Path $testHome -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "$($checks - $failures) / $checks CLI checks passed."
if ($failures -gt 0) { exit 1 }
