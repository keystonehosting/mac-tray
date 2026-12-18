#Requires -Version 5.1
param(
    [ValidatePattern('^[A-Za-z0-9]+$')][string]$SynchronizationName = 'AlexMACTray',
    [switch]$NoShortcuts
)
$ErrorActionPreference = 'Stop'
$installMutex = $null
$ownsInstall = $false
$mutex = $null
$owns = $false
try {
    $files = @('MAC-Tray.ps1','Launch.ps1','Diagnose.ps1','README.md')
    foreach ($name in $files) {
        $path = Join-Path $PSScriptRoot $name
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing package file: $name" }
        if ($name -like '*.ps1') {
            $tokens = $null; $parseErrors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$parseErrors)
            if ($parseErrors.Count -gt 0) { throw (($parseErrors | ForEach-Object Message) -join "`r`n") }
        }
    }
    $installMutex = [Threading.Mutex]::new($false, "Local\${SynchronizationName}Install")
    try { $ownsInstall = $installMutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $ownsInstall = $true }
    if (-not $ownsInstall) { throw 'Another installation is running. Try again after it finishes.' }

    $root = Join-Path $env:LOCALAPPDATA 'Alex-MAC-Tray'
    $config = Join-Path $root 'config.json'
    $sourceConfig = Join-Path $PSScriptRoot 'config.json'
    $hasInstalledConfig = Test-Path -LiteralPath $config
    $configJson = $null
    $adapters = @(Get-NetAdapter -Physical | Sort-Object Name)
    if ($adapters.Count -eq 0) { throw 'No physical network adapters found.' }

    if ($hasInstalledConfig) {
        $configJson = Get-Content -LiteralPath $config -Raw
    } elseif (Test-Path -LiteralPath $sourceConfig) {
        $configJson = Get-Content -LiteralPath $sourceConfig -Raw
    } else {
        for ($n = 0; $n -lt $adapters.Count; $n++) {
            Write-Host ('{0}: {1} - {2} ({3})' -f ($n + 1), $adapters[$n].Name, $adapters[$n].InterfaceDescription, $adapters[$n].Status)
        }
        $pick = 0
        if (-not [int]::TryParse((Read-Host 'Number of the adapter MAC Tray may change'), [ref]$pick) -or $pick -lt 1 -or $pick -gt $adapters.Count) {
            throw 'No adapter chosen. Nothing was installed.'
        }
        $chosen = $adapters[$pick - 1]
        $bytes = New-Object byte[] 1
        $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
        try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
        $entry = [pscustomobject]@{
            Guid = ([guid]$chosen.InterfaceGuid).ToString()
            Label = $env:COMPUTERNAME
            Prefix = '02' + $bytes[0].ToString('X2')
            Permanent = $chosen.PermanentAddress -replace '[:-]', ''
        }
        $configJson = ConvertTo-Json -InputObject @($entry)
    }

    $parsed = ConvertFrom-Json -InputObject $configJson
    $entries = @($parsed)
    if ($entries.Count -eq 0) { throw 'config.json has no adapter entries.' }
    $matchCount = 0
    foreach ($entry in $entries) {
        $adapterGuid = $entry.Guid -as [guid]
        if ($entry -isnot [pscustomobject] -or -not $adapterGuid -or $adapterGuid -eq [guid]::Empty -or
            $entry.Prefix -isnot [string] -or $entry.Prefix -notmatch '\A[0-9A-Fa-f][26AEae][0-9A-Fa-f]{2}\z' -or
            $entry.Permanent -isnot [string] -or $entry.Permanent -notmatch '\A[0-9A-Fa-f]{12}\z') {
            throw 'config.json has an invalid adapter entry.'
        }
        foreach ($adapter in $adapters) {
            if (($adapter.InterfaceGuid -as [guid]) -ne $adapterGuid) { continue }
            if (($adapter.PermanentAddress -replace '[:-]', '') -ne $entry.Permanent) {
                throw 'The configured adapter does not match its permanent MAC address.'
            }
            $matchCount++
        }
    }
    if ($matchCount -ne 1) { throw 'Expected exactly one configured physical network adapter.' }

    $data = Join-Path $env:ProgramData 'Alex-MAC-Tray'
    if (Test-Path -LiteralPath (Join-Path $data 'worker.lock')) {
        try { $workerLock = [IO.File]::Open((Join-Path $data 'worker.lock'),'Open','Read','None'); $workerLock.Dispose() }
        catch { throw 'A MAC operation is running, or its lock cannot be checked. Finish it before installing.' }
    }
    try {
        $stop = [Threading.EventWaitHandle]::OpenExisting("Local\${SynchronizationName}Stop")
        try { [void]$stop.Set() } finally { $stop.Dispose() }
    } catch [Threading.WaitHandleCannotBeOpenedException] { }
    $mutex = [Threading.Mutex]::new($false, "Local\${SynchronizationName}UI")
    try { $owns = $mutex.WaitOne(5000) } catch [Threading.AbandonedMutexException] { $owns = $true }
    if (-not $owns) { throw 'Exit the existing MAC Tray from its menu, then run Install.cmd again. No files were changed.' }
    [void][IO.Directory]::CreateDirectory($root)
    if (-not $hasInstalledConfig) {
        Set-Content -LiteralPath $config -Value $configJson -Encoding UTF8
    }
    foreach ($name in $files) {
        $dest = Join-Path $root $name
        if (Test-Path -LiteralPath $dest) { Copy-Item -LiteralPath $dest -Destination ($dest + '.bak') -Force }
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $dest -Force
        Unblock-File -LiteralPath $dest
    }
    if (-not $NoShortcuts) {
        $shell = New-Object -ComObject WScript.Shell
        try {
            $folders = @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs'))
            $startupPath = Join-Path ([Environment]::GetFolderPath('Startup')) 'MAC Tray.lnk'
            $links = @($folders | ForEach-Object { Join-Path $_ 'MAC Tray.lnk' })
            if (Test-Path -LiteralPath $startupPath) { $links += $startupPath }
            foreach ($path in $links) {
                $link = $shell.CreateShortcut($path)
                $link.TargetPath = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
                $link.Arguments = '-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Minimized -File "' + (Join-Path $root 'Launch.ps1') + '"'
                $link.WorkingDirectory = $root
                $link.Description = 'MAC Tray - right-click the notification icon'
                $link.IconLocation = "$env:SystemRoot\System32\shell32.dll,18"
                $link.Save()
            }
        } finally {
            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
        }
    }
    $mutex.ReleaseMutex(); $owns = $false
    Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList ('-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Minimized -File "' + (Join-Path $root 'Launch.ps1') + '"') -WindowStyle Hidden
    Write-Host 'Installed and launcher started. No network settings changed. Saved MAC history retained.'
} catch { Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }
finally {
    if ($owns) { $mutex.ReleaseMutex() }
    if ($null -ne $mutex) { $mutex.Dispose() }
    if ($ownsInstall) { $installMutex.ReleaseMutex() }
    if ($null -ne $installMutex) { $installMutex.Dispose() }
}
