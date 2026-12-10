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
    It 'propagates explicit vendor hardening' {
        $normalized = & (Get-Module PASeasyInstall) {
            Read-PASConfiguration -Configuration @{schemaVersion=2; execution=@{hardening=$true}}
        }
        $normalized.security.overrides['Vault.ApplyHardening'] | Should -BeTrue
        $normalized.security.overrides['PSM.ApplyHardening'] | Should -BeTrue
    }
}
