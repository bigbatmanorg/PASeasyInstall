param([Parameter(Mandatory = $true)][hashtable]$Settings, [ValidateSet('Primary', 'DR')][string]$Role = 'Primary')
# PAEASY_INCLUDE_VAULT_WORKSPACE
$ErrorActionPreference = 'Stop'
$paths = @(Get-PASeasyVaultWorkspacePaths $Settings)
$changed = @($paths | Where-Object { -not(Test-Path -LiteralPath $_) }).Count -gt 0
Protect-PASeasyVaultWorkspace $Settings
# Capture the existing authenticated management listener. No source-IP policy.
$listeners = @(Get-WSManInstance -ResourceURI winrm/config/Listener -Enumerate | ForEach-Object {
    @{ Address = [string]$_.Address; Transport = [string]$_.Transport; Port = [int]$_.Port; Hostname = [string]$_.Hostname; CertificateThumbprint = [string]$_.CertificateThumbprint }
})
if (-not $listeners.Count) { throw 'No existing WinRM listener was found; configure standard WinRM first.' }
$policy = @{ schemaVersion = 2; Role = $Role; Listeners = $listeners }
$file = Join-Path $Settings.AutomationRoot 'management-policy.json'
Write-PASeasyVaultOwnedFile $file ([Text.Encoding]::UTF8.GetBytes(($policy | ConvertTo-Json -Depth 6)))
[pscustomobject]@{ Changed = $changed; Message = 'Workspace prepared; existing WinRM listener configuration recorded for recovery' }
