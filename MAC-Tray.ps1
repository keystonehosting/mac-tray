#Requires -Version 5.1
param([ValidateSet('Tray','Change','Undo','Factory','Original')][string]$Action = 'Tray', [string]$ReadyEvent = '')
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
$script:Self = $PSCommandPath
$script:Data = Join-Path $env:ProgramData 'Alex-MAC-Tray'
$script:StatePath = Join-Path $script:Data 'state.json'
$script:LogPath = Join-Path $script:Data 'operations.log'
$script:ConfigPath = Join-Path $PSScriptRoot 'config.json'
if (-not (Test-Path -LiteralPath $script:ConfigPath)) { throw 'config.json is missing. Run Install.cmd.' }
# Windows PowerShell 5.1 emits a JSON array as one object, so assign first, then wrap.
$parsed = Get-Content -LiteralPath $script:ConfigPath -Raw | ConvertFrom-Json
$script:Targets = @($parsed)
foreach ($entry in $script:Targets) {
    if ($entry.Prefix -notmatch '^[0-9A-Fa-f][26AEae][0-9A-Fa-f]{2}$' -or $entry.Permanent -notmatch '^[0-9A-Fa-f]{12}$' -or -not ($entry.Guid -as [guid])) { throw 'config.json has an invalid entry.' }
}
function Signal-Ready {
    if ($ReadyEvent -match '^Local\\AlexMACTrayReady-[0-9a-f]{32}$') {
        $ev = [System.Threading.EventWaitHandle]::OpenExisting($ReadyEvent)
        try { [void]$ev.Set() } finally { $ev.Dispose() }
    }
}
function Confirm-Keep {
    $form = New-Object System.Windows.Forms.Form
    $timer = New-Object System.Windows.Forms.Timer
    try {
        $form.Text = 'MAC Tray - confirm connection'
        $form.ClientSize = New-Object System.Drawing.Size(460,175)
        $form.StartPosition = 'CenterScreen'
        $form.FormBorderStyle = 'FixedDialog'
        $form.MaximizeBox = $false
        $form.MinimizeBox = $false
        $form.TopMost = $true
        $label = New-Object System.Windows.Forms.Label
        $label.Location = New-Object System.Drawing.Point(15,15)
        $label.Size = New-Object System.Drawing.Size(430,85)
        $form.Controls.Add($label)
        $yes = New-Object System.Windows.Forms.Button
        $yes.Text = 'Keep this MAC'
        $yes.Location = New-Object System.Drawing.Point(145,120)
        $yes.Size = New-Object System.Drawing.Size(140,30)
        $yes.DialogResult = [System.Windows.Forms.DialogResult]::Yes
        $form.Controls.Add($yes)
        $no = New-Object System.Windows.Forms.Button
        $no.Text = 'Restore previous'
        $no.Location = New-Object System.Drawing.Point(295,120)
        $no.Size = New-Object System.Drawing.Size(145,30)
        $no.DialogResult = [System.Windows.Forms.DialogResult]::No
        $form.Controls.Add($no)
        $form.CancelButton = $no
        $form.AcceptButton = $no
        $deadline = [DateTime]::UtcNow.AddSeconds(90)
        $tick = {
            $left = [Math]::Max(0,[int][Math]::Ceiling(($deadline - [DateTime]::UtcNow).TotalSeconds))
            $label.Text = "Confirm only after your internet and remote connection work.`r`n`r`nAutomatically restoring the previous MAC in $left seconds."
            if ($left -eq 0) { $form.DialogResult = [System.Windows.Forms.DialogResult]::No; $form.Close() }
        }
        & $tick
        $timer.Interval = 250
        $timer.add_Tick($tick)
        $form.add_Shown({ $no.Focus(); $timer.Start() })
        return ($form.ShowDialog() -eq [System.Windows.Forms.DialogResult]::Yes)
    } finally { $timer.Stop(); $timer.Dispose(); $form.Dispose() }
}
function Message([string]$Text) {
    [void][System.Windows.Forms.MessageBox]::Show($Text,'MAC Tray')
}
function Normalize([string]$Mac) { return ($Mac -replace '[:-]','').ToUpperInvariant() }
function Target {
    $all = @(Get-NetAdapter -Physical -ErrorAction Stop)
    $matches = @(foreach ($t in $script:Targets) {
        foreach ($a in $all) {
            if ([guid]$a.InterfaceGuid -eq [guid]$t.Guid) {
                if ((Normalize $a.PermanentAddress) -ne $t.Permanent) { throw 'Adapter identity mismatch. No changes made.' }
                [pscustomobject]@{ Adapter = $a; Profile = $t }
            }
        }
    })
    if ($matches.Count -ne 1) { throw 'Expected exactly one of the configured adapters. No changes made.' }
    return $matches[0]
}
function Override($Adapter) {
    $p = @(Get-NetAdapterAdvancedProperty -Name $Adapter.Name -RegistryKeyword 'NetworkAddress' -AllProperties -ErrorAction Stop)
    if ($p.Count -ne 1) { throw 'NetworkAddress is missing or ambiguous.' }
    return (Normalize ([string]($p[0].RegistryValue -join '')))
}
function Save-State($State) {
    $tmp = Join-Path $script:Data 'state.tmp'
    $State | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $tmp -Encoding UTF8
    if (Test-Path -LiteralPath $script:StatePath) {
        [System.IO.File]::Replace($tmp,$script:StatePath,($script:StatePath + '.previous'))
    } else { [System.IO.File]::Move($tmp,$script:StatePath) }
}
function Log([string]$Text) {
    Add-Content -LiteralPath $script:LogPath -Encoding UTF8 -Value ((Get-Date -Format o) + ' ' + $Text)
}
function Apply-Override([string]$Value) {
    $a = (Target).Adapter
    if ($Value -eq '') {
        Reset-NetAdapterAdvancedProperty -Name $a.Name -RegistryKeyword 'NetworkAddress' -NoRestart -Confirm:$false -ErrorAction Stop
    } else {
        if ($Value -notmatch '^[0-9A-F]{12}$') { throw 'Invalid saved MAC address.' }
        Set-NetAdapterAdvancedProperty -Name $a.Name -RegistryKeyword 'NetworkAddress' -RegistryValue $Value -NoRestart -Confirm:$false -ErrorAction Stop
    }
    if ($a.Status -eq 'Disabled') { Enable-NetAdapter -Name $a.Name -Confirm:$false -ErrorAction Stop }
    else { Restart-NetAdapter -Name $a.Name -Confirm:$false -ErrorAction Stop }
}
function Wait-Address([string]$Expected) {
    for ($n = 0; $n -lt 30; $n++) {
        Start-Sleep -Seconds 1
        $a = (Target).Adapter
        if ((Normalize $a.MacAddress) -eq $Expected -and $a.Status -eq 'Up') { return $true }
    }
    return $false
}
function New-Address([string]$Prefix,[string]$Current) {
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        do {
            $bytes = New-Object byte[] 4
            $rng.GetBytes($bytes)
            $value = $Prefix + (($bytes | ForEach-Object { $_.ToString('X2') }) -join '')
            $local = @(Get-NetAdapter -Physical | ForEach-Object { Normalize $_.MacAddress })
        } while ($value -eq $Current -or $local -contains $value)
        return $value
    } finally { $rng.Dispose() }
}

if ($Action -ne 'Tray') {
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Message 'Changing a MAC requires administrator approval. Open MAC Tray and use its menu.'
        exit 1
    }
    $lock = $null
    $pending = $false
    $state = $null
    $previous = ''
    try {
        $t = Target
        if ($Action -notin @('Undo','Original','Factory') -and $t.Adapter.Status -ne 'Up') { throw 'The confirmed adapter must be connected before a change.' }
        # Protect saved settings from changes by standard users. SID names work across Windows languages.
        [void][System.IO.Directory]::CreateDirectory($script:Data)
        $acl = New-Object System.Security.AccessControl.DirectorySecurity
        $acl.SetAccessRuleProtection($true,$false)
        foreach ($spec in @(@('S-1-5-18','FullControl'),@('S-1-5-32-544','FullControl'),@('S-1-5-32-545','ReadAndExecute'))) {
            $sid = New-Object System.Security.Principal.SecurityIdentifier($spec[0])
            $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($sid,$spec[1],'ContainerInherit,ObjectInherit','None','Allow')
            $acl.AddAccessRule($rule)
        }
        Set-Acl -LiteralPath $script:Data -AclObject $acl
        $lock = [System.IO.File]::Open((Join-Path $script:Data 'worker.lock'),'OpenOrCreate','ReadWrite','None')
        $previous = Override $t.Adapter
        if (Test-Path -LiteralPath $script:StatePath) {
            $state = Get-Content -LiteralPath $script:StatePath -Raw | ConvertFrom-Json
            if ([guid]$state.Guid -ne [guid]$t.Profile.Guid) { throw 'Saved settings belong to another adapter.' }
        } else {
            $state = [pscustomobject]@{ Guid = $t.Profile.Guid; Original = $previous; LastBefore = $previous; Pending = $false }
            Save-State $state
        }
        if ($null -eq $state.PSObject.Properties['Recovery']) {
            $state | Add-Member -NotePropertyName Recovery -NotePropertyValue ([string]$state.LastBefore)
        }
        foreach ($saved in @([string]$state.Original,[string]$state.LastBefore,[string]$state.Recovery)) {
            if ($saved -ne '' -and $saved -notmatch '^[0-9A-F]{12}$') { throw 'Invalid saved MAC state. No changes made.' }
        }
        if ($state.Pending -and $Action -ne 'Undo') { throw 'An earlier operation was interrupted. Choose Undo last change first.' }
        switch ($Action) {
            'Change' { $next = New-Address $t.Profile.Prefix (Normalize $t.Adapter.MacAddress) }
            'Undo' { $next = if ($state.Pending) { [string]$state.Recovery } else { [string]$state.LastBefore } }
            'Factory' { $next = '' }
            'Original' { $next = [string]$state.Original }
        }
        if ($next -eq $previous -and -not $state.Pending) { Message 'That MAC setting is already applied.'; exit 0 }
        $answer = [System.Windows.Forms.MessageBox]::Show(
            "This restarts $($t.Adapter.Name) and can change its IP address. Remote desktop and games may disconnect.`r`n`r`nAfter the change, reconnect and choose Yes in the Keep dialog within 90 seconds. Otherwise the prior MAC setting will be restored.`r`n`r`nHave local access available for the first test. Continue?",
            'Change MAC','YesNo','Warning','Button2')
        if ($answer -ne 'Yes') { exit 0 }
        # Preserve the original recovery target across repeated interrupted undo attempts.
        $recovering = [bool]$state.Pending
        if (-not $recovering) { $state.Recovery = $previous }
        $rollback = if ($recovering) { [string]$state.Recovery } else { $previous }
        $state.Pending = $true
        Save-State $state
        $pending = $true
        Log "$Action beginning; old=$previous; new=$next"
        Apply-Override $next
        $expected = if ($next -eq '') { $t.Profile.Permanent } else { $next }
        if (-not (Wait-Address $expected)) { throw 'Expected MAC and physical link were not confirmed within 30 seconds.' }
        if (-not (Confirm-Keep)) { throw 'Change was not confirmed. Restoring the prior setting.' }
        # Keep the pending state's Undo target available if this save fails.
        $confirmedState = $state.PSObject.Copy()
        $confirmedState.LastBefore = $previous
        $confirmedState.Pending = $false
        Save-State $confirmedState
        $pending = $false
        Log "Kept $expected; address and physical link verified; application connectivity confirmed by user only."
        Message "MAC applied: $expected`r`nPhysical link is up. Use Status to see the current IP address."
    } catch {
        $detail = $_.Exception.Message
        if ($pending) {
            try {
                Apply-Override $rollback
                $expectedOld = if ($rollback -eq '') { (Target).Profile.Permanent } else { $rollback }
                if (-not (Wait-Address $expectedOld)) { throw 'Prior MAC/link could not be verified.' }
                $state.Pending = $false
                Save-State $state
                $pending = $false
                $detail += "`r`nPrior MAC restored; physical link is up. IP address and remote access may still differ."
            } catch { $detail += "`r`nAutomatic restore failed: $($_.Exception.Message). Use local access and Undo last change." }
        }
        try { Log $detail } catch { }
        Message $detail
        exit 1
    } finally { if ($null -ne $lock) { $lock.Dispose() } }
    exit 0
}

$mutex = New-Object System.Threading.Mutex($false,'Local\AlexMACTrayUI')
try { $ownsMutex = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $ownsMutex = $true }
if (-not $ownsMutex) { Signal-Ready; $mutex.Dispose(); exit 0 }
$icon = $null
$menu = $null
$context = $null
$stopEvent = $null
$stopTimer = $null
try {
    $t = Target
    $stopEvent = New-Object System.Threading.EventWaitHandle($false,[System.Threading.EventResetMode]::ManualReset,'Local\AlexMACTrayStop')
    [void]$stopEvent.Reset()
    $stopTimer = New-Object System.Windows.Forms.Timer
    $stopTimer.Interval = 250
    $stopTimer.add_Tick({ if ($stopEvent.WaitOne(0)) { $context.ExitThread() } })
    $stopTimer.Start()
    $context = New-Object System.Windows.Forms.ApplicationContext
    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $icon = New-Object System.Windows.Forms.NotifyIcon
    $icon.Icon = [System.Drawing.SystemIcons]::Information
    $icon.Text = 'MAC Tray - ' + $t.Profile.Label
    $icon.ContextMenuStrip = $menu
    function Start-Worker([string]$Operation) {
        try {
            $argsText = '-NoExit -NoProfile -STA -ExecutionPolicy Bypass -File "' + $script:Self + '" -Action ' + $Operation
            [void](Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $argsText -Verb RunAs -PassThru)
        } catch { Message ('Operation did not start: ' + $_.Exception.Message) }
    }
    $status = $menu.Items.Add('Status / current MAC and IP')
    $status.add_Click({
        try {
            $a = (Target).Adapter
            $ips = @(Get-NetIPAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -ExpandProperty IPAddress)
            Message ("Adapter: $($a.Name)`r`nLink: $($a.Status) / $($a.LinkSpeed)`r`nCurrent MAC: $($a.MacAddress)`r`nFactory MAC: $($a.PermanentAddress)`r`nIPv4: $($ips -join ', ')")
        } catch { Message $_.Exception.Message }
    })
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    $change = $menu.Items.Add('Generate and apply a new MAC...')
    $change.add_Click({ Start-Worker 'Change' })
    $undo = $menu.Items.Add('Undo last change...')
    $undo.add_Click({ Start-Worker 'Undo' })
    $original = $menu.Items.Add('Restore MAC from first use...')
    $original.add_Click({ Start-Worker 'Original' })
    $factory = $menu.Items.Add('Restore factory MAC...')
    $factory.add_Click({ Start-Worker 'Factory' })
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    $startup = $menu.Items.Add('Start tray when I sign in')
    $startup.CheckOnClick = $false
    $script:StartupLink = Join-Path ([Environment]::GetFolderPath('Startup')) 'MAC Tray.lnk'
    $startup.Checked = Test-Path -LiteralPath $script:StartupLink
    $startup.add_Click({
        try {
            if (Test-Path -LiteralPath $script:StartupLink) { Remove-Item -LiteralPath $script:StartupLink }
            else {
                $ws = New-Object -ComObject WScript.Shell
                $link = $ws.CreateShortcut($script:StartupLink)
                $link.TargetPath = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
                $link.Arguments = '-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Minimized -File "' + (Join-Path $PSScriptRoot 'Launch.ps1') + '"'
                $link.Save()
                [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($ws)
            }
            $startup.Checked = Test-Path -LiteralPath $script:StartupLink
        } catch { Message $_.Exception.Message }
    })
    $logs = $menu.Items.Add('Open operation log')
    $logs.add_Click({ if (Test-Path -LiteralPath $script:LogPath) { Start-Process notepad.exe -ArgumentList ('"' + $script:LogPath + '"') } else { Message 'No operations have run yet.' } })
    $diag = $menu.Items.Add('Diagnose Roblox connection (read only)')
    $diag.add_Click({
        Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $PSScriptRoot 'Diagnose.ps1') + '"')
    })
    $exitItem = $menu.Items.Add('Exit')
    $exitItem.add_Click({ $context.ExitThread() })
    $icon.Visible = $true
    Signal-Ready
    $icon.ShowBalloonTip(4000,'MAC Tray','Right-click this icon for actions. No MAC change has been made.',[System.Windows.Forms.ToolTipIcon]::Info)
    [System.Windows.Forms.Application]::Run($context)
} catch { Write-Error -ErrorAction Continue $_; Message $_.Exception.Message; exit 1 }
finally {
    if ($null -ne $stopTimer) { $stopTimer.Stop(); $stopTimer.Dispose() }
    if ($null -ne $stopEvent) { $stopEvent.Dispose() }
    if ($null -ne $icon) { $icon.Visible = $false; $icon.Dispose() }
    if ($null -ne $menu) { $menu.Dispose() }
    if ($null -ne $context) { $context.Dispose() }
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}
