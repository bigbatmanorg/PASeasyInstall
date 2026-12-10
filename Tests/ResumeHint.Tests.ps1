BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-PASTestModule
}
Describe 'The resume hint after a run stopped' {
    It 'names a failed step, to be run again once its cause is corrected' {
        $run = [pscustomobject]@{ RunId = 'a' * 32; Events = @(
                [pscustomobject]@{ Component = 'labgw01'; Stage = 'prerequisites'; Status = 'Failed' }) }
        $hint = InModuleScope PASeasyInstall -Parameters @{ Run = $run } { param($Run) Get-PASResumeHint -Run $Run }
        $hint | Should -Match ('Resume-PASRun -RunId ' + ('a' * 32) + ' -RetryStep labgw01:prerequisites$')
    }
    It 'does not tell the operator to run a step of unknown outcome again' {
        # Lab run 5a508807: lost connectivity made install Unknown after the installer had succeeded.
        $run = [pscustomobject]@{ RunId = 'b' * 32; Events = @(
                [pscustomobject]@{ Component = 'labgw01'; Stage = 'install'; Status = 'Unknown' }) }
        $hint = InModuleScope PASeasyInstall -Parameters @{ Run = $run } { param($Run) Get-PASResumeHint -Run $Run }
        $hint | Should -Match ('Continue with: Resume-PASRun -RunId ' + ('b' * 32) + ' \(')
        $hint | Should -Match 'only after you checked the server'
    }
    It 'gives a plain resume when no step is recorded' {
        $run = [pscustomobject]@{ RunId = 'c' * 32; Events = @() }
        $hint = InModuleScope PASeasyInstall -Parameters @{ Run = $run } { param($Run) Get-PASResumeHint -Run $Run }
        $hint | Should -Match ('continue with: Resume-PASRun -RunId ' + ('c' * 32) + '$')
    }
}
