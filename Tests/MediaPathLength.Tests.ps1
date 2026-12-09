# Media in a place Windows cannot read (a path over 259 characters without long paths) is reported with its
# reason instead of vanishing, and a risky place (a long folder, OneDrive) gets a warning. Measured on Windows
# Server 2022 with LongPathsEnabled = 0: such files cannot be listed, hashed or opened by Windows PowerShell 5.1.
BeforeAll {
    $env:PAS_EASY_DATA_ROOT = Join-Path $TestDrive 'data'
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-PASTestModule
    . (Get-PASTestPrivateProxy)
    function New-TestFile([string]$Path) {
        # Created through the \\?\ form, so the fixture can be made on a machine without long paths.
        $dir = [IO.Path]::GetDirectoryName($Path)
        [void][IO.Directory]::CreateDirectory('\\?\' + $dir)
        [IO.File]::WriteAllText('\\?\' + $Path, 'synthetic')
    }
    $script:media = Join-Path $TestDrive 'm'
    New-TestFile (Join-Path $script:media 'Server-Rls-v15.2.5.158.zip')
    # Three folders below the media folder (the inventory looks four levels deep), the last one past 247.
    $length = [int][Math]::Ceiling((256 - $script:media.Length) / 3) - 1
    $segment = 'Extracted Privileged Access Manager Self-Hosted bundle ' + ('x' * 200)
    $segment = $segment.Substring(0, [Math]::Max(12, $length))
    $script:deep = $script:media
    foreach ($i in 1..3) {
        $script:deep = Join-Path $script:deep $segment
    }
    New-TestFile (Join-Path $script:deep 'Password Vault Web Access-Rls-v15.2.3.zip')
}
AfterAll {
    $long = '\\?\' + (Join-Path $script:media ($script:deep.Substring($script:media.Length + 1) -split '\\')[0])
    if ([IO.Directory]::Exists($long)) {
        [IO.Directory]::Delete($long, $true)
    }
}

Describe 'Media in a path that is too long for Windows' {
    It 'is reported with its reason when long paths are off, and the rest is still found' {
        $script:deep.Length | Should -BeGreaterThan 247
        Mock -ModuleName PASeasyInstall Test-PASLongPathsEnabled { $false }
        $items = @(Get-PASMediaInventory -Path $script:media)
        $tooLong = @($items | Where-Object { $_.Component -eq 'PathIssue' -and $_.Name -eq 'TooLong' })
        $tooLong.Count | Should -Be 1
        $tooLong[0].Level | Should -Be 'Error'
        $tooLong[0].Path | Should -Be $script:deep
        $tooLong[0].Message | Should -BeLike ('This path is ' + $script:deep.Length + ' characters long*C:\CyberArkMedia*')
        @($items | Where-Object Component -eq 'Vault').Count | Should -Be 1
        @($items | Where-Object Component -eq 'PVWA').Count | Should -Be 0
    }
    It 'is read normally when long paths are on' {
        # Windows itself must read the long path: a mock of the setting cannot do that on a machine without it.
        $setting = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -Name LongPathsEnabled -ErrorAction SilentlyContinue
        if (-not $setting -or [int]$setting.LongPathsEnabled -ne 1) {
            Set-ItResult -Skipped -Because 'Windows long paths are off on this machine (LongPathsEnabled is not 1)'
            return
        }
        Mock -ModuleName PASeasyInstall Test-PASLongPathsEnabled { $true }
        $items = @(Get-PASMediaInventory -Path $script:media)
        @($items | Where-Object Component -eq 'PVWA').Count | Should -Be 1
        @($items | Where-Object { $_.Component -eq 'PathIssue' -and $_.Level -eq 'Error' }).Count | Should -Be 0
    }
    It 'refuses the install with the reason instead of reporting missing media' {
        Mock -ModuleName PASeasyInstall Test-PASLongPathsEnabled { $false }
        $folder = $script:media
        $dataRoot = Join-Path $TestDrive 'resolve-data'
        {
            & (Get-Module -Name PASeasyInstall) {
                param($folder, $dataRoot)
                $mediaProfile = [pscustomobject]@{ Mode = 'Primary'; MediaPath = $folder; MediaOverrides = @{} }
                Resolve-PASMediaProfile -Profile $mediaProfile -DataRoot $dataRoot
            } $folder $dataRoot
        } | Should -Throw '*Media path problem at*characters long*long paths are not turned on*'
    }
    It 'refuses a single media file whose own path is too long, by the file limit' {
        $file = 'C:\' + ('f' * 250) + '.zip'
        Mock -ModuleName PASeasyInstall Test-PASLongPathsEnabled { $false }
        $issues = @(Get-PASMediaInventory -Path $file | Where-Object Name -eq 'TooLong')
        $issues.Count | Should -Be 0
        $file = 'C:\' + ('f' * 260) + '.zip'
        $issues = @(Get-PASMediaInventory -Path $file | Where-Object Name -eq 'TooLong')
        $issues.Count | Should -Be 1
        $issues[0].Message | Should -BeLike '*at most 259 characters*'
    }
}

Describe 'Media in a risky place' {
    It 'warns about a media folder longer than 80 characters, not about a short one' {
        @(Get-PASMediaRootIssues -Path 'C:\CyberArkMedia').Count | Should -Be 0
        $long = 'C:\Users\someone\OneDrive - Example\Downloads\Privileged Access Manager Self-Hosted-15.2 (1)'
        $issues = @(Get-PASMediaRootIssues -Path $long | Where-Object Name -eq 'LongFolder')
        $issues.Count | Should -Be 1
        $issues[0].Level | Should -Be 'Warning'
        $issues[0].Message | Should -BeLike ('This path is ' + $long.Length + ' characters long*')
    }
    It 'warns about a folder inside OneDrive, and only inside it' {
        $saved = $env:OneDrive
        try {
            $env:OneDrive = 'C:\Users\someone\OneDrive'
            @(Get-PASMediaRootIssues -Path 'C:\Users\someone\OneDrive\Media' | Where-Object Name -eq 'OneDrive').Count | Should -Be 1
            @(Get-PASMediaRootIssues -Path 'C:\Users\someone\OneDriveBackup\Media' | Where-Object Name -eq 'OneDrive').Count | Should -Be 0
        } finally {
            $env:OneDrive = $saved
        }
    }
    It 'never chooses a path issue as media' {
        Mock -ModuleName PASeasyInstall Test-PASLongPathsEnabled { $false }
        $selection = Get-PASMediaInventory -Path $script:media | Get-PASMediaSelection
        [string]$selection['Vault'].Path | Should -BeLike '*Server-Rls-v15.2.5.158.zip'
        $selection.ContainsKey('PathIssue') | Should -BeFalse
    }
}

Describe 'A media folder that cannot be listed' {
    It 'is reported instead of being skipped in silence' {
        $locked = Join-Path $TestDrive 'locked'
        New-TestFile (Join-Path $locked 'CPM-Rls-v15.2.3.zip')
        $me = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $deny = New-Object Security.AccessControl.FileSystemAccessRule($me, 'ListDirectory', 'Deny')
        $acl = Get-Acl -LiteralPath $locked
        $acl.AddAccessRule($deny)
        Set-Acl -LiteralPath $locked -AclObject $acl
        try {
            $items = @(Get-PASMediaInventory -Path $locked)
            $unreadable = @($items | Where-Object Name -eq 'Unreadable')
            $unreadable.Count | Should -Be 1
            $unreadable[0].Level | Should -Be 'Error'
            $unreadable[0].Message | Should -BeLike 'This folder could not be read completely: *'
        } finally {
            $acl = Get-Acl -LiteralPath $locked
            [void]$acl.RemoveAccessRule($deny)
            Set-Acl -LiteralPath $locked -AclObject $acl
        }
    }
}
