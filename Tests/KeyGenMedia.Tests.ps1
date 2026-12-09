# PAKeyGen is chosen and shipped as one package (its executable with its own DLLs), and a keys folder chosen
# by the operator replaces generated keys. Regression for a run that paired PAKeyGen 15.2 with the DLLs of the
# Vault Ansible Role (exit 0xC0000135) and for a recpub.key that was uploaded but never used.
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
    function Get-ZipNames([string]$Path) {
        $zip = [IO.Compression.ZipFile]::OpenRead($Path)
        try { @($zip.Entries | ForEach-Object FullName | Sort-Object) } finally { $zip.Dispose() }
    }
}

Describe 'PAKeyGen package choice' {
    It 'packs a PAKeyGen folder into one ZIP with exactly its executable, DLLs and openssl.cnf' {
        $folder = Join-Path $TestDrive 'kg-folder'
        New-TestFiles $folder @('PAKeyGen.exe', 'libcrypto-3-x64.dll', 'libssl-3-x64.dll', 'openssl.cnf', 'readme.txt')
        $zip = ConvertTo-PASKeyGenPackagePath -Path $folder
        Get-ZipNames $zip | Should -Be @('libcrypto-3-x64.dll', 'libssl-3-x64.dll', 'openssl.cnf', 'PAKeyGen.exe')
        # The same files give the same package; the .exe stands for its folder.
        ConvertTo-PASKeyGenPackagePath -Path (Join-Path $folder 'PAKeyGen.exe') | Should -Be $zip
    }
    It 'uses a PA Key Gen ZIP as it is and refuses a ZIP without PAKeyGen.exe at the top' {
        $good = Join-Path $TestDrive 'zips/PA Key Gen-Rls-v15.2.zip'
        New-TestZip $good @('PAKeyGen.exe', 'libcrypto-3-x64.dll')
        ConvertTo-PASKeyGenPackagePath -Path $good | Should -Be ([IO.Path]::GetFullPath($good))
        $bad = Join-Path $TestDrive 'zips/other.zip'
        New-TestZip $bad @('sub/PAKeyGen.exe')
        { ConvertTo-PASKeyGenPackagePath -Path $bad } | Should -Throw '*no PAKeyGen.exe at its top level*'
    }
    It 'refuses a folder without PAKeyGen.exe' {
        $folder = Join-Path $TestDrive 'kg-empty'
        New-TestFiles $folder @('libssl-3-x64.dll')
        { ConvertTo-PASKeyGenPackagePath -Path $folder } | Should -Throw '*No PAKeyGen.exe*'
    }
    It 'takes the PA Key Gen ZIP of the Vault server release when several are there' {
        $media = Join-Path $TestDrive 'media-two-keygens'
        New-TestZip (Join-Path $media 'Server-Rls-v15.0.zip') @('setup.exe')
        New-TestZip (Join-Path $media 'PA Key Gen-Rls-v14.2.zip') @('PAKeyGen.exe')
        New-TestZip (Join-Path $media 'PA Key Gen-Rls-v15.0.zip') @('PAKeyGen.exe')
        $found = @(Find-PASMedia -Path $media -Mode Primary | Where-Object Key -eq 'PAKeyGenZip')
        $found[0].Status | Should -Be 'Ready'
        [IO.Path]::GetFileName($found[0].Path) | Should -Be 'PA Key Gen-Rls-v15.0.zip'
    }
    It 'asks for no PAKeyGen when the operator supplies keys' {
        $media = Join-Path $TestDrive 'media-operator'
        New-TestZip (Join-Path $media 'Server-Rls-v15.0.zip') @('setup.exe')
        @(Find-PASMedia -Path $media -Mode Primary -KeySource Operator | Where-Object Key -eq 'PAKeyGenZip').Count | Should -Be 0
        @(Find-PASMedia -Path $media -Mode Primary -KeySource Operator | Where-Object Key -like 'Operator*').Count | Should -Be 3
    }
}

Describe 'PAKeyGen in the media inventory' {
    It 'lists an unpacked PAKeyGen.exe as KeyGen but never a lone PAKeyGen.exe inside a ZIP' {
        $media = Join-Path $TestDrive 'inventory'
        New-TestFiles (Join-Path $media 'PAKeyGen-unpacked') @('PAKeyGen.exe', 'libssl-3-x64.dll')
        New-TestZip (Join-Path $media 'bundle.zip') @('Vault/PAKeyGen.exe', 'Vault/Server-Rls-v15.0.zip')
        $items = @(Get-PASMediaInventory -Path $media)
        @($items | Where-Object Component -eq 'KeyGen').Count | Should -Be 1
        @($items | Where-Object Component -eq 'KeyGen')[0].Entry | Should -BeNullOrEmpty
        @($items | Where-Object Component -eq 'RecoveryKey').Count | Should -Be 0
    }
    It 'selects the PA Key Gen of the selected Vault version' {
        $media = Join-Path $TestDrive 'selection'
        New-TestZip (Join-Path $media 'Server-Rls-v15.0.5.158.zip') @('setup.exe')
        New-TestZip (Join-Path $media 'PA Key Gen-Rls-v14.2.zip') @('PAKeyGen.exe')
        New-TestZip (Join-Path $media 'PA Key Gen-Rls-v15.0.zip') @('PAKeyGen.exe')
        New-TestZip (Join-Path $media 'newer/PA Key Gen-Rls-v15.2.zip') @('PAKeyGen.exe')
        $selection = Get-PASMediaSelection -Inventory @(Get-PASMediaInventory -Path $media) 3>$null
        # Server 15.0.5.158 belongs to release 15.0.
        $selection.KeyGen.Name | Should -Be 'PA Key Gen-Rls-v15.0.zip'
    }
}

Describe 'Operator keys folder' {
    It 'reads a folder that holds the four files' {
        $folder = Join-Path $TestDrive 'keys-flat'
        New-TestFiles $folder @('server.key', 'recpub.key', 'rndbase.dat', 'recprv.key')
        $found = Get-PASOperatorKeyFiles -Folder $folder
        @($found.Keys) | Should -Be @('OperatorServerKey', 'OperatorRecPubKey', 'OperatorRndBase', 'MasterRecPrvKey')
    }
    It 'reads the operator and master folders as PAKeyGen writes them' {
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

Describe 'Composed configuration with a key source' {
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
        function New-Composed([string]$KeysFolder = '') {
            $sel = Get-PASMediaSelection -Inventory @(Get-PASMediaInventory -Path $script:media)
            New-PASDeploymentConfiguration -Environment KG -VaultMode Primary -Instances @() -ControllerAddress 192.0.2.10 `
                -PrimaryAddress 192.0.2.11 -Media $sel -ExecutionMode Sequential -SecurityProfile Lab -KeysFolder $KeysFolder 3>$null
        }
    }
    It 'uploads exactly the chosen PA Key Gen ZIP and generates keys by default' {
        $c = New-Composed
        $c.vault.keySource | Should -Be 'Generate'
        [IO.Path]::GetFileName([string]$c.media.PAKeyGenZip) | Should -Be 'PA Key Gen-Rls-v15.0.zip'
    }
    It 'switches to the operator keys when a keys folder is given' {
        $c = New-Composed -KeysFolder $script:keys
        $c.vault.keySource | Should -Be 'Operator'
        $c.vault.keysFolder | Should -Be ([IO.Path]::GetFullPath($script:keys))
        $c.media.Contains('PAKeyGenZip') | Should -BeFalse
    }
}
