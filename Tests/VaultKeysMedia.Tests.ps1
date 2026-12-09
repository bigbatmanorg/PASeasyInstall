# A new Vault is installed with the operator's own keys, taken only from the keys folder they choose.
# PASeasyInstall does not generate keys: no PA Key Gen package is wanted, listed, selected or uploaded.
BeforeAll {
    $env:PAS_EASY_DATA_ROOT = Join-Path $TestDrive 'data'
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-PASTestModule
    . (Get-PASTestPrivateProxy)
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
    function New-TestZip([string]$Path, [string[]]$Entries) {
        $dir = [IO.Path]::GetDirectoryName($Path)
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory $dir -Force | Out-Null }
        $fs = [IO.File]::Open($Path, [IO.FileMode]::Create)
        $zip = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($e in $Entries) {
                $w = New-Object IO.StreamWriter($zip.CreateEntry($e).Open())
                $w.Write('synthetic ' + $e)
                $w.Dispose()
            }
        } finally {
            $zip.Dispose()
            $fs.Dispose()
        }
    }
    function New-TestFiles([string]$Folder, [string[]]$Names) {
        New-Item -ItemType Directory $Folder -Force | Out-Null
        foreach ($name in $Names) { [IO.File]::WriteAllText((Join-Path $Folder $name), 'synthetic ' + $name) }
    }
}

Describe 'Vault key files in the media requirements' {
    It 'always needs the four key files and never a key generator' {
        $keys = @(Get-PASMediaRequirements -Mode Primary | ForEach-Object Key)
        $keys | Should -Contain 'OperatorServerKey'
        $keys | Should -Contain 'OperatorRecPubKey'
        $keys | Should -Contain 'OperatorRndBase'
        $keys | Should -Contain 'MasterRecPrvKey'
        $keys | Should -Not -Contain 'PAKeyGenZip'
    }
    It 'never takes key files from a scan of the media folder' {
        $media = Join-Path $TestDrive 'media-loose-keys'
        New-TestZip (Join-Path $media 'Server-Rls-v15.0.zip') @('setup.exe')
        New-TestFiles $media @('server.key', 'recpub.key', 'rndbase.dat', 'recprv.key')
        $rows = @(Find-PASMedia -Path $media -Mode Primary | Where-Object { $_.Key -in @('OperatorServerKey', 'OperatorRecPubKey', 'OperatorRndBase', 'MasterRecPrvKey') })
        $rows.Count | Should -Be 4
        @($rows | Where-Object Status -ne 'Missing').Count | Should -Be 0
    }
    It 'takes the four key files from the keys folder of the profile' {
        $media = Join-Path $TestDrive 'media-profile'
        New-TestZip (Join-Path $media 'Server-Rls-v15.0.zip') @('setup.exe')
        $keys = Join-Path $TestDrive 'profile-keys'
        New-TestFiles (Join-Path $keys 'operator') @('server.key', 'recpub.key', 'rndbase.dat')
        New-TestFiles (Join-Path $keys 'master') @('recprv.key')
        $profile = New-PASProfile -Mode Primary -PrimaryIP 192.0.2.11 -ControllerIP 192.0.2.10 -MediaPath $media -KeysFolder $keys
        $profile = Resolve-PASMediaProfile -Profile $profile 3>$null
        $rows = @(Find-PASMedia -Path $profile.MediaPath -Mode Primary -Overrides $profile.MediaOverrides | Where-Object { $_.Key -in @('OperatorServerKey', 'MasterRecPrvKey') })
        @($rows | Where-Object Status -eq 'Ready').Count | Should -Be 2
        @($rows | Where-Object Key -eq 'MasterRecPrvKey')[0].Path | Should -Be (Join-Path $keys 'master\recprv.key')
    }
}

Describe 'PA Key Gen packages in the media inventory' {
    It 'ignores a PA Key Gen ZIP and a PAKeyGen.exe' {
        $media = Join-Path $TestDrive 'inventory'
        New-TestFiles (Join-Path $media 'PAKeyGen-unpacked') @('PAKeyGen.exe', 'libssl-3-x64.dll')
        New-TestZip (Join-Path $media 'PA Key Gen-Rls-v15.2.zip') @('PAKeyGen.exe')
        New-TestZip (Join-Path $media 'bundle.zip') @('Vault/PA Key Gen-Rls-v15.0.zip', 'Vault/Server-Rls-v15.0.zip')
        $items = @(Get-PASMediaInventory -Path $media)
        @($items | Where-Object Component -eq 'KeyGen').Count | Should -Be 0
        @($items | Where-Object Component -eq 'Unknown' | Where-Object Name -match '(?i)key ?gen').Count | Should -Be 0
        @($items | Where-Object Component -eq 'Vault').Count | Should -Be 1
        (Get-PASMediaSelection -Inventory $items).ContainsKey('KeyGen') | Should -BeFalse
    }
}

Describe 'Operator keys folder' {
    It 'reads a folder that holds the four files' {
        $folder = Join-Path $TestDrive 'keys-flat'
        New-TestFiles $folder @('server.key', 'recpub.key', 'rndbase.dat', 'recprv.key')
        $found = Get-PASOperatorKeyFiles -Folder $folder
        @($found.Keys) | Should -Be @('OperatorServerKey', 'OperatorRecPubKey', 'OperatorRndBase', 'MasterRecPrvKey')
    }
    It 'reads the operator and master folders of CyberArk''s key layout' {
        $folder = Join-Path $TestDrive 'keys-tree'
        New-TestFiles (Join-Path $folder 'operator') @('server.key', 'recpub.key', 'rndbase.dat')
        New-TestFiles (Join-Path $folder 'master') @('server.key', 'recpub.key', 'rndbase.dat', 'recprv.key')
        $found = Get-PASOperatorKeyFiles -Folder $folder
        $found.OperatorServerKey | Should -Be (Join-Path $folder 'operator\server.key')
        $found.MasterRecPrvKey | Should -Be (Join-Path $folder 'master\recprv.key')
        # The operator folder itself finds recprv.key in its sibling master folder.
        (Get-PASOperatorKeyFiles -Folder (Join-Path $folder 'operator')).MasterRecPrvKey | Should -Be (Join-Path $folder 'master\recprv.key')
    }
    It 'returns only what exists, so the caller can name what is missing' {
        $folder = Join-Path $TestDrive 'keys-partial'
        New-TestFiles $folder @('server.key', 'recpub.key')
        @((Get-PASOperatorKeyFiles -Folder $folder).Keys) | Should -Be @('OperatorServerKey', 'OperatorRecPubKey')
    }
}

Describe 'Composed configuration and the keys folder' {
    BeforeAll {
        $script:media = Join-Path $TestDrive 'compose'
        New-TestZip (Join-Path $script:media 'Server-Rls-v15.0.zip') @('setup.exe')
        New-TestZip (Join-Path $script:media 'PACLI-Rls-v15.0.zip') @('pacli.exe')
        New-TestZip (Join-Path $script:media 'PA Key Gen-Rls-v15.0.zip') @('PAKeyGen.exe', 'libssl-3-x64.dll')
        [IO.File]::WriteAllText((Join-Path $script:media 'license.xml'), '<license/>')
        [IO.File]::WriteAllText((Join-Path $script:media 'VC_redist.x86.exe'), 'x86')
        [IO.File]::WriteAllText((Join-Path $script:media 'VC_redist.x64.exe'), 'x64')
        $script:keys = Join-Path $TestDrive 'compose-keys'
        New-TestFiles $script:keys @('server.key', 'recpub.key', 'rndbase.dat', 'recprv.key')
        function New-Composed([string]$KeysFolder = '', [string]$VaultMode = 'Primary') {
            $sel = Get-PASMediaSelection -Inventory @(Get-PASMediaInventory -Path $script:media)
            $arguments = @{
                Environment = 'KG'
                VaultMode = $VaultMode
                Instances = @(@{ Type = 'PVWA'; Name = 'PVWA01'; Address = '192.0.2.21' })
                ControllerAddress = '192.0.2.10'
                Media = $sel
                ExecutionMode = 'Sequential'
                SecurityProfile = 'Lab'
                KeysFolder = $KeysFolder
            }
            if ($VaultMode -eq 'Existing') {
                $arguments.ExistingVaultAddress = '192.0.2.11'
            } else {
                $arguments.PrimaryAddress = '192.0.2.11'
            }
            New-PASDeploymentConfiguration @arguments 3>$null
        }
    }
    It 'records the keys folder and uploads no key generator' {
        $c = New-Composed -KeysFolder $script:keys
        $c.vault.keysFolder | Should -Be ([IO.Path]::GetFullPath($script:keys))
        $c.vault.Contains('keySource') | Should -BeFalse
        $c.media.Contains('PAKeyGenZip') | Should -BeFalse
        @((Test-PASConfiguration -Configuration $c).Issues | Where-Object { $_ -match '(?i)key' }) | Should -BeNullOrEmpty
    }
    It 'refuses a new Vault without a keys folder and says what to give' {
        $c = New-Composed
        $result = Test-PASConfiguration -Configuration $c
        $result.Valid | Should -BeFalse
        @($result.Issues | Where-Object { $_ -match 'A new Vault needs your Vault keys' }).Count | Should -Be 1
    }
    It 'refuses a keys folder that does not exist' {
        $c = New-Composed -KeysFolder $script:keys
        $c.vault.keysFolder = Join-Path $TestDrive 'no-such-keys'
        @((Test-PASConfiguration -Configuration $c).Issues | Where-Object { $_ -match 'Keys folder not found' }).Count | Should -Be 1
    }
    It 'refuses a saved lab file that asks for generated keys' {
        $c = New-Composed -KeysFolder $script:keys
        $c.vault.keySource = 'Generate'
        @((Test-PASConfiguration -Configuration $c).Issues | Where-Object { $_ -match "keySource 'Generate' is no longer supported" }).Count | Should -Be 1
    }
    It 'still reads a saved lab file with keySource Operator' {
        $c = New-Composed -KeysFolder $script:keys
        $c.vault.keySource = 'Operator'
        @((Test-PASConfiguration -Configuration $c).Issues | Where-Object { $_ -match '(?i)key' }) | Should -BeNullOrEmpty
    }
    It 'needs no keys for an existing Vault' {
        $c = New-Composed -VaultMode Existing
        @((Test-PASConfiguration -Configuration $c).Issues | Where-Object { $_ -match '(?i)key' }) | Should -BeNullOrEmpty
    }
}
