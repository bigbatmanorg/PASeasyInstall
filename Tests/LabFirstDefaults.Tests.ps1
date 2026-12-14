BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-PASTestModule
}
Describe 'Lab-first installation defaults' {
    It 'does not list hardening or custom management endpoint stages by default' {
        $ids = @(Get-PASStageCatalog | ForEach-Object Stage)
        @($ids | Where-Object { $_ -match '^(harden$|harden-|hardening-|management-endpoint$|management$)' }).Count | Should -Be 0
    }
    It 'lists vendor hardening when explicitly selected' {
        @(Get-PASStageCatalog -Component Vault -Hardening | ForEach-Object Stage) | Should -Contain 'harden-primary'
        @(Get-PASStageCatalog -Component PVWA -Hardening | ForEach-Object Stage) | Should -Contain 'harden'
    }
    It 'normalizes an old config without mandatory workstation or hardening policy' {
        $normalized = & (Get-Module PASeasyInstall) {
            Read-PASConfiguration -Configuration @{schemaVersion=2; security=@{profile='Secure'; overrides=@{}}}
        }
        $normalized.controllerAddress | Should -Be ''
        $normalized.security.profile | Should -Be 'Lab'
        $normalized.security.overrides['Vault.ApplyHardening'] | Should -BeFalse
    }
    It 'warns that the vendor hardening of a new Vault is not supported, and only then' {
        $warningsOf = {
            param([string]$Template, [bool]$Hardening)
            & (Get-Module PASeasyInstall) {
                param($Template, $Hardening, $Path)
                $config = New-PASConfigurationTemplate -Template $Template -Path $Path -Force
                $config.execution.hardening = $Hardening
                @((Test-PASConfiguration -Configuration $config).Warnings)
            } $Template $Hardening (Join-Path $TestDrive 'hardening.json')
        }
        @(& $warningsOf 'Vault' $true) -match 'hardening of a new Vault is not supported' | Should -HaveCount 1
        @(& $warningsOf 'Vault' $false) -match 'hardening of a new Vault' | Should -HaveCount 0
        # An existing Vault is not hardened by the run: hardening the components there is supported.
        @(& $warningsOf 'ExistingVault' $true) -match 'hardening of a new Vault' | Should -HaveCount 0
    }
    It 'says that -SecurityProfile Secure is not applied' {
        $said = & (Get-Module PASeasyInstall) {
            $null = New-PASDeploymentConfiguration -Environment Legacy -VaultMode Existing -ExistingVaultAddress 192.0.2.11 `
                -Instances @() -SecurityProfile Secure -WarningVariable said -WarningAction SilentlyContinue
            $said
        }
        @($said) -match 'Secure is a legacy value and is not applied' | Should -HaveCount 1
        $quiet = & (Get-Module PASeasyInstall) {
            $null = New-PASDeploymentConfiguration -Environment Legacy -VaultMode Existing -ExistingVaultAddress 192.0.2.11 `
                -Instances @() -SecurityProfile Lab -WarningVariable said -WarningAction SilentlyContinue
            $said
        }
        @($quiet) -match 'legacy value' | Should -HaveCount 0
    }
    It 'propagates explicit vendor hardening' {
        $normalized = & (Get-Module PASeasyInstall) {
            Read-PASConfiguration -Configuration @{schemaVersion=2; execution=@{hardening=$true}}
        }
        $normalized.security.overrides['Vault.ApplyHardening'] | Should -BeTrue
        $normalized.security.overrides['PSM.ApplyHardening'] | Should -BeTrue
    }
}
