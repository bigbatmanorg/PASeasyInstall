# Uploads to a WinRM target run in their own powershell.exe. Windows PowerShell 5.1 remoting can crash the whole
# process during Copy-Item/Invoke-Command data sends (NullReferenceException in
# PrioritySendDataCollection.ReadOrRegisterCallback, PowerShell/PowerShell#16683); a lab run lost its controller
# that way. A crash must end only the upload, which is then made again; an ordinary error is reported once.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-PASTestModule
}

Describe 'Invoke-PASIsolatedUpload' {
    It 'makes the upload again when its process crashed, and returns once one succeeds' {
        InModuleScope PASeasyInstall {
            $script:exitCodes = [Collections.Queue]::new(@(-532462766, 0))
            Mock Start-PASUploadProcess { @{ ExitCode = $script:exitCodes.Dequeue(); Error = '' } }
            Invoke-PASIsolatedUpload -Target @{ ComputerName = 'vault.example.test' } -Credentials @{} -LocalPath 'C:\media\a.zip' -RemotePath 'C:\x\a.zip'
            Should -Invoke Start-PASUploadProcess -Exactly 2
        }
    }
    It 'reports an ordinary error at once, without repeating the upload' {
        InModuleScope PASeasyInstall {
            Mock Start-PASUploadProcess { @{ ExitCode = 1; Error = 'Access is denied' } }
            { Invoke-PASIsolatedUpload -Target @{ ComputerName = 'vault.example.test' } -Credentials @{} -LocalPath 'C:\media\a.zip' -RemotePath 'C:\x\a.zip' } |
                Should -Throw 'Access is denied'
            Should -Invoke Start-PASUploadProcess -Exactly 1
        }
    }
    It 'gives up after three crashes and says where to look' {
        InModuleScope PASeasyInstall {
            Mock Start-PASUploadProcess { @{ ExitCode = -532462766; Error = '' } }
            { Invoke-PASIsolatedUpload -Target @{ ComputerName = 'vault.example.test' } -Credentials @{} -LocalPath 'C:\media\a.zip' -RemotePath 'C:\x\a.zip' } |
                Should -Throw '*a.zip to vault.example.test ended its PowerShell process 3 times*Windows Error Reporting*'
            Should -Invoke Start-PASUploadProcess -Exactly 3
        }
    }
}

Describe 'Copy-PASAdapterFile on a WinRM target' {
    It 'uploads through a separate process, and downloads in this one' -Skip:($env:OS -ne 'Windows_NT') {
        InModuleScope PASeasyInstall {
            Mock Invoke-PASIsolatedUpload {}
            Mock Get-PASConnection { throw 'no session in this test' }
            $target = @{ Protocol = 'WinRM'; ComputerName = 'vault.example.test' }
            Copy-PASAdapterFile $target @{} 'C:\media\a.zip' 'C:\x\a.zip'
            Should -Invoke Invoke-PASIsolatedUpload -Exactly 1
            { Copy-PASAdapterFile $target @{} 'C:\local\b.log' 'C:\x\b.log' -Download } | Should -Throw 'no session in this test'
            Should -Invoke Invoke-PASIsolatedUpload -Exactly 1
        }
    }
}

Describe 'Start-PASUploadProcess with the real upload script' -Skip:($env:OS -ne 'Windows_NT') {
    # A Local target copies with Copy-Item, so the child process, its job file and its credential envelope are
    # real while no server is needed.
    It 'uploads in a child process and leaves no work file behind' {
        $source = Join-Path $TestDrive 'source.bin'
        [IO.File]::WriteAllBytes($source, [byte[]](1..200))
        $destination = Join-Path $TestDrive 'destination.bin'
        $before = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'pas-upload-*' -ErrorAction SilentlyContinue).Count
        $result = InModuleScope PASeasyInstall -Parameters @{ Source = $source; Destination = $destination } {
            param($Source, $Destination)
            $credential = [pscredential]::new('labadmin', (ConvertTo-SecureString 'not-a-real-password' -AsPlainText -Force))
            Start-PASUploadProcess -Target @{ Protocol = 'Local'; CredentialRef = 'vault' } -Credentials @{ vault = $credential } -LocalPath $Source -RemotePath $Destination
        }
        $result.ExitCode | Should -Be 0
        (Get-FileHash -LiteralPath $destination).Hash | Should -Be (Get-FileHash -LiteralPath $source).Hash
        @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'pas-upload-*' -ErrorAction SilentlyContinue).Count | Should -Be $before
    }
    It 'returns exit code 1 and the error when the upload fails' {
        $source = Join-Path $TestDrive 'source2.bin'
        [IO.File]::WriteAllBytes($source, [byte[]](1..10))
        $result = InModuleScope PASeasyInstall -Parameters @{ Source = $source; Destination = (Join-Path $TestDrive 'no-such-folder\x.bin') } {
            param($Source, $Destination)
            Start-PASUploadProcess -Target @{ Protocol = 'Local' } -Credentials @{} -LocalPath $Source -RemotePath $Destination
        }
        $result.ExitCode | Should -Be 1
        $result.Error | Should -Match 'no-such-folder'
    }
    It 'protects only its own work folder, never the shared temp folder' {
        # Lab run 602a3aef (3.0 preview): protecting the temp folder itself re-stamped its ACL over every entry,
        # 9 to 40 seconds per upload, and removed the inherited permissions of the user's temp folder.
        $source = Join-Path $TestDrive 'source3.bin'
        [IO.File]::WriteAllBytes($source, [byte[]](1..10))
        $result = InModuleScope PASeasyInstall -Parameters @{ Source = $source; Destination = (Join-Path $TestDrive 'destination3.bin') } {
            param($Source, $Destination)
            Mock Protect-PASDirectory {
                $script:protectedPaths += @($Path)
                New-Item -ItemType Directory -Path $Path -Force | Out-Null
            }
            $script:protectedPaths = @()
            $r = Start-PASUploadProcess -Target @{ Protocol = 'Local' } -Credentials @{} -LocalPath $Source -RemotePath $Destination
            @{ Result = $r; Protected = $script:protectedPaths }
        }
        $result.Result.ExitCode | Should -Be 0
        $temp = [IO.Path]::GetTempPath().TrimEnd('\')
        $result.Protected.Count | Should -BeGreaterThan 0
        foreach ($path in $result.Protected) {
            ([IO.Path]::GetFullPath($path).TrimEnd('\')) | Should -Not -Be $temp
            (Split-Path -Parent ([IO.Path]::GetFullPath($path).TrimEnd('\'))) | Should -Be $temp
        }
    }
}
