#Requires -Version 5.1
$ErrorActionPreference = 'Stop'

function Assert($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

# Run the worker's state handling and real file saves, bypassing elevation,
# directory ACL setup and dialogs. Load no tray or adapter code into the test.
$source = Join-Path (Split-Path -Parent $PSScriptRoot) 'MAC-Tray.ps1'
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$null, [ref]$parseErrors)
Assert ($parseErrors.Count -eq 0) "MAC-Tray.ps1 has parse errors: $parseErrors"
$worker = @($ast.EndBlock.Statements | Where-Object {
    $_ -is [System.Management.Automation.Language.IfStatementAst] -and
    $_.Clauses[0].Item1.Extent.Text -eq '$Action -ne ''Tray'''
})
Assert ($worker.Count -eq 1) 'Could not identify the MAC Tray worker.'
$transaction = @($worker[0].Clauses[0].Item2.Statements | Where-Object {
    $_ -is [System.Management.Automation.Language.TryStatementAst]
})
Assert ($transaction.Count -eq 1) 'Could not identify the worker transaction.'
$body = $transaction[0].Body.Statements
$setup = @($body | Where-Object {
    $_.Extent.Text -eq '[void][System.IO.Directory]::CreateDirectory($script:Data)'
})
$lock = @($body | Where-Object {
    $_ -is [System.Management.Automation.Language.AssignmentStatementAst] -and $_.Left.Extent.Text -eq '$lock'
})
$dialog = @($body | Where-Object {
    $_ -is [System.Management.Automation.Language.AssignmentStatementAst] -and $_.Left.Extent.Text -eq '$answer'
})
Assert ($setup.Count -eq 1 -and $lock.Count -eq 1 -and $dialog.Count -eq 1) 'Could not identify worker setup and dialog.'
$functions = @($ast.EndBlock.Statements | Where-Object {
    $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -in @('Normalize', 'Save-State')
})
Assert ($functions.Count -eq 2) 'Could not identify Normalize and Save-State.'

$transactionText = $transaction[0].Extent.Text
$start = $transaction[0].Extent.StartOffset
$transactionText = $transactionText.Remove(
    ($dialog[0].Extent.StartOffset - $start), $dialog[0].Extent.Text.Length
).Insert(($dialog[0].Extent.StartOffset - $start), '$answer = ''Yes''')
$setupStart = $setup[0].Extent.StartOffset - $start
$transactionText = $transactionText.Remove($setupStart, ($lock[0].Extent.EndOffset - $start - $setupStart))

function Target { $fixture.Target }
function Override($Adapter) { $fixture.Current }
function New-Address($Prefix, $Current) { $fixture.NewMac }
function Confirm-Keep { $true }
function Log([string]$Text) { }
function Message([string]$Text) { $fixture.Message = $Text }
function Wait-Address([string]$Expected) {
    $actual = if ($fixture.Current -eq '') { $fixture.Target.Profile.Permanent } else { $fixture.Current }
    $actual -ceq $Expected
}
function Apply-Override([string]$Value) {
    $fixture.Attempts.Add($Value)
    if ($fixture.FailRollback -and $fixture.Attempts.Count -eq 2) { throw 'Simulated rollback failure.' }
    $fixture.Current = $Value
}
function Set-Content {
    [CmdletBinding()]
    param([string]$LiteralPath, [string]$Encoding, [Parameter(ValueFromPipeline)]$Value)
    process {
        Assert ($LiteralPath -eq (Join-Path $fixture.Data 'state.tmp')) 'Unexpected save destination.'
        $fixture.Saves++
        if ($fixture.FailSaves -contains $fixture.Saves) { throw 'Simulated state save failure.' }
        Microsoft.PowerShell.Management\Set-Content -LiteralPath $LiteralPath -Encoding $Encoding -Value $Value
    }
}

$original = '02A100000001'
$lastBefore = '02A100000002'
$current = '02A100000003'
$newMac = '02A100000004'
$profile = [pscustomobject]@{ Guid = [guid]::NewGuid(); Prefix = '02A1'; Permanent = '001122334455' }

function Reset-Fixture([string]$CurrentOverride = $current) {
    $fixture.Current = $CurrentOverride
    $fixture.NewMac = $newMac
    $fixture.FailSaves = @()
    $fixture.FailRollback = $false
    [pscustomobject]@{
        Guid = $profile.Guid
        Original = $original
        LastBefore = $lastBefore
        Pending = $false
    } | ConvertTo-Json | Microsoft.PowerShell.Management\Set-Content -LiteralPath $fixture.StatePath -Encoding UTF8
}

function Invoke-Worker([string]$Action, [int]$ExpectedExit) {
    $fixture.Saves = 0
    $fixture.Attempts.Clear()
    $fixture.Message = ''
    $global:LASTEXITCODE = -1
    & $workerPath $Action
    Assert ($LASTEXITCODE -eq $ExpectedExit) "Unexpected worker exit code ${LASTEXITCODE}: $($fixture.Message)"
}

function Assert-State([string]$Mac, [string]$Undo, [bool]$Pending, [string]$Recovery) {
    $state = Get-Content -LiteralPath $fixture.StatePath -Raw | ConvertFrom-Json
    Assert ($fixture.Current -ceq $Mac) "Wrong simulated adapter override: '$($fixture.Current)'."
    Assert ($state.Original -ceq $original) "Original target changed to '$($state.Original)'."
    Assert ($state.LastBefore -ceq $Undo) "Expected Undo target '$Undo', got '$($state.LastBefore)'."
    Assert ($state.Pending -eq $Pending) "Expected Pending to be $Pending."
    Assert ($state.Recovery -ceq $Recovery) "Expected recovery target '$Recovery', got '$($state.Recovery)'."
}

$temp = Join-Path ([IO.Path]::GetTempPath()) ('MACTrayWorkerTests-' + [guid]::NewGuid().ToString('N'))
$fixture = @{
    Data = $temp
    StatePath = Join-Path $temp 'state.json'
    Target = [pscustomobject]@{ Adapter = [pscustomobject]@{ Status = 'Up'; Name = 'Simulated' }; Profile = $profile }
    Attempts = [System.Collections.Generic.List[string]]::new()
}
$workerPath = Join-Path $temp 'SimulatedWorker.ps1'
try {
    [void][IO.Directory]::CreateDirectory($temp)
    @'
param([string]$Action)
$script:Data = $fixture.Data
$script:StatePath = $fixture.StatePath
$pending = $false
$lock = $null
'@, ($functions.Extent.Text -join "`r`n"), $transactionText, 'exit 0' |
        Microsoft.PowerShell.Management\Set-Content -LiteralPath $workerPath -Encoding UTF8

    Reset-Fixture
    $fixture.FailSaves = @(2)
    Invoke-Worker Change 1
    Assert ($fixture.Message -match 'Simulated state save failure.*\s+Prior MAC restored') $fixture.Message
    Assert-State $current $lastBefore $false $current
    $fixture.FailSaves = @()
    Invoke-Worker Undo 0
    Assert-State $lastBefore $current $false $current
    Write-Host 'PASS failed confirmation save restores prior setting and preserves Undo'

    Reset-Fixture ''
    $fixture.FailSaves = @(2)
    Invoke-Worker Change 1
    Assert-State '' $lastBefore $false ''
    Write-Host 'PASS failed confirmation save restores factory setting'

    Reset-Fixture
    $fixture.FailSaves = @(2)
    $fixture.FailRollback = $true
    Invoke-Worker Change 1
    Assert-State $newMac $lastBefore $true $current
    Assert ($fixture.Message -match 'Automatic restore failed: Simulated rollback failure') $fixture.Message
    $fixture.FailSaves = @()
    $fixture.FailRollback = $false
    Invoke-Worker Undo 0
    Assert-State $current $newMac $false $current
    Write-Host 'PASS failed automatic rollback leaves recovery available through Undo'

    Reset-Fixture
    $fixture.FailSaves = @(2, 3)
    Invoke-Worker Change 1
    Assert-State $current $lastBefore $true $current
    Assert ($fixture.Message -match 'Automatic restore failed: Simulated state save failure') $fixture.Message
    Write-Host 'PASS failed rollback save retains pending recovery and Undo target'

    Reset-Fixture
    Invoke-Worker Change 0
    Assert-State $newMac $current $false $current
    Invoke-Worker Undo 0
    Assert-State $current $newMac $false $newMac
    Write-Host 'PASS normal confirmation and subsequent Undo'
} finally {
    foreach ($file in @($workerPath, $fixture.StatePath, ($fixture.StatePath + '.previous'), (Join-Path $temp 'state.tmp'))) {
        if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file }
    }
    if (Test-Path -LiteralPath $temp) { [IO.Directory]::Delete($temp) }
}
