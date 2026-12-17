$ErrorActionPreference = "Stop"

function Assert-Test {
    param(
        [Parameter(Mandatory = $true)][bool]$Condition,
        [Parameter(Mandatory = $true)][string]$Message
    )

    if (-not $Condition) {
        throw "FAIL: $Message"
    }
    Write-Host "PASS: $Message"
}

function Assert-Throws {
    param(
        [Parameter(Mandatory = $true)][scriptblock]$Action,
        [Parameter(Mandatory = $true)][string]$Message
    )

    $threw = $false
    try {
        & $Action | Out-Null
    } catch {
        $threw = $true
    }
    Assert-Test -Condition $threw -Message $Message
}

$rootPath = Split-Path -Parent $PSScriptRoot
$listenerPath = Join-Path $rootPath "host\notify\Listener.ps1"
$listenerText = Get-Content -LiteralPath $listenerPath -Raw -Encoding UTF8
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile(
    $listenerPath,
    [ref]$tokens,
    [ref]$parseErrors
)
Assert-Test -Condition ($parseErrors.Count -eq 0) -Message "listener syntax is valid"

foreach ($functionName in @("Test-FixedToken", "Get-ValidatedNotifyToken")) {
    $functionAst = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $node.Name -eq $functionName
    }, $true)
    Assert-Test -Condition ($null -ne $functionAst) -Message "$functionName is defined"
    Invoke-Expression $functionAst.Extent.Text
}

Assert-Test -Condition (
    $listenerText -match '(?s)\$expectedToken\s*=\s*Get-ValidatedNotifyToken.*?catch\s*\{.*?-StatusCode\s+503'
) -Message "token read failures return service unavailable"
Assert-Test -Condition (
    $listenerText -match '\$client\.ReceiveTimeout\s*=\s*5000' -and
    $listenerText -match '\$client\.SendTimeout\s*=\s*5000'
) -Message "incomplete local HTTP clients cannot block the listener indefinitely"

$validToken = "A" * 43 + "="
$otherToken = "B" * 43 + "="
Assert-Test -Condition (Test-FixedToken -Actual $validToken -Expected $validToken) `
    -Message "matching valid tokens are accepted"
Assert-Test -Condition (-not (Test-FixedToken -Actual $null -Expected $validToken)) `
    -Message "a missing request token is rejected"
Assert-Test -Condition (-not (Test-FixedToken -Actual "" -Expected "")) `
    -Message "empty tokens never authenticate"
Assert-Test -Condition (-not (Test-FixedToken -Actual (" " * 44) -Expected (" " * 44))) `
    -Message "whitespace tokens never authenticate"
Assert-Test -Condition (-not (Test-FixedToken -Actual ("A" * 39) -Expected ("A" * 39))) `
    -Message "matching short tokens never authenticate"
Assert-Test -Condition (-not (Test-FixedToken -Actual $otherToken -Expected $validToken)) `
    -Message "different valid-length tokens are rejected"

$tempPath = Join-Path ([System.IO.Path]::GetTempPath()) ("kafdino-listener-auth-" + [guid]::NewGuid().ToString("N"))
$tokenPath = Join-Path $tempPath "notify-token"
New-Item -ItemType Directory -Path $tempPath | Out-Null
try {
    Assert-Throws -Action { Get-ValidatedNotifyToken -Path $tokenPath } `
        -Message "a missing token file fails closed"

    [System.IO.File]::WriteAllText($tokenPath, "", [System.Text.Encoding]::ASCII)
    Assert-Throws -Action { Get-ValidatedNotifyToken -Path $tokenPath } `
        -Message "an empty token file fails closed"

    [System.IO.File]::WriteAllText($tokenPath, "   `r`n", [System.Text.Encoding]::ASCII)
    Assert-Throws -Action { Get-ValidatedNotifyToken -Path $tokenPath } `
        -Message "a whitespace token file fails closed"

    [System.IO.File]::WriteAllText($tokenPath, ("A" * 39), [System.Text.Encoding]::ASCII)
    Assert-Throws -Action { Get-ValidatedNotifyToken -Path $tokenPath } `
        -Message "a short token file fails closed"

    [System.IO.File]::WriteAllText($tokenPath, "$validToken`r`n", [System.Text.Encoding]::ASCII)
    Assert-Test -Condition ((Get-ValidatedNotifyToken -Path $tokenPath) -ceq $validToken) `
        -Message "a valid token is read and trimmed"

    $lockedFile = [System.IO.File]::Open(
        $tokenPath,
        [System.IO.FileMode]::Open,
        [System.IO.FileAccess]::ReadWrite,
        [System.IO.FileShare]::None
    )
    try {
        Assert-Throws -Action { Get-ValidatedNotifyToken -Path $tokenPath } `
            -Message "an unreadable token file fails closed"
    } finally {
        $lockedFile.Dispose()
    }
} finally {
    if (Test-Path -LiteralPath $tempPath) {
        Remove-Item -LiteralPath $tempPath -Recurse -Force
    }
}

Write-Host "Listener authentication tests passed."
