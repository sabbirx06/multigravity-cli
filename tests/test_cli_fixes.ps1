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

    # IDE/app launches must not leave the caller's shell pointing at the profile.
    $launchProbe = Join-Path $testHome "launch_probe.ps1"
    Set-Content -Path $launchProbe -Encoding UTF8 -Value @"
. '$mgScript' help *> `$null
function Prepare-ProfileVault {}
function Start-Process { `$script:spawnedHome = `$env:USERPROFILE }
`$before = `$env:USERPROFILE
foreach (`$launcher in 'Invoke-LaunchIde', 'Invoke-LaunchApp') {
    `$script:spawnedHome = `$null
    & `$launcher probe @()
    "`$launcher spawned=`$(`$script:spawnedHome -eq '$testHome\probe') restored=`$(`$env:USERPROFILE -eq `$before)"
}
"@
    $env:MULTIGRAVITY_IDE = $psExe
    $env:MULTIGRAVITY_APP = $psExe
    $out = & $psExe -NoProfile -File $launchProbe 2>&1 | Out-String
    Remove-Item Env:\MULTIGRAVITY_IDE, Env:\MULTIGRAVITY_APP
    foreach ($launcher in "Invoke-LaunchIde", "Invoke-LaunchApp") {
        Assert-Check ($out -match "$launcher spawned=True restored=True") "$launcher spawns with the profile environment and restores the caller's"
    }

    # Copies of a profile must not inherit its login; rename/delete keep the registry in step.
    $realAppData = $env:APPDATA
    $env:APPDATA = "$testHome\appdata"  # keep test shortcuts out of the real Start Menu
    New-Item -ItemType Directory -Path "$env:APPDATA\Microsoft\Windows\Start Menu\Programs" -Force | Out-Null
    $authFiles = @(".auth_vault", ".account", ".designated_account",
                   ".gemini\antigravity-cli\antigravity-oauth-token", ".gemini\antigravity-cli\jetski-standalone-oauth-token")
    function Test-HasAnyAuth($dir) { @($authFiles | Where-Object { Test-Path (Join-Path $dir $_) }).Count -gt 0 }
    function Get-Registry { Get-Content "$testHome\.profile_mappings.json" -Raw | ConvertFrom-Json }

    New-Item -ItemType Directory -Path "$testHome\src\.gemini\antigravity-cli" -Force | Out-Null
    foreach ($f in $authFiles) { Set-Content -Path "$testHome\src\$f" -Value '{"id_token_email":"src@example.test"}' -NoNewline }
    Set-Content -Path "$testHome\src\settings-marker" -Value "keep"
    Invoke-Mg auth bind src src@example.test | Out-Null

    Invoke-Mg template save src tpl | Out-Null
    Assert-Check (!(Test-HasAnyAuth "$testHome\.templates\tpl") -and (Test-Path "$testHome\.templates\tpl\settings-marker")) "template save keeps settings but drops the login"

    Copy-Item "$testHome\src\.auth_vault" "$testHome\.templates\tpl\.auth_vault"  # template from an older version
    Invoke-Mg new fromtpl --from tpl | Out-Null
    Assert-Check ((Test-Path "$testHome\fromtpl\settings-marker") -and !(Test-HasAnyAuth "$testHome\fromtpl")) "new --from drops a login left in an old template"

    Invoke-Mg clone src copy | Out-Null
    Assert-Check ((Test-Path "$testHome\copy\settings-marker") -and !(Test-HasAnyAuth "$testHome\copy") -and !(Get-Registry).PSObject.Properties["copy"]) "clone copies settings but starts signed out and unbound"

    Invoke-Mg rename src moved | Out-Null
    $reg = Get-Registry
    Assert-Check (!$reg.PSObject.Properties["src"] -and $reg.moved -eq "src@example.test") "rename moves the central registry entry"

    Invoke-Mg auth bind copy copy@example.test | Out-Null
    "y" | & $psExe -NoProfile -File $mgScript delete copy 2>&1 | Out-Null
    Assert-Check (!(Test-Path "$testHome\copy") -and !(Get-Registry).PSObject.Properties["copy"]) "delete removes the central registry entry"
    $env:APPDATA = $realAppData

    # A conflicted profile still owns its accounts: an unbound profile must not claim them.
    New-Item -ItemType Directory -Path "$testHome\conflicted", "$testHome\unbound" -Force | Out-Null
    Invoke-Mg auth bind conflicted central@example.test | Out-Null
    Set-Content -Path "$testHome\conflicted\.designated_account" -Value "marker@example.test" -NoNewline
    $guardProbe = Join-Path $testHome "guard_probe.ps1"
    Set-Content -Path $guardProbe -Encoding UTF8 -Value @"
. '$mgScript' help *> `$null
function Get-GeminiCredential { '{"token":{"access_token":"x"},"id_token_email":"central@example.test"}' }
Save-ProfileVault unbound 2>&1 | Out-String
"@
    $out = & $psExe -NoProfile -File $guardProbe 2>&1 | Out-String
    Assert-Check ($out -match "CROSS-PROFILE BINDING BLOCKED" -and !(Test-Path "$testHome\unbound\.auth_vault")) "unbound profile cannot claim an account owned by a conflicted profile"

    # Launch paths validate the profile name; auth clear rejects unknown profiles.
    foreach ($launch in @(@("..\outside"), @("app", "..\outside"), @("agy", "..\outside"))) {
        $out = Invoke-Mg @launch
        Assert-Check ($out -match "must start with alphanumeric") "'multigravity $($launch -join ' ')' is rejected by name validation"
    }
    $out = Invoke-Mg auth clear nosuch
    Assert-Check ($out -match "does not exist" -and $out -notmatch "Cleared") "'auth clear' rejects a profile that does not exist"

    # status: a running 'work2' must not mark 'work' as running.
    New-Item -ItemType Directory -Path "$testHome\work", "$testHome\work2" -Force | Out-Null
    $statusProbe = Join-Path $testHome "status_probe.ps1"
    Set-Content -Path $statusProbe -Encoding UTF8 -Value @"
. '$mgScript' help *> `$null
function Get-Process { [pscustomobject]@{ Id = 4242 } }
function Get-CimInstance { [pscustomobject]@{ CommandLine = 'ide.exe --user-data-dir "$testHome\work2\AppData\Roaming\Antigravity IDE"' } }
function Get-FolderSize { "0 B" }
Invoke-StatusProfiles *>&1 | Out-String -Width 300
"@
    $out = & $psExe -NoProfile -File $statusProbe 2>&1 | Out-String -Width 300
    Assert-Check (($out -split "`n" | Where-Object { $_ -match "^work\s" }) -match "\sno\s" -and ($out -split "`n" | Where-Object { $_ -match "^work2\s" }) -notmatch "\sno\s") "status matches running profiles by folder path, not name substring"
}
finally {
    Remove-Item -Path $testHome -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "$($checks - $failures) / $checks CLI checks passed."
if ($failures -gt 0) { exit 1 }
