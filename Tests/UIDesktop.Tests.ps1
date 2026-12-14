# The desktop window (PASeasyInstall\Desktop) and the public commands it calls. No server, no vendor
# execution: synthetic media in TestDrive. The screens are WPF controls: they are built here without showing
# a window and read back as text. One test starts the window process, one walks it with the simulated installer.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $repo = $PASRepoRoot
    $uiRoot = $PASUIModuleRoot
    $script:SavedDataRoot = $env:PAS_EASY_DATA_ROOT
    $env:PAS_EASY_DATA_ROOT = Join-Path $TestDrive 'data'
    Import-PASTestModule
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
    function New-TestZip([string]$Path, [string[]]$Entries) {
        $dir = [IO.Path]::GetDirectoryName($Path)
        if (-not(Test-Path $dir)) { New-Item -ItemType Directory $dir -Force | Out-Null }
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
    $media = Join-Path $TestDrive 'media'
    New-TestZip (Join-Path $media 'CorePAS/Vault/Server-Rls-v15.0.zip') @('setup.exe')
    New-TestZip (Join-Path $media 'CorePAS/Vault/PACLI-Rls-v15.0.zip') @('pacli.exe')
    New-TestZip (Join-Path $media 'CorePAS/Vault/Disaster Recovery-Rls-v15.0.zip') @('setup.exe')
    New-TestZip (Join-Path $media 'CorePAS/Password Vault Web Access/Password Vault Web Access-Rls-v15.0.zip') @('x')
    New-TestZip (Join-Path $media 'keys.zip') @('master/recpub.key', 'master/recprv.key')
    # Bundle: CPM/PSM/PSMP only inside; PVWA also loose (duplicate must be dropped).
    New-TestZip (Join-Path $media 'Privileged Access Manager Self-Hosted_15.0.zip') @(
        'CorePAS/Password Vault Web Access/Password Vault Web Access-Rls-v15.0.zip',
        'CorePAS/Central Policy Manager/Central Policy Manager-Rls-v15.0.zip',
        'CorePAS/Privileged Session Manager/Privileged Session Manager-Rls-v15.0.zip',
        'CorePAS/Privileged Session Manager for SSH/PrivilegedSessionManagerSSHProxy-RHELinux9-Intel64-Rls-v15.0.zip',
        'CorePAS/Privileged Session Manager for SSH/PrivilegedSessionManagerSSHProxy-Ubuntu24-Intel64-Rls-v15.0.zip',
        'CorePAS/Vault/Vault Ansible Role-Rls-v15.0.zip')
    [IO.File]::WriteAllText((Join-Path $media 'license.xml'), '<license/>')
    [IO.File]::WriteAllText((Join-Path $media 'VC_redist.x86.exe'), 'x')
    # The operator's own Vault keys (synthetic): a new Vault is always installed with them.
    $script:keys = Join-Path $TestDrive 'VaultKeys'
    New-Item -ItemType Directory -Path $script:keys -Force | Out-Null
    foreach ($name in @('server.key', 'recpub.key', 'rndbase.dat', 'recprv.key')) {
        [IO.File]::WriteAllText((Join-Path $script:keys $name), 'synthetic')
    }
    $script:inventory = @(Get-PASMediaInventory -Path $media)
    $script:selection = Get-PASMediaSelection -Inventory $script:inventory
    $script:lab = @(@{Type = 'PVWA'; Name = 'PAS-PVWA'; Address = '192.0.2.33' }, @{Type = 'CPM'; Name = 'PAS-CPM'; Address = '192.0.2.34' },
        @{Type = 'PSM'; Name = 'PAS-PSM'; Address = '192.0.2.35' }, @{Type = 'PSMP'; Name = 'PAS-PSMP'; Address = '192.0.2.36' })
    function New-LabConfig([string]$Profile = 'Lab', [switch]$NoEula, [object[]]$Instances = $script:lab) {
        New-PASLabConfiguration -Environment MyPAM -VaultMode PrimaryDR -Instances $Instances -ControllerAddress 198.51.100.250 `
            -PrimaryAddress 192.0.2.31 -DRAddress 192.0.2.32 -Media $script:selection -SecurityProfile $Profile -AcceptEula:(-not $NoEula) -KeysFolder $script:keys
    }
    # The screens: the shell of the window is read from Window.xaml but never shown. WPF needs an STA thread,
    # which Windows PowerShell 5.1 has by default.
    $script:CanDraw = ($env:OS -eq 'Windows_NT' -and [Threading.Thread]::CurrentThread.GetApartmentState() -eq 'STA')
    . (Join-Path $uiRoot 'Model.ps1')
    if ($script:CanDraw) {
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml
        $script:window = [Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $uiRoot 'Window.xaml')))
        $script:ui = @{}
        foreach ($name in @('Shell', 'Main', 'Nav', 'NavToggle', 'NavHome', 'BrandIcon', 'BrandText', 'NavItems', 'NavActions',
                'SimBadge', 'SimText', 'Content', 'TopBar', 'PageTitle', 'HeadExtra', 'HeadActions', 'StatusBar',
                'Notice', 'NoticeIcon', 'NoticeText', 'Bar', 'BtnBack', 'BackText', 'BtnNext', 'NextBusy', 'NextText', 'NextArrow', 'BarText', 'Page', 'PageHost')) {
            $script:ui[$name] = $script:window.FindName($name)
        }
        $script:R = @{}
        $script:PasswordBoxes = @{}
        $script:Catalog = @{}
        $script:S = New-PASUIState
        . (Join-Path $uiRoot 'Controls.ps1')
        . (Join-Path $uiRoot 'Views.ps1')
    }
    function Get-TestPage {
        # Builds one screen for a state, as the window does, and returns its controls and its text.
        param([hashtable]$State, [string]$Screen)
        $script:S = $State
        $State.Screen = $Screen
        $script:R.Clear()
        $script:ui.HeadActions.Children.Clear()
        $script:ui.HeadExtra.Content = $null
        $panel = New-Object Windows.Controls.StackPanel
        switch ($Screen) {
            'home' { Add-PASUIHomePage $panel }
            'lab' { Add-PASUILabPage $panel }
            'media' { Add-PASUIMediaPage $panel }
            'servers' { Add-PASUIServersPage $panel }
            'run' { Add-PASUIRunPage $panel }
        }
        if ($Screen -ne 'run') {
            # Back and the button of the step, as the window draws them after the page.
            Show-PASUIBar
        }
        # The page header (title, its buttons) belongs to the screen as well.
        $text = (Get-PASUIShownText $script:ui.Bar) + ' ' + (Get-PASUIShownText $panel)
        return [pscustomobject]@{ Panel = $panel; Text = $text }
    }
    function New-ReadyState {
        # A lab whose servers were checked and are ready: what the Servers step shows before Install.
        $state = New-PASUIState
        Set-PASUIPreset $state 'starter'
        $state.Check = @{ Valid = $true; Issues = @(); Warnings = @() }
        $state.Configuration = @{ execution = @{ hardening = $false } }
        $state.Plan = [pscustomobject]@{ Items = @([pscustomobject]@{ Id = 'pvwa01'; Type = 'PVWA'; Address = '192.0.2.21'; Name = 'PVWA01'; Media = 'C:\media\PVWA-Rls-v15.0.zip' }) }
        $state.Preflight = @([pscustomobject]@{ Server = 'pvwa01'; Address = '192.0.2.21'; Check = 'Sign-in'; Passed = $true; Detail = 'signed in' })
        return $state
    }
    function Test-PageControl {
        # Is there a control with this id on the page or in its header?
        param($Page, [string]$Id)
        return ([bool](Find-PASUIControl $Page.Panel $Id) -or [bool](Find-PASUIControl $script:ui.Bar $Id))
    }
}
AfterAll {
    $env:PAS_EASY_DATA_ROOT = $script:SavedDataRoot
    if ($script:CanDraw) {
        Stop-PASUITasks
    }
}

Describe 'UI backend contract' {
    It 'is satisfied by the PASeasyInstall module (Live) and by the Mock' {
        . (Join-Path $uiRoot 'Backend/Backend.Contract.ps1')
        { Assert-PASUIBackend } | Should -Not -Throw
        $mock = Import-Module (Join-Path $uiRoot 'Backend/Mock/PASeasyInstall.Mock.psd1') -PassThru -Force
        try {
            foreach ($name in (Get-PASUIBackendContract).Keys) {
                $cmd = Get-Command -Module PASeasyInstall.Mock -Name $name
                foreach ($p in (Get-PASUIBackendContract)[$name]) { $cmd.Parameters.ContainsKey($p) | Should -BeTrue -Because "$name -$p" }
            }
        } finally {
            Remove-Module $mock
            Import-PASTestModule
        }
    }
    It 'stops a running installation with Stop-PASRun -Force (without it the command refuses a running run)' {
        $text = Get-Content -LiteralPath (Join-Path $uiRoot 'App.ps1') -Raw
        $calls = @([regex]::Matches($text, 'Stop-PASRun\s[^\r\n]*') | ForEach-Object { $_.Value })
        $calls.Count | Should -BeGreaterThan 0
        foreach ($call in $calls) { $call | Should -Match '-Force' }
        $text | Should -Not -Match 'You can continue the installation later'
    }
    It 'chooses folders in the same Windows dialog as files, and that dialog definition compiles' {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $uiRoot 'App.ps1'), [ref]$null, [ref]$null)
        $assignment = $ast.Find({
                param($node)
                $node -is [Management.Automation.Language.AssignmentStatementAst] -and
                $node.Left.Extent.Text -eq '$script:PASUIFolderPickerSource'
            }, $true)
        $assignment | Should -Not -BeNullOrEmpty
        $source = $assignment.Right.Expression.Value
        $source | Should -Match 'd57c7288-d4ad-4768-be02-9d969532d960'
        $source | Should -Match 'PickFolders = 0x20'
        if (-not ('PASeasyInstall.FolderPicker' -as [type])) {
            Add-Type -TypeDefinition $source -Language CSharp
        }
        [PASeasyInstall.FolderPicker].GetMethod('Pick') | Should -Not -BeNullOrEmpty
        $select = $ast.Find({
                param($node)
                $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Select-PASUIFile'
            }, $true)
        $select.Extent.Text | Should -Match 'Select-PASUIFolder'
        $select.Extent.Text | Should -Not -Match 'FolderBrowserDialog'
    }
    It 'lists only public commands of the PASeasyInstall module' {
        . (Join-Path $uiRoot 'Backend/Backend.Contract.ps1')
        $public = @((Get-Command -Module PASeasyInstall).Name)
        foreach ($name in (Get-PASUIBackendContract).Keys) { $public | Should -Contain $name }
    }
    It 'stores non-ASCII PowerShell sources as UTF-8 with BOM (Windows PowerShell 5.1 reads BOM-less files as ANSI)' {
        foreach ($f in @(Get-ChildItem -LiteralPath $PASModuleRoot, $uiRoot -Recurse -File | Where-Object { $_.Extension -in @('.ps1', '.psm1', '.psd1') })) {
            $bytes = [IO.File]::ReadAllBytes($f.FullName)
            $nonAscii = @($bytes | Where-Object { $_ -gt 127 }).Count -gt 0
            if ($nonAscii) {
                ($bytes.Length -ge 3 -and
                $bytes[0] -eq 0xEF -and
                $bytes[1] -eq 0xBB -and
                $bytes[2] -eq 0xBF) |
                    Should -BeTrue -Because $f.FullName
            }
        }
    }
    It 'defaults the desktop to the real installer and offers only Live and Mock' {
        foreach ($file in @((Join-Path $repo 'Start-PASeasyInstall.ps1'), (Join-Path $uiRoot 'App.ps1'), (Join-Path (Join-Path $PASModuleRoot 'Public') 'Start-PASeasyInstall.ps1'))) {
            $text = Get-Content -LiteralPath $file -Raw
            $text | Should -Match "ValidateSet\('Live', 'Mock'\)\]\[string\]\`$Backend = 'Live'" -Because $file
            $text | Should -Not -Match '\[switch\]\$Advanced|\$Theme\b' -Because $file
        }
    }
    It 'is part of the one module: Start-PASeasyInstall is exported and nothing else is required to import it' {
        $manifest = Import-PowerShellDataFile -Path $PASModuleManifest
        @($manifest.FunctionsToExport) | Should -Contain 'Start-PASeasyInstall'
        $manifest.ContainsKey('RequiredModules') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $repo 'PASeasyInstall.UI') | Should -BeFalse
    }
}

Describe 'A run says whether it applies the vendor hardening' {
    It 'reads it from the frozen configuration of the run (Live)' {
        InModuleScope PASeasyInstall -Parameters @{ Root = (Join-Path $TestDrive 'hardening-data'); Selection = $script:selection } {
            param($Root, $Selection)
            Mock Get-PASRunRecord {
                return [pscustomobject]@{ name = 'Lab'; status = 'Running'; currentComponent = ''; message = ''; startedUtc = ''; finishedUtc = '' }
            }
            Mock Get-PASDeploymentEvents { return @() }
            Mock Get-PASRunComponents { return @() }
            foreach ($case in @(@{ Id = ('a' * 32); Hardening = $true }, @{ Id = ('b' * 32); Hardening = $false })) {
                $directory = Get-PASRunDirectory $case.Id $Root
                $null = New-Item -ItemType Directory -Path $directory -Force
                $cfg = New-PASLabConfiguration -Environment HardLab -VaultMode Existing -ExistingVaultAddress 192.0.2.5 -Media $Selection -AcceptEula `
                    -Instances @(@{ Type = 'PVWA'; Name = 'PVWA01'; Address = '192.0.2.33' }) -Hardening:$case.Hardening
                $null = Export-PASLabConfiguration -Configuration $cfg -Path (Join-Path $directory 'config.json') -Force
                (Get-PASDeploymentSnapshot -RunId $case.Id -DataRoot $Root).Hardening | Should -Be $case.Hardening
            }
            # A run whose configuration cannot be read counts as not hardened.
            (Get-PASDeploymentSnapshot -RunId ('c' * 32) -DataRoot $Root).Hardening | Should -BeFalse
        }
    }
    It 'is simulated the same way, with the hardening steps in the simulated run (Mock)' {
        $mock = Import-Module (Join-Path $uiRoot 'Backend/Mock/PASeasyInstall.Mock.psd1') -PassThru -Force
        try {
            $password = New-Object Security.SecureString
            foreach ($char in 'not-a-real-password'.ToCharArray()) {
                $password.AppendChar($char)
            }
            $steps = @{}
            foreach ($hardening in $true, $false) {
                $cfg = New-PASLabConfiguration -Environment HardLab -VaultMode Existing -ExistingVaultAddress 192.0.2.5 -Media $script:selection -AcceptEula `
                    -Instances @(@{ Type = 'PVWA'; Name = 'PVWA01'; Address = '192.0.2.33' }) -Hardening:$hardening
                $runId = Install-PASLab -Configuration $cfg -LabPassword $password
                $run = Get-PASRun -RunId $runId
                $run.Hardening | Should -Be $hardening
                $null = Stop-PASRun -RunId $runId -Force
                $steps[$hardening] = @(Get-PASStageCatalog -Component PVWA -Hardening:$hardening).Count
            }
            $steps[$true] | Should -BeGreaterThan $steps[$false]
        } finally {
            Remove-Module $mock
            Import-PASTestModule
        }
    }
}

Describe 'Media inventory and selection' {
    It 'finds plain files and bundle entries without extracting, and drops bundle copies of plain files' {
        @($script:inventory | Where-Object { $_.Component -eq 'PVWA' }).Count | Should -Be 1
        @($script:inventory | Where-Object { $_.Component -eq 'PVWA' })[0].Entry | Should -BeNullOrEmpty
        @($script:inventory | Where-Object { $_.Component -eq 'CPM' })[0].Entry | Should -Match 'Central Policy Manager'
        @($script:inventory | Where-Object { $_.Component -eq 'PSMP' }).Count | Should -Be 2
        @($script:inventory | Where-Object { $_.Component -eq 'Prerequisite' }).Count | Should -Be 1
        @($script:inventory | Where-Object { $_.Name -match 'Ansible' }).Count | Should -Be 0
        @(Get-ChildItem (Join-Path $env:PAS_EASY_DATA_ROOT 'MediaCache') -ErrorAction SilentlyContinue).Count | Should -Be 0
    }
    It 'recommends Ubuntu24 PSMP, no key generator and no key out of a key archive' {
        $script:selection.PSMP.Variant | Should -Be 'Ubuntu24'
        $script:selection.ContainsKey('KeyGen') | Should -BeFalse
        $script:selection.ContainsKey('RecoveryKey') | Should -BeFalse
        $script:selection.License.Name | Should -Be 'license.xml'
    }
}

Describe 'Deployment composition' {
    BeforeAll {
        $script:c = New-LabConfig
        $script:v = Test-PASLabConfiguration -Configuration $script:c
    }
    It 'composes one valid Primary + DR + four component configuration' {
        $script:v.Issues | Should -BeNullOrEmpty
        $script:v.Valid | Should -BeTrue
        @($script:c.components | ForEach-Object { $_.id }) | Should -Be @('vault', 'dr', 'pas-pvwa', 'pas-cpm', 'pas-psm', 'pas-psmp')
        @($script:c.components | ForEach-Object { $_.name })[2] | Should -Be 'PAS-PVWA'
        $script:c.execution.mode | Should -Be 'Parallel'
        $script:c.hosts['vault01'].user | Should -Be 'Administrator'
    }
    It 'extracts only selected bundle entries into the media cache, and never a key' {
        $cpm = @($script:c.components | Where-Object { $_.type -eq 'CPM' })[0]
        $cpm.media | Should -Match 'MediaCache'
        Test-Path -LiteralPath $cpm.media | Should -BeTrue
        $script:c.media.Contains('PublicRecoveryKey') | Should -BeFalse
        $script:c.media.Contains('PAKeyGenZip') | Should -BeFalse
        $script:c.vault.keysFolder | Should -Be $script:keys
        @(Get-ChildItem (Join-Path $env:PAS_EASY_DATA_ROOT 'MediaCache') -Recurse -File | Where-Object Name -eq 'recpub.key').Count |
            Should -Be 0
        @(Get-ChildItem (Join-Path $env:PAS_EASY_DATA_ROOT 'MediaCache') -Recurse -File | Where-Object Name -eq 'recprv.key').Count |
            Should -Be 0
        $script:c.media.ServerZip | Should -Match 'Server-Rls-v15.0.zip$'
    }
    It 'records the lab deviations a template-built lab needs, and no RDP policy or hardening by default' {
        # 3.0: every configuration is a lab configuration (a "Secure" profile is accepted and treated as Lab);
        # no Vault RDP policy; the vendor hardening is off unless -Hardening is given.
        $o = $script:c.security.overrides
        foreach ($k in 'WinRM.SkipCACheck', 'WinRM.SkipCNCheck', 'CPM.AllowPinnedLeafTrust') { $o[$k] | Should -BeTrue }
        $o.Contains('Vault.AllowRDP') | Should -BeFalse
        $script:c.security.profile | Should -Be 'Lab'
        [bool]$script:c.execution.hardening | Should -BeFalse
        foreach ($type in 'Vault', 'PVWA', 'CPM', 'PSM') { $o[$type + '.ApplyHardening'] | Should -BeFalse }
        $legacy = New-LabConfig -Profile Secure
        $legacy.security.profile | Should -Be 'Lab'
        $legacy.controllerAddress | Should -Be ''
    }
    It 'wires PVWA lab certificate, CPM pinning and PSMP EULA and SSH identity' {
        $pvwa = @($script:c.components | Where-Object { $_.type -eq 'PVWA' })[0]
        $pvwa.options.createLabCertificate | Should -BeTrue
        $pvwa.options.pvwaUrl | Should -Be 'https://PAS-PVWA/PasswordVault'
        @($script:c.components | Where-Object { $_.type -eq 'CPM' })[0].options.pvwaTrustFrom | Should -Be 'pas-pvwa'
        @($script:c.components | Where-Object { $_.type -eq 'PSMP' })[0].options.acceptEula | Should -BeTrue
        $script:c.hosts['pas-psmp'].identityFile | Should -Match 'ssh.mypam.id_ed25519$'
    }
    It 'refuses PSMP without EULA acceptance' {
        $v = Test-PASLabConfiguration -Configuration (New-LabConfig -NoEula)
        $v.Valid | Should -BeFalse
        ($v.Issues -join ';') | Should -Match 'EULA'
    }
    It 'co-locates instances that share an address on one server named after the first' {
        $c = New-LabConfig -Instances @(@{
                Type = 'PVWA'
                Name = 'PVWA01'
                Address = '192.0.2.40'
            }, @{
                Type = 'CPM'
                Name = 'CPM01'
                Address = '192.0.2.40'
            })
        @($c.hosts.Keys) | Should -Contain 'pvwa01'
        @($c.hosts.Keys) | Should -Not -Contain 'cpm01'
        @($c.components | Where-Object { $_.type -eq 'CPM' })[0].host | Should -Be 'pvwa01'
    }
    It 'never reuses engine journal names as instance ids' {
        $c = New-LabConfig -Instances @(@{Type = 'PVWA'; Name = 'primary'; Address = '192.0.2.40' })
        @($c.components | Where-Object { $_.type -eq 'PVWA' })[0].id | Should -Not -Be 'primary'
    }
    It 'enriches plan items for the review' {
        $p = Get-PASLabPlan -Configuration $script:c
        $item = @($p.Items | Where-Object { $_.Type -eq 'PVWA' })[0]
        $item.Name |
            Should -Be 'PAS-PVWA'
        $item.Address |
            Should -Be '192.0.2.33'
        $item.Media |
            Should -Be 'Password Vault Web Access-Rls-v15.0.zip'
        @($p.Items | Where-Object { $_.Type -eq 'Vault' })[0].Media | Should -Be 'Server-Rls-v15.0.zip'
    }
    It 'saves and reloads to the same reviewed plan digest' {
        $path = Join-Path $TestDrive 'project.json'
        $saved = Export-PASLabConfiguration -Configuration $script:c -Path $path -Force
        $reloaded = Import-PASLabConfiguration -Path $saved
        (Get-PASLabPlan -Configuration $reloaded).ConfigDigest | Should -Be (Get-PASLabPlan -Configuration $script:c).ConfigDigest
    }
}

Describe 'Run preparation for a composed lab' {
    BeforeAll { $script:m = Get-Module PASeasyInstall }
    It 'turns a WinRM user into an explicit local account only for Windows servers' {
        $pw = ConvertTo-SecureString 'synthetic' -AsPlainText -Force
        $map = @{
            'pas-pvwa' = [pscredential]::new('Administrator', $pw)
            'pas-psmp' = [pscredential]::new('root', $pw)
            'vault01' = [pscredential]::new('LAB\admin', $pw)
        }
        $out = & $script:m { param(
                $c,
                $m
            ) ConvertTo-PASControllerCredentialMap $c $m } (Test-PASLabConfiguration -Configuration (New-LabConfig)).Configuration $map
        $out['pas-pvwa'].UserName | Should -Be '.\Administrator'
        $out['pas-psmp'].UserName | Should -Be 'root'
        $out['vault01'].UserName | Should -Be 'LAB\admin'
    }
    It 'plans the Vault first, then every component, CPM after its PVWA' {
        $p = Get-PASLabPlan -Configuration (New-LabConfig)
        @($p.Items | ForEach-Object { $_.Id }) | Should -Be @('vault', 'dr', 'pas-pvwa', 'pas-cpm', 'pas-psm', 'pas-psmp')
        @(@($p.Items | Where-Object { $_.Id -eq 'pas-cpm' })[0].DependsOn) | Should -Contain 'pas-pvwa'
    }
    It 'lists the credentials and secrets the wizard asks for' {
        $req = @(Get-PASCredentialRequirement -Configuration (New-LabConfig))
        @($req | Where-Object Kind -eq 'Credential' | ForEach-Object Key) |
            Should -Be @('vault01', 'dr01', 'pas-pvwa', 'pas-cpm', 'pas-psm', 'pas-psmp')
        @($req | Where-Object Kind -eq 'Secret' | ForEach-Object Key) | Should -Be @('VaultAdmin', 'VaultMaster', 'DRPassword')
    }
    It 'maps the Vault engine journal names onto the plan ids' {
        & $script:m { ConvertTo-PASComponentId 'primary_final' } | Should -Be 'vault'
        & $script:m { ConvertTo-PASComponentId 'dr_final' } | Should -Be 'dr'
        & $script:m { ConvertTo-PASComponentId 'pas-cpm' } | Should -Be 'pas-cpm'
    }
}

Describe 'Desktop model' {
    BeforeAll {
        . (Join-Path $uiRoot 'Model.ps1')
    }
    It 'counts a hardened installation against the steps with the hardening, whatever the form says' {
        $plain = @{ PVWA = @('install', 'register', 'verify') }
        $hardened = @{ PVWA = @('install', 'register', 'harden', 'verify') }
        $run = [pscustomobject]@{ Hardening = $true; Components = @(); Events = @() }
        (Get-PASUIRunCatalog $run $plain $hardened).PVWA.Count | Should -Be 4
        $run.Hardening = $false
        (Get-PASUIRunCatalog $run $plain $hardened).PVWA.Count | Should -Be 3
        # A snapshot without the property (an older backend) and no snapshot count as not hardened.
        (Get-PASUIRunCatalog ([pscustomobject]@{ Components = @() }) $plain $hardened).PVWA.Count | Should -Be 3
        (Get-PASUIRunCatalog $null $plain $hardened).PVWA.Count | Should -Be 3
    }
    It 'needs five servers for the Full lab and puts CPM on the PVWA server' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'full'
        $slots = @(Get-PASUIServerSlots $state)
        @($slots | ForEach-Object { $_.Key }) -join ',' | Should -Be 'vault,dr,pvwa1,psm1,psmp1'
        ($slots | Where-Object { $_.Key -eq 'pvwa1' }).Roles | Should -Be 'PVWA + CPM'
        Set-PASUISlotValue $state 'pvwa1' 'Address' '192.0.2.21'
        $instances = @(Get-PASUIInstances $state)
        ($instances | Where-Object { $_.Type -eq 'CPM' }).Address | Should -Be '192.0.2.21'
        ($instances | Where-Object { $_.Type -eq 'CPM' }).Name | Should -Be 'CPM01'
        @($instances | Where-Object { $_.Type -in @('Vault', 'DRVault') }).Count | Should -Be 0
    }
    It 'gives a CPM its own server when there is no PVWA to share with' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'standard'
        $state.Counts.CPM = 2
        @(Get-PASUIServerSlots $state | ForEach-Object { $_.Key }) -join ',' | Should -Be 'vault,pvwa1,cpm2,psm1'
        $state.Colocate = $false
        @(Get-PASUIServerSlots $state | ForEach-Object { $_.Key }) -join ',' | Should -Be 'vault,pvwa1,cpm1,cpm2,psm1'
    }
    It 'puts the HTML5 Gateway on the PSM for SSH server, or on a server of its own when asked' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'standard'
        $state.Counts.PSMP = 1
        $state.Counts['HTML5GW'] = 1
        @(Get-PASUIServerSlots $state | ForEach-Object { $_.Key }) -join ',' | Should -Be 'vault,pvwa1,psm1,psmp1'
        (Get-PASUIServerSlots $state | Where-Object { $_.Key -eq 'psmp1' }).Types -join ',' | Should -Be 'PSMP,HTML5GW'
        $state.ColocateGw = $false
        @(Get-PASUIServerSlots $state | ForEach-Object { $_.Key }) -join ',' | Should -Be 'vault,pvwa1,psm1,psmp1,gw1'
        (Get-PASUIServerSlots $state | Where-Object { $_.Key -eq 'psmp1' }).Types -join ',' | Should -Be 'PSMP'
        Set-PASUISlotValue $state 'psmp1' 'Address' '192.0.2.41'
        Set-PASUISlotValue $state 'gw1' 'Address' '192.0.2.42'
        $instances = @(Get-PASUIInstances $state)
        ($instances | Where-Object { $_.Type -eq 'PSMP' }).Address | Should -Be '192.0.2.41'
        ($instances | Where-Object { $_.Type -eq 'HTML5GW' }).Address | Should -Be '192.0.2.42'
    }
    It 'tells a check of finished steps and a server that gave up from an installation step' {
        $snapshot = [pscustomobject]@{
            Status = 'Running'
            Components = @(
                [pscustomobject]@{ Id = 'pvwa01'; Type = 'PVWA'; Status = 'Running'; Message = '' },
                [pscustomobject]@{ Id = 'psm01'; Type = 'PSM'; Status = 'Stopped'; Message = '' })
            Events = @(
                [pscustomobject]@{ Component = 'pvwa01'; Stage = 'extract'; Event = 'TaskRevalidated' },
                [pscustomobject]@{ Component = 'psm01'; Stage = 'register'; Event = 'VaultWaiting' },
                [pscustomobject]@{ Component = 'psm01'; Stage = ''; Event = 'LaneWaitingEnded' })
        }
        $rows = @((Get-PASUIRunProgress -Snapshot $snapshot).Components)
        ($rows | Where-Object { $_.Id -eq 'pvwa01' }).Checking | Should -BeTrue
        ($rows | Where-Object { $_.Id -eq 'pvwa01' }).GaveUp | Should -BeFalse
        ($rows | Where-Object { $_.Id -eq 'psm01' }).GaveUp | Should -BeTrue
        ($rows | Where-Object { $_.Id -eq 'psm01' }).Checking | Should -BeFalse
    }
    It 'says in plain words what is missing on the servers step' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'full'
        $issues = @(Get-PASUIInputIssues $state 'servers')
        ($issues -join ' ') | Should -Match 'Enter the address of the Vault server'
        ($issues -join ' ') | Should -Match 'Enter the Vault Master password'
        ($issues -join ' ') | Should -Match 'license agreement'
        $number = 10
        foreach ($slot in Get-PASUIServerSlots $state) {
            $number++
            Set-PASUISlotValue $state $slot.Key 'Address' "192.0.2.$number"
        }
        # Several Windows servers share one account: its password is asked once. The one Linux server has its own line.
        (@(Get-PASUIInputIssues $state 'servers') -join ' ') | Should -Match 'Enter the password for all Windows servers, or a password of its own for each of them'
        @(@(Get-PASUIInputIssues $state 'servers') -match 'Windows servers').Count | Should -Be 1
        (@(Get-PASUIInputIssues $state 'servers') -join ' ') | Should -Not -Match 'on the Vault server'
        (@(Get-PASUIInputIssues $state 'servers') -join ' ') | Should -Match 'Enter the password of root on the PSMP server'
        foreach ($slot in Get-PASUIServerSlots $state) {
            Set-PASUISlotValue $state $slot.Key 'Password' 'p'
        }
        foreach ($field in Get-PASUIVaultSecrets $state) {
            $state.Secrets[$field.Key] = 'Secret-1'
        }
        $state.Secrets.VaultMaster = 'has "quote'
        (@(Get-PASUIInputIssues $state 'servers') -join ' ') | Should -Match 'no double quote'
        $state.Secrets.VaultMaster = 'Secret-2'
        $state.AcceptEula = $true
        @(Get-PASUIInputIssues $state 'servers').Count | Should -Be 0
        Set-PASUISlotValue $state 'dr' 'Address' '192.0.2.11'
        (@(Get-PASUIInputIssues $state 'servers') -join ' ') | Should -Match 'used for two servers'
    }
    It 'counts finished steps per component and names the step to retry' {
        $snapshot = [pscustomobject]@{
            Status = 'Failed'
            Components = @(
                [pscustomobject]@{ Id = 'vault'; Type = 'Vault'; Status = 'Succeeded'; Message = '' }
                [pscustomobject]@{ Id = 'pvwa01'; Type = 'PVWA'; Status = 'Failed'; Message = 'boom' })
            Events = @(
                [pscustomobject]@{ Component = 'pvwa01'; Stage = 'install'; Event = 'TaskCompleted'; Status = 'Complete'; Message = '' }
                [pscustomobject]@{ Component = 'pvwa01'; Stage = 'install'; Event = 'TaskOutput'; Status = 'Info'; Message = 'late line' }
                [pscustomobject]@{ Component = 'pvwa01'; Stage = 'register'; Event = 'TaskFailed'; Status = 'Failed'; Message = 'ITATS937E limit' })
        }
        $progress = Get-PASUIRunProgress -Snapshot $snapshot -Catalog @{ Vault = 20; PVWA = 10 }
        $vault = $progress.Components | Where-Object { $_.Id -eq 'vault' }
        $vault.Done | Should -Be 20
        $pvwa = $progress.Components | Where-Object { $_.Id -eq 'pvwa01' }
        $pvwa.Done | Should -Be 1
        $pvwa.Current | Should -Be 'register'
        $pvwa.Kind | Should -Be 'bad'
        $progress.Percent | Should -Be 70
        (Get-PASUIFailure $snapshot).RetryStep | Should -Be 'pvwa01:register'
    }
    It 'tries every failed server again and offers to finish without the servers that failed' {
        $snapshot = [pscustomobject]@{
            Status = 'Failed'
            LeftOut = @()
            Components = @(
                [pscustomobject]@{ Id = 'vault'; Type = 'Vault'; Status = 'Succeeded'; Message = '' }
                [pscustomobject]@{ Id = 'pvwa01'; Type = 'PVWA'; Status = 'Succeeded'; Message = '' }
                [pscustomobject]@{ Id = 'pta01'; Type = 'PTA'; Status = 'Failed'; Message = 'x' }
                [pscustomobject]@{ Id = 'pta02'; Type = 'PTA'; Status = 'Failed'; Message = 'x' })
            Events = @(
                [pscustomobject]@{ Component = 'pvwa01'; Stage = 'install'; Event = 'TaskFailed'; Status = 'Failed'; Message = 'once' }
                [pscustomobject]@{ Component = 'pvwa01'; Stage = 'install'; Event = 'TaskCompleted'; Status = 'Complete'; Message = '' }
                [pscustomobject]@{ Component = 'pta01'; Stage = 'register'; Event = 'TaskFailed'; Status = 'Failed'; Message = 'keytool' }
                [pscustomobject]@{ Component = 'pta02'; Stage = 'register'; Event = 'TaskFailed'; Status = 'Failed'; Message = 'keytool' })
        }
        # pvwa01 failed once and finished on the next try: only the two PTA servers are to be tried again.
        @(Get-PASUIFailures $snapshot | ForEach-Object { $_.RetryStep }) -join ',' | Should -Be 'pta01:register,pta02:register'
        (Get-PASUIFailure $snapshot).RetryStep | Should -Be 'pta02:register'
        $progress = Get-PASUIRunProgress -Snapshot $snapshot -Catalog @{ Vault = 20; PVWA = 10; PTA = 4 }
        @(Get-PASUILeaveOutCandidates $snapshot $progress) -join ',' | Should -Be 'pta01,pta02'
        # A lab cannot be finished without its Vault or its first PVWA.
        $snapshot.Components[1].Status = 'Failed'
        $progress = Get-PASUIRunProgress -Snapshot $snapshot -Catalog @{ Vault = 20; PVWA = 10; PTA = 4 }
        @(Get-PASUILeaveOutCandidates $snapshot $progress).Count | Should -Be 0
    }
    It 'shows a left-out server as left out and counts none of its steps' {
        $snapshot = [pscustomobject]@{
            Status = 'Succeeded'
            LeftOut = @('pta01')
            Components = @(
                [pscustomobject]@{ Id = 'pvwa01'; Type = 'PVWA'; Status = 'Succeeded'; Message = '' }
                [pscustomobject]@{ Id = 'pta01'; Type = 'PTA'; Status = 'Failed'; Message = 'x' })
            Events = @([pscustomobject]@{ Component = 'pta01'; Stage = 'register'; Event = 'TaskFailed'; Status = 'Failed'; Message = 'keytool' })
        }
        $progress = Get-PASUIRunProgress -Snapshot $snapshot -Catalog @{ PVWA = 10; PTA = 4 }
        $pta = $progress.Components | Where-Object { $_.Id -eq 'pta01' }
        $pta.Status | Should -Be 'LeftOut'
        $pta.Kind | Should -Be 'idle'
        $progress.Total | Should -Be 10
        @(Get-PASUIFailures $snapshot).Count | Should -Be 0
        Get-PASUIStatusText 'LeftOut' | Should -Be 'Left out'
    }
    It 'offers one PTA and up to four of every other component' {
        $state = New-PASUIState
        Get-PASUIMaxCount $state 'PTA' | Should -Be 1
        Get-PASUIMaxCount $state 'PSM' | Should -Be 4
        Get-PASUIMaxCount $state 'PVWA' | Should -Be 4
    }
    It 'uses one account and password for all servers of a kind, unless a server has its own' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'full'
        $slots = @(Get-PASUIServerSlots $state)
        $vault = $slots | Where-Object { $_.Key -eq 'vault' }
        $psmp = $slots | Where-Object { $_.Key -eq 'psmp1' }
        # Offered for a kind the lab has two or more servers of: here Windows, not the one Linux server.
        @(Get-PASUISharedKinds $state) | Should -Be @('Windows')
        Get-PASUISharedAccount $state $psmp | Should -BeNullOrEmpty
        Get-PASUISlotValue $state $vault 'User' | Should -Be 'Administrator'
        $state.Shared.Windows.User = ' labadmin '
        $state.Shared.Windows.Password = 'set'
        Get-PASUISlotValue $state $vault 'User' | Should -Be 'labadmin'
        Get-PASUISlotValue $state $vault 'Password' | Should -Be 'set'
        Get-PASUISlotValue $state $vault 'User' -Own | Should -Be ''
        Get-PASUISlotValue $state $vault 'Password' -Own | Should -Be ''
        Get-PASUISlotValue $state $psmp 'User' | Should -Be 'root'
        Get-PASUISlotValue $state $psmp 'Password' | Should -Be ''
        # The account goes to the installer for every server that has none of its own.
        @(Get-PASUIInstances $state | Where-Object { $_.Type -eq 'PVWA' })[0].Username | Should -Be 'labadmin'
        Set-PASUISlotValue $state 'psm1' 'User' 'psmadmin'
        @(Get-PASUIInstances $state | Where-Object { $_.Type -eq 'PSM' })[0].Username | Should -Be 'psmadmin'
        # A lab with one Windows server has nothing to share.
        $single = New-PASUIState
        $single.VaultMode = 'Existing'
        foreach ($type in @($single.Counts.Keys)) {
            $single.Counts[$type] = 0
        }
        $single.Counts.PVWA = 1
        @(Get-PASUISharedKinds $single).Count | Should -Be 0
        # The account of an existing domain is never the one of the Windows servers.
        $state.Domain = 'Existing'
        $domain = Get-PASUIServerSlots $state | Where-Object { $_.Key -eq 'domain' }
        Get-PASUISharedAccount $state $domain | Should -BeNullOrEmpty
    }
    It 'takes the account most servers of a kind have in a lab file as the one for all of them' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'full'
        # As after opening a lab file: every server came with its account.
        foreach ($slot in Get-PASUIServerSlots $state) {
            $user = 'labadmin'
            if ($slot.Os -eq 'Linux') {
                $user = 'root'
            }
            Set-PASUISlotValue $state $slot.Key 'User' $user
        }
        Set-PASUISlotValue $state 'psm1' 'User' 'psmadmin'
        Set-PASUISharedFromSlots $state
        $state.Shared.Windows.User | Should -Be 'labadmin'
        $vault = Get-PASUIServerSlots $state | Where-Object { $_.Key -eq 'vault' }
        $psm = Get-PASUIServerSlots $state | Where-Object { $_.Key -eq 'psm1' }
        Get-PASUISlotValue $state $vault 'User' -Own | Should -Be ''
        Get-PASUISlotValue $state $psm 'User' -Own | Should -Be 'psmadmin'
        # Now the line for all servers decides: changing it changes every server without an account of its own.
        $state.Shared.Windows.User = 'other'
        Get-PASUISlotValue $state $vault 'User' | Should -Be 'other'
        Get-PASUISlotValue $state $psm 'User' | Should -Be 'psmadmin'
        # The one Linux server has nothing to share and keeps its line.
        $psmp = Get-PASUIServerSlots $state | Where-Object { $_.Key -eq 'psmp1' }
        Get-PASUISlotValue $state $psmp 'User' -Own | Should -Be 'root'
    }
    It 'can install only when the plan is valid and the server check passed for the entries as they are' {
        $state = New-ReadyState
        Test-PASUIReadyToInstall $state | Should -BeTrue
        $state.Checking = $true
        Test-PASUIReadyToInstall $state | Should -BeFalse
        $state.Checking = $false
        $state.Preflight = $null
        Test-PASUIReadyToInstall $state | Should -BeFalse
        $state = New-ReadyState
        $state.Preflight += [pscustomobject]@{ Server = 'psm01'; Address = '192.0.2.22'; Check = 'TCP port 5986'; Passed = $false; Detail = 'no answer' }
        Test-PASUIReadyToInstall $state | Should -BeFalse
        $state = New-ReadyState
        $state.Check.Valid = $false
        Test-PASUIReadyToInstall $state | Should -BeFalse
        $state = New-ReadyState
        $state.Configuration = $null
        Test-PASUIReadyToInstall $state | Should -BeFalse
    }
    It 'shows the activity as one line per step with how it ended and how long it took' {
        $at = { param([int]$Second) '2026-12-14T10:00:{0:00}Z' -f $Second }
        $events = @(
            [pscustomobject]@{ TimestampUtc = (& $at 0); Component = 'controller'; Stage = ''; Event = 'RunStarted'; Level = 'Information'; Status = ''; Message = 'started' }
            [pscustomobject]@{ TimestampUtc = (& $at 1); Component = 'pvwa01'; Stage = 'install'; Event = 'TaskStarted'; Level = 'Information'; Status = ''; Message = 'install started' }
            [pscustomobject]@{ TimestampUtc = (& $at 2); Component = 'psm01'; Stage = 'install'; Event = 'TaskStarted'; Level = 'Information'; Status = ''; Message = 'install started' }
            [pscustomobject]@{ TimestampUtc = (& $at 43); Component = 'pvwa01'; Stage = 'install'; Event = 'TaskCompleted'; Level = 'Information'; Status = 'Succeeded'; Message = 'install completed' }
            [pscustomobject]@{ TimestampUtc = (& $at 50); Component = 'psm01'; Stage = 'install'; Event = 'TaskFailed'; Level = 'Error'; Status = 'Failed'; Message = 'exit code 3' }
            [pscustomobject]@{ TimestampUtc = (& $at 55); Component = 'pvwa01'; Stage = 'verify'; Event = 'TaskStarted'; Level = 'Information'; Status = ''; Message = 'verify started' }
            [pscustomobject]@{ TimestampUtc = (& $at 56); Component = 'cpm01'; Stage = 'install'; Event = 'TaskRevalidated'; Level = 'Information'; Status = 'Succeeded'; Message = 'checked' }
        )
        $rows = @(Get-PASUIActivityRows $events)
        # Seven events, five lines: a step and its end are one line. Newest first.
        $rows.Count | Should -Be 5
        $rows[0].Message | Should -Be 'already done, checked again'
        $rows[1].Message | Should -Be 'running'
        $rows[1].Kind | Should -Be 'run'
        $rows[2].Component | Should -Be 'psm01'
        $rows[2].Kind | Should -Be 'bad'
        $rows[2].Message | Should -Be 'exit code 3'
        $rows[3].Component | Should -Be 'pvwa01'
        $rows[3].Kind | Should -Be 'ok'
        $rows[3].Message | Should -Be 'done in 42 s'
        $rows[3].Step | Should -Be (Get-PASUIStageText 'install')
        $rows[4].Message | Should -Be 'started'
        # A step that is tried again gets a line of its own; the failed try stays.
        $again = $events + @(
            [pscustomobject]@{ TimestampUtc = '2026-12-14T10:02:00Z'; Component = 'psm01'; Stage = 'install'; Event = 'TaskStarted'; Level = 'Information'; Status = ''; Message = 'install started' }
            [pscustomobject]@{ TimestampUtc = '2026-12-14T10:04:05Z'; Component = 'psm01'; Stage = 'install'; Event = 'TaskCompleted'; Level = 'Information'; Status = 'Succeeded'; Message = 'install completed' })
        $rows = @(Get-PASUIActivityRows $again)
        $rows[0].Message | Should -Be 'done in 2 min 05 s'
        @($rows | Where-Object { $_.Component -eq 'psm01' }).Count | Should -Be 2
        @(Get-PASUIActivityRows $again -Limit 2).Count | Should -Be 2
        # A step whose result is unclear ends its line; it does not stay "running".
        $unclear = @(
            [pscustomobject]@{ TimestampUtc = (& $at 1); Component = 'psmp01'; Stage = 'install'; Event = 'TaskStarted'; Level = 'Information'; Status = ''; Message = 'install started' }
            [pscustomobject]@{ TimestampUtc = (& $at 9); Component = 'psmp01'; Stage = 'install'; Event = 'TaskUnknown'; Level = 'Error'; Status = 'Unknown'; Message = 'the connection was lost' })
        $rows = @(Get-PASUIActivityRows $unclear)
        $rows.Count | Should -Be 1
        $rows[0].Kind | Should -Be 'bad'
        $rows[0].Message | Should -Be 'the connection was lost'
        # A step that is not needed reports "skipped" and then "completed": one line, not two.
        $notNeeded = @(
            [pscustomobject]@{ TimestampUtc = (& $at 1); Component = 'cpm01'; Stage = 'certificate'; Event = 'TaskStarted'; Level = 'Information'; Status = ''; Message = 'started' }
            [pscustomobject]@{ TimestampUtc = (& $at 2); Component = 'cpm01'; Stage = 'certificate'; Event = 'TaskSkipped'; Level = 'Information'; Status = 'Skipped'; Message = 'skipped' }
            [pscustomobject]@{ TimestampUtc = (& $at 2); Component = 'cpm01'; Stage = 'certificate'; Event = 'TaskCompleted'; Level = 'Information'; Status = 'Succeeded'; Message = 'completed' })
        $rows = @(Get-PASUIActivityRows $notNeeded)
        $rows.Count | Should -Be 1
        $rows[0].Message | Should -Be 'not needed, skipped'
        @(Get-PASUIActivityRows @()).Count | Should -Be 0
    }
    It 'knows the address of the web portal of a finished lab, under the name PVWA was installed with' {
        $run = [pscustomobject]@{
            Status = 'Succeeded'
            Components = @(
                [pscustomobject]@{ Id = 'pvwa01'; Type = 'PVWA'; Status = 'Succeeded'; Message = '' }
                [pscustomobject]@{ Id = 'psm01'; Type = 'PSM'; Status = 'Succeeded'; Message = '' })
        }
        Get-PASUIPvwaUrl $run @{ pvwa01 = @{ Address = '192.0.2.21'; Name = 'PVWA01' } } | Should -Be 'https://PVWA01/PasswordVault'
        Get-PASUIPvwaUrl $run @{ pvwa01 = @{ Address = '192.0.2.21'; Name = '' } } | Should -Be 'https://192.0.2.21/PasswordVault'
        # Unknown where it is, a name that is no host name, no PVWA, or a PVWA that did not finish: no address.
        Get-PASUIPvwaUrl $run @{} | Should -Be ''
        Get-PASUIPvwaUrl $run @{ pvwa01 = @{ Address = 'x y'; Name = 'a/b' } } | Should -Be ''
        Get-PASUIPvwaUrl $null @{} | Should -Be ''
        $run.Components[0].Status = 'Failed'
        Get-PASUIPvwaUrl $run @{ pvwa01 = @{ Address = '192.0.2.21'; Name = 'PVWA01' } } | Should -Be ''
    }
    It 'keeps "More options" as the user left it, and opens it by itself when it holds a choice' {
        $state = New-PASUIState
        Test-PASUIFoldOpen $state 'lab' | Should -BeFalse
        Test-PASUIFoldOpen $state 'lab' $true | Should -BeTrue
        $state.Open['lab'] = $false
        Test-PASUIFoldOpen $state 'lab' $true | Should -BeFalse
        $state.Open['lab'] = $true
        Test-PASUIFoldOpen $state 'lab' | Should -BeTrue
        Test-PASUIFoldOpen $state 'servers' | Should -BeFalse
    }
    It 'reads the media from every folder and file that was added, and from the path that is typed' {
        $state = New-PASUIState
        Add-PASUIMediaSource -State $state -Paths @('D:\Media\', ' "D:\x\license.xml" ') | Should -Be 2
        Add-PASUIMediaSource -State $state -Paths @('D:\Media') | Should -Be 0
        $state.MediaPath = 'D:\x\keys.zip'
        @(Get-PASUIMediaPaths $state) -join '|' | Should -Be 'D:\Media|D:\x\license.xml|D:\x\keys.zip'
        $state.MediaScanned = $true
        Remove-PASUIMediaSource -State $state -Index 0
        @($state.MediaSources) -join '|' | Should -Be 'D:\x\license.xml'
        $state.MediaScanned | Should -BeFalse
    }
    It 'says for every found item in which added folder or file it lies' {
        $state = New-PASUIState
        $license = Join-Path $TestDrive 'elsewhere\license.xml'
        New-Item -ItemType Directory -Path (Split-Path $license -Parent) -Force | Out-Null
        [IO.File]::WriteAllText($license, '<license/>')
        $null = Add-PASUIMediaSource -State $state -Paths @($media, $license)
        $state.MediaItems = @(Get-PASMediaInventory -Path @($media, $license))
        $state.MediaSelection = Get-PASMediaSelection -Inventory $state.MediaItems
        $state.MediaScanned = $true
        $rows = @(Get-PASUIMediaRows $state)
        ($rows | Where-Object { $_.Kind -eq 'PVWA' }).Source | Should -Be $media
        # CPM lies inside the bundle ZIP of the media folder.
        ($rows | Where-Object { $_.Kind -eq 'CPM' }).Inside | Should -Match '\.zip$'
        ($rows | Where-Object { $_.Kind -eq 'CPM' }).Source | Should -Be $media
        $sources = @(Get-PASUIMediaSourceRows $state)
        $sources.Count | Should -Be 2
        $sources[0].Labels | Should -Contain 'PVWA'
        $sources[1].Count | Should -BeGreaterThan 0
        $sources[1].Labels -join ',' | Should -Match 'license'
        @($sources | Where-Object { $_.Missing }).Count | Should -Be 0
    }
    It 'knows which media the chosen lab needs, and lists that first' {
        $state = New-PASUIState
        $state.MediaItems = @(Get-PASMediaInventory -Path @($media))
        $state.MediaSelection = Get-PASMediaSelection -Inventory $state.MediaItems 3>$null
        $state.MediaScanned = $true
        $state.VaultMode = 'Existing'
        foreach ($type in @($state.Counts.Keys)) {
            $state.Counts[$type] = 0
        }
        $state.Counts.PVWA = 1
        @(Get-PASUIMediaNeeds $state) | Should -Be @('PVWA')
        $state.VaultMode = 'PrimaryDR'
        @(Get-PASUIMediaNeeds $state) | Should -Be @('Vault', 'DR', 'PVWA')
        # PTA needs the PSMP package (the package signing key), the HTML5 Gateway needs PACLI.
        $state.Counts.PTA = 1
        @(Get-PASUIMediaNeeds $state) | Should -Contain 'PSMP'
        $state.Counts.PTA = 0
        $state.Counts.HTML5GW = 1
        @(Get-PASUIMediaNeeds $state) | Should -Contain 'PACLI'
        @(Get-PASUIMissingMedia $state) -join ',' | Should -Match 'HTML5'
        $state.Counts.HTML5GW = 0
        $state.VaultMode = 'Existing'
        $rows = @(Get-PASUIMediaRows $state)
        $rows[0].Kind | Should -Be 'PVWA'
        $rows[0].Needed | Should -BeTrue
        ($rows | Where-Object Kind -eq 'CPM').Needed | Should -BeFalse
        @($rows | Where-Object { $_.Damaged }).Count | Should -Be 0
        @($rows | Where-Object Kind -eq 'RecoveryKey').Count | Should -Be 0
        # A part found in one file has nothing to choose from; the same file found twice is no choice either.
        # A second, different file for the part is one.
        $single = @($rows | Where-Object { $_.Found -and -not $_.Choice -and @($state.MediaItems | Where-Object Component -eq $_.Kind).Count -eq 1 })
        $single.Count | Should -BeGreaterThan 0
        $kind = [string]$single[0].Kind
        $state.MediaItems += @($state.MediaItems | Where-Object Component -eq $kind)[0]
        (Get-PASUIMediaRows $state | Where-Object Kind -eq $kind).Choice | Should -BeFalse
        $state.MediaItems += [pscustomobject]@{ Component = $kind; Name = 'Other-Rls-v14.0.zip'; Version = '14.0'; Path = 'C:\other\Other-Rls-v14.0.zip'; Entry = '' }
        (Get-PASUIMediaRows $state | Where-Object Kind -eq $kind).Choice | Should -BeTrue
    }
    It 'keeps a file chosen by hand over what a later scan finds, until "Use found"' {
        $state = New-PASUIState
        $auto = Get-PASMediaSelection -Inventory @(Get-PASMediaInventory -Path @($media)) 3>$null
        $state.MediaAuto = $auto
        $state.MediaSelection = Merge-PASUIMediaSelection $state $auto
        $own = Join-Path $TestDrive 'own-license'
        New-Item -ItemType Directory $own -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $own 'license.xml'), '<license/>')
        $item = New-PASUIManualMediaItem -Kind 'License' -Path (Join-Path $own 'license.xml') -Items @(Get-PASMediaInventory -Path @($own))
        $item.Path | Should -Be (Join-Path $own 'license.xml')
        Set-PASUIManualMedia -State $state -Kind 'License' -Item $item
        $state.MediaSelection.License.Path | Should -Be $item.Path
        # The next scan chooses on its own again; the hand-chosen file stays on top.
        $state.MediaSelection = Merge-PASUIMediaSelection $state $auto
        $state.MediaSelection.License.Path | Should -Be $item.Path
        (@(Get-PASUIMediaRows $state) | Where-Object Kind -eq 'License').Manual | Should -BeTrue
        Get-PASUICommandText $state | Should -Match ([regex]::Escape("`$media['License'] = '" + $item.Path + "'"))
        Set-PASUIManualMedia -State $state -Kind 'License' -Item $null
        $state.MediaSelection.License.Path | Should -Be $auto.License.Path
    }
    It 'uses a file the inventory does not know by name as the user chose it, but never a missing path' {
        $file = Join-Path $TestDrive 'renamed-server.zip'
        [IO.File]::WriteAllText($file, 'synthetic')
        $item = New-PASUIManualMediaItem -Kind 'Vault' -Path $file -Items @()
        $item.Component | Should -Be 'Vault'
        $item.Path | Should -Be $file
        { New-PASUIManualMediaItem -Kind 'Vault' -Path (Join-Path $TestDrive 'nothing.zip') } | Should -Throw '*Not found*'
    }
    It 'asks a new Vault for its keys folder on the media step, and refuses one that does not exist' {
        # The lab is chosen before the media: the media step knows that the Vault is new.
        $state = New-PASUIState
        $null = Add-PASUIMediaSource -State $state -Paths @($media)
        $state.MediaItems = @(Get-PASMediaInventory -Path @($media))
        $state.MediaSelection = Get-PASMediaSelection -Inventory $state.MediaItems 3>$null
        $state.MediaScanned = $true
        $state.VaultMode | Should -Not -Be 'Existing'
        @(Get-PASUIInputIssues $state 'media') | Should -Contain 'A new Vault needs your Vault keys: enter their folder.'
        @(Get-PASUIInputIssues $state 'lab') -join ' ' | Should -Not -Match 'Vault keys'
        $state.KeysFolder = Join-Path $TestDrive 'no-such-keys'
        @(Get-PASUIInputIssues $state 'media') -join ' ' | Should -Match 'does not exist'
        $state.KeysFolder = $script:keys
        @(Get-PASUIInputIssues $state 'media').Count | Should -Be 0
        Get-PASUICommandText $state | Should -Match ([regex]::Escape("-KeysFolder '" + $script:keys + "'"))
    }
    It 'stops on the media step while something the chosen lab needs was not found' {
        $state = New-PASUIState
        $null = Add-PASUIMediaSource -State $state -Paths @($media)
        $state.MediaItems = @(Get-PASMediaInventory -Path @($media))
        $state.MediaSelection = Get-PASMediaSelection -Inventory $state.MediaItems 3>$null
        $state.MediaScanned = $true
        $state.KeysFolder = $script:keys
        @(Get-PASUIInputIssues $state 'media').Count | Should -Be 0
        # This media has no PTA installer: a lab with PTA cannot go on, and the lab step no longer says so
        # (the media comes after it).
        $state.Counts.PTA = 1
        $issues = @(Get-PASUIInputIssues $state 'media')
        $issues.Count | Should -Be 1
        $issues[0] | Should -Match '^Not found for this lab: .*PTA'
        @(Get-PASUIInputIssues $state 'lab') -join ' ' | Should -Not -Match 'installer|media'
        $state.Counts.PTA = 0
        @(Get-PASUIInputIssues $state 'media').Count | Should -Be 0
    }
    It 'asks for no keys folder when the lab uses an existing Vault' {
        $state = New-PASUIState
        $null = Add-PASUIMediaSource -State $state -Paths @($media)
        $state.MediaItems = @(Get-PASMediaInventory -Path @($media))
        $state.MediaSelection = Get-PASMediaSelection -Inventory $state.MediaItems 3>$null
        $state.MediaScanned = $true
        $state.VaultMode = 'Existing'
        @(Get-PASUIInputIssues $state 'media').Count | Should -Be 0
        @(Get-PASUIInputIssues $state 'lab') -join ' ' | Should -Not -Match 'Vault keys'
        Get-PASUICommandText $state | Should -Not -Match 'KeysFolder'
    }
    It 'marks an added path that does not exist' {
        $state = New-PASUIState
        $gone = Join-Path $TestDrive 'not-there'
        $null = Add-PASUIMediaSource -State $state -Paths @($gone)
        $state.MediaItems = @(Get-PASMediaInventory -Path @($gone))
        $state.MediaScanned = $true
        $state.KeysFolder = $script:keys
        @(Get-PASUIMediaSourceRows $state)[0].Missing | Should -BeTrue
        @(Get-PASUIInputIssues $state 'media').Count | Should -Be 1
    }
    It 'lists the places in an added folder that Windows cannot read, or that are risky, errors first' {
        $state = New-PASUIState
        $root = 'C:\Users\someone\OneDrive\Downloads\PAM'
        $null = Add-PASUIMediaSource -State $state -Paths @($root)
        $issue = {
            param($Path, $Name, $Level, $Message)
            [pscustomobject]@{ Component = 'PathIssue'; Name = $Name; Path = $Path; Entry = ''; Level = $Level; Message = $Message; Damaged = ($Level -eq 'Error') }
        }
        $state.MediaItems = @(
            (& $issue $root 'OneDrive' 'Warning' 'This folder is in OneDrive.'),
            (& $issue ($root + '\PVWA\InstallationAutomation') 'TooLong' 'Error' 'This path is 300 characters long.')
        )
        $state.MediaScanned = $true
        $issues = @(@(Get-PASUIMediaSourceRows $state)[0].Issues)
        $issues.Count | Should -Be 2
        $issues[0].Level | Should -Be 'Error'
        $issues[0].Where | Should -Be 'PVWA\InstallationAutomation'
        $issues[1].Where | Should -Be ''
        Get-PASUIShortTail ('a\' + ('b' * 80) + '\cde') 10 | Should -Be 'cde'
    }
    It 'keeps the choice of a server for CPM when another lab is picked' {
        $state = New-PASUIState
        $state.Colocate = $false
        Set-PASUIPreset $state 'full'
        $state.Colocate | Should -BeFalse
        @(Get-PASUIServerSlots $state | Where-Object { $_.Key -eq 'cpm1' }).Count | Should -Be 1
        Set-PASUIPreset $state 'starter'
        @(Get-PASUIServerSlots $state | ForEach-Object { $_.Key }) -join ',' | Should -Be 'vault,pvwa1,cpm1'
    }
    It 'estimates a lab whose servers are installed at the same time' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'full'
        # Measured on 22 November 2026: 23 minutes.
        Get-PASUIEstimateMinutes $state | Should -BeIn (20..26)
        $state.Domain = 'New'
        Set-PASUIPreset $state 'standard'
        Get-PASUIEstimateMinutes $state | Should -BeIn (18..24)
    }
    It 'adds -Hardening to the PowerShell equivalent only when hardening is switched on' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'starter'
        $state.MediaPath = 'D:\Media'
        $state.KeysFolder = 'D:\VaultKeys'
        $state.Hardening | Should -BeFalse
        $text = Get-PASUICommandText $state
        $text | Should -Not -Match 'Hardening'
        $text | Should -Not -Match 'ControllerAddress|SecurityProfile'
        $state.Hardening = $true
        Get-PASUICommandText $state | Should -Match ([regex]::Escape("-KeysFolder 'D:\VaultKeys' -Hardening"))
    }
    It 'writes the PowerShell equivalent without any password' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'starter'
        Set-PASUISlotValue $state 'vault' 'Password' 'SYNTHETIC_PASSWORD_642'
        $state.Secrets.VaultAdmin = 'SYNTHETIC_PASSWORD_642'
        $state.MediaPath = 'D:\Media'
        $text = Get-PASUICommandText $state
        $text | Should -Match 'New-PASLabConfiguration -Environment MyPAM -VaultMode Primary'
        $text | Should -Match 'Install-PASLab'
        $text | Should -Not -Match 'SYNTHETIC_PASSWORD_642'
    }
}

Describe 'Desktop screens' {
    It 'shows what comes from the user or a server as plain text, and offers to try a failed step again' {
        $state = New-PASUIState
        $state.LabName = '<script>alert(1)</script>'
        $state.Run = [pscustomobject]@{
            RunId = ('a' * 32); Name = '<b>lab</b>'; Status = 'Failed'; Message = '<i>m</i>'
            Components = @([pscustomobject]@{ Id = 'vault'; Type = 'Vault'; Status = 'Failed'; Message = '' })
            Events = @([pscustomobject]@{ TimestampUtc = '2026-11-21T10:00:00Z'; Component = 'vault'; Stage = 'install'; Event = 'TaskFailed'; Level = 'Error'; Status = 'Failed'; Message = '<img src=x>' })
        }
        $page = Get-TestPage $state 'run'
        $page.Text | Should -Match ([regex]::Escape('<b>lab</b>'))
        $page.Text | Should -Match ([regex]::Escape('<img src=x>'))
        $page.Text | Should -Match 'The installation stopped'
        Test-PageControl $page 'act-retry' | Should -BeTrue
        Test-PageControl $page 'act-health' | Should -BeFalse
        (Get-TestPage $state 'lab').Text | Should -Match 'What should the lab have'
    }
    It 'offers to continue, not to run the step again, when the result of a step is unclear' {
        # Lab run 5a508807: lost connectivity made install Unknown after the installer had finished.
        $state = New-PASUIState
        $state.Run = [pscustomobject]@{
            RunId = ('b' * 32); Name = 'lab'; Status = 'Unknown'; Message = 'Unknown: install'
            Components = @([pscustomobject]@{ Id = 'psmp01'; Type = 'PSMP'; Status = 'Unknown'; Message = '' })
            Events = @([pscustomobject]@{ TimestampUtc = '2026-12-10T20:21:54Z'; Component = 'psmp01'; Stage = 'install'; Event = 'TaskUnknown'; Level = 'Error'; Status = 'Unknown'; Message = 'PAExecUnknown: completed check task cleanup is unconfirmed' })
        }
        $page = Get-TestPage $state 'run'
        $page.Text | Should -Match 'does not run the step again'
        $resume = Find-PASUIControl $page.Panel 'act-resume'
        $retry = Find-PASUIControl $page.Panel 'act-retry'
        $resume | Should -Not -BeNullOrEmpty
        $retry | Should -Not -BeNullOrEmpty
        [object]::ReferenceEquals($resume.Style, $script:window.Resources['Primary']) | Should -BeTrue
        [object]::ReferenceEquals($retry.Style, $script:window.Resources['Primary']) | Should -BeFalse
    }
    It 'lists on the media step what the chosen lab needs, with no box to tick, and "Change..." only where there is a choice or a problem' {
        $state = New-PASUIState
        $null = Add-PASUIMediaSource -State $state -Paths @($media)
        # Before anything is added, the step says what this lab needs.
        (Get-TestPage $state 'media').Text | Should -Match 'This lab needs: Vault server, PVWA'
        $state.MediaItems = @(Get-PASMediaInventory -Path @($media))
        $state.MediaSelection = Get-PASMediaSelection -Inventory $state.MediaItems 3>$null
        $state.MediaScanned = $true
        $page = Get-TestPage $state 'media'
        $page.Text | Should -Match 'What this lab needs'
        $page.Text | Should -Match 'Everything this lab needs was found'
        foreach ($id in @('f-keysfolder', 'act-keys-browse')) {
            Test-PageControl $page $id | Should -BeTrue
        }
        # The Lab step decides what the lab has: nothing is ticked here. One good file per part: nothing to change.
        foreach ($id in @('media-all', 'media-use-Vault', 'media-use-PVWA', 'act-media-change-CPM', 'act-media-change-License', 'act-media-change-KeyGen', 'keys-Generate', 'keys-Operator')) {
            Test-PageControl $page $id | Should -BeFalse -Because $id
        }
        $page.Text | Should -Not -Match 'PAKeyGen|PA Key Gen|Key generator'
        # A part the lab does not have is not a row; it is named in one line under the list.
        $state.Counts.PSMP | Should -Be 0
        $page.Text | Should -Match 'Also found, not part of this lab: [^.]*PSMP'
        # A part the lab needs and the media does not hold: marked, with "Change..." to point at its file.
        $state.Counts.PTA = 1
        $page = Get-TestPage $state 'media'
        $page.Text | Should -Match 'missing'
        $page.Text | Should -Match 'Not found for this lab:'
        Test-PageControl $page 'act-media-change-PTA' | Should -BeTrue
        $state.Counts.PTA = 0
        # Two different files for one part: the row offers the choice.
        $state.MediaItems += [pscustomobject]@{ Component = 'CPM'; Name = 'CPM-Rls-v14.0.zip'; Version = '14.0'; Path = 'C:\other\CPM-Rls-v14.0.zip'; Entry = '' }
        $page = Get-TestPage $state 'media'
        Test-PageControl $page 'act-media-change-CPM' | Should -BeTrue
        Test-PageControl $page 'act-media-change-PSM' | Should -BeFalse
        $state.MediaEditing = 'CPM'
        $page = Get-TestPage $state 'media'
        Test-PageControl $page 'f-media-override' | Should -BeTrue
        Test-PageControl $page 'act-media-pick-folder' | Should -BeFalse
        # The keys are asked for a new Vault only.
        $state.VaultMode = 'Existing'
        $page = Get-TestPage $state 'media'
        Test-PageControl $page 'f-keysfolder' | Should -BeFalse
    }
    It 'puts "Use found" under "Change..." for a part chosen by hand, so the row stays one button wide' {
        $state = New-PASUIState
        $null = Add-PASUIMediaSource -State $state -Paths @($media)
        $state.MediaItems = @(Get-PASMediaInventory -Path @($media))
        $state.MediaSelection = Get-PASMediaSelection -Inventory $state.MediaItems 3>$null
        $state.MediaScanned = $true
        $item = New-PASUIManualMediaItem -Kind 'PVWA' -Path $media -Items @([pscustomobject]@{ Component = 'PVWA'; Name = 'PVWA-Rls-v14.2.zip'; Version = '14.2'; Path = $media })
        Set-PASUIManualMedia -State $state -Kind 'PVWA' -Item $item
        $page = Get-TestPage $state 'media'
        $page.Text | Should -Match 'your choice'
        $auto = Find-PASUIControl $page.Panel 'act-media-auto-PVWA'
        $change = Find-PASUIControl $page.Panel 'act-media-change-PVWA'
        $auto | Should -Not -BeNullOrEmpty
        $change | Should -Not -BeNullOrEmpty
        $auto.Parent | Should -Be $change.Parent
        $auto.Parent.Orientation | Should -Be 'Vertical'
        $auto.Parent.Children.IndexOf($auto) | Should -BeGreaterThan $auto.Parent.Children.IndexOf($change)
    }
    It 'shows under the folder why Windows cannot read a place in it' {
        $state = New-PASUIState
        $root = 'C:\PAM'
        $null = Add-PASUIMediaSource -State $state -Paths @($root)
        $state.MediaItems = @([pscustomobject]@{ Component = 'PathIssue'; Name = 'TooLong'; Path = ($root + '\Deep\Folder'); Entry = ''; Level = 'Error'; Message = 'This path is 300 characters long.'; Damaged = $true })
        $state.MediaScanned = $true
        (Get-TestPage $state 'media').Text | Should -Match ([regex]::Escape('In Deep\Folder: This path is 300 characters long.'))
    }
    It 'checks the servers first: the last step shows no summary and its button does not install before the check passed' {
        $state = New-ReadyState
        $state.Preflight = $null
        $page = Get-TestPage $state 'servers'
        $page.Text | Should -Match 'Which servers\?'
        $page.Text | Should -Not -Match 'What will be installed'
        $script:ui.NextText.Text | Should -Be 'Check the servers'
        # A plan that is not valid cannot be installed, whatever the check said.
        $state = New-ReadyState
        $state.Check = @{ Valid = $false; Issues = @('Vault media file is Missing'); Warnings = @() }
        $page = Get-TestPage $state 'servers'
        $page.Text | Should -Not -Match 'What will be installed'
        $script:ui.NextText.Text | Should -Be 'Check the servers'
        # A server with a problem: the problem, no summary, and the button still checks.
        $state = New-ReadyState
        $state.Preflight += [pscustomobject]@{ Server = 'psm01'; Address = '192.0.2.22'; Check = 'TCP port 5986'; Passed = $false; Detail = 'did not answer' }
        $page = Get-TestPage $state 'servers'
        $page.Text | Should -Match 'The servers are not ready'
        $page.Text | Should -Not -Match 'What will be installed'
        $script:ui.NextText.Text | Should -Be 'Check the servers'
    }
    It 'shows what will be installed on the same page once the server check passed, and its button installs' {
        $state = New-ReadyState
        $state.Check.Warnings = @('Existing Vault configured; no new primary Vault will be installed')
        $page = Get-TestPage $state 'servers'
        $page.Text | Should -Match 'Ready to install'
        $page.Text | Should -Match 'The servers are ready\. Nothing has been changed on them yet'
        $page.Text | Should -Match 'What will be installed'
        $page.Text | Should -Match '192\.0\.2\.21'
        $page.Text | Should -Match 'PVWA-Rls-v15\.0\.zip'
        $page.Text | Should -Match 'Takes\s+about \d+ minutes'
        $script:ui.NextText.Text | Should -Be 'Install the lab'
        $script:ui.BtnNext.IsEnabled | Should -BeTrue
        # The form is still there: an entry can be corrected without going back.
        Test-PageControl $page 'srv-pvwa1-addr' | Should -BeTrue
        # The notes of the plan check are not shown, only what must be corrected.
        $page.Text | Should -Not -Match 'Existing Vault configured'
        # The PowerShell commands and every single check are there, behind a button each.
        $page.Text | Should -Not -Match 'New-PASLabConfiguration'
        $script:R['More-commands'].Visibility | Should -Be 'Collapsed'
        $script:R['More-checks'].Visibility | Should -Be 'Collapsed'
        Test-PageControl $page 'more-commands' | Should -BeTrue
        $state.Open['commands'] = $true
        (Get-TestPage $state 'servers').Text | Should -Match 'New-PASLabConfiguration'
        # While the installation is being started the button is locked.
        $state.Starting = @{}
        Show-PASUIBar
        $script:ui.BtnNext.IsEnabled | Should -BeFalse
        # There is no fourth step and no page of its own for the review.
        @(Get-PASUIFlowSteps | ForEach-Object { $_.Id }) | Should -Be @('lab', 'media', 'servers')
    }
    It 'keeps what most labs never need behind "More options" on the page it belongs to' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'standard'
        # The Lab step: the domain and the vendor hardening. Closed while both are the default.
        $page = Get-TestPage $state 'lab'
        $script:R['More-lab'].Visibility | Should -Be 'Collapsed'
        $page.Text | Should -Not -Match 'Apply the vendor hardening'
        $page.Text | Should -Match 'More options: Active Directory, hardening'
        Test-PageControl $page 'more-lab' | Should -BeTrue
        Test-PageControl $page 'f-hardening' | Should -BeFalse
        # Opened, it holds both, and stays open when the page is drawn again.
        $state.Open['lab'] = $true
        $page = Get-TestPage $state 'lab'
        foreach ($id in 'f-hardening', 'domain-None', 'domain-New', 'domain-Existing') {
            Test-PageControl $page $id | Should -BeTrue -Because $id
        }
        $state.Open.Remove('lab')
        # A choice that was made is never hidden: the part is open by itself.
        $state.Hardening = $true
        $page = Get-TestPage $state 'lab'
        $script:R['More-lab'].Visibility | Should -Be 'Visible'
        $page.Text | Should -Match 'Apply the vendor hardening'
        # The Servers step has no hardening choice any more, and asks for no address of this computer.
        $page = Get-TestPage $state 'servers'
        Test-PageControl $page 'f-hardening' | Should -BeFalse
        Test-PageControl $page 'f-controller' | Should -BeFalse
        # There is no Advanced switch anywhere.
        $script:window.FindName('OptAdvanced') | Should -BeNullOrEmpty
        $state.ContainsKey('Advanced') | Should -BeFalse
    }
    It 'shows one compact row per component on the Lab step, with the name of the lab on top' {
        $state = New-PASUIState
        $page = Get-TestPage $state 'lab'
        foreach ($type in 'PVWA', 'CPM', 'PSM', 'PSMP', 'HTML5GW', 'PTA') {
            Test-PageControl $page "cnt-$type-inc" | Should -BeTrue -Because $type
            Test-PageControl $page "cnt-$type-dec" | Should -BeTrue -Because $type
        }
        $page.Text | Should -Match 'PVWA Web portal'
        $page.Text | Should -Match 'PTA Threat analytics \(one per lab\)'
        # The name is the first thing on the page, before the Vault and the components.
        $page.Text.IndexOf('Name of the lab') | Should -BeLessThan $page.Text.IndexOf('Components')
        # A component that is not in the lab cannot go below none; PTA stops at one.
        $state.Counts.PSMP = 0
        $state.Counts.PTA = 1
        $page = Get-TestPage $state 'lab'
        (Find-PASUIControl $page.Panel 'cnt-PSMP-dec').IsEnabled | Should -BeFalse
        (Find-PASUIControl $page.Panel 'cnt-PSMP-inc').IsEnabled | Should -BeTrue
        (Find-PASUIControl $page.Panel 'cnt-PTA-inc').IsEnabled | Should -BeFalse
        # The Vault that exists already is one of the three choices, not a hidden option.
        Test-PageControl $page 'vault-Existing' | Should -BeTrue
    }
    It 'lists the three steps in the navigation once a lab is started, and lets only the reached ones be pressed' {
        $script:S = New-PASUIState
        Show-PASUINav
        @($script:ui.NavItems.Children | Where-Object { [string]$_.Uid -like 'step-*' }).Count | Should -Be 0
        (Find-PASUIControl $script:ui.NavItems 'nav-installations') | Should -Not -BeNullOrEmpty
        $script:S.Screen = 'media'
        Show-PASUINav
        $steps = @($script:ui.NavItems.Children | Where-Object { [string]$_.Uid -like 'step-*' })
        ($steps | ForEach-Object { [string]$_.Uid }) -join ',' | Should -Be 'step-lab,step-media,step-servers'
        # The steps reached so far can be pressed; the one ahead cannot.
        ($steps | ForEach-Object { [string]$_.IsEnabled }) -join ',' | Should -Be 'True,True,False'
        (Find-PASUIControl $script:ui.NavActions 'act-save').IsEnabled | Should -BeTrue
        # While an installation is open, the steps of the lab are not listed.
        $script:S.Screen = 'run'
        Show-PASUINav
        @($script:ui.NavItems.Children | Where-Object { [string]$_.Uid -like 'step-*' }).Count | Should -Be 0
        $script:S.Screen = 'home'
        Show-PASUINav
        @($script:ui.NavItems.Children | Where-Object { [string]$_.Uid -like 'step-*' }).Count | Should -Be 3
    }
    It 'offers to open PVWA when the lab is installed and the window knows where it is' {
        $state = New-PASUIState
        $state.Run = [pscustomobject]@{
            RunId = ('c' * 32); Name = 'lab'; Status = 'Succeeded'; Message = ''
            Components = @([pscustomobject]@{ Id = 'pvwa01'; Type = 'PVWA'; Status = 'Succeeded'; Message = '' })
            Events = @()
        }
        $state.RunPlan = @{ pvwa01 = @{ Address = '192.0.2.21'; Name = 'PVWA01' } }
        $page = Get-TestPage $state 'run'
        Test-PageControl $page 'act-health' | Should -BeTrue
        $open = Find-PASUIControl $page.Panel 'act-open-pvwa'
        $open | Should -Not -BeNullOrEmpty
        [string]$open.ToolTip | Should -Match ([regex]::Escape('https://PVWA01/PasswordVault'))
        $state.RunPlan = @{}
        Test-PageControl (Get-TestPage $state 'run') 'act-open-pvwa' | Should -BeFalse
        # The commands for this installation are behind a button, whatever the state of the run.
        $page = Get-TestPage $state 'run'
        Test-PageControl $page 'more-run' | Should -BeTrue
        $script:R['More-run'].Visibility | Should -Be 'Collapsed'
        $page.Text | Should -Not -Match 'Resume-PASRun'
        Test-PageControl $page 'act-stop' | Should -BeFalse
        $state.Run.Status = 'Running'
        Test-PageControl (Get-TestPage $state 'run') 'act-stop' | Should -BeTrue
    }
    It 'shows only the icons of the navigation when it is collapsed, with the names as tooltips' {
        $script:S = New-PASUIState
        $script:S.Screen = 'lab'
        $script:S.NavCollapsed = $true
        try {
            Show-PASUINav
            $script:ui.Nav.Width | Should -Be 56
            $lab = Find-PASUIControl $script:ui.NavItems 'step-lab'
            [string]$lab.ToolTip | Should -Match 'Lab'
            $script:S.NavCollapsed = $false
            Show-PASUINav
            $script:ui.Nav.Width | Should -Be 232
        } finally {
            $script:S.NavCollapsed = $false
        }
    }
    It 'keeps the page header inside the window at a laptop, a small and the smallest width' {
        $script:S = New-PASUIState
        $script:S.Screen = 'servers'
        $null = Get-TestPage $script:S 'servers'
        Show-PASUIBar
        foreach ($width in @(1280, 900, 520)) {
            $script:S.NavCollapsed = ($width -lt 1100)
            Show-PASUINav
            # Lay the shell out at this width twice: once to fit the header, once with what the fit changed.
            for ($pass = 0; $pass -lt 2; $pass++) {
                $script:ui.Shell.Measure((New-Object Windows.Size($width, 660)))
                $script:ui.Shell.Arrange((New-Object Windows.Rect(0, 0, $width, 660)))
                $narrow = Update-PASUIHeadFit
                $script:ui.Shell.UpdateLayout()
            }
            $narrow | Should -Be ($width -lt 800) -Because "at $width the header drops the buttons the navigation has"
            $bar = $script:ui.Bar
            foreach ($part in @($script:ui.BtnNext, $script:ui.PageTitle)) {
                $part.ActualWidth | Should -BeGreaterThan 0 -Because "at $width the title and Next are shown"
                $left = $part.TransformToAncestor($bar).Transform((New-Object Windows.Point(0, 0))).X
                $left | Should -BeGreaterOrEqual 0 -Because "at $width nothing is pushed out of the header"
                ($left + $part.ActualWidth) | Should -BeLessOrEqual ($bar.ActualWidth + 0.5) -Because "at $width $($part.Name) ($($part.ActualWidth) wide, Content $($script:ui.Content.ActualWidth)) is not pushed out of the header"
            }
        }
        $script:S.NavCollapsed = $false
    }
    It 'says once that finished steps are not repeated when a step failed' {
        $state = New-PASUIState
        $state.Run = [pscustomobject]@{
            RunId = ('b' * 32); Name = 'lab'; Status = 'Failed'; Message = ''
            Components = @([pscustomobject]@{ Id = 'vault'; Type = 'Vault'; Status = 'Failed'; Message = '' })
            Events = @([pscustomobject]@{ TimestampUtc = '2026-11-21T10:00:00Z'; Component = 'vault'; Stage = 'install'; Event = 'TaskFailed'; Level = 'Error'; Status = 'Failed'; Message = 'exit code 1603' })
        }
        $page = Get-TestPage $state 'run'
        $page.Text | Should -Match 'Try this step again'
        ([regex]::Matches($page.Text, 'Steps that are finished are not repeated')).Count | Should -Be 1
    }
    It 'tells in the summary what the planned lab does, not what the tick box says now' {
        # The tick box can change after the lab was planned; Install-PASLab gets the planned lab.
        $state = New-ReadyState
        $state.Hardening = $true
        $state.Configuration = @{ execution = @{ hardening = $false } }
        Test-PASUIPlanHardened $state | Should -BeFalse
        (Get-TestPage $state 'servers').Text | Should -Match 'Hardening\s+off: the servers keep their settings'
        $state.Hardening = $false
        $state.Configuration = @{ execution = @{ hardening = $true } }
        Test-PASUIPlanHardened $state | Should -BeTrue
        (Get-TestPage $state 'servers').Text | Should -Match 'Hardening\s+on: the vendor hardening is applied'
        # No planned lab yet: the form decides.
        $state.Configuration = $null
        Test-PASUIPlanHardened $state | Should -BeFalse
    }
    It 'locks the whole form of the Servers step while the servers are checked' {
        $state = New-PASUIState
        $null = Get-TestPage $state 'servers'
        foreach ($part in 'ServersGrid', 'SharedAccounts', 'VaultFields', 'More-servers') {
            $script:R[$part].IsEnabled | Should -BeTrue -Because $part
        }
        $state.Checking = $true
        $null = Get-TestPage $state 'servers'
        foreach ($part in 'ServersGrid', 'SharedAccounts', 'VaultFields', 'More-servers') {
            $script:R[$part].IsEnabled | Should -BeFalse -Because $part
        }
    }
    It 'gives up background work that only reads when it does not answer in time, and goes on' {
        $script:S = New-PASUIState
        $script:S.Backend = 'Mock'
        $script:taskAnswer = @{ Failure = $null; Completed = $false; Quick = $null }
        # The window's own wrapper (App.ps1) turns an error of a callback into the red message line; the
        # screens here have no window, so an error simply reaches the test.
        function Invoke-PASUISafe {
            param([scriptblock]$Action)
            & $Action
        }
        $started = [DateTime]::UtcNow
        Start-PASUITask -TimeoutSeconds 1 -ScriptBlock {
            Start-Sleep -Seconds 120
        } -OnCompleted {
            $script:taskAnswer.Completed = $true
        } -OnFailed {
            param($failure)
            $script:taskAnswer.Failure = $failure
        }
        $deadline = [DateTime]::UtcNow.AddSeconds(30)
        while (-not $script:taskAnswer.Failure -and [DateTime]::UtcNow -lt $deadline) {
            Wait-PASUIPump 100
        }
        $script:taskAnswer.Failure | Should -Not -BeNullOrEmpty
        ([string]$script:taskAnswer.Failure.Message) | Should -Match 'no answer within 1 seconds'
        $script:taskAnswer.Completed | Should -BeFalse
        ([DateTime]::UtcNow - $started).TotalSeconds | Should -BeLessThan 30
        # Work without a limit, and work that answers in time, still ends the usual way.
        Start-PASUITask -TimeoutSeconds 60 -ScriptBlock {
            'done'
        } -OnCompleted {
            param($result)
            $script:taskAnswer.Quick = @($result)[0]
        }
        $deadline = [DateTime]::UtcNow.AddSeconds(30)
        while (-not $script:taskAnswer.Quick -and [DateTime]::UtcNow -lt $deadline) {
            Wait-PASUIPump 100
        }
        $script:taskAnswer.Quick | Should -Be 'done'
    }
    It 'lists the installations of this computer on the start page' {
        $state = New-PASUIState
        $state.Runs = @([pscustomobject]@{ RunId = ('b' * 32); Name = 'Lab01'; Status = 'Succeeded'; StartedUtc = '2026-11-21T10:00:00Z' })
        $page = Get-TestPage $state 'home'
        $page.Text | Should -Match 'Build a CyberArk PAM lab'
        $page.Text | Should -Match 'Lab01'
        Test-PageControl $page ('run-' + ('b' * 32)) | Should -BeTrue
    }
}

Describe 'Desktop window (simulated installation)' -Skip:($env:OS -ne 'Windows_NT') {
    It 'Start-PASeasyInstall opens the window in its own process and returns at once' {
        # The window process starts and waits. It is found by its start folder and stopped.
        $folder = Join-Path $TestDrive 'start-here'
        New-Item -ItemType Directory -Path $folder | Out-Null
        $saved = @{ Root = $env:PAS_EASY_DATA_ROOT }
        $env:PAS_EASY_DATA_ROOT = Join-Path $TestDrive 'start-data'
        Push-Location $folder
        try {
            $watch = [Diagnostics.Stopwatch]::StartNew()
            Start-PASeasyInstall -Backend Mock
            $watch.Elapsed.TotalSeconds | Should -BeLessThan 30
            $mine = @(Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" | Where-Object { [string]$_.CommandLine -like "*Desktop\App.ps1*" -and [string]$_.CommandLine -like "*start-here*" })
            $mine.Count | Should -BeGreaterThan 0
            (Get-Content -LiteralPath (Join-Path $env:PAS_EASY_DATA_ROOT 'desktop.err.log') -Raw -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
        } finally {
            Pop-Location
            Get-CimInstance Win32_Process | Where-Object { [string]$_.CommandLine -like "*start-here*" -and $_.ProcessId -ne $PID } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
            $env:PAS_EASY_DATA_ROOT = $saved.Root
        }
    }
    It 'walks from the start page to a finished and checked lab' {
        $out = Join-Path $TestDrive 'selftest.out'
        $err = Join-Path $TestDrive 'selftest.err'
        $saved = @{ Seconds = $env:PASUI_MOCK_STAGE_SECONDS }
        $env:PASUI_MOCK_STAGE_SECONDS = '0.05'
        try {
            # Components are added to an existing Vault: the synthetic media has no real Vault installer.
            $scenario = Join-Path $TestDrive 'scenario.json'
            # It walks every screen: the three steps with their "More options", the confirmation, the
            # installation page and, because the window is told to forget the accounts, the accounts dialog
            # before the lab check. The media is added by its path; a second folder is added and removed again;
            # the lab is installed without the vendor hardening, which the summary and the confirmation must say.
            # The lab gets a new domain: its domain controller has no password of its own, so the check and the
            # installation must get the one typed for all Windows servers.
            $extra = Join-Path $TestDrive 'extra-media'
            New-TestZip (Join-Path $extra 'PTA-Installer-Rls-v15.2.2.zip') @('pta_installer.sh')
            @{ media = $media; removedMedia = $extra; labName = 'SelfTest'; preset = 'custom'; existingVault = '192.0.2.5'; keysFolder = $script:keys; forgetAccounts = $true; domain = @{ mode = 'New'; name = 'pam.lab' } } |
                ConvertTo-Json | Set-Content -LiteralPath $scenario -Encoding UTF8
            $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Join-Path $uiRoot 'App.ps1') + '"'), '-Backend', 'Mock',
                '-StartDirectory', ('"' + $TestDrive + '"'), '-SelfTest', ('"' + $scenario + '"'))
            $process = Start-Process powershell.exe -ArgumentList $arguments -RedirectStandardOutput $out -RedirectStandardError $err -PassThru -WindowStyle Hidden
            if (-not $process.WaitForExit(240000)) {
                $process.Kill()
                throw 'The window did not finish its walk within four minutes'
            }
        } finally {
            $env:PASUI_MOCK_STAGE_SECONDS = $saved.Seconds
        }
        $text = (Get-Content -LiteralPath $out -Raw)
        $text | Should -Match 'SELFTEST failures=0' -Because ($text + (Get-Content -LiteralPath $err -Raw))
        $text | Should -Not -Match '(?m)^FAIL'
    }
}

Describe 'Servers form and server check' {
    It 'asks for an account and a password per server and for the Vault passwords, not for one lab password' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'full'
        $page = Get-TestPage $state 'servers'
        foreach ($id in 'srv-vault-user', 'srv-vault-pass', 'srv-dr-pass', 'srv-pvwa1-user', 'srv-psmp1-pass', 'sec-VaultAdmin', 'sec-VaultMaster', 'sec-DRPassword') {
            Test-PageControl $page $id | Should -BeTrue -Because $id
        }
        (Find-PASUIControl $page.Panel 'srv-psmp1-user').Text | Should -Be 'root'
        (Find-PASUIControl $page.Panel 'srv-vault-pass') | Should -BeOfType ([Windows.Controls.PasswordBox])
        $page.Text | Should -Not -Match 'Lab password'
        # The Windows servers of this lab share one account, typed once; the line of a server holds only what
        # differs, and says "as above" while it is empty. The one Linux server has nothing to share.
        foreach ($id in 'all-windows-user', 'all-windows-pass') {
            Test-PageControl $page $id | Should -BeTrue -Because $id
        }
        Test-PageControl $page 'all-linux-user' | Should -BeFalse
        (Find-PASUIControl $page.Panel 'all-windows-user').Text | Should -Be 'Administrator'
        (Find-PASUIControl $page.Panel 'all-windows-pass') | Should -BeOfType ([Windows.Controls.PasswordBox])
        (Find-PASUIControl $page.Panel 'srv-vault-user').Text | Should -Be ''
        $script:R['EmptyHint-srv-vault-user'].Text | Should -Be 'as above'
        $script:R['EmptyHint-srv-vault-user'].Visibility | Should -Be 'Visible'
        $script:R['EmptyHint-srv-vault-pass'].Visibility | Should -Be 'Visible'
        $script:R.ContainsKey('EmptyHint-srv-psmp1-user') | Should -BeFalse
        # The password for all servers reaches the model as a mark only, and counts for each of them.
        (Find-PASUIControl $page.Panel 'all-windows-pass').Password = 'SYNTHETIC_PASSWORD_917'
        $state.Shared.Windows.Password | Should -Be 'set'
        $vaultSlot = Get-PASUIServerSlots $state | Where-Object { $_.Key -eq 'vault' }
        Get-PASUISlotValue $state $vaultSlot 'Password' | Should -Be 'set'
        ($state | ConvertTo-Json -Depth 6 -WarningAction SilentlyContinue) | Should -Not -Match 'SYNTHETIC_PASSWORD_917'
        # A password of its own on the line of a server: the note leaves.
        (Find-PASUIControl $page.Panel 'srv-vault-pass').Password = 'SYNTHETIC_PASSWORD_918'
        $script:R['EmptyHint-srv-vault-pass'].Visibility | Should -Be 'Collapsed'
        (Find-PASUIControl $page.Panel 'srv-vault-pass').Clear()
        $script:R['EmptyHint-srv-vault-pass'].Visibility | Should -Be 'Visible'
        (Find-PASUIControl $page.Panel 'all-windows-pass').Clear()
        $state.Shared.Windows.Password | Should -Be ''
        # An account of its own that was typed before is shown on the line of its server.
        Set-PASUISlotValue $state 'psm1' 'User' 'psmadmin'
        $page = Get-TestPage $state 'servers'
        (Find-PASUIControl $page.Panel 'srv-psm1-user').Text | Should -Be 'psmadmin'
        $script:R['EmptyHint-srv-psm1-user'].Visibility | Should -Be 'Collapsed'
        $state.VaultMode = 'Existing'
        @(Get-PASUIVaultSecrets $state | ForEach-Object { $_.Key }) | Should -Be @('VaultAdmin')
    }
    It 'hands the account of each server to the configuration' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'standard'
        Set-PASUISlotValue $state 'psm1' 'User' 'labadmin'
        (Get-PASUIInstances $state | Where-Object { $_.Type -eq 'PSM' }).Username | Should -Be 'labadmin'
        (Get-PASUIInstances $state | Where-Object { $_.Type -eq 'PVWA' }).Username | Should -Be 'Administrator'
    }
    It 'shows every problem of the server check in words and never the typed passwords' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'starter'
        $state.Preflight = @(
            [pscustomobject]@{ Server = 'vault01'; Address = '192.0.2.11'; Check = 'TCP port 5986'; Passed = $false; Detail = 'WinRM HTTPS port 5986 did not answer within 4 seconds.' }
            [pscustomobject]@{ Server = 'pvwa01'; Address = '192.0.2.12'; Check = 'TCP port 5986'; Passed = $true; Detail = 'answers' })
        $page = Get-TestPage $state 'servers'
        # A password is typed into its box: the model only learns that there is one, the page never shows it.
        (Find-PASUIControl $page.Panel 'srv-vault-pass').Password = 'SYNTHETIC_PASSWORD_642'
        $state.Slots['vault']['Password'] | Should -Be 'set'
        $page = Get-TestPage $state 'servers'
        $page.Text | Should -Match 'The servers are not ready'
        $page.Text | Should -Match '192\.0\.2\.11 vault01'
        $page.Text | Should -Match 'did not answer within 4 seconds'
        $page.Text | Should -Not -Match 'SYNTHETIC_PASSWORD_642'
        ($state | ConvertTo-Json -Depth 6 -WarningAction SilentlyContinue) | Should -Not -Match 'SYNTHETIC_PASSWORD_642'
        $state.Checking = $true
        Show-PASUIBar
        $script:ui.BtnNext.IsEnabled | Should -BeFalse
        $script:ui.NextText.Text | Should -Be 'Checking...'
        (Find-PASUIControl $page.Panel 'srv-vault-pass').Clear()
    }
    It 'says which part of the server check is running' {
        $state = New-PASUIState
        $state.Configuration = @{ hosts = [ordered]@{ a = @{}; b = @{}; c = @{} } }
        $state.Checking = $true
        $state.CheckPhase = 'reach'
        Set-PASUIPreset $state 'starter'
        (Get-TestPage $state 'servers').Text | Should -Match 'part 1 of 2.*the 3 servers answer'
        $state.CheckPhase = 'signin'
        (Get-TestPage $state 'servers').Text | Should -Match 'part 2 of 2.*signing in to the 3 servers'
    }
    It 'counts a step, its restart and its continuation as one step' {
        $events = @()
        foreach ($stage in 'management', 'media-upload', 'preflight', 'extract', 'prerequisites', 'prerequisites-reboot', 'prerequisites-pass2', 'prerequisites-pass2-reboot', 'install') {
            $events += [pscustomobject]@{ Component = 'psm'; Stage = $stage; Event = 'TaskStarted' }
            $events += [pscustomobject]@{ Component = 'psm'; Stage = $stage; Event = 'TaskCompleted' }
        }
        $events += [pscustomobject]@{ Component = 'psm'; Stage = 'install-reboot'; Event = 'TaskStarted' }
        $snapshot = [pscustomobject]@{ Status = 'Running'; Events = $events; Components = @([pscustomobject]@{ Id = 'psm'; Type = 'PSM'; Status = 'Running'; Message = '' }) }
        $row = (Get-PASUIRunProgress -Snapshot $snapshot -Catalog @{ PSM = 10 }).Components[0]
        $row.Total | Should -Be 10
        $row.Done | Should -Be 5
        $row.Current | Should -Be 'install-reboot'
        Get-PASUIStageText 'install-pass2' | Should -Match 'continued after the restart'
        # A step whose own name ends in -reboot stays a step of its own.
        Get-PASUIStepOfStage 'hardening-reboot' @('harden-primary', 'hardening-reboot') | Should -Be 'hardening-reboot'
    }
    It 'keeps the number of steps of a component from the start to the end' {
        $names = @('media-upload', 'preflight', 'install', 'register', 'verify')
        $events = @(
            [pscustomobject]@{ Component = 'cpm'; Stage = 'LocalPreflight'; Event = 'TaskCompleted' }
            [pscustomobject]@{ Component = 'cpm'; Stage = 'pvwa-trust-certificate'; Event = 'TaskCompleted' }
            [pscustomobject]@{ Component = 'cpm'; Stage = 'media-upload'; Event = 'TaskCompleted' }
            [pscustomobject]@{ Component = 'cpm'; Stage = 'preflight'; Event = 'TaskStarted' })
        $components = @(
            [pscustomobject]@{ Id = 'cpm'; Type = 'CPM'; Status = 'Running'; Message = '' }
            [pscustomobject]@{ Id = 'join-web'; Type = 'DomainJoin'; Status = 'Pending'; Message = '' })
        $snapshot = [pscustomobject]@{ Status = 'Running'; Events = $events; Components = $components }
        $catalog = @{ CPM = $names; DomainJoin = @('dns', 'join', 'reboot', 'local-admin', 'verify') }
        $progress = Get-PASUIRunProgress -Snapshot $snapshot -Catalog $catalog
        $progress.Components[0].Done | Should -Be 1
        $progress.Components[0].Total | Should -Be 5
        $progress.Components[1].Total | Should -Be 5
        $progress.Total | Should -Be 10
    }
    It 'says that a component waits for its turn at the Vault' {
        $events = @(
            [pscustomobject]@{ Component = 'psm'; Stage = 'install'; Event = 'TaskCompleted' }
            [pscustomobject]@{ Component = 'psm'; Stage = 'register'; Event = 'VaultWaiting' }
            [pscustomobject]@{ Component = 'pta'; Stage = ''; Event = 'ComponentWaiting' })
        $components = @(
            [pscustomobject]@{ Id = 'psm'; Type = 'PSM'; Status = 'Running'; Message = '' }
            [pscustomobject]@{ Id = 'pta'; Type = 'PTA'; Status = 'Pending'; Message = '' })
        $snapshot = [pscustomobject]@{ Status = 'Running'; Events = $events; Components = $components }
        $rows = (Get-PASUIRunProgress -Snapshot $snapshot -Catalog @{ PSM = 10; PTA = 7 }).Components
        $rows[0].Waiting | Should -Match 'turn at the Vault'
        $rows[1].Waiting | Should -Be 'Waiting for PVWA'
        $state = New-PASUIState
        $state.Run = $snapshot
        $script:Catalog = @{ PSM = 10; PTA = 7 }
        $text = (Get-TestPage $state 'run').Text
        $script:Catalog = @{}
        $text | Should -Match 'Waiting for its turn at the Vault'
        $text | Should -Match 'Waiting for PVWA'
    }

}

Describe 'Fast reachability check before an installation' {
    It 'names the servers that do not answer, within seconds, and starts nothing' {
        $cfg = New-PASLabConfiguration -Environment Unreachable -VaultMode Existing -ExistingVaultAddress 192.0.2.5 -ControllerAddress 198.51.100.250 `
            -Media $script:selection -SecurityProfile Lab -Instances @(@{ Type = 'PVWA'; Name = 'PVWA01'; Address = '192.0.2.33' })
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $problems = @(& (Get-Module -Name PASeasyInstall) { param($c) Get-PASUnreachableServer -Configuration $c -TimeoutSeconds 2 } $cfg)
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 10
        $problems.Count | Should -Be 1
        $problems[0] | Should -Match '192\.0\.2\.33 \(pvwa01\): no answer on WinRM HTTPS port 5986'
        { & (Get-Module -Name PASeasyInstall) { param($c) Assert-PASServersReachable -Configuration $c } $cfg } | Should -Throw '*Nothing was started*192.0.2.33*'
        $rows = @(Test-PASPreflight -Configuration $cfg -ConnectivityOnly)
        @($rows | Where-Object { $_.Check -like 'TCP port*' -and -not $_.Passed }).Count | Should -Be 1
        @($rows | Where-Object { $_.Check -like '*session*' -or $_.Check -like '*sign-in*' }).Count | Should -Be 0
    }
}

Describe 'Server check of a Linux server before its SSH key exists' {
    BeforeAll {
        $script:linuxCfg = New-PASLabConfiguration -Environment LinuxCheck -VaultMode Existing -ExistingVaultAddress 192.0.2.5 -ControllerAddress 198.51.100.250 `
            -Media $script:selection -SecurityProfile Lab -AcceptEula -Instances @(@{ Type = 'PSMP'; Name = 'PSMP01'; Address = '192.0.2.36' })
        $script:linuxPassword = ConvertTo-SecureString 'SYNTHETIC_PASSWORD_731' -AsPlainText -Force
        Mock -ModuleName PASeasyInstall Test-PASTcpPort { $true }
        # ssh-keygen -F: the server is not in a known_hosts file yet.
        Mock -ModuleName PASeasyInstall Invoke-PASNativeQuiet { @{ ExitCode = 1; Output = '' } }
    }
    It 'reports a wrong root password' {
        Mock -ModuleName PASeasyInstall Invoke-PASSshWithPassword { @{ ExitCode = 255; Output = 'root@192.0.2.36: Permission denied (publickey,password).' } }
        $rows = @(Test-PASPreflight -Configuration $script:linuxCfg -LabPassword $script:linuxPassword)
        $row = @($rows | Where-Object { $_.Check -eq 'SSH password sign-in' })
        $row.Count | Should -Be 1
        $row[0].Passed | Should -Be $false
        $row[0].Detail | Should -Match 'Password sign-in as root failed.*Permission denied'
        ($rows | Out-String) | Should -Not -Match 'SYNTHETIC_PASSWORD_731'
    }
    It 'passes with the right password, reads account and distribution, and authorises no key' {
        Mock -ModuleName PASeasyInstall Invoke-PASSshWithPassword { @{ ExitCode = 0; Output = "0`nID=ubuntu`nVERSION_ID=`"24.04`"`nPRETTY_NAME=`"Ubuntu 24.04 LTS`"" } }
        $rows = @(Test-PASPreflight -Configuration $script:linuxCfg -LabPassword $script:linuxPassword)
        @($rows | Where-Object { $_.Check -in @('SSH password sign-in', 'Root account', 'Operating system') -and $_.Passed -eq $true }).Count | Should -Be 3
        Should -Invoke -ModuleName PASeasyInstall Invoke-PASSshWithPassword -Times 1 -Exactly -ParameterFilter {
            $Arguments[-1] -eq 'id -u; cat /etc/os-release' -and ($Arguments -join ' ') -notmatch 'authorized_keys'
        }
    }
    It 'says "not checked" when no password was given' {
        Mock -ModuleName PASeasyInstall Invoke-PASSshWithPassword { throw 'must not be called' }
        $rows = @(Test-PASPreflight -Configuration $script:linuxCfg)
        $row = @($rows | Where-Object { $_.Check -eq 'SSH password sign-in' })
        $row.Count | Should -Be 1
        $row[0].Passed | Should -BeNullOrEmpty
    }
}

Describe '"Who installs": user and company name for the vendor installers' {
    It 'is optional, is kept in the configuration and reaches every Windows component' {
        $plain = New-LabConfig
        $plain.options.Contains('installerName') | Should -BeFalse
        $cfg = New-PASLabConfiguration -Environment WhoLab -VaultMode Existing -ExistingVaultAddress 192.0.2.5 -Media $script:selection -SecurityProfile Lab `
            -InstallerName ' Lab Admin ' -InstallerCompany 'Example & Co. (Lab)' -Instances @(@{ Type = 'PVWA'; Name = 'PVWA01'; Address = '192.0.2.33' })
        $cfg.options.installerName | Should -Be 'Lab Admin'
        $cfg.options.installerCompany | Should -Be 'Example & Co. (Lab)'
        (Test-PASLabConfiguration -Configuration $cfg).Valid | Should -BeTrue
        $inventory = & (Get-Module -Name PASeasyInstall) { param($c) New-PASRuntimeInventory -Config $c -CredentialMap @{} -SkipMediaHash } $cfg
        $inventory.Values.Components['pvwa01'].InstallerName | Should -Be 'Lab Admin'
        $inventory.Values.Components['pvwa01'].InstallerCompany | Should -Be 'Example & Co. (Lab)'
    }
    It 'refuses characters that do not belong into an installer answer file' {
        $cfg = New-PASLabConfiguration -Environment WhoLab -VaultMode Existing -ExistingVaultAddress 192.0.2.5 -Media $script:selection -SecurityProfile Lab `
            -InstallerName "Lab`"Admin" -Instances @(@{ Type = 'PVWA'; Name = 'PVWA01'; Address = '192.0.2.33' })
        $check = Test-PASLabConfiguration -Configuration $cfg
        $check.Valid | Should -BeFalse
        ($check.Issues -join ' ') | Should -Match 'options\.installerName'
    }
    It 'has a field pair for who installs behind "More options" of the Servers step' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'starter'
        $page = Get-TestPage $state 'servers'
        $script:R['More-servers'].Visibility | Should -Be 'Collapsed'
        $page.Text | Should -Not -Match 'Registered company'
        Test-PageControl $page 'more-servers' | Should -BeTrue
        # A value that was given is never hidden.
        $state.InstallerCompany = 'Example Corp'
        $page = Get-TestPage $state 'servers'
        $script:R['More-servers'].Visibility | Should -Be 'Visible'
        Test-PageControl $page 'f-installer-name' | Should -BeTrue
        (Find-PASUIControl $page.Panel 'f-installer-company').Text | Should -Be 'Example Corp'
    }
}

Describe 'A lab with an Active Directory domain' {
    It 'creates a new forest and joins the PVWA, CPM and PSM servers, never the Vault or the Linux server' {
        $cfg = New-PASLabConfiguration -Environment DomLab -VaultMode Primary -PrimaryAddress 192.0.2.31 -ControllerAddress 198.51.100.250 -KeysFolder $script:keys `
            -Media $script:selection -SecurityProfile Lab -AcceptEula -Instances $script:lab `
            -DomainMode New -DomainName pam.lab -DomainControllerAddress 192.0.2.40
        $cfg.activeDirectory.mode | Should -Be 'Create'
        $cfg.activeDirectory.domain | Should -Be 'pam.lab'
        $cfg.activeDirectory.joinUser | Should -Be 'PAM\Administrator'
        $cfg.hosts['dc01'].address | Should -Be '192.0.2.40'
        @($cfg.activeDirectory.join).Count | Should -Be 3
        @($cfg.activeDirectory.join) | Should -Not -Contain 'vault01'
        @($cfg.activeDirectory.join | Where-Object { $cfg.hosts[$_].os -ne 'Windows' }).Count | Should -Be 0
        $check = Test-PASLabConfiguration -Configuration $cfg
        $check.Issues | Should -BeNullOrEmpty
        $plan = Get-PASLabPlan -Configuration $cfg
        $plan.Items[0].Type | Should -Be 'AD'
        @($plan.DomainJoins).Count | Should -Be 3
        $keys = @(Get-PASCredentialRequirement -Configuration $cfg | ForEach-Object { $_.Key })
        foreach ($key in @('dc01', 'ADSafeMode', 'DomainJoinPassword', 'PSMDomainInstaller')) {
            $keys | Should -Contain $key
        }
    }
    It 'uses an existing domain through one of its DNS servers' {
        $instances = @(@{ Type = 'PVWA'; Name = 'PVWA01'; Address = '192.0.2.33' })
        $cfg = New-PASLabConfiguration -Environment DomLab -VaultMode Existing -ExistingVaultAddress 192.0.2.5 -Media $script:selection -SecurityProfile Lab `
            -Instances $instances -DomainMode Existing -DomainName corp.example -DomainControllerAddress 192.0.2.40 -DomainUsername 'CORP\joiner'
        $cfg.activeDirectory.mode | Should -Be 'Existing'
        $cfg.activeDirectory.joinUser | Should -Be 'CORP\joiner'
        @($cfg.activeDirectory.dnsServers) | Should -Be @('192.0.2.40')
        @($cfg.components | Where-Object { $_.type -eq 'AD' }).Count | Should -Be 0
        (Test-PASLabConfiguration -Configuration $cfg).Issues | Should -BeNullOrEmpty
        $missing = New-PASLabConfiguration -Environment DomLab -VaultMode Existing -ExistingVaultAddress 192.0.2.5 -Media $script:selection -SecurityProfile Lab `
            -Instances $instances -DomainMode Existing -DomainName corp.example
        ((Test-PASLabConfiguration -Configuration $missing).Issues -join ' ') | Should -Match 'DNS servers'
    }
    It 'leaves a lab without a domain as it was' {
        $cfg = New-LabConfig
        $cfg.activeDirectory.mode | Should -Be 'None'
        @($cfg.activeDirectory.join).Count | Should -Be 0
    }
}

Describe 'Desktop: a lab with a domain' {
    It 'adds one server line for a new domain and none without a domain' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'standard'
        $before = @(Get-PASUIServerSlots $state).Count
        $page = Get-TestPage $state 'lab'
        # The domain is behind "More options" of the Lab step, closed while there is none.
        Test-PageControl $page 'domain-New' | Should -BeFalse
        $script:R['More-lab'].Visibility | Should -Be 'Collapsed'
        Test-PageControl $page 'more-lab' | Should -BeTrue
        Test-PageControl $page 'f-domainname' | Should -BeFalse
        $state.Domain = 'New'
        $slots = @(Get-PASUIServerSlots $state)
        $slots.Count | Should -Be ($before + 1)
        $slots[0].Key | Should -Be 'dc'
        @(Get-PASUIInstances $state | Where-Object { $_.Type -eq 'AD' }).Count | Should -Be 0
        (Find-PASUIControl (Get-TestPage $state 'lab').Panel 'f-domainname').Text | Should -Be 'pam.lab'
        $script:R['More-lab'].Visibility | Should -Be 'Visible'
        $page = Get-TestPage $state 'servers'
        Test-PageControl $page 'srv-dc-addr' | Should -BeTrue
        $page.Text | Should -Match 'restore mode password'
        Get-PASUICommandText $state | Should -Match '-DomainMode New -DomainName pam\.lab'
    }
    It 'asks for the domain name and offers a line for an existing domain' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'standard'
        $state.Domain = 'Existing'
        $state.DomainName = 'nodots'
        (Get-PASUIInputIssues $state 'lab') -join ' ' | Should -Match 'DNS name of the domain'
        $state.DomainName = 'corp.example'
        (Get-PASUIInputIssues $state 'lab') -join ' ' | Should -Not -Match 'DNS name of the domain'
        Test-PageControl (Get-TestPage $state 'servers') 'srv-domain-addr' | Should -BeTrue
        (Get-PASUIInputIssues $state 'servers') -join ' ' | Should -Match 'address of the Existing domain'
    }
}

Describe 'HTML5 Gateway' {
    BeforeAll {
        $gatewayMedia = Join-Path $TestDrive 'gw-media'
        New-TestZip (Join-Path $gatewayMedia 'HTML5 Gateway-Rls-15.0.zip') @('HTML5 Gateway-Rls-15.0/PSMGWDocker/html5_console.sh')
        $script:gatewayInventory = @($script:inventory) + @(Get-PASMediaInventory -Path $gatewayMedia)
        $script:gatewaySelection = Get-PASMediaSelection -Inventory $script:gatewayInventory
        $script:gatewayLab = @(@{ Type = 'PVWA'; Name = 'PAS-PVWA'; Address = '192.0.2.33' }, @{ Type = 'PSM'; Name = 'PAS-PSM'; Address = '192.0.2.35' },
            @{ Type = 'PSMP'; Name = 'pas-psmp'; Address = '192.0.2.36' }, @{ Type = 'HTML5GW'; Name = 'pas-psmp'; Address = '192.0.2.36' })
    }
    It 'is found in the media folder, with a version also without the letter v' {
        $item = @($script:gatewayInventory | Where-Object Component -eq 'HTML5GW')
        $item.Count | Should -Be 1
        $item[0].Version | Should -Be '15.0'
        $script:gatewaySelection.ContainsKey('HTML5GW') | Should -BeTrue
    }
    It 'shares the PSMP server, comes after PVWA and PSM, and trusts the lab PVWA' {
        $cfg = New-PASLabConfiguration -Environment GwLab -VaultMode Primary -PrimaryAddress 192.0.2.31 -ControllerAddress 198.51.100.250 -KeysFolder $script:keys `
            -Media $script:gatewaySelection -SecurityProfile Lab -AcceptEula -Instances $script:gatewayLab
        (Test-PASLabConfiguration -Configuration $cfg).Issues | Should -BeNullOrEmpty
        $gateway = @($cfg.components | Where-Object type -eq 'HTML5GW')[0]
        $psmp = @($cfg.components | Where-Object type -eq 'PSMP')[0]
        $gateway.host | Should -Be $psmp.host
        $gateway.options.pvwaTrustFrom | Should -Be 'pas-pvwa'
        [string]$cfg.options.pacliPackage | Should -Match 'PACLI-Rls'
        $plan = Get-PASLabPlan -Configuration $cfg
        $plan.Items[-1].Type | Should -Be 'HTML5GW'
        $plan.Items[-1].DependsOn | Should -Contain 'pas-pvwa'
        $plan.Items[-1].DependsOn | Should -Contain 'pas-psm'
        @(Get-PASStageCatalog -Component HTML5GW | ForEach-Object Stage) | Should -Be @('media-upload', 'preflight', 'extract', 'prerequisites', 'install', 'verify')
    }
    It 'needs the license agreement and a PVWA in the same lab' {
        $noEula = New-PASLabConfiguration -Environment GwLab -VaultMode Primary -PrimaryAddress 192.0.2.31 -ControllerAddress 198.51.100.250 -KeysFolder $script:keys `
            -Media $script:gatewaySelection -SecurityProfile Lab -Instances @($script:gatewayLab | Where-Object { $_.Type -ne 'PSMP' })
        ((Test-PASLabConfiguration -Configuration $noEula).Issues -join ' ') | Should -Match 'license agreement.*HTML5 Gateway'
        $noPvwa = New-PASLabConfiguration -Environment GwLab -VaultMode Existing -ExistingVaultAddress 192.0.2.5 -Media $script:gatewaySelection -SecurityProfile Lab -AcceptEula `
            -Instances @(@{ Type = 'HTML5GW'; Name = 'gw01'; Address = '192.0.2.36' })
        ((Test-PASLabConfiguration -Configuration $noPvwa).Issues -join ' ') | Should -Match 'needs a PVWA in the same lab'
    }
    It 'is one more component in the window, on the PSMP server when there is one' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'full'
        $state.Counts['HTML5GW'] = 1
        $slots = @(Get-PASUIServerSlots $state)
        @($slots | Where-Object { $_.Types -contains 'HTML5GW' }).Count | Should -Be 1
        ($slots | Where-Object { $_.Types -contains 'HTML5GW' }).Roles | Should -Be 'PSMP + HTML5 Gateway'
        @(Get-PASUIInstances $state | Where-Object Type -eq 'HTML5GW').Count | Should -Be 1
        $state.Counts.PSMP = 0
        (@(Get-PASUIServerSlots $state) | Where-Object { $_.Types -contains 'HTML5GW' }).Roles | Should -Be 'HTML5 Gateway'
        Test-PageControl (Get-TestPage $state 'lab') 'cnt-HTML5GW-inc' | Should -BeTrue
    }
}

Describe 'PTA' {
    BeforeAll {
        $ptaMedia = Join-Path $TestDrive 'pta-media'
        New-TestZip (Join-Path $ptaMedia 'PTA-Installer-Rls-v15.2.2.zip') @('pta_installer.sh', 'pta-15.2.2.tgz')
        New-TestZip (Join-Path $ptaMedia 'PTA-Upgrade-Rls-v15.2.2.zip') @('x')
        New-TestZip (Join-Path $ptaMedia 'PrivilegedSessionManagerSSHProxy-RHELinux9-Intel64-Rls-v15.2.1.zip') @('CARKpsmp-15.2.1.24.x86_64.rpm', 'RPM-GPG-KEY-CyberArk')
        $script:ptaInventory = @($script:inventory | Where-Object { $_.Component -ne 'PSMP' }) + @(Get-PASMediaInventory -Path $ptaMedia)
        $script:ptaSelection = Get-PASMediaSelection -Inventory $script:ptaInventory
        $script:ptaLab = @(@{ Type = 'PVWA'; Name = 'PAS-PVWA'; Address = '192.0.2.33' }, @{ Type = 'PTA'; Name = 'pta01'; Address = '192.0.2.37'; VaultTimezone = 'Europe/Berlin' })
        $script:SavedPtaDataRoot = $env:PAS_EASY_DATA_ROOT
    }
    It 'finds the installer package, not the upgrade package' {
        $items = @($script:ptaInventory | Where-Object Component -eq 'PTA')
        $items.Count | Should -Be 1
        $items[0].Name | Should -Be 'PTA-Installer-Rls-v15.2.2.zip'
        $items[0].Version | Should -Be '15.2.2'
    }
    It 'warns about a second PTA and refuses to install it' {
        $two = $script:ptaLab + @(@{ Type = 'PTA'; Name = 'pta02'; Address = '192.0.2.38' })
        $cfg = New-PASLabConfiguration -Environment PtaTwo -VaultMode Primary -PrimaryAddress 192.0.2.31 -ControllerAddress 198.51.100.250 -KeysFolder $script:keys `
            -Media $script:ptaSelection -SecurityProfile Lab -AcceptEula -Instances $two
        $check = Test-PASLabConfiguration -Configuration $cfg
        $check.Issues | Should -BeNullOrEmpty
        ($check.Warnings -join ' ') | Should -Match 'Only one PTA server is supported'
        # A plan can still be read (an installation started before this rule is opened and finished).
        @((Get-PASLabPlan -Configuration $cfg).Items | Where-Object Type -eq 'PTA').Count | Should -Be 2
        { & (Get-Module -Name PASeasyInstall) { param($c) Start-PASDeployment -Configuration $c -PlanOnly } $cfg } | Should -Throw '*Only one PTA server is supported*'
    }
    It 'takes the signing key from the PSMP package, comes last and gets the Vault time zone' {
        $cfg = New-PASLabConfiguration -Environment PtaLab -VaultMode Primary -PrimaryAddress 192.0.2.31 -ControllerAddress 198.51.100.250 -KeysFolder $script:keys `
            -Media $script:ptaSelection -SecurityProfile Lab -AcceptEula -Instances $script:ptaLab
        $check = Test-PASLabConfiguration -Configuration $cfg
        $check.Issues | Should -BeNullOrEmpty
        ($check.Warnings -join ' ') | Should -Not -Match 'assumes that the Vault server runs in UTC'
        [IO.Path]::GetFileName([string]$cfg.options.cyberArkRpmKey) | Should -Be 'RPM-GPG-KEY-CyberArk'
        Test-Path -LiteralPath $cfg.options.cyberArkRpmKey | Should -BeTrue
        $pta = @($cfg.components | Where-Object type -eq 'PTA')[0]
        $pta.options.vaultTimezone | Should -Be 'Europe/Berlin'
        $pta.options.pvwaTrustFrom | Should -Be 'pas-pvwa'
        $plan = Get-PASLabPlan -Configuration $cfg
        $plan.Items[-1].Type | Should -Be 'PTA'
        $inventory = & (Get-Module -Name PASeasyInstall) { param($c) New-PASRuntimeInventory -Config $c -CredentialMap @{} -SkipMediaHash -ComponentId 'pta01' } $cfg
        $settings = $inventory.Values.Components['pta01']
        $settings.PvwaHost | Should -Be 'PAS-PVWA'
        $settings.PvwaAddress | Should -Be '192.0.2.33'
        $settings.VaultTimezone | Should -Be 'Europe/Berlin'
        $settings.RpmKeyTarget | Should -Be '/opt/paeasyinstall/media/pta01/RPM-GPG-KEY-CyberArk'
    }
    It 'names what is missing: the license agreement, a PVWA, the signing key; and warns about UTC' {
        $bare = New-PASLabConfiguration -Environment PtaLab -VaultMode Existing -ExistingVaultAddress 192.0.2.5 -Media ($script:ptaSelection.Clone()) -SecurityProfile Lab `
            -Instances @(@{ Type = 'PTA'; Name = 'pta01'; Address = '192.0.2.37' })
        $text = (Test-PASLabConfiguration -Configuration $bare).Issues -join ' '
        $text | Should -Match 'license agreement \(EULA\) for PTA'
        $text | Should -Match 'needs a PVWA in the same lab'
        $noKey = $script:ptaSelection.Clone()
        $noKey.Remove('PSMP')
        $cfg = New-PASLabConfiguration -Environment PtaLab -VaultMode Primary -PrimaryAddress 192.0.2.31 -ControllerAddress 198.51.100.250 -KeysFolder $script:keys `
            -Media $noKey -SecurityProfile Lab -AcceptEula -Instances @(@{ Type = 'PVWA'; Name = 'PAS-PVWA'; Address = '192.0.2.33' }, @{ Type = 'PTA'; Name = 'pta01'; Address = '192.0.2.37' })
        $check = Test-PASLabConfiguration -Configuration $cfg
        ($check.Issues -join ' ') | Should -Match 'needs a PSMP package in the media folder'
        ($check.Warnings -join ' ') | Should -Match 'assumes that the Vault server runs in UTC'
    }
    It 'is one more component in the window, on its own Linux server' {
        $state = New-PASUIState
        Set-PASUIPreset $state 'standard'
        $state.Counts['PTA'] = 1
        $state.VaultTimezone = 'Europe/Berlin'
        $slot = @(Get-PASUIServerSlots $state | Where-Object { $_.Types -contains 'PTA' })
        $slot.Count | Should -Be 1
        $slot[0].Os | Should -Be 'Linux'
        (Get-PASUIInstances $state | Where-Object Type -eq 'PTA').VaultTimezone | Should -Be 'Europe/Berlin'
        $state.Preset = 'custom'
        Test-PageControl (Get-TestPage $state 'lab') 'cnt-PTA-inc' | Should -BeTrue
        (Find-PASUIControl (Get-TestPage $state 'servers').Panel 'f-vault-timezone').Text | Should -Be 'Europe/Berlin'
        (Get-PASUIInputIssues $state 'servers') -join ' ' | Should -Match 'license agreement of the Linux installers'
    }
}
