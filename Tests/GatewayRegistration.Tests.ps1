# Register-Gateway.ps1 runs on the first PVWA server. Here it runs on this computer with a pretended Vault:
# the PACLI functions, icacls and the IIS commands are replaced, the XML work and the script's own order are real.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $script:recipe = Get-PASTestModulePath 'Recipes/Html5Gateway/Register-Gateway.ps1'
    $script:verify = Get-PASTestModulePath 'Recipes/Html5Gateway/Register-Verify.ps1'

    function Invoke-TestRegistration {
        # Runs the recipe once. $State: Vault (the stored XML text), Restarts (count), FailRestart (bool).
        param([hashtable]$State, [string]$Work, [string]$Address = 'gw01.pam.lab')
        $settings = @{ GatewayId = 'gw01'; GatewayAddress = $Address; GatewayPort = 443; WorkRoot = $Work
            VaultAddress = '192.0.2.11'; PacliArchive = '' }
        & {
            function icacls.exe { $global:LASTEXITCODE = 0 }
            function Open-PAPacliVaultSession { return @{ Id = 2000001 } }
            function Open-PAPacliSafe { }
            function Close-PAPacliSafe { }
            function Close-PAPacliVaultSession { }
            function Test-PAPacliCleanAcknowledgement { return $true }
            function Invoke-PAPacliProcess {
                param($Pacli, $Operation, $SessionId, $Arguments, $TimeoutSeconds)
                $folder = (@($Arguments) -like 'LOCALFOLDER=*')[0].Substring('LOCALFOLDER='.Length)
                $path = Join-Path $folder 'PVConfiguration.xml'
                if ($Operation -eq 'RETRIEVEFILE') {
                    [IO.File]::WriteAllText($path, $State.Vault)
                } elseif ($Operation -eq 'STOREFILE') {
                    $State.Vault = [IO.File]::ReadAllText($path)
                }
                return @{ ExitCode = 0 }
            }
            function Import-Module { }
            function Restart-WebAppPool {
                if ($State.FailRestart) {
                    throw 'The application pool did not restart'
                }
                $State.Restarts++
            }
            & $script:recipe -Stage Register -Settings $settings -VaultPassword 'not-a-real-password'
        }
    }

    function New-TestWorkFolder {
        # WorkRoot must be a path without spaces; Pacli.exe only has to exist.
        $work = Join-Path $TestDrive ('gw-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path (Join-Path $work 'PACLI') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $work 'PACLI\Pacli.exe') -Value 'stub'
        return $work
    }

    $script:plainConfiguration = '<PasswordVaultConfiguration><PSMConfiguration><PSMServers>' +
        '<PSMServer ID="PSMServer"><ConnectionDetails><TSGateway Enable="No" /></ConnectionDetails></PSMServer>' +
        '</PSMServers></PSMConfiguration></PasswordVaultConfiguration>'
}

Describe 'HTML5 Gateway registration on the PVWA server' {
    It 'stores the gateway, restarts the PVWA application pool and writes its record' {
        $work = New-TestWorkFolder
        $state = @{ Vault = $script:plainConfiguration; Restarts = 0; FailRestart = $false }
        $result = Invoke-TestRegistration -State $state -Work $work
        $result.Changed | Should -BeTrue
        $state.Restarts | Should -Be 1
        $state.Vault | Should -Match '<PSMGatewayServer ID="gw01">'
        $state.Vault | Should -Match '<PSMGateway ID="gw01" Enable="Yes"'
        $check = & $script:verify -Stage Verify -Settings @{ WorkRoot = $work; GatewayId = 'gw01'; GatewayAddress = 'gw01.pam.lab'; GatewayPort = 443 }
        $check.Passed | Should -BeTrue
    }

    It 'restarts the application pool on the next run when the restart failed after the change was stored' {
        $work = New-TestWorkFolder
        $state = @{ Vault = $script:plainConfiguration; Restarts = 0; FailRestart = $true }
        { Invoke-TestRegistration -State $state -Work $work } | Should -Throw '*did not restart*'
        # The change is in the Vault, so the next run finds nothing to change.
        $state.Vault | Should -Match '<PSMGatewayServer ID="gw01">'
        Test-Path -LiteralPath (Join-Path $work 'registered-gw01.json') | Should -BeFalse

        $state.FailRestart = $false
        $result = Invoke-TestRegistration -State $state -Work $work
        $result.Changed | Should -BeFalse
        $state.Restarts | Should -Be 1
        Test-Path -LiteralPath (Join-Path $work 'registered-gw01.json') | Should -BeTrue
    }

    It 'does not trust the record of an earlier registration after a new change' {
        $work = New-TestWorkFolder
        $state = @{ Vault = $script:plainConfiguration; Restarts = 0; FailRestart = $false }
        $null = Invoke-TestRegistration -State $state -Work $work
        # The gateway moves to another address; this time the restart fails.
        $state.FailRestart = $true
        { Invoke-TestRegistration -State $state -Work $work -Address 'gw02.pam.lab' } | Should -Throw '*did not restart*'
        Test-Path -LiteralPath (Join-Path $work 'registered-gw01.json') | Should -BeFalse

        $state.FailRestart = $false
        $null = Invoke-TestRegistration -State $state -Work $work -Address 'gw02.pam.lab'
        $state.Restarts | Should -Be 2
    }

    It 'does not restart the application pool again when nothing changed and nothing is owed' {
        $work = New-TestWorkFolder
        $state = @{ Vault = $script:plainConfiguration; Restarts = 0; FailRestart = $false }
        $null = Invoke-TestRegistration -State $state -Work $work
        $null = Invoke-TestRegistration -State $state -Work $work
        $state.Restarts | Should -Be 1
    }
}
