# The data behind the desktop window: what the user chose and what follows from it.
# Nothing here opens a window or calls the installer, so every function can be tested on its own.

$script:PASUIComponentTypes = @('PVWA', 'CPM', 'PSM', 'PSMP', 'HTML5GW', 'PTA')

$script:PASUITypeNames = @{
    Vault = 'Vault'
    DRVault = 'DR Vault'
    DR = 'DR Vault'
    PVWA = 'PVWA (web portal)'
    CPM = 'CPM (password changes)'
    PSM = 'PSM (session recording)'
    PSMP = 'PSMP (SSH sessions)'
    HTML5GW = 'HTML5 Gateway (sessions in the browser)'
    PTA = 'PTA (threat analytics)'
    AD = 'Domain controller'
}

$script:PASUIMediaNames = [ordered]@{
    Vault = 'Vault server'
    PACLI = 'PACLI (Vault command line)'
    DR = 'Disaster Recovery'
    PVWA = 'PVWA'
    CPM = 'CPM'
    PSM = 'PSM'
    PSMP = 'PSMP (Linux)'
    HTML5GW = 'HTML5 Gateway (Linux)'
    PTA = 'PTA (Linux)'
    License = 'Vault license (license.xml)'
    Prerequisite = 'Visual C++ runtimes'
}

$script:PASUIStageNames = @{
    'media-upload' = 'Copying the installer'
    'pvwa-trust-certificate' = 'Copying the PVWA certificate'
    'preflight' = 'Checking the server'
    'prepare-tools' = 'Preparing Linux archive tools'
    'extract' = 'Unpacking the installer'
    'prerequisites' = 'Preparing the server'
    'install' = 'Installing'
    'certificate' = 'Creating the HTTPS certificate'
    'configuretls' = 'Setting up HTTPS'
    'register' = 'Registering with the Vault'
    'harden' = 'Hardening'
    'hardening' = 'Hardening'
    'postinstall' = 'Finishing the installation'
    'verify' = 'Verifying'
    'ssh-bootstrap' = 'Setting up the SSH key'
    'media-select' = 'Choosing the installer package'
    'ad-prerequisites' = 'Preparing the domain controller'
    'ad-install' = 'Creating the domain'
    'ad-verify' = 'Verifying the domain'
    'dns' = 'Pointing the server at the domain'
    'join' = 'Joining the domain'
    'local-admin' = 'Giving the domain account administrator rights'
    'rpm-signing-key' = 'Copying the CyberArk signing key'
    'pta-trust' = 'Making PVWA trust PTA'
    'pacli-upload' = 'Copying PACLI to the PVWA server'
    'gateway-register' = 'Registering the gateway in PVWA'
    'gpo-firewall' = 'Allowing the management port in the firewall'
    'gpo-import' = 'Importing the CyberArk hardening GPOs'
    'gpo-apply' = 'Applying the CyberArk hardening GPO'
}

function New-PASUIState {
    # The state of one window. One hashtable, changed in place by the actions.
    param([string]$Backend = 'Live', [string]$StartDirectory = '', [string]$ControllerAddress = '')
    return @{
        Backend = $Backend
        StartDirectory = $StartDirectory
        Screen = 'home'
        Notice = $null
        # The "More options" parts of the pages that were opened or closed by hand: id -> $true or $false
        # (see Test-PASUIFoldOpen). One that was never touched is open when it holds a choice that is not the default.
        Open = @{}
        # The navigation: only its icons (chosen with its button); a lab is being prepared (its steps are listed);
        # the furthest of its steps that was reached (0 lab, 1 media, 2 servers).
        NavCollapsed = $false
        LabStarted = $false
        StepReached = 0

        # Work that is under way in the background: the list of installations, the media scan.
        RunsLoading = $false
        Scanning = $false

        MediaPath = ''
        MediaSources = @()
        MediaItems = @()
        MediaSelection = @{}
        MediaScanned = $false
        # Files the user chose for a row ("Change..."): Kind -> inventory item. They win over what a scan picks,
        # also after a later scan. The row being changed, and the path typed for it.
        MediaManual = @{}
        # What the last scan chose on its own, before the files chosen by hand were put over it.
        MediaAuto = @{}
        MediaEditing = ''
        MediaOverridePath = ''
        # A chosen file being read in the background: @{ Kind; Path }.
        MediaPending = $null
        # The folder with the operator's own Vault keys; a new Vault is always installed with them.
        KeysFolder = ''

        LabName = 'MyPAM'
        Preset = 'custom' # Legacy value for saved UI scenarios; the UI offers only direct component selection
        VaultMode = 'Primary'
        Counts = @{ PVWA = 1; CPM = 1; PSM = 1; PSMP = 0; HTML5GW = 0; PTA = 0 }
        # CPM on the PVWA server (one server less), in every lab that has both. Off: CPM gets its own server.
        Colocate = $true
        # The HTML5 Gateway on the PSM for SSH server (one server less), or on a server of its own.
        ColocateGw = $true
        # More options of the Lab step: apply the vendor hardening. Off: the lab is installed without it.
        Hardening = $false
        ExistingVault = ''
        # Active Directory: None, New (a new forest on one more server) or Existing.
        Domain = 'None'
        DomainName = 'pam.lab'

        # Per server: Name, Address, User, Password. Vault passwords: VaultAdmin, VaultMaster, DRPassword.
        # The window writes only a mark ('set') for a password that is typed; the password itself stays in
        # its password box as a SecureString. The checks below need no more than "typed or not".
        Slots = @{}
        Secrets = @{}
        # One account for all servers of a kind (Servers step, when the lab has two or more of them): User, and
        # the mark that a password was typed. A server whose own account or password is empty uses these.
        Shared = @{ Windows = @{ User = ''; Password = '' }; Linux = @{ User = ''; Password = '' } }
        Controller = $ControllerAddress
        # "Who installs" (more options of the Servers step): empty means the vendor defaults.
        InstallerName = ''
        # PTA (more options of the Servers step): the time zone of the Vault server as a tz database name; empty means UTC.
        VaultTimezone = ''
        InstallerCompany = ''
        AcceptEula = $false

        # Server check of the Servers step: running, and the configuration it passed for.
        Checking = $false
        # Which part of the server check runs: 'reach' (does each server answer) or 'signin'.
        CheckPhase = ''
        # The plan is laid out in the background, one at a time (App.ps1 Start-PASUIPlan): running, what runs
        # when it is there, and what waits for the next one.
        PlanBusy = $false
        AfterPlan = @()
        PlanQueue = (New-Object System.Collections.ArrayList)
        # An installation is being started in the background: the accounts it was started with, else $null.
        Starting = $null
        # The accounts of the Servers form while the server check runs.
        CheckAccounts = $null
        # Accounts and Vault passwords of the installation started from this window (protected in memory),
        # so that "Try again" and "Check the lab" do not ask for them again while the window stays open.
        Kept = $null

        Configuration = $null
        Check = $null
        Plan = $null
        Requirements = @()
        Preflight = $null

        Runs = @()
        RunId = ''
        Run = $null
        RunPlan = @{}
        Health = $null
        Pending = $null
        DialogRequirements = @()
        Polling = $false
        ResumeUntil = $null
        # The activity log of the installation page is unfolded.
        LogOpen = $false
    }
}

function Get-PASUIPresets {
    # The ready-made labs of the "What to build" step.
    return @(
        @{ Id = 'starter'; Title = 'Starter'; What = 'Vault, web portal and password changes.'
            VaultMode = 'Primary'; Counts = @{ PVWA = 1; CPM = 1; PSM = 0; PSMP = 0 } }
        @{ Id = 'standard'; Title = 'Standard'; What = 'Starter plus recorded sessions through PSM.'
            VaultMode = 'Primary'; Counts = @{ PVWA = 1; CPM = 1; PSM = 1; PSMP = 0 }; Recommended = $true }
        @{ Id = 'full'; Title = 'Full'; What = 'Standard plus a DR Vault and SSH sessions through PSMP.'
            VaultMode = 'PrimaryDR'; Counts = @{ PVWA = 1; CPM = 1; PSM = 1; PSMP = 1 } }
        @{ Id = 'custom'; Title = 'Custom'; What = 'Choose every part yourself, or add to a Vault you already have.'
            VaultMode = ''; Counts = $null }
    )
}

function Set-PASUIPreset {
    param([hashtable]$State, [string]$Id)
    $State.Preset = $Id
    foreach ($preset in Get-PASUIPresets) {
        if ($preset.Id -ne $Id -or -not $preset.Counts) {
            continue
        }
        $State.VaultMode = $preset.VaultMode
        foreach ($type in $script:PASUIComponentTypes) {
            $State.Counts[$type] = [int]$preset.Counts[$type]
        }
    }
}

function Test-PASUIFoldOpen {
    # Is a "More options" part of a page open? What the user did with it wins; one that was never touched is
    # open when it holds something that is not the default ($HasContent), so that a choice is never hidden.
    param([hashtable]$State, [string]$Id, [bool]$HasContent = $false)
    if ($State.Open -is [System.Collections.IDictionary] -and $State.Open.Contains($Id)) {
        return [bool]$State.Open[$Id]
    }
    return $HasContent
}

function Get-PASUIMaxCount {
    # The four of each the installer accepts; two of each is what was tested (the Lab step says so).
    # PTA: one server only. A lab has one PTA; a second one is not supported.
    param([hashtable]$State, [string]$Type = '')
    if ($Type -eq 'PTA') {
        return 1
    }
    return 4
}

function Get-PASUIServerSlots {
    # The servers the chosen lab needs, in installation order. A slot is one server:
    # Key (stable id), Roles (text), Types, Os, DefaultName, Named (the computer name matters).
    param([hashtable]$State)
    $slots = New-Object System.Collections.ArrayList
    $domainSlot = Get-PASUIDomainSlot $State
    if ($domainSlot) {
        [void]$slots.Add($domainSlot)
    }
    if ($State.VaultMode -ne 'Existing') {
        [void]$slots.Add(@{ Key = 'vault'; Roles = 'Vault'; Types = @('Vault'); Os = 'Windows'; DefaultName = ''; Named = $false })
        if ($State.VaultMode -eq 'PrimaryDR') {
            [void]$slots.Add(@{ Key = 'dr'; Roles = 'DR Vault'; Types = @('DRVault'); Os = 'Windows'; DefaultName = ''; Named = $false })
        }
    }
    $pvwa = [int]$State.Counts.PVWA
    $cpm = [int]$State.Counts.CPM
    for ($i = 1; $i -le $pvwa; $i++) {
        $types = @('PVWA')
        $roles = 'PVWA'
        if ($State.Colocate -and $i -le $cpm) {
            $types = @('PVWA', 'CPM')
            $roles = 'PVWA + CPM'
        }
        [void]$slots.Add(@{ Key = "pvwa$i"; Roles = $roles; Types = $types; Os = 'Windows'; DefaultName = ('PVWA{0:00}' -f $i); Named = $true })
    }
    for ($i = 1; $i -le $cpm; $i++) {
        if ($State.Colocate -and $i -le $pvwa) {
            continue
        }
        [void]$slots.Add(@{ Key = "cpm$i"; Roles = 'CPM'; Types = @('CPM'); Os = 'Windows'; DefaultName = ('CPM{0:00}' -f $i); Named = $true })
    }
    for ($i = 1; $i -le [int]$State.Counts.PSM; $i++) {
        [void]$slots.Add(@{ Key = "psm$i"; Roles = 'PSM'; Types = @('PSM'); Os = 'Windows'; DefaultName = ('PSM{0:00}' -f $i); Named = $true })
    }
    # An HTML5 Gateway shares the server of a PSMP when there is one and the user did not ask for a server of
    # its own (ColocateGw); otherwise it gets its own Linux server.
    $gateways = [int]$State.Counts['HTML5GW']
    $shareGateway = (-not $State.ContainsKey('ColocateGw') -or [bool]$State.ColocateGw)
    $firstOwnGateway = 1
    if ($shareGateway) {
        $firstOwnGateway = [int]$State.Counts.PSMP + 1
    }
    for ($i = 1; $i -le [int]$State.Counts.PSMP; $i++) {
        $types = @('PSMP')
        $roles = 'PSMP'
        if ($shareGateway -and $i -le $gateways) {
            $types = @('PSMP', 'HTML5GW')
            $roles = 'PSMP + HTML5 Gateway'
        }
        [void]$slots.Add(@{ Key = "psmp$i"; Roles = $roles; Types = $types; Os = 'Linux'; DefaultName = ('psmp{0:00}' -f $i); Named = $true })
    }
    for ($i = $firstOwnGateway; $i -le $gateways; $i++) {
        [void]$slots.Add(@{ Key = "gw$i"; Roles = 'HTML5 Gateway'; Types = @('HTML5GW'); Os = 'Linux'; DefaultName = ('html5gw{0:00}' -f $i); Named = $true })
    }
    # PTA needs its own RHEL-family server with 8 GB.
    for ($i = 1; $i -le [int]$State.Counts['PTA']; $i++) {
        [void]$slots.Add(@{ Key = "pta$i"; Roles = 'PTA (RHEL family, 8 GB)'; Types = @('PTA'); Os = 'Linux'; DefaultName = ('pta{0:00}' -f $i); Named = $true })
    }
    return @($slots)
}

function Get-PASUIDomainSlot {
    # The form line of the domain, or $null without a domain. New: the server that becomes the domain
    # controller, with its local administrator. Existing: a DNS server of the domain, with a domain account
    # that may join computers. The password of that line is also the password the domain is joined with.
    param([hashtable]$State)
    $mode = ''
    if ($State.ContainsKey('Domain')) {
        $mode = [string]$State.Domain
    }
    if ($mode -eq 'New') {
        return @{ Key = 'dc'; Roles = 'Domain controller'; Types = @('AD'); Os = 'Windows'; DefaultName = ''; Named = $false }
    }
    if ($mode -eq 'Existing') {
        # OwnAccount: a domain account, never the one account of the Windows servers.
        return @{ Key = 'domain'; Roles = 'Existing domain (a DNS server of it)'; Types = @(); Os = 'Windows'; DefaultName = ''; Named = $false; OwnAccount = $true }
    }
    return $null
}

function Get-PASUISharedKinds {
    # The kinds of servers (Windows, Linux) the Servers step offers one account for: those the lab has two or
    # more servers of. With one server there is nothing to share, and the line is not shown.
    param([hashtable]$State)
    $kinds = @()
    foreach ($os in 'Windows', 'Linux') {
        $servers = @(Get-PASUIServerSlots $State | Where-Object { [string]$_.Os -eq $os -and -not $_['OwnAccount'] })
        if ($servers.Count -ge 2) {
            $kinds += $os
        }
    }
    return @($kinds)
}

function Set-PASUISharedFromSlots {
    # After a lab file was opened: every server came with its account. Where the step offers one account for
    # all servers of a kind, the account most of them have becomes that one, and only the servers that differ
    # keep an account on their own line. So the line for all servers says what is used, and changing it works.
    param([hashtable]$State)
    foreach ($os in Get-PASUISharedKinds $State) {
        $servers = @(Get-PASUIServerSlots $State | Where-Object { [string]$_.Os -eq $os -and -not $_['OwnAccount'] })
        $users = @($servers | ForEach-Object { Get-PASUISlotValue $State $_ 'User' -Own } | Where-Object { $_ })
        if (-not $users.Count) {
            continue
        }
        $common = [string](@($users | Group-Object | Sort-Object Count -Descending)[0].Name)
        $State.Shared[$os].User = $common
        foreach ($slot in $servers) {
            if ((Get-PASUISlotValue $State $slot 'User' -Own) -eq $common) {
                $State.Slots[$slot.Key].Remove('User')
            }
        }
    }
}

function Get-PASUISharedAccount {
    # The one account a server falls back to, or $null when its kind has none (see Get-PASUISharedKinds).
    param([hashtable]$State, [hashtable]$Slot)
    if ($Slot['OwnAccount'] -or $State['Shared'] -isnot [System.Collections.IDictionary]) {
        return $null
    }
    if (@(Get-PASUISharedKinds $State) -notcontains [string]$Slot.Os) {
        return $null
    }
    return $State.Shared[[string]$Slot.Os]
}

function Get-PASUISlotValue {
    # What counts for a server: Field is Name, Address, User or Password. What was typed on its own line wins.
    # Without it: a name is the default name; an account or a password is the one given for all servers of
    # its kind (when the step offers that), and an account then Administrator (Windows) or root (Linux).
    # A password is returned exactly as typed (the window stores only the mark 'set').
    # -Own: only what was typed on the server's own line.
    param([hashtable]$State, [hashtable]$Slot, [string]$Field, [switch]$Own)
    $value = ''
    if ($State.Slots.ContainsKey($Slot.Key) -and $State.Slots[$Slot.Key].ContainsKey($Field)) {
        $value = [string]$State.Slots[$Slot.Key][$Field]
    }
    $shared = $null
    if (-not $Own -and $Field -in @('User', 'Password')) {
        $shared = Get-PASUISharedAccount $State $Slot
    }
    if ($Field -eq 'Password') {
        if (-not $value -and $shared) {
            return [string]$shared.Password
        }
        return $value
    }
    $value = $value.Trim()
    if ($Own) {
        return $value
    }
    if (-not $value -and $Field -eq 'Name') {
        return [string]$Slot.DefaultName
    }
    if (-not $value -and $Field -eq 'User') {
        if ($shared -and ([string]$shared.User).Trim()) {
            return ([string]$shared.User).Trim()
        }
        if ($Slot.Os -eq 'Linux') {
            return 'root'
        }
        return 'Administrator'
    }
    return $value
}

function Get-PASUIVaultSecrets {
    # The Vault passwords the chosen lab needs: Key (as Install-PASLab wants it), Label, Hint.
    param([hashtable]$State)
    if ($State.VaultMode -eq 'Existing') {
        return @(@{ Key = 'VaultAdmin'; Label = 'Password of the Vault user Administrator'; Hint = 'The password it has now. Used to register the components.' })
    }
    $fields = @(
        @{ Key = 'VaultAdmin'; Label = 'Vault Administrator password'; Hint = 'New Vault: the password to set.' }
        @{ Key = 'VaultMaster'; Label = 'Vault Master password'; Hint = 'New Vault: the password to set.' }
    )
    if ($State.VaultMode -eq 'PrimaryDR') {
        $fields += @{ Key = 'DRPassword'; Label = 'Vault DR user password'; Hint = 'The password to set for the user the DR Vault replicates with.' }
    }
    return @($fields)
}

function Set-PASUISlotValue {
    param([hashtable]$State, [string]$Key, [string]$Field, [string]$Value)
    if (-not $State.Slots.ContainsKey($Key)) {
        $State.Slots[$Key] = @{}
    }
    $State.Slots[$Key][$Field] = $Value
}

function Get-PASUIInstances {
    # The -Instances list of New-PASLabConfiguration. A CPM on the PVWA server gets the PVWA's address.
    param([hashtable]$State)
    $instances = New-Object System.Collections.ArrayList
    $cpmNumber = 0
    foreach ($slot in Get-PASUIServerSlots $State) {
        $address = Get-PASUISlotValue $State $slot 'Address'
        $name = Get-PASUISlotValue $State $slot 'Name'
        foreach ($type in $slot.Types) {
            if ($type -in @('Vault', 'DRVault', 'AD')) {
                continue
            }
            $instanceName = $name
            if ($type -eq 'CPM' -and $slot.Types.Count -gt 1) {
                $cpmNumber++
                $instanceName = ('CPM{0:00}' -f $cpmNumber)
            } elseif ($type -eq 'CPM') {
                $cpmNumber++
            }
            $instance = @{ Type = $type; Name = $instanceName; Address = $address; Username = (Get-PASUISlotValue $State $slot 'User') }
            if ($type -eq 'PTA' -and ([string]$State.VaultTimezone).Trim()) {
                $instance.VaultTimezone = ([string]$State.VaultTimezone).Trim()
            }
            [void]$instances.Add($instance)
        }
    }
    return @($instances)
}

function Get-PASUIInputIssues {
    # What is still missing on a step, in the user's words. Empty list: the step is complete.
    param([hashtable]$State, [string]$Screen)
    $issues = New-Object System.Collections.ArrayList
    if ($Screen -eq 'media') {
        if (-not @(Get-PASUIMediaPaths $State).Count) {
            [void]$issues.Add('Add the folder or the files that hold the CyberArk installer media.')
        } elseif (-not $State.MediaScanned) {
            [void]$issues.Add('The media is still being looked through.')
        } elseif (-not @($State.MediaItems | Where-Object { $script:PASUIMediaNames.Contains([string]$_.Component) }).Count -and -not $State.MediaManual.Count) {
            [void]$issues.Add('No CyberArk installer was recognised in what you added.')
        } else {
            # Installers were recognised: what the chosen lab needs and is not among them.
            $missing = @(Get-PASUIMissingMedia $State)
            if ($missing.Count) {
                [void]$issues.Add('Not found for this lab: ' + ($missing -join ', ') + '. Add the folder or file that holds it, or go back and leave that part out of the lab.')
            }
        }
        # A new Vault is installed with the operator's own keys.
        $folder = ([string]$State.KeysFolder).Trim().Trim('"')
        if ($State.VaultMode -ne 'Existing' -and -not $folder) {
            [void]$issues.Add('A new Vault needs your Vault keys: enter their folder.')
        } elseif ($State.VaultMode -ne 'Existing' -and -not (Test-Path -LiteralPath $folder -PathType Container)) {
            [void]$issues.Add("The keys folder $folder does not exist.")
        }
    }
    if ($Screen -eq 'lab') {
        if ([string]$State.LabName -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$') {
            [void]$issues.Add('Give the lab a short name: letters, digits, dot, dash or underscore.')
        }
        $total = 0
        foreach ($type in $script:PASUIComponentTypes) {
            $total += [int]$State.Counts[$type]
        }
        if ($State.VaultMode -eq 'Existing' -and $total -eq 0) {
            [void]$issues.Add('With an existing Vault, choose at least one component to add.')
        }
        if ((Get-PASUIDomainSlot $State) -and [string]$State.DomainName -notmatch '^[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*)+$') {
            [void]$issues.Add('Enter the DNS name of the domain, for example pam.lab.')
        }
        if ([int]$State.Counts['PTA'] -gt 0 -and [int]$State.Counts.PVWA -eq 0) {
            [void]$issues.Add('PTA connects to PVWA: add a PVWA to the lab.')
        }
        if ([int]$State.Counts['HTML5GW'] -gt 0 -and ([int]$State.Counts.PVWA -eq 0 -or ([int]$State.Counts.PSM -eq 0 -and $State.VaultMode -ne 'Existing'))) {
            [void]$issues.Add('The HTML5 Gateway opens PSM sessions and is registered in PVWA: add a PVWA and a PSM to the lab.')
        }
    }
    if ($Screen -eq 'servers') {
        $seen = @{}
        foreach ($slot in Get-PASUIServerSlots $State) {
            $address = Get-PASUISlotValue $State $slot 'Address'
            if (-not $address) {
                [void]$issues.Add("Enter the address of the $($slot.Roles) server.")
                continue
            }
            if ($address -notmatch '^[A-Za-z0-9][A-Za-z0-9.:-]*$') {
                [void]$issues.Add("'$address' is not an IP address or a DNS name.")
            }
            if ($seen.ContainsKey($address.ToLowerInvariant())) {
                [void]$issues.Add("$address is used for two servers. Every server needs its own address.")
            }
            $seen[$address.ToLowerInvariant()] = $true
            if ($slot.Named -and (Get-PASUISlotValue $State $slot 'Name') -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,62}$') {
                [void]$issues.Add("The computer name of the $($slot.Roles) server may hold letters, digits and dashes only.")
            }
        }
        # A password that is missing: named once for all servers of a kind that share an account, else per server.
        $asked = @{}
        foreach ($slot in Get-PASUIServerSlots $State) {
            if (Get-PASUISlotValue $State $slot 'Password') {
                continue
            }
            if (Get-PASUISharedAccount $State $slot) {
                if (-not $asked.ContainsKey([string]$slot.Os)) {
                    $asked[[string]$slot.Os] = $true
                    [void]$issues.Add("Enter the password for all $($slot.Os) servers, or a password of its own for each of them.")
                }
                continue
            }
            [void]$issues.Add("Enter the password of $(Get-PASUISlotValue $State $slot 'User') on the $($slot.Roles) server.")
        }
        if ($State.VaultMode -eq 'Existing' -and -not ([string]$State.ExistingVault).Trim()) {
            [void]$issues.Add('Enter the address of the Vault you already have.')
        }
        foreach ($field in Get-PASUIVaultSecrets $State) {
            $value = ''
            if ($State.Secrets.ContainsKey($field.Key)) {
                $value = [string]$State.Secrets[$field.Key]
            }
            if (-not $value) {
                [void]$issues.Add("Enter the $($field.Label).")
            } elseif ($value -notmatch '^[\x21\x23-\x7E]+$') {
                [void]$issues.Add("The $($field.Label) may hold letters, digits and the usual signs, but no space and no double quote.")
            }
        }
        if (([int]$State.Counts.PSMP -gt 0 -or [int]$State.Counts['HTML5GW'] -gt 0 -or [int]$State.Counts['PTA'] -gt 0) -and -not $State.AcceptEula) {
            [void]$issues.Add('Accept the CyberArk license agreement of the Linux installers (PSMP, HTML5 Gateway, PTA).')
        }
    }
    return @($issues)
}

function Get-PASUIMediaNeeds {
    # The kinds of media the chosen lab cannot be installed without: the installer of every part, the PSMP
    # package for PTA (it holds the CyberArk package signing key) and PACLI for the HTML5 Gateway (its entry
    # in PVWA). The license and the Visual C++ runtimes are used when they are there.
    param([hashtable]$State)
    $need = @()
    if ($State.VaultMode -ne 'Existing') {
        $need += 'Vault'
    }
    if ($State.VaultMode -eq 'PrimaryDR') {
        $need += 'DR'
    }
    foreach ($type in $script:PASUIComponentTypes) {
        if ([int]$State.Counts[$type] -gt 0) {
            $need += $type
        }
    }
    if ([int]$State.Counts['PTA'] -gt 0 -and $need -notcontains 'PSMP') {
        $need += 'PSMP'
    }
    if ([int]$State.Counts['HTML5GW'] -gt 0) {
        $need += 'PACLI'
    }
    return @($need)
}

function Get-PASUIMissingMedia {
    # Names of what the chosen lab needs (Get-PASUIMediaNeeds) and the added folders and files do not hold.
    param([hashtable]$State)
    $missing = @()
    foreach ($kind in Get-PASUIMediaNeeds $State) {
        if (-not $State.MediaSelection.ContainsKey($kind)) {
            $missing += [string]$script:PASUIMediaNames[$kind]
        }
    }
    return @($missing)
}

function Get-PASUIMediaPaths {
    # Everything the media is read from: the folders and files that were added, and a path that is typed
    # into the field but not added yet.
    param([hashtable]$State)
    $paths = @()
    foreach ($source in @($State.MediaSources)) {
        if ($source -and $paths -notcontains [string]$source) {
            $paths += [string]$source
        }
    }
    $typed = ([string]$State.MediaPath).Trim().Trim('"')
    if ($typed -and $paths -notcontains $typed) {
        $paths += $typed
    }
    return @($paths)
}

function Add-PASUIMediaSource {
    # Adds folders or files to the places the media is read from. Returns how many were new.
    param([hashtable]$State, [string[]]$Paths)
    $added = 0
    foreach ($path in @($Paths)) {
        $clean = ([string]$path).Trim().Trim('"')
        if ($clean.Length -gt 3) {
            $clean = $clean.TrimEnd([char]92)
        }
        if (-not $clean -or @($State.MediaSources) -contains $clean) {
            continue
        }
        $State.MediaSources = @($State.MediaSources) + $clean
        $added++
    }
    if ($added) {
        $State.MediaScanned = $false
    }
    return $added
}

function Remove-PASUIMediaSource {
    # Forgets one of the places the media is read from (by its position in the list).
    param([hashtable]$State, [int]$Index)
    $sources = @($State.MediaSources)
    if ($Index -lt 0 -or $Index -ge $sources.Count) {
        return
    }
    $kept = @()
    for ($i = 0; $i -lt $sources.Count; $i++) {
        if ($i -ne $Index) {
            $kept += $sources[$i]
        }
    }
    $State.MediaSources = $kept
    $State.MediaScanned = $false
    if (-not $kept.Count -and -not ([string]$State.MediaPath).Trim()) {
        $State.MediaItems = @()
        $State.MediaSelection = @{}
    }
}

function Get-PASUIShortTail {
    # The end of a long path, at most Max characters, cut at a folder boundary when there is one.
    param([string]$Text, [int]$Max)
    if ($Text.Length -le $Max) {
        return $Text
    }
    $tail = $Text.Substring($Text.Length - $Max)
    $cut = $tail.IndexOf([char]92)
    if ($cut -ge 0 -and $cut -lt $tail.Length - 1) {
        $tail = $tail.Substring($cut + 1)
    }
    return $tail
}

function Get-PASUIMediaSourceOf {
    # The added folder or file a media item came from: the source that is the file itself or the folder
    # it lies in (the longest match). '' when none matches.
    param([hashtable]$State, $Item)
    $path = [string]$Item.Path
    $best = ''
    foreach ($source in @(Get-PASUIMediaPaths $State)) {
        $candidate = [string]$source
        $inside = ($path -ieq $candidate) -or $path.StartsWith($candidate.TrimEnd([char]92) + [char]92, [StringComparison]::OrdinalIgnoreCase)
        if ($inside -and $candidate.Length -gt $best.Length) {
            $best = $candidate
        }
    }
    return $best
}

function Merge-PASUIMediaSelection {
    # What a scan chose, with the files the user chose by hand put over it. Returns the selection to use.
    param([hashtable]$State, [hashtable]$Selection)
    $merged = @{}
    if ($Selection) {
        foreach ($key in @($Selection.Keys)) {
            $merged[$key] = $Selection[$key]
        }
    }
    foreach ($key in @($State.MediaManual.Keys)) {
        $merged[$key] = $State.MediaManual[$key]
    }
    return $merged
}

function New-PASUIManualMediaItem {
    # The item for a file the user chose for a row. $Items: what the inventory recognised at that path. An
    # item of the row's kind is taken as it is; a file the inventory does not know by its name is used as the
    # user said (the plan check reads it again before anything is installed).
    param([string]$Kind, [string]$Path, [object[]]$Items = @())
    $match = @($Items | Where-Object { [string]$_.Component -eq $Kind })
    if ($match.Count) {
        return $match[0]
    }
    $full = [IO.Path]::GetFullPath($Path)
    if (-not (Test-Path -LiteralPath $full)) {
        throw "Not found: $full"
    }
    $version = ''
    if ([IO.Path]::GetFileName($full) -match '(?i)-rls-v?([0-9][0-9.]*[0-9])') {
        $version = $Matches[1]
    }
    return [pscustomobject]@{
        Component = $Kind
        Name = [IO.Path]::GetFileName($full)
        Version = $version
        Variant = ''
        Path = $full
        Entry = ''
        Source = $full
        Container = 'File'
        Damaged = $false
    }
}

function Set-PASUIManualMedia {
    # Uses the item for a row from now on (also after the next scan). $null: back to what the scan finds.
    param([hashtable]$State, [string]$Kind, $Item)
    if ($null -eq $Item) {
        $State.MediaManual.Remove($Kind)
    } else {
        $State.MediaManual[$Kind] = $Item
    }
    $State.MediaSelection = Merge-PASUIMediaSelection $State $State.MediaSelection
    if ($null -eq $Item -and $State.MediaAuto.ContainsKey($Kind)) {
        $State.MediaSelection[$Kind] = $State.MediaAuto[$Kind]
    } elseif ($null -eq $Item) {
        $State.MediaSelection.Remove($Kind)
    }
    $State.MediaEditing = ''
    $State.MediaOverridePath = ''
    $State.Preflight = $null
}

function Get-PASUIMediaRows {
    # One row per kind of media: Kind, Label, Found, Detail (version and file name), Source (the added folder
    # or file it was found in), Inside (the ZIP bundle that holds it, when it lies inside one), Manual (chosen
    # by hand), Needed (the chosen lab cannot be installed without it), Damaged (a copy of it is not a complete
    # ZIP file) and Choice (several different files were found for it, so the user may want another one).
    # What the lab needs comes first.
    param([hashtable]$State)
    $rows = New-Object System.Collections.ArrayList
    $needs = @(Get-PASUIMediaNeeds $State)
    $kinds = @($script:PASUIMediaNames.Keys | Where-Object { $needs -contains $_ }) + @($script:PASUIMediaNames.Keys | Where-Object { $needs -notcontains $_ })
    foreach ($kind in $kinds) {
        $found = @($State.MediaItems | Where-Object { [string]$_.Component -eq $kind })
        if ($State.MediaManual.ContainsKey($kind)) {
            $found = @($State.MediaManual[$kind])
        }
        $detail = ''
        $source = ''
        $inside = ''
        $item = $null
        if ($State.MediaSelection.ContainsKey($kind)) {
            $item = $State.MediaSelection[$kind]
            $detail = [string]$item.Name
            if ([string]$item.Version) {
                $detail = 'version ' + [string]$item.Version + ' (' + [string]$item.Name + ')'
            }
        } elseif ($found.Count) {
            $item = $found[0]
            $detail = (@($found | ForEach-Object { [string]$_.Name } | Select-Object -Unique) -join ', ')
        }
        # A package that is not a complete ZIP file: say so, and which copy is used instead.
        $broken = @($found | Where-Object { $_.PSObject.Properties['Damaged'] -and $_.Damaged })
        if ($broken.Count) {
            $names = (@($broken | ForEach-Object { [string]$_.Name } | Select-Object -Unique) -join ', ')
            if ($item -and $item.PSObject.Properties['Damaged'] -and $item.Damaged) {
                $detail += '. DAMAGED: not a complete ZIP file. Download it again or add a good copy as a single file.'
            } else {
                $detail += '. Not used, because damaged (not a complete ZIP file): ' + $names
            }
        }
        if ($item -and $item.PSObject.Properties['Path']) {
            $source = Get-PASUIMediaSourceOf $State $item
            if ($item.PSObject.Properties['Entry'] -and [string]$item.Entry) {
                $inside = [IO.Path]::GetFileName([string]$item.Path)
            }
        }
        $isFound = [bool]$found.Count
        if ($kind -eq 'Prerequisite' -and -not $isFound) {
            # The CPM, PVWA and PSM installers carry the runtimes; the Vault installation takes them from there.
            $carrier = @('CPM', 'PVWA', 'PSM' | Where-Object { $State.MediaSelection.ContainsKey($_) } | Select-Object -First 1)
            if ($carrier.Count) {
                $isFound = $true
                $detail = 'taken from the ' + $carrier[0] + ' installer'
            }
        }
        $choice = (@($found | ForEach-Object { [string]$_.Path + '|' + [string]$_.Name } | Select-Object -Unique).Count -gt 1)
        [void]$rows.Add([pscustomobject]@{
                Kind = [string]$kind
                Label = [string]$script:PASUIMediaNames[$kind]
                Found = $isFound
                Detail = $detail
                Source = $source
                Inside = $inside
                Manual = $State.MediaManual.ContainsKey($kind)
                Needed = ($needs -contains [string]$kind)
                Damaged = [bool]$broken.Count
                Choice = [bool]$choice
            })
    }
    return @($rows)
}

function Get-PASUIMediaSourceRows {
    # One row per added folder or file: Index, Path, Count (recognised items in it), Labels (what they are),
    # Missing (the path does not exist) and Issues (places in it Windows cannot read or that are risky: a path
    # too long for Windows, a long folder, OneDrive), each with Level, Where and Message.
    param([hashtable]$State)
    $rows = New-Object System.Collections.ArrayList
    $sources = @($State.MediaSources)
    for ($i = 0; $i -lt $sources.Count; $i++) {
        $path = [string]$sources[$i]
        $labels = @()
        $count = 0
        $missing = $false
        $issues = @()
        foreach ($item in @($State.MediaItems)) {
            $kind = [string]$item.Component
            if ($kind -eq 'Missing' -and [string]$item.Path -ieq $path) {
                # The installer reports a path that does not exist as an item of its own.
                $missing = $true
            }
            if ($kind -eq 'PathIssue' -and (Get-PASUIMediaSourceOf $State $item) -eq $path) {
                $where = ''
                if ([string]$item.Path -ine $path) {
                    $where = ([string]$item.Path).Substring($path.TrimEnd([char]92).Length).TrimStart([char]92)
                }
                $issues += [pscustomobject]@{ Level = [string]$item.Level; Where = $where; Message = [string]$item.Message }
            }
            if (-not $script:PASUIMediaNames.Contains($kind)) {
                continue
            }
            if ((Get-PASUIMediaSourceOf $State $item) -ne $path) {
                continue
            }
            $count++
            $label = [string]$script:PASUIMediaNames[$kind]
            if ($labels -notcontains $label) {
                $labels += $label
            }
        }
        # In the order of the result table below.
        $labels = @($script:PASUIMediaNames.Values | Where-Object { $labels -contains [string]$_ })
        # Errors first: they explain media that is not found.
        $issues = @($issues | Sort-Object @{ Expression = { $_.Level -ne 'Error' } }, Where)
        [void]$rows.Add([pscustomobject]@{ Index = $i; Path = $path; Count = $count; Labels = @($labels); Missing = $missing; Issues = $issues })
    }
    return @($rows)
}

function Get-PASUIEstimateMinutes {
    # A rough duration, good enough to plan a coffee. The servers are installed at the same time, so the lab
    # takes as long as its longest part: the Vault, then the registrations one after the other, or one server
    # that takes longer than all of that. From the lab runs of 22 November 2026 (Full lab with DR: 23 minutes;
    # new domain with PVWA, CPM, PSM and PSMP: 20 minutes).
    param([hashtable]$State)
    $vault = 0
    if ($State.VaultMode -ne 'Existing') {
        $vault = 9
    }
    if ($State.VaultMode -eq 'PrimaryDR') {
        $vault = 16
    }
    $pvwa = [int]$State.Counts.PVWA
    $cpm = [int]$State.Counts.CPM
    $psm = [int]$State.Counts.PSM
    # What one server needs on its own, from the first upload to the last check.
    $alone = @(0)
    if ($pvwa) {
        $web = 8
        if ($cpm -and $State.Colocate) {
            $web += 3
        }
        $alone += $web
    }
    if ($cpm -and -not $State.Colocate) {
        $alone += 5
    }
    if ($psm) {
        $alone += 13
    }
    if ([int]$State.Counts.PSMP -or [int]$State.Counts['HTML5GW']) {
        $alone += 3 + 3 * [Math]::Sign([int]$State.Counts['HTML5GW'])
    }
    if ([int]$State.Counts['PTA']) {
        $alone += 15
    }
    $longest = [int]($alone | Measure-Object -Maximum).Maximum
    # What is left once the Vault is there: the registrations in turn, then hardening and the last checks.
    $after = 0
    if ($pvwa) {
        $after = 3
    }
    if ($cpm) {
        $after += 4
    }
    if ($psm) {
        $after = [Math]::Max($after, 8)
    }
    $instances = $pvwa + $cpm + $psm + [int]$State.Counts.PSMP + [int]$State.Counts['HTML5GW'] + [int]$State.Counts['PTA']
    $after += 2 * [Math]::Max(0, $instances - 4)
    $minutes = [Math]::Max($vault + $after, $longest)
    if ((Get-PASUIDomainSlot $State)) {
        # A new forest first, and one restart for every server that joins.
        $minutes += 4
    }
    return [int][Math]::Max(3, $minutes)
}

function Get-PASUICommandText {
    # The same installation from the PowerShell prompt, for the advanced view. No password in it.
    param([hashtable]$State)
    $lines = New-Object System.Collections.ArrayList
    $paths = (@(Get-PASUIMediaPaths $State | ForEach-Object { "'" + ([string]$_).Replace("'", "''") + "'" }) -join ', ')
    [void]$lines.Add('$media = Get-PASMediaInventory -Path ' + $paths + ' | Get-PASMediaSelection')
    foreach ($kind in @($State.MediaManual.Keys | Sort-Object)) {
        [void]$lines.Add('$media[''' + $kind + '''] = ''' + ([string]$State.MediaManual[$kind].Path).Replace("'", "''") + '''')
    }
    $instances = @(Get-PASUIInstances $State | ForEach-Object { "@{Type='$($_.Type)';Name='$($_.Name)';Address='$($_.Address)';Username='$($_.Username)'}" })
    $command = '$lab = New-PASLabConfiguration -Environment ' + [string]$State.LabName + ' -VaultMode ' + [string]$State.VaultMode
    foreach ($slot in Get-PASUIServerSlots $State) {
        if ($slot.Key -eq 'vault') {
            $command += ' -PrimaryAddress ' + (Get-PASUISlotValue $State $slot 'Address')
        }
        if ($slot.Key -eq 'dr') {
            $command += ' -DRAddress ' + (Get-PASUISlotValue $State $slot 'Address')
        }
    }
    if ($State.VaultMode -eq 'Existing') {
        $command += ' -ExistingVaultAddress ' + [string]$State.ExistingVault
    }
    $command += ' -Media $media'
    if ($State.VaultMode -ne 'Existing') {
        $command += " -KeysFolder '" + ([string]$State.KeysFolder).Trim().Trim('"').Replace("'", "''") + "'"
    }
    if ($State.Hardening) { $command += ' -Hardening' }
    if ($State.AcceptEula) {
        $command += ' -AcceptEula'
    }
    $domainSlot = Get-PASUIDomainSlot $State
    if ($domainSlot) {
        $command += ' -DomainMode ' + [string]$State.Domain + ' -DomainName ' + [string]$State.DomainName + ' -DomainControllerAddress ' + (Get-PASUISlotValue $State $domainSlot 'Address')
    }
    if ($instances.Count) {
        $command += " ``" + "`n    -Instances @(" + ($instances -join ', ') + ')'
    }
    [void]$lines.Add($command)
    [void]$lines.Add('# Asks for the account of every server and for the Vault passwords:')
    [void]$lines.Add('Install-PASLab -Configuration $lab -Wait')
    return ($lines -join "`n")
}

function Get-PASUIStatusKind {
    # Maps a run or component status to one of four looks: ok, run, bad, idle.
    param([string]$Status)
    switch ($Status) {
        'Succeeded' { return 'ok' }
        'Running' { return 'run' }
        'Launching' { return 'run' }
        'Starting' { return 'run' }
        'Failed' { return 'bad' }
        'LaunchFailed' { return 'bad' }
        'Unknown' { return 'bad' }
        'Interrupted' { return 'bad' }
        'Blocked' { return 'bad' }
    }
    return 'idle'
}

function Get-PASUIStatusText {
    # A run status in plain words.
    param([string]$Status)
    switch ($Status) {
        'Succeeded' { return 'Finished' }
        'Running' { return 'Installing' }
        'Launching' { return 'Starting' }
        'Starting' { return 'Starting' }
        'Failed' { return 'Stopped with an error' }
        'LaunchFailed' { return 'Could not start' }
        'Unknown' { return 'Stopped, result unclear' }
        'Interrupted' { return 'Interrupted' }
        'Blocked' { return 'Blocked by another installation' }
        'Abandoned' { return 'Stopped by you' }
        'Pending' { return 'Waiting' }
        'LeftOut' { return 'Left out' }
    }
    return $Status
}

function Test-PASUIRunActive {
    param([string]$Status)
    return ($Status -in @('Running', 'Launching', 'Starting'))
}

function Get-PASUIStageText {
    param([string]$Stage)
    if (-not $Stage) {
        return ''
    }
    if ($script:PASUIStageNames.ContainsKey($Stage)) {
        return [string]$script:PASUIStageNames[$Stage]
    }
    if ($Stage -match 'reboot') {
        return 'Restarting the server'
    }
    if ($Stage -match '^(.+)-pass\d+$') {
        # The same step again after a restart the vendor installer asked for.
        return ((Get-PASUIStageText $Matches[1]) + ' (continued after the restart)')
    }
    $text = $Stage -replace '-', ' '
    return ($text.Substring(0, 1).ToUpperInvariant() + $text.Substring(1))
}

function Get-PASUIStepOfStage {
    # The step of the list a stage belongs to. A component can run a step in several parts: the step itself, a
    # restart of the server (<step>-reboot) and the step again (<step>-pass2). They count as the one step,
    # so that the number of steps does not grow while a component is installed. Seen: the stages that occurred.
    param([string]$Stage, [string[]]$Seen)
    if ($Stage -match '^(.+?)(-pass\d+)?(-reboot)?$' -and $Matches[1] -ne $Stage -and $Seen -contains $Matches[1]) {
        return [string]$Matches[1]
    }
    return $Stage
}

function Get-PASUIRunProgress {
    # What the run page shows: per component Done/Total steps and the current step; plus the totals.
    # Catalog: @{ <type> = <names of its steps> } (or the number of steps). With names, only these steps are
    # counted: what a run does besides them (the controller's own checks, an extra upload) changes no number.
    # PlanItems: @{ <component id> = @{ Address } }.
    param($Snapshot, [hashtable]$Catalog = @{}, [hashtable]$PlanItems = @{})
    $events = @($Snapshot.Events)
    $rows = New-Object System.Collections.ArrayList
    $doneAll = 0
    $totalAll = 0
    $leftOut = @(Get-PASUIRunLeftOut $Snapshot)
    foreach ($component in @($Snapshot.Components)) {
        $id = [string]$component.Id
        $type = [string]$component.Type
        if ($leftOut -contains $id) {
            # Left out after it failed (Resume-PASRun -LeaveOut): not installed, and not counted.
            $address = ''
            if ($PlanItems.ContainsKey($id)) {
                $address = [string]$PlanItems[$id].Address
            }
            [void]$rows.Add([pscustomobject]@{
                    Id = $id; Type = $type; Status = 'LeftOut'; Kind = 'idle'; Message = [string]$component.Message
                    Address = $address; Done = 0; Total = 0; Percent = 0; Current = ''; Waiting = ''
                    Checking = $false; GaveUp = $false
                })
            continue
        }
        $mine = @($events | Where-Object { [string]$_.Component -eq $id -and [string]$_.Stage })
        $seen = @($mine | ForEach-Object { [string]$_.Stage } | Select-Object -Unique)
        $finished = @($mine | Where-Object { [string]$_.Event -in @('TaskCompleted', 'TaskRevalidated') } | ForEach-Object { Get-PASUIStepOfStage ([string]$_.Stage) $seen } | Select-Object -Unique)
        if ($mine.Count -and [string]$mine[-1].Event -notin @('TaskCompleted', 'TaskRevalidated', 'TaskSkipped')) {
            # A later part of a step is running (its restart, or the step again): the step is not finished yet.
            $running = Get-PASUIStepOfStage ([string]$mine[-1].Stage) $seen
            $finished = @($finished | Where-Object { $_ -ne $running })
        }
        $total = 0
        $catalogKey = $type
        if ($type -eq 'DRVault') {
            $catalogKey = 'DR'
        }
        if ($Catalog.ContainsKey($catalogKey)) {
            $entry = $Catalog[$catalogKey]
            if ($entry -is [int]) {
                $total = $entry
            } else {
                $known = @($entry | ForEach-Object { [string]$_ })
                $total = $known.Count
                $finished = @($finished | Where-Object { $known -contains $_ })
            }
        }
        $done = $finished.Count
        if ($done -gt $total) {
            $total = $done
        }
        $status = [string]$component.Status
        if ($status -eq 'Succeeded') {
            if ($total -eq 0) {
                $total = 1
            }
            $done = $total
        }
        $current = ''
        if ($mine.Count -and $status -ne 'Succeeded') {
            $current = [string]$mine[-1].Stage
        }
        # A parallel installation: the component waits for the Vault or for the PVWA certificate.
        $waiting = ''
        $latest = @($events | Where-Object { [string]$_.Component -eq $id }) | Select-Object -Last 1
        if ($latest -and $status -notin @('Succeeded', 'Failed', 'Unknown', 'Blocked')) {
            if ([string]$latest.Event -eq 'VaultWaiting') {
                $waiting = 'Waiting for its turn at the Vault'
            } elseif ([string]$latest.Event -eq 'ComponentWaiting') {
                $waiting = 'Waiting for PVWA'
            } elseif ([string]$latest.Event -eq 'WaitingForMilestone') {
                $waiting = 'Waiting for the Primary Vault'
            }
        }
        # A continued installation looks at every finished step again before it goes on: that is a check,
        # not the step itself.
        $checking = ($mine.Count -and [string]$mine[-1].Event -eq 'TaskRevalidated' -and $status -notin @('Succeeded', 'Failed', 'Unknown', 'Blocked'))
        # The server was not continued because a server it depends on failed.
        $gaveUp = ($latest -and [string]$latest.Event -eq 'LaneWaitingEnded' -and $status -ne 'Succeeded')
        $address = ''
        if ($PlanItems.ContainsKey($id)) {
            $address = [string]$PlanItems[$id].Address
        }
        $percent = 0
        if ($total -gt 0) {
            $percent = [int][math]::Floor(100 * $done / $total)
        }
        [void]$rows.Add([pscustomobject]@{
                Id = $id
                Type = $type
                Status = $status
                Kind = (Get-PASUIStatusKind $status)
                Message = [string]$component.Message
                Address = $address
                Done = $done
                Total = $total
                Percent = $percent
                Current = $current
                Waiting = $waiting
                Checking = [bool]$checking
                GaveUp = [bool]$gaveUp
            })
        $doneAll += $done
        $totalAll += $total
    }
    $percentAll = 0
    if ($totalAll -gt 0) {
        $percentAll = [int][math]::Floor(100 * $doneAll / $totalAll)
    }
    if ([string]$Snapshot.Status -eq 'Succeeded') {
        $percentAll = 100
    }
    return [pscustomobject]@{
        Components = @($rows)
        Done = $doneAll
        Total = $totalAll
        Percent = $percentAll
    }
}

function Get-PASUIRunCatalog {
    # The step lists a run is counted against: those with the hardening steps when the run applies the vendor
    # hardening (property Hardening of its snapshot), the plain ones otherwise. The run decides, not the form:
    # the open installation may be another one than the lab on the form.
    param($Snapshot, [hashtable]$Catalog = @{}, [hashtable]$HardenedCatalog = @{})
    if ($Snapshot -and $Snapshot.PSObject.Properties['Hardening'] -and [bool]$Snapshot.Hardening -and $HardenedCatalog -and $HardenedCatalog.Count) {
        return $HardenedCatalog
    }
    return $Catalog
}

function Test-PASUIPlanHardened {
    # Does the lab that would be installed apply the vendor hardening? The planned configuration decides when
    # there is one: it is what Install-PASLab gets. The check box on the form can have been changed after it.
    param([hashtable]$State)
    $configuration = $State['Configuration']
    if ($configuration -is [System.Collections.IDictionary] -and $configuration['execution'] -is [System.Collections.IDictionary] -and
        $configuration['execution'].Contains('hardening')) {
        return [bool]$configuration['execution']['hardening']
    }
    return [bool]$State.Hardening
}

function Get-PASUIRunLeftOut {
    # The ids of the components a run left out (Resume-PASRun -LeaveOut).
    param($Snapshot)
    if (-not $Snapshot -or -not $Snapshot.PSObject.Properties['LeftOut']) {
        return @()
    }
    return @(@($Snapshot.LeftOut) | ForEach-Object { [string]$_ } | Where-Object { $_ })
}

function Get-PASUIFailures {
    # The steps that stopped a run, one per component (its last failed step), oldest first: Component, Stage,
    # Status (Failed or Unknown), Message and the retry step for Resume-PASRun. A step that failed and then
    # finished on a later try is not one of them; neither is a component that was left out.
    param($Snapshot)
    $leftOut = @(Get-PASUIRunLeftOut $Snapshot)
    $result = @()
    $components = @($Snapshot.Events | Where-Object { [string]$_.Stage -and [string]$_.Component } | ForEach-Object { [string]$_.Component } | Select-Object -Unique)
    foreach ($id in $components) {
        if ($leftOut -contains $id) {
            continue
        }
        $mine = @($Snapshot.Events | Where-Object { [string]$_.Component -eq $id -and [string]$_.Stage })
        $failed = @($mine | Where-Object { [string]$_.Status -in @('Failed', 'Unknown') }) | Select-Object -Last 1
        if (-not $failed) {
            continue
        }
        $stage = [string]$failed.Stage
        $later = @($mine | Where-Object { [string]$_.Stage -eq $stage }) | Select-Object -Last 1
        if ([string]$later.Event -in @('TaskCompleted', 'TaskRevalidated', 'TaskSkipped')) {
            continue
        }
        $result += [pscustomobject]@{
            Component = $id
            Stage = $stage
            Status = [string]$failed.Status
            Message = [string]$failed.Message
            RetryStep = ($id + ':' + $stage)
            Order = [array]::IndexOf(@($Snapshot.Events), $failed)
        }
    }
    return @($result | Sort-Object Order)
}

function Get-PASUIFailure {
    # The step that stopped a run last: Component, Stage, Message and the retry step for Resume-PASRun.
    param($Snapshot)
    $all = @(Get-PASUIFailures $Snapshot)
    if (-not $all.Count) {
        return $null
    }
    return $all[-1]
}

function Get-PASUILeaveOutCandidates {
    # The components a stopped run can finish without (Resume-PASRun -LeaveOut): those that failed and those
    # that were not continued because of them. Empty when one of them is the AD forest, the Vault, the DR
    # Vault or the first PVWA: the lab cannot be finished without it.
    param($Snapshot, $Progress)
    $firstPvwa = [string](@($Snapshot.Components | Where-Object { [string]$_.Type -eq 'PVWA' } | ForEach-Object { [string]$_.Id }) | Select-Object -First 1)
    $ids = @()
    foreach ($row in @($Progress.Components)) {
        if ($row.Kind -ne 'bad' -and -not $row.GaveUp) {
            continue
        }
        if ([string]$row.Type -in @('AD', 'Vault', 'DRVault') -or ([string]$row.Type -eq 'PVWA' -and [string]$row.Id -eq $firstPvwa)) {
            return @()
        }
        $ids += [string]$row.Id
    }
    return @($ids)
}

function Format-PASUIWhen {
    # A UTC time stamp as local "21 Nov 14:05". Empty when it cannot be read.
    param([string]$Utc)
    if (-not $Utc) {
        return ''
    }
    $when = [datetime]::MinValue
    $styles = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
    if (-not [datetime]::TryParse($Utc, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$when)) {
        return ''
    }
    return $when.ToLocalTime().ToString('d MMM HH:mm', [Globalization.CultureInfo]::InvariantCulture)
}

function Format-PASUITime {
    # A UTC time stamp as local "14:05:09", for the activity log.
    param([string]$Utc)
    $when = [datetime]::MinValue
    $styles = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
    if (-not $Utc -or -not [datetime]::TryParse($Utc, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$when)) {
        return ''
    }
    return $when.ToLocalTime().ToString('HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-PASUIEventKind {
    # How a log line is coloured: bad (failed), warn, ok (a step finished), run (a step started), or nothing.
    param($Entry)
    if ([string]$Entry.Status -in @('Failed', 'Unknown') -or [string]$Entry.Level -eq 'Error') {
        return 'bad'
    }
    if ([string]$Entry.Level -eq 'Warning' -or [string]$Entry.Event -eq 'Warning') {
        return 'warn'
    }
    if ([string]$Entry.Event -in @('TaskCompleted', 'TaskRevalidated', 'RunCompleted', 'ComponentCompleted')) {
        return 'ok'
    }
    if ([string]$Entry.Event -in @('TaskStarted', 'RunStarted', 'RunResumed', 'ControllerLaunched')) {
        return 'run'
    }
    return ''
}

function Format-PASUIDuration {
    # Minutes between two UTC time stamps (or until now) as "42 min" or "1 h 05 min".
    param([string]$StartUtc, [string]$EndUtc = '')
    $styles = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
    $start = [datetime]::MinValue
    if (-not [datetime]::TryParse($StartUtc, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$start)) {
        return ''
    }
    $end = [datetime]::UtcNow
    if ($EndUtc) {
        $parsed = [datetime]::MinValue
        if ([datetime]::TryParse($EndUtc, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) {
            $end = $parsed
        }
    }
    $minutes = [int][math]::Max(0, [math]::Floor(($end - $start).TotalMinutes))
    if ($minutes -lt 60) {
        return "$minutes min"
    }
    return ('{0} h {1:00} min' -f [int][math]::Floor($minutes / 60), ($minutes % 60))
}

function Format-PASUISeconds {
    # The time between two UTC time stamps as "12 s" or "3 min 05 s"; empty when one cannot be read.
    param([string]$StartUtc, [string]$EndUtc)
    $styles = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
    $start = [datetime]::MinValue
    $end = [datetime]::MinValue
    if (-not [datetime]::TryParse($StartUtc, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$start)) {
        return ''
    }
    if (-not [datetime]::TryParse($EndUtc, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$end)) {
        return ''
    }
    $seconds = [int][math]::Max(0, [math]::Round(($end - $start).TotalSeconds))
    if ($seconds -lt 60) {
        return "$seconds s"
    }
    return ('{0} min {1:00} s' -f [int][math]::Floor($seconds / 60), ($seconds % 60))
}

function Get-PASUIActivityRows {
    # The activity list of the installation page, newest first: one line per step of a component, not one
    # per event. A step that started is "running"; when it ends the same line says how it ended and how long
    # it took. A step that is tried again gets a new line. Everything else a run reports (the controller's
    # own lines, waiting, warnings, output of an installer) keeps its own line.
    # Rows: Kind (ok, run, warn, bad or empty), Time, Component, Step, Message.
    param([object[]]$Events, [int]$Limit = 200)
    $rows = New-Object System.Collections.ArrayList
    $open = @{}
    $skipped = @{}
    foreach ($entry in @($Events)) {
        if (-not $entry) {
            continue
        }
        $kindOfEvent = [string]$entry.Event
        $stage = [string]$entry.Stage
        $key = [string]$entry.Component + '|' + $stage
        $row = $null
        if ($stage -and $kindOfEvent -eq 'TaskStarted') {
            $row = @{ Kind = 'run'; Start = [string]$entry.TimestampUtc; Component = [string]$entry.Component; Stage = $stage; Message = 'running' }
            $open[$key] = $row
        } elseif ($stage -and $kindOfEvent -eq 'TaskCompleted' -and -not $open.ContainsKey($key) -and $skipped.ContainsKey($key)) {
            # A step that was skipped also reports that it is completed: its line says it already.
            $skipped.Remove($key)
            continue
        } elseif ($stage -and $kindOfEvent -in @('TaskCompleted', 'TaskRevalidated', 'TaskFailed', 'TaskSkipped', 'TaskUnknown')) {
            if ($kindOfEvent -eq 'TaskSkipped') {
                $skipped[$key] = $true
            }
            if ($open.ContainsKey($key)) {
                # The line of the step that was running: it moves up to where the step ended.
                $row = $open[$key]
                $open.Remove($key)
                [void]$rows.Remove($row)
            } else {
                $row = @{ Start = ''; Component = [string]$entry.Component; Stage = $stage }
            }
            $took = ''
            if ($row.Start) {
                $took = Format-PASUISeconds $row.Start ([string]$entry.TimestampUtc)
            }
            $row.Kind = Get-PASUIEventKind $entry
            switch ($kindOfEvent) {
                'TaskCompleted' {
                    $row.Message = 'done'
                    if ($took -and $took -ne '0 s') {
                        $row.Message = "done in $took"
                    }
                }
                'TaskRevalidated' {
                    $row.Message = 'already done, checked again'
                }
                'TaskSkipped' {
                    $row.Message = 'not needed, skipped'
                }
                default {
                    $row.Message = [string]$entry.Message
                }
            }
        } else {
            $row = @{ Kind = (Get-PASUIEventKind $entry); Component = [string]$entry.Component; Stage = $stage; Message = [string]$entry.Message }
        }
        $row.Time = [string]$entry.TimestampUtc
        [void]$rows.Add($row)
    }
    $shown = @($rows | Select-Object -Last $Limit)
    [array]::Reverse($shown)
    return @($shown | ForEach-Object {
            [pscustomobject]@{
                Kind = [string]$_.Kind
                Time = (Format-PASUITime ([string]$_.Time))
                Component = [string]$_.Component
                Step = (Get-PASUIStageText ([string]$_.Stage))
                Message = [string]$_.Message
            }
        })
}

function Test-PASUIReadyToInstall {
    # The Servers step may install: the plan is valid, the server check ran for the entries as they are now
    # and found no problem, and no check is running. Any change of an entry takes the result away
    # ($State.Preflight is cleared), so the servers are checked again first.
    param([hashtable]$State)
    if ($State.Checking -or -not $State.Configuration -or -not $State.Plan) {
        return $false
    }
    if (-not $State.Check -or -not [bool]$State.Check.Valid) {
        return $false
    }
    $rows = @($State.Preflight | Where-Object { $_ })
    if (-not $rows.Count) {
        return $false
    }
    return (-not @($rows | Where-Object { $_.Passed -is [bool] -and -not $_.Passed }).Count)
}

function Get-PASUIPvwaUrl {
    # The address of the web portal of a finished installation: the first PVWA that was installed, under the
    # computer name it was installed with (its certificate names it), else under its address. Empty when the
    # run has no PVWA or the window does not know where it is. PlanItems: @{ <id> = @{ Address; Name } }.
    param($Snapshot, [hashtable]$PlanItems = @{})
    if (-not $Snapshot) {
        return ''
    }
    $leftOut = @(Get-PASUIRunLeftOut $Snapshot)
    foreach ($component in @($Snapshot.Components)) {
        $id = [string]$component.Id
        if ([string]$component.Type -ne 'PVWA' -or [string]$component.Status -ne 'Succeeded' -or $leftOut -contains $id) {
            continue
        }
        if (-not $PlanItems.ContainsKey($id)) {
            continue
        }
        $where = [string]$PlanItems[$id]['Name']
        if (-not $where) {
            $where = [string]$PlanItems[$id]['Address']
        }
        if ($where -match '^[A-Za-z0-9][A-Za-z0-9.:-]*$') {
            return 'https://' + $where + '/PasswordVault'
        }
    }
    return ''
}
