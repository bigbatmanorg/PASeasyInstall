BeforeAll {
    $repo = Split-Path -Parent $PSScriptRoot
    $ownership = Get-Content (Join-Path $repo 'PASeasyInstall/Recipes/WindowsComponent/Ownership.ps1') -Raw
    $workspace = Get-Content (Join-Path $repo 'PASeasyInstall/Recipes/Vault/Tasks/Common/VaultWorkspace.ps1') -Raw
    $keyCode = Get-Content (Join-Path $repo 'PASeasyInstall/Recipes/Vault/Tasks/Common/VaultKeys.ps1') -Raw
    . ([scriptblock]::Create($ownership))
    . ([scriptblock]::Create($workspace))
    . ([scriptblock]::Create($keyCode))
    $identityCode = (Get-Command Assert-PASeasyKeyInstallerIdentity).ScriptBlock
    function Set-KeyFixtureFile($Path, $Body) { Write-PASeasyVaultOwnedFile $Path ([Text.Encoding]::UTF8.GetBytes($Body)) -CreateNew }
}
Describe 'Installing the operator''s Vault keys' {
    BeforeEach {
        $fixture = Join-Path $env:SystemDrive ('PAeasyKeyTests-' + [guid]::NewGuid().ToString('N'))
        New-PASeasyVaultDirectory $fixture
        $settings = @{KeysDir = (Join-Path $fixture 'keys'); AutomationRoot = (Join-Path $fixture 'automation'); PackagesRoot = (Join-Path $fixture 'packages') }
        New-PASeasyVaultDirectory $settings.KeysDir
        New-PASeasyVaultDirectory $settings.AutomationRoot
        New-PASeasyVaultDirectory $settings.PackagesRoot
        Set-KeyFixtureFile (Join-Path $settings.KeysDir 'license.xml') 'LICENSE_UNCHANGED'
        $staging = Join-Path $settings.PackagesRoot 'OperatorKeys'
        New-PASeasyVaultDirectory $staging
        $hashNames = @{ 'server.key' = 'ServerKey'; 'recprv.key' = 'RecPrvKey'; 'recpub.key' = 'RecPubKey'; 'rndbase.dat' = 'RndBase' }
        $settings.OperatorKeyHashes = @{}
        foreach ($name in @(Get-PASeasyKeyNames)) {
            $path = Join-Path $staging $name
            Set-KeyFixtureFile $path ('SYNTHETIC_OPERATOR_' + $name)
            $settings.OperatorKeyHashes[$hashNames[$name]] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        }
        Mock Assert-PASeasyKeyInstallerIdentity {}
    }
    AfterEach { if (Test-Path $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force } }
    It 'admits the four uploaded keys once, with a receipt, and leaves the license alone' {
        $result = Install-PASeasyVaultKeys $settings
        $result.Changed | Should -BeTrue
        Test-PASeasyKeyReceipt $settings | Should -BeTrue
        $receipt = Get-Content (Join-Path $settings.KeysDir '.paeasy-key-generation.json') -Raw
        ($receipt | ConvertFrom-Json).source | Should -Be 'Operator'
        $receipt | Should -Not -Match SYNTHETIC_OPERATOR
        [IO.File]::ReadAllText((Join-Path $settings.KeysDir 'recprv.key')) | Should -BeExactly 'SYNTHETIC_OPERATOR_recprv.key'
        [IO.File]::ReadAllText((Join-Path $settings.KeysDir 'license.xml')) | Should -BeExactly LICENSE_UNCHANGED
        (Install-PASeasyVaultKeys $settings).Changed | Should -BeFalse
    }
    It 'refuses a key that differs from the file chosen on the controller and writes nothing' {
        $settings.OperatorKeyHashes.RecPubKey = ('0' * 64)
        { Install-PASeasyVaultKeys $settings } | Should -Throw '*recpub.key differs*'
        Test-Path (Join-Path $settings.KeysDir '.paeasy-key-generation.json') | Should -BeFalse
        # Nothing was written, so choosing the right files and retrying works.
        Test-Path (Join-Path $settings.KeysDir '.paeasy-key-generation.claim.json') | Should -BeFalse
        @(Get-ChildItem -LiteralPath $settings.KeysDir -File | Where-Object Name -ne 'license.xml').Count | Should -Be 0
    }
    It 'refuses without recorded hashes and says to choose the keys folder' {
        $settings.Remove('OperatorKeyHashes')
        { Install-PASeasyVaultKeys $settings } | Should -Throw '*folder with your Vault keys*'
    }
    It 'refuses a key without a recorded SHA-256' {
        $settings.OperatorKeyHashes.Remove('RndBase')
        { Install-PASeasyVaultKeys $settings } | Should -Throw '*rndbase.dat has no recorded SHA-256*'
    }
    It 'never installs over keys that are already in the Keys folder' {
        Set-KeyFixtureFile (Join-Path $settings.KeysDir 'server.key') 'EARLIER_KEY'
        { Install-PASeasyVaultKeys $settings } | Should -Throw '*Unmarked key material exists*'
        [IO.File]::ReadAllText((Join-Path $settings.KeysDir 'server.key')) | Should -BeExactly 'EARLIER_KEY'
        Test-Path (Join-Path $settings.KeysDir '.paeasy-key-generation.claim.json') | Should -BeFalse
    }
    It 'refuses when a key was not uploaded' {
        Remove-Item -LiteralPath (Join-Path $staging 'rndbase.dat') -Force
        { Install-PASeasyVaultKeys $settings } | Should -Throw '*rndbase.dat was not uploaded*'
    }
    It 'stops at the intent of an interrupted installation instead of writing again' {
        $claim = @{schemaVersion = 2; generationId = [guid]::NewGuid().ToString('N'); source = 'Operator' } | ConvertTo-Json -Compress
        Set-KeyFixtureFile (Join-Path $settings.KeysDir '.paeasy-key-generation.claim.json') $claim
        { Install-PASeasyVaultKeys $settings } | Should -Throw '*interrupted*reconciliation*'
        Test-Path (Join-Path $settings.KeysDir 'server.key') | Should -BeFalse
    }
    It 'retains a partial publication and does not write again' -Tag 'RequiresLabController' {
        Mock Write-PASeasyVaultOwnedFile { throw 'Synthetic protected publication failure' } -ParameterFilter { $Path -like '*\keys\recprv.key' }
        { Install-PASeasyVaultKeys $settings } | Should -Throw '*publication failure*'
        Test-Path (Join-Path $settings.KeysDir 'server.key') | Should -BeTrue
        Test-Path (Join-Path $settings.KeysDir '.paeasy-key-generation.json') | Should -BeFalse
        { Install-PASeasyVaultKeys $settings } | Should -Throw '*interrupted*'
    }
    It 'rejects length/hash tamper and a transient owner' {
        $null = Install-PASeasyVaultKeys $settings
        $file = Join-Path $settings.KeysDir 'server.key'
        [IO.File]::WriteAllText($file, 'tampered')
        { Test-PASeasyKeyReceipt $settings } | Should -Throw '*differ*'
        $acl = Get-Acl $file
        $acl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-94-1'))
        Invoke-PASeasyWithRestorePrivilege { ([IO.FileInfo]::new($file)).SetAccessControl($acl) }
        { Test-PASeasyKeyReceipt $settings } | Should -Throw '*owner*'
    }
    It 'refuses a malformed receipt instead of accepting four files' {
        $null = Install-PASeasyVaultKeys $settings
        [IO.File]::WriteAllText((Join-Path $settings.KeysDir '.paeasy-key-generation.json'), '{bad-json')
        { Test-PASeasyKeyReceipt $settings } | Should -Throw '*receipt*'
        { Install-PASeasyVaultKeys $settings } | Should -Throw
    }
    It 'still verifies keys an older version recorded as generated' {
        $null = Install-PASeasyVaultKeys $settings
        foreach ($name in @('.paeasy-key-generation.json', '.paeasy-key-generation.claim.json')) {
            $path = Join-Path $settings.KeysDir $name
            $data = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
            $data.source = 'Generate'
            Remove-Item -LiteralPath $path -Force
            Set-KeyFixtureFile $path ($data | ConvertTo-Json -Compress -Depth 5)
        }
        Test-PASeasyKeyReceipt $settings | Should -BeTrue
        (Install-PASeasyVaultKeys $settings).Changed | Should -BeFalse
    }
    It 'rejects receipt ACL broadening without printing key material' {
        $null = Install-PASeasyVaultKeys $settings
        $file = Join-Path $settings.KeysDir '.paeasy-key-generation.json'
        $acl = Get-Acl $file
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new('S-1-5-32-545'), 'Read', 'Allow'))
        Set-Acl $file $acl
        { Test-PASeasyKeyReceipt $settings } | Should -Throw '*principal*'
    }
    It 'real identity assertion rejects the controller before any key is written' {
        if ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -eq 'S-1-5-18') {
            Set-ItResult -Skipped -Because 'Requires nonSYSTEM controller'
            return
        }
        { & $identityCode } | Should -Throw '*SYSTEM*'
    }
}
Describe 'No key generator in the recipe' {
    It 'ships no PAKeyGen code, step or upload' {
        $root = Join-Path $repo 'PASeasyInstall'
        $hits = @(Get-ChildItem -LiteralPath $root -Recurse -File -Include '*.ps1', '*.psd1', '*.psm1', '*.xaml' |
                Select-String -Pattern 'PAKeyGen|PA Key Gen|Generate-Keys|upload-keygen' -SimpleMatch:$false |
                Where-Object { $_.Path -notlike '*PASeasyInstall.psd1' })
        $hits | ForEach-Object { "$($_.Path):$($_.LineNumber)" } | Should -BeNullOrEmpty
        foreach ($name in @('VaultPrimary', 'VaultPrimary-Phase1', 'VaultPrimaryOnly')) {
            $workflow = Import-PowerShellDataFile (Join-Path $root "Recipes/Vault/Workflows/$name.psd1")
            $keys = @($workflow.Steps | Where-Object { $_.Id -eq 'install-keys' })
            $keys.Count | Should -Be 1
            $keys[0].Script | Should -Be 'Tasks/Vault/Install-Keys.ps1'
            @($workflow.Steps | Where-Object { $_.Contains('Optional') }).Count | Should -Be 0
            foreach ($id in @('upload-operator-server-key', 'upload-operator-recpub-key', 'upload-operator-rndbase', 'upload-master-recprv-key')) {
                @($workflow.Steps | Where-Object { $_.Id -eq $id }).Count | Should -Be 1
            }
        }
    }
}
