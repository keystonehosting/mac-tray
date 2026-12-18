#Requires -Version 5.1
$ErrorActionPreference = 'Stop'

$fixture = @{}

function Assert($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Get-NetAdapter {
    param([switch]$Physical)
    Assert $Physical 'Installer must enumerate physical adapters.'
    $fixture.adapters
}

function Read-Host([string]$Prompt) {
    $fixture.promptCount++
    $fixture.selection
}

function Start-Process([string]$FilePath, [string]$ArgumentList, [string]$WindowStyle) {
    Assert ($ArgumentList.EndsWith('"' + (Join-Path $fixture.installed 'Launch.ps1') + '"')) 'Unexpected launcher path.'
    Assert (Test-Path -LiteralPath (Join-Path $fixture.installed 'Launch.ps1')) 'Launcher was called before copying files.'
    $fixture.launchCount++
}

function Get-InstallSnapshot {
    if (Test-Path -LiteralPath $fixture.installed) {
        Get-ChildItem -LiteralPath $fixture.installed -File -Recurse | Sort-Object FullName | ForEach-Object {
            '{0} {1}' -f $_.FullName, (Get-FileHash -LiteralPath $_.FullName).Hash
        }
    }
}

function Invoke-InstallCheck {
    param([string]$Name, [switch]$Success, [switch]$Prompt, [switch]$RunningTray, [string]$ExpectedError)
    $before = @(Get-InstallSnapshot) -join "`n"
    $existed = Test-Path -LiteralPath $fixture.installed
    $fixture.launchCount = 0
    $fixture.promptCount = 0
    $instance = 'MACTrayTest' + [guid]::NewGuid().ToString('N')
    $stop = $null
    $previousExitCode = $global:LASTEXITCODE
    try {
        if ($RunningTray) {
            $stop = [Threading.EventWaitHandle]::new($false, 'ManualReset', "Local\${instance}Stop")
        }
        $global:LASTEXITCODE = 0
        $output = & $fixture.installer -SynchronizationName $instance -NoShortcuts 6>&1
        $exitCode = $global:LASTEXITCODE
        Assert ($fixture.promptCount -eq [int][bool]$Prompt) "$Name called the picker $fixture.promptCount time(s): $output"
        if ($Success) {
            Assert ($exitCode -eq 0 -and $fixture.launchCount -eq 1) "$Name failed: $output"
        } else {
            Assert ($exitCode -eq 1 -and $fixture.launchCount -eq 0) "$Name did not fail safely: $output"
            Assert (($output -join "`n") -match $ExpectedError) "$Name failed for the wrong reason: $output"
            Assert ((Test-Path -LiteralPath $fixture.installed) -eq $existed) "$Name changed installation folder existence."
            Assert ((@(Get-InstallSnapshot) -join "`n") -ceq $before) "$Name changed installed files."
        }
        if ($RunningTray) {
            Assert ($stop.WaitOne(0) -eq [bool]$Success) "$Name signalled the running tray at the wrong time."
        }
        Write-Host "PASS $Name"
    } finally {
        $global:LASTEXITCODE = $previousExitCode
        if ($stop) { $stop.Dispose() }
    }
}

$tempParent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$temp = Join-Path $tempParent ('MACTrayInstallTests-' + [guid]::NewGuid().ToString('N'))
$oldLocal = $env:LOCALAPPDATA
$oldProgramData = $env:ProgramData
$repo = Split-Path -Parent $PSScriptRoot
try {
    $package = Join-Path $temp 'package'
    [void][IO.Directory]::CreateDirectory($package)
    foreach ($file in @('Install.ps1', 'MAC-Tray.ps1', 'Launch.ps1', 'Diagnose.ps1', 'README.md')) {
        Copy-Item -LiteralPath (Join-Path $repo $file) -Destination $package
    }
    $fixture.installer = Join-Path $package 'Install.ps1'
    $sourceConfig = Join-Path $package 'config.json'
    $env:LOCALAPPDATA = Join-Path $temp 'Local'
    $env:ProgramData = Join-Path $temp 'Data'
    $fixture.installed = Join-Path $env:LOCALAPPDATA 'Alex-MAC-Tray'
    $config = Join-Path $fixture.installed 'config.json'
    $ethernet = [pscustomobject]@{
        InterfaceGuid = [guid]::NewGuid()
        Name = 'Ethernet'
        InterfaceDescription = 'Simulated wired adapter'
        Status = 'Up'
        PermanentAddress = '00-11-22-33-44-55'
    }
    $wifi = [pscustomobject]@{
        InterfaceGuid = [guid]::NewGuid()
        Name = 'Wi-Fi'
        InterfaceDescription = 'Simulated wireless adapter'
        Status = 'Disconnected'
        PermanentAddress = '00:66:77:88:99:aa'
    }
    $fixture.adapters = @($wifi, $ethernet)
    $fixture.selection = ''
    Invoke-InstallCheck 'Cancelled first installation' -Prompt -ExpectedError 'No adapter chosen'
    $fixture.selection = '2'
    Invoke-InstallCheck 'First installation from picker' -Success -Prompt
    $savedJson = Get-Content -LiteralPath $config -Raw
    $savedEntries = ConvertFrom-Json -InputObject $savedJson
    Assert ($savedEntries.Count -eq 1 -and [guid]$savedEntries[0].Guid -eq $wifi.InterfaceGuid) 'Installer saved the wrong adapter.'
    Assert ($savedEntries[0].Permanent -eq '0066778899aa' -and $savedEntries[0].Prefix -match '^02[0-9A-F]{2}$') 'Installer saved an invalid adapter profile.'
    $savedHash = (Get-FileHash -LiteralPath $config).Hash
    $oldTrayHash = (Get-FileHash -LiteralPath (Join-Path $fixture.installed 'MAC-Tray.ps1')).Hash

    $wiredJson = '[{"Guid":"' + $ethernet.InterfaceGuid + '","Prefix":"02A1","Permanent":"001122334455"}]'
    Set-Content -LiteralPath $sourceConfig -Value $wiredJson
    Add-Content -LiteralPath (Join-Path $package 'MAC-Tray.ps1') -Value '# Updated package'
    Invoke-InstallCheck 'Reinstall with a different packaged adapter' -Success -RunningTray
    Assert ((Get-FileHash -LiteralPath $config).Hash -eq $savedHash) 'Reinstall rewrote the selected adapter configuration.'
    Assert ((Get-FileHash -LiteralPath (Join-Path $fixture.installed 'MAC-Tray.ps1.bak')).Hash -eq $oldTrayHash) 'Reinstall did not back up the prior script.'
    Assert ((Get-FileHash -LiteralPath (Join-Path $fixture.installed 'MAC-Tray.ps1')).Hash -eq
        (Get-FileHash -LiteralPath (Join-Path $package 'MAC-Tray.ps1')).Hash) 'Reinstall did not copy the updated script.'

    $fixture.adapters = @($ethernet)
    Invoke-InstallCheck 'Selected adapter missing on reinstall' -RunningTray -ExpectedError 'Expected exactly one'
    $fixture.adapters = @()
    Invoke-InstallCheck 'No adapters on reinstall' -RunningTray -ExpectedError 'No physical network adapters'
    $fixture.adapters = @($wifi, $ethernet)
    $wifi.PermanentAddress = '00:66:77:88:99:bb'
    Invoke-InstallCheck 'Permanent address mismatch' -RunningTray -ExpectedError 'does not match'
    $wifi.PermanentAddress = '00:66:77:88:99:aa'

    Set-Content -LiteralPath $config -Value $savedJson.Replace($savedEntries[0].Prefix, '01A1')
    Invoke-InstallCheck 'Invalid installed prefix' -RunningTray -ExpectedError 'invalid adapter entry'
    Set-Content -LiteralPath $config -Value '[]'
    Invoke-InstallCheck 'Empty installed configuration' -RunningTray -ExpectedError 'no adapter entries'
    Set-Content -LiteralPath $config -Value '[{"Guid":'
    Invoke-InstallCheck 'Malformed installed JSON' -RunningTray -ExpectedError 'Invalid JSON|Unexpected end|Invalid object|Expected'

    # Use fresh simulated profiles for first-install and partial-install failure cases.
    $env:LOCALAPPDATA = Join-Path $temp 'FreshLocal'
    $fixture.installed = Join-Path $env:LOCALAPPDATA 'Alex-MAC-Tray'
    Set-Content -LiteralPath $sourceConfig -Value '{}'
    Invoke-InstallCheck 'Invalid packaged configuration' -ExpectedError 'invalid adapter entry'
    Set-Content -LiteralPath $sourceConfig -Value $wiredJson
    Invoke-InstallCheck 'First installation from packaged configuration' -Success
    $imported = Get-Content -LiteralPath (Join-Path $fixture.installed 'config.json') -Raw
    Assert ($imported.Trim() -ceq $wiredJson) 'Installer changed the packaged adapter profile.'

    $env:LOCALAPPDATA = Join-Path $temp 'PartialLocal'
    $fixture.installed = Join-Path $env:LOCALAPPDATA 'Alex-MAC-Tray'
    [void][IO.Directory]::CreateDirectory($fixture.installed)
    Set-Content -LiteralPath (Join-Path $fixture.installed 'MAC-Tray.ps1') -Value '# Existing tray'
    Move-Item -LiteralPath $sourceConfig -Destination (Join-Path $temp 'fixture-config.json')
    $fixture.selection = ''
    Invoke-InstallCheck 'Cancelled selection with an existing tray' -Prompt -RunningTray -ExpectedError 'No adapter chosen'
    Write-Host 'All installer checks passed.'
} finally {
    $env:LOCALAPPDATA = $oldLocal
    $env:ProgramData = $oldProgramData
    if ((Split-Path -Parent $temp).TrimEnd('\') -eq $tempParent.TrimEnd('\') -and
        (Split-Path -Leaf $temp) -match '^MACTrayInstallTests-[0-9a-f]{32}$' -and
        (Test-Path -LiteralPath $temp)) {
        [IO.Directory]::Delete($temp, $true)
    }
}
