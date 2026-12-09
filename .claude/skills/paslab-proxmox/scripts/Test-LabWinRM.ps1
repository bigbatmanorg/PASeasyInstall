param(
    [Parameter(Mandatory)][string[]]$Address,
    [int]$TimeoutSeconds = 600
)
# Signs in over WinRM HTTPS (5986) as .\Administrator with labPassword from the repository's .env and prints
# host facts. Prints "<address> OK ..." or "<address> FAILED <reason>" per address; exits 1 if any failed.
$ErrorActionPreference = 'Stop'
# powershell.exe -File passes "a,b" as one string: split it into addresses.
$Address = @($Address | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$envFile = Join-Path $PSScriptRoot '..\..\..\..\.env'
$line = Get-Content -LiteralPath $envFile | Where-Object { $_ -like 'labPassword=*' } | Select-Object -First 1
if (-not $line) {
    throw "labPassword is not set in $envFile. Add a line labPassword=<lab password>."
}
$secure = ConvertTo-SecureString ($line.Substring('labPassword='.Length)) -AsPlainText -Force
Remove-Variable line
$cred = New-Object System.Management.Automation.PSCredential ('.\Administrator', $secure)
$opt = New-PSSessionOption -SkipCACheck -SkipCNCheck -SkipRevocationCheck -OpenTimeout 15000
$failed = 0
foreach ($a in $Address) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $done = $false
    $lastError = ''
    while (-not $done -and (Get-Date) -lt $deadline) {
        try {
            $r = Invoke-Command -ComputerName $a -UseSSL -Port 5986 -Credential $cred -SessionOption $opt -ErrorAction Stop -ScriptBlock {
                $ip = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -ne '127.0.0.1' }).IPAddress -join ','
                $dhcp = (Get-NetIPInterface -AddressFamily IPv4 | Where-Object { $_.ConnectionState -eq 'Connected' -and $_.InterfaceAlias -notlike 'Loopback*' }).Dhcp -join ','
                $domain = (Get-CimInstance Win32_ComputerSystem).PartOfDomain
                $rdp = (Get-ItemProperty 'HKLM:\System\CurrentControlSet\Control\Terminal Server').fDenyTSConnections -eq 0
                $pending = Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
                $free = [math]::Round((Get-PSDrive C).Free / 1GB)
                "$env:COMPUTERNAME ip=$ip dhcp=$dhcp ps=$($PSVersionTable.PSVersion) domain=$domain rdp=$rdp pendingReboot=$pending freeGB=$free"
            }
            Write-Output "$a OK  $r"
            $done = $true
        }
        catch {
            $lastError = $_.Exception.Message
            Start-Sleep -Seconds 10
        }
    }
    if (-not $done) {
        Write-Output "$a FAILED  $lastError"
        $failed++
    }
}
if ($failed -gt 0) {
    exit 1
}
