#Requires -Version 5.1
$ErrorActionPreference = 'Continue'
$report = Join-Path ([Environment]::GetFolderPath('Desktop')) ('Roblox-Diagnostic-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt')
$lines = New-Object System.Collections.Generic.List[string]
function Record([string]$Text) { $lines.Add($Text); Write-Host $Text }
Record ('Roblox connection diagnostic - ' + (Get-Date -Format o))
Record 'Read only: no DNS, routing, certificates, MAC, firewall or VPN settings are changed.'
Record 'Run with the VPN disconnected. Website success does not prove game UDP connectivity.'
Record "`r`nConfigured DNS servers:"
Record ((Get-DnsClientServerAddress | Where-Object { $_.ServerAddresses.Count -gt 0 } | Format-Table InterfaceAlias,AddressFamily,ServerAddresses -AutoSize | Out-String).Trim())
Record "`r`nSystem DNS result for www.roblox.com:"
Record ((Resolve-DnsName www.roblox.com -Type A -QuickTimeout -ErrorAction Continue 2>&1 | Out-String).Trim())
Record "`r`nGoogle HTTPS DNS lookup (independent of normal DNS replies, if reachable):"
try {
    $dns = Invoke-RestMethod -Uri 'https://dns.google/resolve?name=www.roblox.com&type=A' -TimeoutSec 12 -ErrorAction Stop
    Record ($dns | ConvertTo-Json -Depth 8)
    $ips = @($dns.Answer | Where-Object { $_.type -eq 1 } | Select-Object -First 2 -ExpandProperty data)
} catch { Record $_.Exception.Message; $ips = @() }
$curl = Join-Path $env:SystemRoot 'System32\curl.exe'
if (Test-Path -LiteralPath $curl) {
    Record "`r`nNormal HTTPS request, direct (no explicit HTTP proxy), certificate validation enabled:"
    Record ((& $curl --ipv4 --noproxy '*' --silent --show-error --head --connect-timeout 5 --max-time 12 'https://www.roblox.com/' 2>&1 | Out-String).Trim())
    Record ('curl exit code: ' + $LASTEXITCODE)
    foreach ($address in $ips) {
        $ip = $null
        if ([Net.IPAddress]::TryParse([string]$address,[ref]$ip) -and $ip.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork) {
            Record ("`r`nHTTPS with independent DNS address $address (same hostname and certificate validation):")
            Record ((& $curl --ipv4 --noproxy '*' --silent --show-error --head --connect-timeout 5 --max-time 12 --resolve ('www.roblox.com:443:' + $address) 'https://www.roblox.com/' 2>&1 | Out-String).Trim())
            Record ('curl exit code: ' + $LASTEXITCODE)
        }
    }
} else { Record 'Windows curl.exe is unavailable; HTTPS comparison skipped.' }
Record "`r`nInterpretation: normal HTTPS fails but independent-address HTTPS succeeds -> DNS redirection is implicated. Both fail -> DNS alone has not been shown to solve this. Both succeed -> browser-specific state/proxy or a separate game restriction needs investigation. A HEAD response such as 403 may be an application response, not a network filter."
try {
    $lines | Set-Content -LiteralPath $report -Encoding UTF8 -ErrorAction Stop
    Start-Process notepad.exe -ArgumentList ('"' + $report + '"')
} catch { Write-Host $_.Exception.Message; Read-Host 'Press Enter to close' }
