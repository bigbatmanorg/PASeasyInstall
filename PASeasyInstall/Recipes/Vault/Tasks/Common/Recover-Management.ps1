# Repair only authenticated WinRM if the vendor installer changes it. Lab only.
$ErrorActionPreference = 'Stop'
$policyPath = 'C:\Cyberark\Automation\management-policy.json'
$policy = Get-Content -LiteralPath $policyPath -Raw | ConvertFrom-Json
if ($policy.schemaVersion -ne 2) { throw 'Invalid WinRM recovery snapshot; use the VM console to inspect WinRM' }
$actions = @()
try {
    # Vault setup can restrict HTTP.sys to loopback. Add usable local interfaces
    # before starting WinRM; never remove existing HTTP.sys bindings.
    $listen = (& netsh.exe http show iplisten | Out-String)
    if ($listen -match '\d+\.\d+\.\d+\.\d+|::') {
        $ips = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.AddressState -eq 'Preferred' -and $_.IPAddress -notmatch '^(127\.|169\.254\.)' })
        foreach ($ip in $ips) {
            if ($listen -notmatch [regex]::Escape([string]$ip.IPAddress)) {
                & netsh.exe http add iplisten "ipaddress=$($ip.IPAddress)" | Out-Null
                if ($LASTEXITCODE -ne 0) { throw "Unable to repair HTTP.sys for $($ip.IPAddress)" }
                $actions += 'HTTP.sys listener restored'
            }
        }
    }
    if ((Get-Service WinRM).StartType -ne 'Automatic') { Set-Service WinRM -StartupType Automatic }
    if ((Get-Service WinRM).Status -ne 'Running') { Start-Service WinRM }
    elseif ($actions.Count) { Restart-Service WinRM -Force }
    foreach ($original in @($policy.Listeners)) {
        $transport = [string]$original.Transport
        $port = [int]$original.Port
        if ($transport -notin @('HTTP','HTTPS') -or $port -lt 1 -or $port -gt 65535) { throw 'Invalid captured WinRM listener' }
        $existing = @(Get-WSManInstance -ResourceURI winrm/config/Listener -Enumerate | Where-Object { $_.Transport -eq $transport -and [int]$_.Port -eq $port })
        if (-not $existing.Count) {
            $selector = @{ Address = [string]$original.Address; Transport = $transport }
            $values = @{ Port = [string]$port }
            if ($transport -eq 'HTTPS') {
                $thumb = [string]$original.CertificateThumbprint
                if (-not $thumb -or -not (Test-Path "Cert:\LocalMachine\My\$thumb")) { throw 'Original HTTPS certificate missing; repair from VM console' }
                $values.CertificateThumbprint = $thumb
                if ($original.Hostname) { $values.Hostname = [string]$original.Hostname }
            }
            New-WSManInstance -ResourceURI winrm/config/Listener -SelectorSet $selector -ValueSet $values | Out-Null
            $actions += "Restored $transport listener $port"
        }
        # Do not impose a new source address allow-list. Only repair the management
        # port if vendor hardening changed the default inbound policy to Block.
        if (@(Get-NetFirewallProfile -PolicyStore ActiveStore | Where-Object { $_.DefaultInboundAction -eq 'Block' }).Count) {
            $name = "PASeasyInstall-WinRM-$port"
            if (-not (Get-NetFirewallRule -Name $name -ErrorAction SilentlyContinue)) {
                New-NetFirewallRule -Name $name -DisplayName "PASeasyInstall WinRM $port (isolated lab)" -Direction Inbound -Action Allow -Protocol TCP -LocalPort $port -Profile Any | Out-Null
                $actions += "Restored inbound management TCP $port"
            }
        }
    }
    if (-not (Get-PSSessionConfiguration -Name Microsoft.PowerShell -ErrorAction SilentlyContinue)) { throw 'Standard PowerShell endpoint missing; repair WinRM from VM console' }
    Write-Output ('Management recovery completed: ' + ($actions -join '; '))
} finally {
    Add-Content -LiteralPath 'C:\Cyberark\Automation\management-recovery.log' -Value ((Get-Date).ToUniversalTime().ToString('o') + ' ' + ($actions -join '; '))
}
