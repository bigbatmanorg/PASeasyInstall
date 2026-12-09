# Installer media identification by file name. Pure PowerShell (5.1 + 7), read-only:
# folders are walked, and ZIP files are inspected through their central directory only
# (nothing is extracted, so a 5 GB bundle is classified instantly).
# These are the private helpers of the public commands Get-PASMediaInventory and Get-PASMediaSelection
# (Public folder): the classification table, version/variant parsing and the ZIP reader.

$script:PASMediaRules = @(
    # Component, regex on the file/entry base name. First match wins; order matters.
    @{
        C = 'Ignore'
        R = '(?i)ansible|upgrade|add-ons|docs|documentation|replicate|exportvaultdata|remote control|signed dna|self-hosted_on'
    }
    @{C = 'Vault'; R = '(?i)^server-rls-v' }
    @{C = 'PACLI'; R = '(?i)^pacli-rls-v' }
    @{C = 'DR'; R = '(?i)^disaster recovery-rls-v' }
    @{C = 'KeyGen'; R = '(?i)^pa key gen-rls-v' }
    # An unpacked PA Key Gen folder (its DLLs are taken from next to it; never a lone PAKeyGen.exe from a ZIP).
    @{C = 'KeyGen'; R = '(?i)^pakeygen\.exe$' }
    @{C = 'PVWA'; R = '(?i)^(password vault web access|pvwa)-rls-v' }
    @{C = 'CPM'; R = '(?i)^(central policy manager|cpm)-rls-v' }
    @{C = 'PSM'; R = '(?i)^(privileged session manager|psm)-rls-v' }
    @{C = 'PSMP'; R = '(?i)^privilegedsessionmanagersshproxy-' }
    @{C = 'HTML5GW'; R = '(?i)^html5 gateway-rls-' }
    @{C = 'PTA'; R = '(?i)^pta-installer-rls-' }
    @{C = 'License'; R = '(?i)licen[cs]e.*\.xml$' }
    # Needed by the Vault install, found by the backend in the media folder; not a selectable installer.
    @{C = 'Prerequisite'; R = '(?i)^(vc_redist\.(x86|x64)|vcredist_x86(_2013)?)\.exe$' }
)
$script:PASMediaInstallable = @('Vault', 'PACLI', 'DR', 'KeyGen', 'PVWA', 'CPM', 'PSM', 'PSMP', 'HTML5GW', 'PTA', 'License')

# Windows path limits (MAX_PATH): a file path of at most 259 characters, a folder path of at most 247, unless
# long paths are turned on (LongPathsEnabled). Without them, Windows PowerShell 5.1 cannot list, hash or open
# anything deeper: measured on Windows Server 2022, the files are simply "not found".
$script:PASMaxFilePath = 259
$script:PASMaxFolderPath = 247
# A media folder longer than this gets a warning. Measured on the PAM Self-Hosted 15.2 bundle: its installers,
# once extracted, reach 169 characters below the folder they are extracted into (PSM: 78 + 94), so a folder
# of more than about 90 characters leaves no room. Explorer's own ZIP extraction ignores long paths even
# when Windows allows them and drops what does not fit.
$script:PASMediaFolderWarnLength = 80

function Test-PASLongPathsEnabled {
    $value = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -Name 'LongPathsEnabled' -ErrorAction SilentlyContinue
    return ($null -ne $value -and [int]$value.LongPathsEnabled -eq 1)
}

function New-PASMediaPathIssue {
    # A media inventory item that is not an installer: a place that cannot be read (Level Error) or that is
    # likely to cause trouble (Level Warning). Name is the reason: TooLong, Unreadable, LongFolder, OneDrive.
    param([string]$Path, [string]$Reason, [ValidateSet('Error', 'Warning')][string]$Level, [string]$Message)
    [pscustomobject]@{
        Component = 'PathIssue'
        Name = $Reason
        Version = ''
        Variant = ''
        Path = $Path
        Entry = ''
        Source = $Path
        Container = 'File'
        Damaged = ($Level -eq 'Error')
        Level = $Level
        Message = $Message
    }
}

function Get-PASMediaTooLongIssue {
    # The issue for one file or folder that Windows cannot reach because of its length; $null when it can.
    param([string]$Path, [bool]$Folder, [bool]$LongPaths)
    $limit = $script:PASMaxFilePath
    if ($Folder) {
        $limit = $script:PASMaxFolderPath
    }
    if ($LongPaths -or $Path.Length -le $limit) {
        return $null
    }
    $message = 'This path is ' + $Path.Length + ' characters long. Windows reads at most ' + $limit +
    ' characters here because long paths are not turned on, so what is in it is not found. Move or extract the media to a short folder, such as C:\CyberArkMedia.'
    return (New-PASMediaPathIssue -Path $Path -Reason 'TooLong' -Level 'Error' -Message $message)
}

function Get-PASMediaRootIssues {
    # Warnings about a folder or file that was given as media: a long path, or a place inside OneDrive.
    param([string]$Path)
    $issues = @()
    $full = $Path
    try {
        $full = [IO.Path]::GetFullPath($Path)
    } catch {
        $full = $Path
    }
    if ($full.Length -gt $script:PASMediaFolderWarnLength) {
        $message = 'This path is ' + $full.Length + ' characters long. The installers of a CyberArk bundle add up to about 170 characters below the folder they are extracted into, and Windows allows 259: extracting here can drop files without a clear error. Use a short folder, such as C:\CyberArkMedia.'
        $issues += New-PASMediaPathIssue -Path $Path -Reason 'LongFolder' -Level 'Warning' -Message $message
    }
    foreach ($root in @($env:OneDrive, $env:OneDriveCommercial, $env:OneDriveConsumer)) {
        if (-not $root) {
            continue
        }
        $base = $root.TrimEnd([char]92)
        if ($full -ieq $base -or $full.StartsWith($base + [char]92, [StringComparison]::OrdinalIgnoreCase)) {
            $message = 'This folder is in OneDrive. Files that are kept only online are downloaded while they are read, and the long paths of OneDrive folders often break extraction. Copy the media to a local folder, such as C:\CyberArkMedia.'
            $issues += New-PASMediaPathIssue -Path $Path -Reason 'OneDrive' -Level 'Warning' -Message $message
            break
        }
    }
    return @($issues)
}

function Get-PASMediaPathIssues {
    # Every path issue below a media folder or file: the root warnings, then each file or folder that is too
    # long to be read, or a folder that could not be listed. Walks the whole tree (the media resolver does).
    param([string]$Path)
    $issues = New-Object System.Collections.ArrayList
    foreach ($issue in @(Get-PASMediaRootIssues -Path $Path)) {
        [void]$issues.Add($issue)
    }
    $longPaths = Test-PASLongPathsEnabled
    $pending = New-Object System.Collections.Stack
    # A path that is too long cannot even be tested for being a folder: a media file is known by its extension.
    $isFile = $Path -match '(?i)\.(zip|xml|exe|key)$'
    $rootIssue = Get-PASMediaTooLongIssue -Path $Path -Folder (-not $isFile) -LongPaths $longPaths
    if ($rootIssue) {
        [void]$issues.Add($rootIssue)
        return @($issues)
    }
    if (Test-Path -LiteralPath $Path -PathType Container) {
        $pending.Push($Path)
    }
    while ($pending.Count) {
        $folder = [string]$pending.Pop()
        $problems = $null
        $children = @(Get-ChildItem -LiteralPath $folder -Force -ErrorAction SilentlyContinue -ErrorVariable problems)
        if ($problems) {
            $text = 'This folder could not be read completely: ' + ($problems[0].Exception.Message -split "`n")[0]
            [void]$issues.Add((New-PASMediaPathIssue -Path $folder -Reason 'Unreadable' -Level 'Error' -Message $text))
        }
        foreach ($child in $children) {
            if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                continue
            }
            $long = Get-PASMediaTooLongIssue -Path $child.FullName -Folder $child.PSIsContainer -LongPaths $longPaths
            if ($long) {
                [void]$issues.Add($long)
                continue
            }
            if ($child.PSIsContainer) {
                $pending.Push($child.FullName)
            }
        }
    }
    return @($issues)
}

function Get-PASMediaClassification {
    param([string]$Name)
    foreach ($rule in $script:PASMediaRules) { if ($Name -match $rule.R) { return $rule.C } }
    return 'Unknown'
}
function Get-PASMediaVersion {
    param([string]$Name)
    if ($Name -match '(?i)-rls-v?([0-9][0-9.]*[0-9])') { return $Matches[1] }
    if ($Name -match '(?i)v([0-9]+(\.[0-9]+)+)') { return $Matches[1] }
    return ''
}
function Get-PASMediaVariant {
    param([string]$Component, [string]$Name)
    if ($Component -eq 'PSMP' -and $Name -match '(?i)sshproxy-([A-Za-z0-9]+)-') { return $Matches[1] }
    return ''
}
function Test-PASZipTail {
    # $true when the ZIP end record ("PK" 05 06) is found in the last bytes of a file, or of a part of it
    # (-Offset, -Length: a package stored inside a bundle). A ZIP without it was cut off or damaged.
    param([string]$Path, [long]$Offset = 0, [long]$Length = -1)
    $stream = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
    try {
        if ($Length -lt 0) {
            $Length = $stream.Length - $Offset
        }
        $count = [int][Math]::Min($Length, 66000)
        if ($count -lt 22) {
            return $false
        }
        $buffer = New-Object byte[] $count
        $stream.Position = $Offset + $Length - $count
        $read = 0
        while ($read -lt $count) {
            $got = $stream.Read($buffer, $read, $count - $read)
            if ($got -le 0) {
                break
            }
            $read += $got
        }
        for ($i = $read - 22; $i -ge 0; $i--) {
            if ($buffer[$i] -eq 0x50 -and $buffer[$i + 1] -eq 0x4B -and $buffer[$i + 2] -eq 0x05 -and $buffer[$i + 3] -eq 0x06) {
                return $true
            }
        }
        return $false
    } finally {
        $stream.Dispose()
    }
}
function Test-PASMediaDamaged {
    # $true when a package (a .zip file, or a .zip stored inside a bundle) is not a complete ZIP file.
    # What cannot be judged (a compressed entry, an unexpected .NET build) counts as not damaged: the
    # installation checks the package again when it unpacks it.
    param([string]$Path, [string]$Name, $Entry = $null)
    if ($Name -notmatch '(?i)\.zip$') {
        return $false
    }
    try {
        if ($null -eq $Entry) {
            return (-not (Test-PASZipTail -Path $Path))
        }
        if ($Entry.CompressedLength -ne $Entry.Length) {
            return $false
        }
        $property = $Entry.GetType().GetProperty('OffsetOfCompressedData', [Reflection.BindingFlags]'NonPublic,Instance')
        if (-not $property) {
            return $false
        }
        $offset = [long]$property.GetValue($Entry, $null)
        return (-not (Test-PASZipTail -Path $Path -Offset $offset -Length ([long]$Entry.Length)))
    } catch {
        return $false
    }
}
function New-PASMediaItem {
    param([string]$Path, [string]$Entry, [string]$Component, [string]$Name, [string]$Container, [bool]$Damaged = $false)
    if (-not $Entry -and -not $Damaged -and $Component -in $script:PASMediaInstallable -and (Test-Path -LiteralPath $Path -PathType Leaf)) {
        $Damaged = Test-PASMediaDamaged -Path $Path -Name $Name
    }
    [pscustomobject]@{
        Component = $Component; Name = $Name; Version = (Get-PASMediaVersion $Name)
        Variant = (Get-PASMediaVariant $Component $Name)
        Path = $Path; Entry = $Entry   # Entry: path inside a ZIP bundle, '' for a plain file
        Source = $(if ($Entry) { [IO.Path]::GetFileName($Path) + ' › ' + $Entry } else { $Path })
        Container = $Container
        # $true: the package is not a complete ZIP file (cut off or damaged). It is never chosen when
        # another copy of the component is there.
        Damaged = $Damaged
    }
}
function Get-PASZipMedia {
    param([string]$Path)
    $found = New-Object System.Collections.ArrayList
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
        $zip = [IO.Compression.ZipFile]::OpenRead($Path)
        try {
            foreach ($entry in $zip.Entries) {
                if (-not $entry.Name) { continue }   # directory entry
                $kind = Get-PASMediaClassification $entry.Name
                # PAKeyGen.exe alone, out of a ZIP, would lose the DLLs it needs: only a PA Key Gen ZIP counts there.
                if ($kind -eq 'KeyGen' -and $entry.Name -ieq 'PAKeyGen.exe') {
                    continue
                }
                if ($kind -in $script:PASMediaInstallable) {
                    $damaged = Test-PASMediaDamaged -Path $Path -Name $entry.Name -Entry $entry
                    [void]$found.Add((New-PASMediaItem -Path $Path -Entry $entry.FullName -Component $kind -Name $entry.Name -Container 'Bundle' -Damaged $damaged))
                }
            }
        } finally { $zip.Dispose() }
    } catch { }
    return @($found.ToArray())
}
