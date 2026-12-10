# Get-PASStageCatalog must list the steps a run really executes: the step ids written by the workflow
# generator (Private\Config\Planning.ps1) for PVWA, CPM, PSM, PSMP and AD, and the Vault workflow files.
BeforeDiscovery {
    $componentTypes = @(@{ Type = 'PVWA' }, @{ Type = 'CPM' }, @{ Type = 'PSM' }, @{ Type = 'PSMP' }, @{ Type = 'AD' })
}
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-PASTestModule
    function Get-GeneratedStepIds([string]$Type) {
        # Writes the workflow of one component into TestDrive and returns its step ids, in order.
        $runDirectory = Join-Path $TestDrive ('run-' + [guid]::NewGuid().ToString('N'))
        $path = InModuleScope PASeasyInstall -Parameters @{ Type = $Type; RunDirectory = $runDirectory } {
            param($Type, $RunDirectory)
            $component = @{
                id = 'fixture'
                type = $Type
                host = 'host01'
                media = 'C:\media\installer.zip'
                options = @{}
            }
            $configuration = @{ activeDirectory = @{ mode = 'None'; join = @() } }
            New-PASComponentWorkflow -Component $component -Configuration $configuration -RunDirectory $RunDirectory
        }
        $workflow = Import-PowerShellDataFile -Path $path
        return @($workflow.Steps | ForEach-Object { [string]$_.Id })
    }
}

Describe 'Stage catalog of <Type>' -ForEach $componentTypes {
    It 'equals the step ids of the generated workflow' {
        $generated = @(Get-GeneratedStepIds $Type)
        # The catalog leaves out the run-dependent PSM continuations: <stage>-pass2, <stage>-reboot, ...
        $expected = @($generated | Where-Object { $_ -notmatch '-pass\d+(-reboot)?$' -and ($Type -ne 'PSM' -or $_ -notmatch '-reboot$') })
        $catalog = @(Get-PASStageCatalog -Component $Type | Sort-Object Order | ForEach-Object { $_.Stage })
        ($catalog -join ',') | Should -Be ($expected -join ',')
    }
    It 'numbers the stages from 1 without gaps' {
        $orders = @(Get-PASStageCatalog -Component $Type | ForEach-Object { $_.Order })
        ($orders -join ',') | Should -Be ((1..$orders.Count) -join ',')
        @(Get-PASStageCatalog -Component $Type | Where-Object { $_.Component -ne $Type }).Count | Should -Be 0
    }
}

Describe 'Stage catalog of the Vault' {
    # 3.0: a run never executes the custom management endpoint or the hardened-service step, and runs the
    # vendor hardening steps only with -Hardening (Private\Engine\Manifest.ps1). The catalog lists the same.
    It 'lists the step ids of the Primary Vault workflow file that a run executes' {
        $workflow = Import-PowerShellDataFile -Path (Get-PASTestModulePath 'Recipes/Vault/Workflows/VaultPrimaryOnly.psd1')
        $all = @($workflow.Steps | ForEach-Object { [string]$_.Id } | Where-Object { $_ -notin @('management-endpoint', 'hardening-services') })
        $functional = @($all | Where-Object { $_ -notmatch '^(harden$|harden-|hardening-)' })
        (@(Get-PASStageCatalog -Component Vault | ForEach-Object { $_.Stage }) -join ',') | Should -Be ($functional -join ',')
        (@(Get-PASStageCatalog -Component Vault -Hardening | ForEach-Object { $_.Stage }) -join ',') | Should -Be ($all -join ',')
        $functional | Should -Not -Contain 'harden-primary'
        $all | Should -Contain 'harden-primary'
    }
    It 'lists both DR phases in order' {
        $expected = @()
        foreach ($file in 'VaultDR-Phase1.psd1', 'VaultDR-Phase2.psd1') {
            $workflow = Import-PowerShellDataFile -Path (Get-PASTestModulePath ('Recipes/Vault/Workflows/' + $file))
            $expected += @($workflow.Steps | ForEach-Object { [string]$_.Id } | Where-Object { $_ -notin @('management-endpoint', 'hardening-services') -and $_ -notmatch '^(harden$|harden-|hardening-)' })
        }
        (@(Get-PASStageCatalog -Component DR | ForEach-Object { $_.Stage }) -join ',') | Should -Be ($expected -join ',')
    }
    It 'releases the DR key relay only after the Primary Vault installer in <_>' -ForEach @('VaultPrimary.psd1', 'VaultPrimary-Phase1.psd1', 'VaultPrimaryOnly.psd1') {
        # Lab run 75a5: the DR lane copied the keys from the Primary while its Vault installer ran, and the
        # installer had WinRM briefly unavailable, so the relay failed. The keys are relayed after the installer.
        $steps = @((Import-PowerShellDataFile -Path (Get-PASTestModulePath ('Recipes/Vault/Workflows/' + $_))).Steps)
        $ids = @($steps | ForEach-Object { [string]$_.Id })
        $publisher = @($steps | Where-Object { @($_['Publishes']) -contains 'primary-keys' })
        $publisher.Count | Should -Be 1
        $ids.IndexOf([string]$publisher[0].Id) | Should -BeGreaterOrEqual $ids.IndexOf('install-server')
    }
    It 'lists the PTA stages with the restart after the vendor installer' {
        $stages = @(Get-PASStageCatalog -Component PTA | ForEach-Object { $_.Stage })
        ($stages -join ',') | Should -Be 'media-upload,preflight,extract,prerequisites,install,register,verify'
    }
}

Describe 'Steps that announce a registration to the other servers of a parallel run' {
    It 'are real steps of the generated workflow of <Type>' -ForEach @(@{ Type = 'PVWA' }, @{ Type = 'CPM' }, @{ Type = 'PSM' }, @{ Type = 'PSMP' }) {
        $generated = @(Get-GeneratedStepIds $Type)
        $gate = InModuleScope PASeasyInstall -Parameters @{ Type = $Type } {
            param($Type)
            $config = @{ components = @(@{ id = 'fixture'; type = $Type; host = 'host01'; options = @{} }); activeDirectory = @{ mode = 'None'; join = @() } }
            Get-PASLaneComponentGate -Config $config -Component $config.components[0]
        }
        foreach ($step in @($gate.StepSignals.Keys)) { $generated | Should -Contain $step }
    }
    It 'come after the last PSM step that signs in to the Vault (PTA must not take the Vault between the passes)' {
        $runDirectory = Join-Path $TestDrive ('run-' + [guid]::NewGuid().ToString('N'))
        $path = InModuleScope PASeasyInstall -Parameters @{ RunDirectory = $runDirectory } {
            param($RunDirectory)
            $component = @{ id = 'fixture'; type = 'PSM'; host = 'host01'; media = 'C:\media\installer.zip'; options = @{} }
            New-PASComponentWorkflow -Component $component -Configuration @{ activeDirectory = @{ mode = 'None'; join = @() } } -RunDirectory $RunDirectory
        }
        $steps = @((Import-PowerShellDataFile -Path $path).Steps)
        $lastVault = -1
        for ($i = 0; $i -lt $steps.Count; $i++) { if ($steps[$i].RequiresVaultSession) { $lastVault = $i } }
        $lastVault | Should -BeGreaterThan -1
        $gate = InModuleScope PASeasyInstall {
            $config = @{ components = @(@{ id = 'fixture'; type = 'PSM'; host = 'host01'; options = @{} }); activeDirectory = @{ mode = 'None'; join = @() } }
            Get-PASLaneComponentGate -Config $config -Component $config.components[0]
        }
        $signalled = @($gate.StepSignals.Keys)[0]
        [string]$steps[$lastVault].Id | Should -Be $signalled
    }
}
