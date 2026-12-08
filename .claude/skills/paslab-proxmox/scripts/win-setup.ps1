$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$name = '__NAME__'
$ip = '__IP__'
$gw = '__GW__'
$plain = [Console]::In.ReadLine()
$secure = ConvertTo-SecureString $plain -AsPlainText -Force
Remove-Variable plain
Set-LocalUser -Name Administrator -Password $secure -PasswordNeverExpires $true
Enable-LocalUser -Name Administrator

$nic = Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -First 1
Set-NetIPInterface -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -Dhcp Disabled
Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false
Get-NetRoute -InterfaceIndex $nic.ifIndex -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Remove-NetRoute -Confirm:$false
New-NetIPAddress -InterfaceIndex $nic.ifIndex -IPAddress $ip -PrefixLength 24 -DefaultGateway $gw | Out-Null
Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $gw

Set-Service WinRM -StartupType Automatic
Get-ChildItem WSMan:\localhost\Listener | Where-Object { $_.Keys -contains 'Transport=HTTPS' } | Remove-Item -Recurse -Force
Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Subject -like 'CN=WIN-*' } | Remove-Item -Force
$cert = New-SelfSignedCertificate -DnsName $name -CertStoreLocation Cert:\LocalMachine\My -NotAfter (Get-Date).AddYears(5)
New-Item -Path WSMan:\localhost\Listener -Transport HTTPS -Address * -Hostname $name -CertificateThumbPrint $cert.Thumbprint -Force | Out-Null
if (-not (Get-NetFirewallRule -DisplayName 'WinRM HTTPS' -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -DisplayName 'WinRM HTTPS' -Direction Inbound -Protocol TCP -LocalPort 5986 -Action Allow | Out-Null
}
Set-ItemProperty 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -Value 0
Enable-NetFirewallRule -DisplayGroup 'Remote Desktop'

Rename-Computer -NewName $name -Force
Write-Output "configured $name $ip"
shutdown.exe /r /t 5 /c "PASeasyInstall lab setup" | Out-Null
