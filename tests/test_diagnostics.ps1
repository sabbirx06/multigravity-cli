$ErrorActionPreference = "Stop"

$mgScript = Join-Path (Split-Path -Parent $PSScriptRoot) "multigravity.ps1"
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($mgScript, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }

# Load only the diagnostic functions, without CLI dispatch or native credential access.
foreach ($functionName in @("Get-EmailFromCredential", "Get-DesignatedAccount", "Invoke-AuthCmd", "Invoke-StatusProfiles", "Invoke-DoctorCli")) {
    $definition = $ast.Find({ param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $functionName
    }, $false)
    . ([scriptblock]::Create($definition.Extent.Text))
}

$script:mockCred = '{"id_token_email":"alice@example.test"}'
function Get-GeminiCredential { return $script:mockCred }
function Get-Process { return $null }
function Get-FolderSize { return "0 B" }
function Get-Command { return [pscustomobject]@{ Source = "fixture-multigravity.ps1" } }

$IDE_APP = $mgScript
$APP = $mgScript
$AGY_APP = $mgScript
$previousEnvironment = @{}
foreach ($name in @("MULTIGRAVITY_ISOLATED", "MULTIGRAVITY_AUTH_MODE", "SSH_CONNECTION")) {
    $previousEnvironment[$name] = [System.Environment]::GetEnvironmentVariable($name, "Process")
}

$tempRoot = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
$BASE = Join-Path $tempRoot ("multigravity-diagnostics-" + [guid]::NewGuid().ToString("N"))
$profileDir = Join-Path $BASE "work"
$vaultFile = Join-Path $profileDir ".auth_vault"
$accountFile = Join-Path $profileDir ".account"
$passed = 0

function Assert-Diagnostic($condition, $message) {
    if (!$condition) { throw $message }
    $script:passed++
    Write-Host "[PASS] $message"
}

try {
    New-Item -ItemType Directory -Path $profileDir -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $profileDir ".designated_account"), "alice@example.test")
    [System.IO.File]::WriteAllText($accountFile, "alice@example.test")
    $vault = '{"token":{"access_token":"private-access","refresh_token":"private-refresh"},"id_token_email":"bob@example.test"}'
    [System.IO.File]::WriteAllText($vaultFile, $vault)

    $output = Invoke-AuthCmd "status" @() 6>&1 | Out-String
    Assert-Diagnostic ($output -match "(?s)work\s+alice@example\.test\s+bob@example\.test\s+MISMATCH!") "Auth status detects the vault account despite a stale account cache"
    Assert-Diagnostic ($output -notmatch "private-access|private-refresh") "Auth status never prints token values"
    Assert-Diagnostic ([System.IO.File]::ReadAllText($vaultFile) -eq $vault) "Auth status leaves saved credentials unchanged"

    $output = Invoke-StatusProfiles 6>&1 | Out-String
    Assert-Diagnostic ($output -match "bob@example.test" -and $output -notmatch "alice@example.test") "Profile status reads the saved vault instead of the account cache"

    [System.IO.File]::WriteAllText($vaultFile, "invalid-json")
    $output = Invoke-AuthCmd "status" @() 6>&1 | Out-String
    Assert-Diagnostic ($output -match "UNPARSED!" -and $output -notmatch "(?m)^active\s*$") "Malformed vaults are reported instead of appearing active"
    $output = Invoke-StatusProfiles 6>&1 | Out-String
    Assert-Diagnostic ($output -notmatch "alice@example.test") "Profile status does not disguise a malformed vault with cached metadata"

    Remove-Item -LiteralPath $vaultFile
    $output = Invoke-AuthCmd "status" @() 6>&1 | Out-String
    Assert-Diagnostic ($output -match "empty" -and $output -notmatch "(?m)^active\s*$") "A cached account without a vault is not an active saved session"

    [System.IO.File]::WriteAllText($vaultFile, $script:mockCred)
    [System.IO.File]::WriteAllText($accountFile, "bob@example.test")
    $output = Invoke-AuthCmd "status" @() 6>&1 | Out-String
    Assert-Diagnostic ($output -match "(?s)work\s+alice@example\.test\s+alice@example\.test\s+active\b" -and $output -notmatch "bob@example.test") "A matching saved vault is active even when its account cache is stale"

    foreach ($name in $previousEnvironment.Keys) { Remove-Item "Env:\$name" -ErrorAction SilentlyContinue }
    $existingProbe = Join-Path $BASE ".write-test"
    [System.IO.File]::WriteAllText($existingProbe, "existing user file")
    $output = Invoke-DoctorCli 6>&1 | Out-String
    Assert-Diagnostic ((Test-Path -LiteralPath $existingProbe) -and [System.IO.File]::ReadAllText($existingProbe) -eq "existing user file") "Doctor preserves an existing .write-test file"
    Assert-Diagnostic (@(Get-ChildItem -LiteralPath $BASE -Filter ".write-test-*").Count -eq 0) "Doctor cleans up its unique storage probe"
    Assert-Diagnostic ($output -match "Shared Windows login: alice@example\.test") "Doctor identifies the shared Windows login"
    Assert-Diagnostic ($output -match "Default CLI authentication: shared Windows keyring") "Doctor describes the default shared-keyring behavior"
    Assert-Diagnostic ($output -match "no model requests" -and $output -notmatch "perfect") "Doctor does not claim local checks prove provider availability"

    $env:MULTIGRAVITY_ISOLATED = "1"
    $output = Invoke-DoctorCli 6>&1 | Out-String
    Assert-Diagnostic ($output -match "Default CLI authentication: profile-local file auth") "Doctor respects MULTIGRAVITY_ISOLATED"
    Remove-Item Env:\MULTIGRAVITY_ISOLATED
    $env:MULTIGRAVITY_AUTH_MODE = "isolated"
    $output = Invoke-DoctorCli 6>&1 | Out-String
    Assert-Diagnostic ($output -match "Default CLI authentication: profile-local file auth") "Doctor respects MULTIGRAVITY_AUTH_MODE"
    Remove-Item Env:\MULTIGRAVITY_AUTH_MODE

    $env:SSH_CONNECTION = "127.0.0.1 0 127.0.0.1 0"
    $output = Invoke-DoctorCli 6>&1 | Out-String
    Assert-Diagnostic ($output -match "Inherited SSH_CONNECTION") "Doctor exposes inherited SSH authentication overrides"
    Remove-Item Env:\SSH_CONNECTION

    $script:mockCred = "private-malformed-credential"
    $output = Invoke-DoctorCli 6>&1 | Out-String
    Assert-Diagnostic ($output -match "Shared Windows login: .*unparsed" -and $output -notmatch "private-malformed-credential") "Doctor reports unidentifiable credentials without revealing them"
    $script:mockCred = $null
    $output = Invoke-DoctorCli 6>&1 | Out-String
    Assert-Diagnostic ($output -match "Shared Windows login: .*none") "Doctor reports an empty keyring without inventing an account"
    Assert-Diagnostic ([System.IO.File]::ReadAllText($vaultFile) -eq '{"id_token_email":"alice@example.test"}') "Doctor leaves profile credentials unchanged"
} finally {
    foreach ($name in $previousEnvironment.Keys) {
        [System.Environment]::SetEnvironmentVariable($name, $previousEnvironment[$name], "Process")
    }
    $resolved = [System.IO.Path]::GetFullPath($BASE)
    if (!$resolved.StartsWith((Join-Path $tempRoot "multigravity-diagnostics-"), [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing cleanup outside the diagnostic fixture directory: $resolved"
    }
    if (Test-Path -LiteralPath $resolved) { Remove-Item -LiteralPath $resolved -Recurse -Force }
}

Write-Host "$passed diagnostic checks passed. No real credentials or model requests were used."
