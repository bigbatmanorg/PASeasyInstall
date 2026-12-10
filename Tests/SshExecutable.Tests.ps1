BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-PASTestModule
}
Describe 'Choosing the ssh executable' {
    It 'starts the first ssh on PATH when several are installed' {
        # Lab 2026-12-10: Git for Windows and Windows OpenSSH both on PATH made Stop-PASRun -ReleaseLocksAfterReset
        # fail with "The system cannot find the file specified" (two paths joined as one file name).
        InModuleScope PASeasyInstall {
            Mock Get-Command {
                @([pscustomobject]@{ Source = 'C:\first\ssh.exe' }, [pscustomobject]@{ Source = 'C:\second\ssh.exe' })
            } -ParameterFilter { $Name -in @('ssh', 'scp') }
            Get-PASSshExecutable | Should -Be 'C:\first\ssh.exe'
            Get-PASSshExecutable scp | Should -Be 'C:\first\ssh.exe'
        }
    }
    It 'says that ssh is missing when none is installed' {
        InModuleScope PASeasyInstall {
            Mock Get-Command { $null } -ParameterFilter { $Name -in @('ssh', 'scp') }
            { Get-PASSshExecutable } | Should -Throw '*OpenSSH client*'
        }
    }
}
