#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$mutex = $null
$owns = $false
try {
    $files = @('MAC-Tray.ps1','Launch.ps1','Diagnose.ps1','README.md')
    foreach ($name in $files) {
        $path = Join-Path $PSScriptRoot $name
        if (-not (Test-Path -LiteralPath $path)) { throw "Missing package file: $name" }
        if ($name -like '*.ps1') {
            $tokens = $null; $parseErrors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$parseErrors)
            if ($parseErrors.Count -gt 0) { throw (($parseErrors | ForEach-Object Message) -join "`r`n") }
        }
    }
    $data = Join-Path $env:ProgramData 'Alex-MAC-Tray'
    if (Test-Path -LiteralPath (Join-Path $data 'worker.lock')) {
        try { $workerLock = [IO.File]::Open((Join-Path $data 'worker.lock'),'Open','Read','None'); $workerLock.Dispose() }
        catch { throw 'A MAC operation is running, or its lock cannot be checked. Finish it before installing.' }
    }
    try { $stop = [Threading.EventWaitHandle]::OpenExisting('Local\AlexMACTrayStop'); [void]$stop.Set(); $stop.Dispose() } catch [Threading.WaitHandleCannotBeOpenedException] { }
    $mutex = New-Object Threading.Mutex($false,'Local\AlexMACTrayUI')
    try { $owns = $mutex.WaitOne(5000) } catch [Threading.AbandonedMutexException] { $owns = $true }
    if (-not $owns) { throw 'Exit the existing MAC Tray from its menu, then run Install.cmd again. No files were changed.' }
    $root = Join-Path $env:LOCALAPPDATA 'Alex-MAC-Tray'
    [void][IO.Directory]::CreateDirectory($root)
    $config = Join-Path $root 'config.json'
    if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'config.json')) {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'config.json') -Destination $config -Force
    } elseif (-not (Test-Path -LiteralPath $config)) {
        $adapters = @(Get-NetAdapter -Physical | Sort-Object Name)
        for ($n = 0; $n -lt $adapters.Count; $n++) { Write-Host ('{0}: {1} - {2} ({3})' -f ($n + 1), $adapters[$n].Name, $adapters[$n].InterfaceDescription, $adapters[$n].Status) }
        $pick = 0
        if (-not [int]::TryParse((Read-Host 'Number of the adapter MAC Tray may change'), [ref]$pick) -or $pick -lt 1 -or $pick -gt $adapters.Count) { throw 'No adapter chosen. Nothing was installed.' }
        $chosen = $adapters[$pick - 1]
        $bytes = New-Object byte[] 1
        [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
        $entry = [pscustomobject]@{ Guid = ([guid]$chosen.InterfaceGuid).ToString(); Label = $env:COMPUTERNAME; Prefix = ('02' + $bytes[0].ToString('X2')); Permanent = ($chosen.PermanentAddress -replace '[:-]', '') }
        ConvertTo-Json -InputObject @($entry) | Set-Content -LiteralPath $config -Encoding UTF8
    }
    foreach ($name in $files) {
        $dest = Join-Path $root $name
        if (Test-Path -LiteralPath $dest) { Copy-Item -LiteralPath $dest -Destination ($dest + '.bak') -Force }
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $dest -Force
        Unblock-File -LiteralPath $dest
    }
    $shell = New-Object -ComObject WScript.Shell
    $folders = @([Environment]::GetFolderPath('Desktop'),[Environment]::GetFolderPath('Programs'))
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
    [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
    $mutex.ReleaseMutex(); $owns = $false
    Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList ('-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Minimized -File "' + (Join-Path $root 'Launch.ps1') + '"')
    Write-Host 'Installed and launcher started. No network settings changed. Saved MAC history retained.'
} catch { Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }
finally { if ($owns) { $mutex.ReleaseMutex() }; if ($null -ne $mutex) { $mutex.Dispose() } }
