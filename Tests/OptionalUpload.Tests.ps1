# An upload marked Optional is skipped (and journalled) when the configuration chose no file for it, for example
# the PAKeyGen package when the operator brings their own Vault keys. A chosen file is uploaded as before.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-PASTestModule
    . (Get-PASTestPrivateProxy)
}
Describe 'Optional uploads' {
    BeforeEach {
        $base = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item $base -ItemType Directory | Out-Null
        [IO.File]::WriteAllText((Join-Path $base 'task.ps1'), 'param($Stage) [pscustomobject]@{Changed=$true;Message="synthetic action"}')
        [IO.File]::WriteAllText((Join-Path $base 'verify.ps1'), 'param($Stage) [pscustomobject]@{Passed=$true;Message="synthetic check"}')
        $wf = Join-Path $base 'workflow.psd1'
        $inv = Join-Path $base 'inventory.psd1'
        $state = Join-Path $base 'state'
        $write = {
            param($wf, $inv, $source, [bool]$optional, $destination)
            $upload = @{Id = 'upload-keygen'; Kind = 'Transfer'; Source = @{ConfigRef = 'Values.Media.PAKeyGenZip' }; Destination = $destination }
            if ($optional) { $upload.Optional = $true }
            [IO.File]::WriteAllText($wf, (ConvertTo-PASLiteral @{SchemaVersion = 1
                        Name = 'Optional upload fixture'
                        Target = 'fixture'
                        Steps = @(
                            $upload
                            @{Id = 'install'; Script = 'task.ps1'; Verify = 'verify.ps1'; Inputs = @{Stage = 'Install' } }
                        )
                    }))
            [IO.File]::WriteAllText($inv, (ConvertTo-PASLiteral @{
                        SchemaVersion = 1
                        Targets = @{fixture = @{
                                Protocol = 'Local'
                                Runtime = 'PowerShell'
                            }
                        }
                        Values = @{Media = @{PAKeyGenZip = $source } }
                    }))
        }
        $script:WriteFixture = { param($source, $optional) & (Get-Module PASeasyInstall) $write $wf $inv $source $optional (Join-Path $base 'dest.zip') }
        $script:RunFixture = { & (Get-Module PASeasyInstall) { param($w, $i, $s) Invoke-PASWorkflow $w $i -StateRoot $s -RunId optional001 -Quiet } $wf $inv $state }
        Mock Invoke-PASRemoteLock -ModuleName PASeasyInstall { $false }
        Mock Clear-PASConnections -ModuleName PASeasyInstall {}
        Mock Clear-PASRecoveryTasks -ModuleName PASeasyInstall {}
        Mock Invoke-PASAdapterScript -ModuleName PASeasyInstall { @{
                Ok = $true
                Terminal = @{
                    Changed = $true
                    Message = 'Synthetic install completed'
                    Data = @{}
                }
                Output = ''
            } }
        Mock Get-PASCheck -ModuleName PASeasyInstall { [pscustomobject]@{ Passed = $true; Message = 'Synthetic check'; Evidence = @() } }
    }
    It 'skips an optional upload with no file chosen, journals why, and runs the next step' {
        & $script:WriteFixture '' $true
        $result = & $script:RunFixture
        $result.Status | Should -BeExactly Succeeded
        $journal = Get-Content (Join-Path $state 'optional001/fixture/state.json') -Raw | ConvertFrom-Json
        $journal.steps.'upload-keygen'.status | Should -BeExactly Skipped
        $journal.steps.install.status | Should -BeExactly Succeeded
        $events = Get-ChildItem (Join-Path $state 'optional001') -Recurse -File | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw }
        ($events -join "`n") | Should -Match 'optional upload not used by this configuration'
        Test-Path (Join-Path $base 'dest.zip') | Should -BeFalse
    }
    It 'uploads a chosen file even when the step is optional (a missing file fails the step)' {
        & $script:WriteFixture (Join-Path $base 'not-there.zip') $true
        { & $script:RunFixture } | Should -Throw '*Source missing*'
    }
    It 'never skips a required upload whose source is empty' {
        & $script:WriteFixture '' $false
        { & $script:RunFixture } | Should -Throw '*upload-keygen*Source missing*'
        Should -Invoke Invoke-PASAdapterScript -ModuleName PASeasyInstall -Times 0
    }
    It 'refuses Optional on a step that is not an upload' {
        & $script:WriteFixture '' $true
        & (Get-Module PASeasyInstall) {
            param($path)
            $data = Import-PowerShellDataFile $path
            $data.Steps[1].Optional = $true
            [IO.File]::WriteAllText($path, (ConvertTo-PASLiteral $data))
        } $wf
        { & (Get-Module PASeasyInstall) { param($w, $i) Get-PASWorkflowPlan $w $i } $wf $inv } | Should -Throw '*Optional is a Boolean for upload transfers only*'
    }
}
