#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$proc = $null
$ready = $null
$logRoot = Join-Path $env:LOCALAPPDATA 'Alex-MAC-Tray-Logs'
try {
    [void][IO.Directory]::CreateDirectory($logRoot)
    $id = [guid]::NewGuid().ToString('N')
    $outPath = Join-Path $logRoot ($id + '-out.txt')
    $errPath = Join-Path $logRoot ($id + '-error.txt')
    $eventName = 'Local\AlexMACTrayReady-' + $id
    $ready = New-Object System.Threading.EventWaitHandle($false,[System.Threading.EventResetMode]::ManualReset,$eventName)
    $scriptPath = Join-Path $PSScriptRoot 'MAC-Tray.ps1'
    $tokens = $null
    $parseErrors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($scriptPath,[ref]$tokens,[ref]$parseErrors)
    if ($parseErrors.Count -gt 0) { throw (($parseErrors | ForEach-Object Message) -join "`r`n") }
    $argsText = '-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $scriptPath + '" -ReadyEvent "' + $eventName + '"'
    $proc = Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $argsText -WindowStyle Hidden -RedirectStandardOutput $outPath -RedirectStandardError $errPath -PassThru
    $deadline = [DateTime]::UtcNow.AddSeconds(40)
    while ([DateTime]::UtcNow -lt $deadline) {
        if ($ready.WaitOne(100)) { exit 0 }
        if ($proc.HasExited) { throw "Tray process exited before reporting ready (exit $($proc.ExitCode))." }
    }
    # This child was started only in Tray mode and cannot change networking.
    if (-not $proc.HasExited) { $proc.Kill() }
    throw 'Tray startup did not complete in 40 seconds.'
} catch {
    $detail = $_.Exception.ToString()
    if ($errPath -and (Test-Path -LiteralPath $errPath)) { $detail += "`r`n" + (Get-Content -LiteralPath $errPath -Raw) }
    $report = Join-Path $logRoot 'last-launch-error.txt'
    try { Set-Content -LiteralPath $report -Value $detail -Encoding UTF8 } catch { }
    Add-Type -AssemblyName System.Windows.Forms
    [void][System.Windows.Forms.MessageBox]::Show("MAC Tray did not start.`r`n`r`n$detail`r`n`r`nSaved report: $report",'MAC Tray - startup failed')
    exit 1
} finally {
    if ($null -ne $ready) { $ready.Dispose() }
    if ($null -ne $proc) { $proc.Dispose() }
}
