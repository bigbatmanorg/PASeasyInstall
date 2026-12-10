# Verify-Hardening.ps1 (3.0): the vendor hardening is optional. When it ran, the check accepts only the vendor's
# own completion record; the functional health of the Vault is checked by verify-primary, not here. The former
# firewall/RDP/endpoint measurements belonged to the removed custom management policy (Docs/ARCHITECTURE-3.0.md).
BeforeAll {
    $path = Join-Path (Split-Path -Parent $PSScriptRoot) 'PASeasyInstall/Recipes/Vault/Tasks/Verify/Verify-Hardening.ps1'
    $script:VerifyHardening = [scriptblock]::Create((Get-Content -LiteralPath $path -Raw))
    function New-Settings([string]$Root, [bool]$Skip) {
        @{ AutomationRoot = $Root; Hardening = @{ Skip = $Skip } }
    }
}
Describe 'Verify-Hardening of the Vault' {
    It 'passes without measuring anything when hardening was not requested' {
        $result = & $script:VerifyHardening -Settings (New-Settings (Join-Path $TestDrive 'none') $true)
        $result.Passed | Should -BeTrue
        $result.Message | Should -Match 'not requested'
    }
    It 'passes only when the vendor log records a completed hardening' {
        $root = Join-Path $TestDrive 'done'
        New-Item -ItemType Directory -Path $root | Out-Null
        Set-Content -LiteralPath (Join-Path $root 'hardening.log') -Value 'Windows Firewall successfully hardened.', 'Hardening process was completed successfully!'
        (& $script:VerifyHardening -Settings (New-Settings $root $false)).Passed | Should -BeTrue
    }
    It 'fails when the vendor log is missing' {
        (& $script:VerifyHardening -Settings (New-Settings (Join-Path $TestDrive 'missing') $false)).Passed | Should -BeFalse
    }
    It 'fails when the vendor log reports a failed module, even with the completion line' {
        $root = Join-Path $TestDrive 'failed'
        New-Item -ItemType Directory -Path $root | Out-Null
        Set-Content -LiteralPath (Join-Path $root 'hardening.log') -Value 'Windows Registry hardening failed', 'Hardening process was completed successfully!'
        (& $script:VerifyHardening -Settings (New-Settings $root $false)).Passed | Should -BeFalse
    }
}
