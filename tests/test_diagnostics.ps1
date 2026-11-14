$ErrorActionPreference = "Stop"

$mgScript = Join-Path (Split-Path -Parent $PSScriptRoot) "multigravity.ps1"
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($mgScript, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }

# Load only the diagnostic functions, without CLI dispatch or native credential access.
foreach ($functionName in @("Get-EmailFromCredential", "Get-DesignatedAccount", "Invoke-AuthCmd", "Invoke-StatusProfiles")) {
    $definition = $ast.Find({ param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $functionName
    }, $false)
    . ([scriptblock]::Create($definition.Extent.Text))
}

$script:mockCred = '{"id_token_email":"alice@example.test"}'
function Get-GeminiCredential { return $script:mockCred }
function Get-Process { return $null }
function Get-FolderSize { return "0 B" }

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
} finally {
    $resolved = [System.IO.Path]::GetFullPath($BASE)
    if (!$resolved.StartsWith((Join-Path $tempRoot "multigravity-diagnostics-"), [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing cleanup outside the diagnostic fixture directory: $resolved"
    }
    if (Test-Path -LiteralPath $resolved) { Remove-Item -LiteralPath $resolved -Recurse -Force }
}

Write-Host "$passed diagnostic checks passed. No real credentials or model requests were used."
