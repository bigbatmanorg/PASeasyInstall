# Desired-state configuration. Pure data; no executable strings or plaintext secrets.
function Read-PASConfiguration {
    param([string]$Path, $Configuration)
    if ($Path -and $null -ne $Configuration) { throw 'Supply -Config OR -Configuration, not both' }
    if ($Path) {
        if (-not(Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Configuration file not found: $Path" }
        $Configuration = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    }
    if ($null -eq $Configuration) { throw 'Deployment configuration required' }
    $result = ConvertTo-PASHashtable $Configuration
    if ($result -isnot [System.Collections.IDictionary]) { throw 'Configuration root must be an object' }
    # Keep the existing wire format for saved projects and recipe inputs. The Lab
    # value is now an internal compatibility value, not an operator policy choice.
    if (-not $result.Contains('security') -or -not $result.security) { $result.security = @{} }
    if (-not $result.security.Contains('overrides') -or -not $result.security.overrides) { $result.security.overrides = @{} }
    $result.security.profile = 'Lab'
    if (-not $result.Contains('controllerAddress')) { $result.controllerAddress = '' }
    if (-not $result.Contains('execution') -or -not $result.execution) { $result.execution = @{ mode = 'Parallel' } }
    if (-not $result.execution.Contains('mode')) { $result.execution.mode = 'Parallel' }
    # Explicit old per-component hardening settings are understood. New plans use
    # execution.hardening; old configs without an explicit setting default to off.
    $hardening = [bool](Get-PASValue $result.execution 'hardening' $false)
    foreach ($type in @('Vault','PVWA','CPM','PSM','PSMP')) {
        $key = $type + '.ApplyHardening'
        if ($result.execution.Contains('hardening') -or -not $result.security.overrides.Contains($key)) {
            $result.security.overrides[$key] = $hardening
        }
    }
    # Never introduce an application-specific RDP policy.
    [void]$result.security.overrides.Remove('Vault.AllowRDP')
    return $result
}
function Get-PASDeploymentHostIds {
    param([hashtable]$Configuration)
    return @(@($Configuration.components | ForEach-Object { [string]$_.host }) + @($Configuration.activeDirectory.join) | Where-Object { $_ } | Sort-Object -Unique)
}
function New-PASConfigurationTemplate {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([ValidateSet('Vault', 'VaultDR', 'FullLab', 'ADOnly', 'ExistingVault', 'DomainJoin')][string]$Template = 'FullLab',
        [Parameter(Mandatory)][string]$Path, [switch]$Force)
    $hosts = @{
        'vault01' = @{address = '192.0.2.11'; os = 'Windows'; user = 'Administrator'; credentialRef = 'vault01' }
        'dr01' = @{address = '192.0.2.12'; os = 'Windows'; user = 'Administrator'; credentialRef = 'dr01' }
        'pam01' = @{address = '192.0.2.13'; os = 'Windows'; user = 'Administrator'; credentialRef = 'pam01' }
        'psm01' = @{address = '192.0.2.14'; os = 'Windows'; user = 'Administrator'; credentialRef = 'psm01' }
        'psmp01' = @{address = '192.0.2.15'; os = 'Linux'; user = 'root'; credentialRef = 'psmp01' }
        'dc01' = @{address = '192.0.2.10'; os = 'Windows'; user = 'Administrator'; credentialRef = 'dc01' }
    }
    $comps = @()
    if ($Template -in @('Vault', 'VaultDR', 'FullLab')) {
        $comps += @{
            id = 'vault'
            type = 'Vault'
            host = 'vault01'
            variant = 'Standalone'
        }
    }
    if ($Template -in @('VaultDR', 'FullLab')) { $comps += @{id = 'dr'; type = 'DRVault'; host = 'dr01'; variant = 'StandardDR' } }
    if ($Template -eq 'FullLab') {
        $comps += @{id = 'pvwa'; type = 'PVWA'; host = 'pam01'; variant = 'Standard'; options = @{} }
        $comps += @{id = 'cpm'; type = 'CPM'; host = 'pam01'; variant = 'Standard'; options = @{} }
        $comps += @{id = 'psm'; type = 'PSM'; host = 'psm01'; variant = 'Standard'; options = @{} }
        $comps += @{id = 'psmp'; type = 'PSMP'; host = 'psmp01'; variant = 'Standard'; options = @{} }
    }
    if ($Template -eq 'ADOnly') { $comps += @{id = 'ad'; type = 'AD'; host = 'dc01'; variant = 'NewForest' } }
    if ($Template -eq 'ExistingVault') { $comps += @{id = 'pvwa'; type = 'PVWA'; host = 'pam01'; variant = 'Standard'; options = @{} } }
    $config = [ordered]@{
        schemaVersion = 2; name = 'PASeasyLab'; mediaRoot = 'F:\CyberArk\InstallMedia'; controllerAddress = ''
        security = @{profile = 'Lab'; overrides = @{} }
        execution = @{mode = 'Parallel'; hardening = $false}
        vault = @{
            address = '192.0.2.11'
            adminUser = 'Administrator'
            secretRef = 'VaultAdmin'
            masterSecretRef = 'VaultMaster'
            drSecretRef = 'DRPassword'
            existing = ($Template -eq 'ExistingVault')
        }
        activeDirectory = @{
            mode = $(if ($Template -eq 'ADOnly') { 'Create' }else { 'None' })
            host = 'dc01'
            domain = 'pam.lab'
            join = @()
            joinUser = 'PAM\Administrator'
            createTestAccounts = $false
        }
        hosts = $hosts; components = $comps; media = @{}; options = @{}
    }
    if ($Template -eq 'ADOnly') {
        $config.vault.existing = $true
        $config.activeDirectory.join = @()
    }
    if ($Template -eq 'DomainJoin') {
        $config.vault.existing = $true
        $config.activeDirectory.mode = 'Existing'
        $config.activeDirectory.join = @('pam01')
        $config.activeDirectory.dnsServers = @('192.0.2.10')
    }
    if ((Test-Path -LiteralPath $Path) -and -not $Force) { throw "Configuration exists: $Path (use -Force to overwrite)" }
    if ($PSCmdlet.ShouldProcess($Path, 'Create sample deployment configuration')) {
        Write-PASJsonAtomic -Path $Path -Data $config
    }
    return $config
}
function Test-PASConfiguration {
    # The one validation of a deployment configuration: structure, topology and composition rules and,
    # with -CheckMedia, the installer files. Accepts hand-written and composed (New-PASDeploymentConfiguration)
    # configurations alike. Contacts no server. Returns Valid, Issues, Warnings and the normalized Configuration.
    [CmdletBinding()]param([string]$Config, $Configuration, [switch]$CheckMedia, [switch]$Strict)
    $c = Read-PASConfiguration -Path $Config -Configuration $Configuration
    $issues = New-Object 'System.Collections.Generic.List[string]'
    $warnings = New-Object 'System.Collections.Generic.List[string]'
    if ([int]$c.schemaVersion -ne 2) { $issues.Add('schemaVersion must be 2') }
    if ([string]$c.name -notmatch '^[A-Za-z0-9_.-]{1,64}$') { $issues.Add('name must be 1-64 safe characters') }
    if ($c.hosts -isnot [System.Collections.IDictionary]) { $issues.Add('hosts must be an object') }
    $ids = @{}
    $windows = @('Vault', 'DRVault', 'PVWA', 'CPM', 'PSM', 'AD')
    $linux = @('PSMP', 'HTML5GW', 'PTA')
    if ($c.vault -is [System.Collections.IDictionary]) {
        foreach ($field in @('secretRef', 'masterSecretRef', 'drSecretRef')) {
            if ($c.vault.Contains($field) -and
                ($c.vault[$field] -isnot [string] -or
                [string]::IsNullOrWhiteSpace($c.vault[$field]))) { $issues.Add("Vault $field must be a nonempty string") }
        }
        # A new Vault is installed with the operator's own keys from vault.keysFolder; keys are never generated.
        # 'keySource' is from lab files of 2.0.18 and earlier: Operator still reads, Generate is refused.
        $keySource = [string](Get-PASValue $c.vault 'keySource' '')
        $keysFolder = [string](Get-PASValue $c.vault 'keysFolder' '')
        $newVault = @($c.components | Where-Object { $_ -and [string]$_.type -eq 'Vault' }).Count -gt 0
        if ($keySource -and $keySource -ne 'Operator') {
            $issues.Add("vault.keySource '$keySource' is no longer supported: PASeasyInstall does not generate Vault keys. Remove keySource and set vault.keysFolder to the folder with your Vault keys")
        } elseif ($newVault -and -not $keysFolder.Trim()) {
            $issues.Add('A new Vault needs your Vault keys: set vault.keysFolder (New-PASLabConfiguration -KeysFolder, window: Vault keys) to the folder with server.key, recpub.key, rndbase.dat and recprv.key, or with operator and master subfolders')
        } elseif ($keysFolder.Trim() -and -not (Test-Path -LiteralPath $keysFolder -PathType Container)) {
            $issues.Add("Keys folder not found: $keysFolder")
        }
    }
    foreach ($entry in @($c.components)) {
        if ($null -eq $entry) { continue }
        $id = [string]$entry.id
        $type = [string]$entry.type
        $host = [string]$entry.host
        if ($id -notmatch '^[a-z][a-z0-9_-]{0,39}$' -or
            $ids.ContainsKey($id)) { $issues.Add("Invalid or duplicate component id '$id'") }else { $ids[$id] = $true }
        if ($type -notin @($windows + $linux)) { $issues.Add("Unsupported component type: $type") }
        if (-not $c.hosts -or -not $c.hosts.Contains($host)) {
            $issues.Add("Component $id references unknown host $host")
            continue
        }
        $target = $c.hosts[$host]
        $entryOptions = Get-PASValue $entry 'options' $null
        $label = [string](Get-PASValue $entry 'name' '')
        if (-not $label) { $label = $id }
        if ($type -eq 'PTA') {
            if (-not [bool](Get-PASValue $entryOptions 'acceptEula' $false)) {
                $issues.Add("Accept the CyberArk license agreement (EULA) for PTA ($label): options.acceptEula = true")
            }
            if (-not @($c.components | Where-Object { $_ -and $_.type -eq 'PVWA' }).Count) {
                $issues.Add("PTA ($label) needs a PVWA in the same lab: PTA connects to it and PVWA must trust PTA")
            }
            if (-not [string](Get-PASValue (Get-PASValue $c 'options' @{}) 'cyberArkRpmKey' '')) {
                $issues.Add("PTA ($label) needs a PSMP package in the media folder: it holds the CyberArk package signing key the PTA installer checks")
            }
            if ([string](Get-PASValue $entryOptions 'vaultTimezone' 'UTC') -eq 'UTC') {
                $warnings.Add("PTA ($label) assumes that the Vault server runs in UTC. Set the time zone of the Vault server (tz database name, for example Europe/Berlin) as VaultTimezone of the PTA instance.")
            }
        }
        if ($type -eq 'HTML5GW') {
            if (-not [bool](Get-PASValue $entryOptions 'acceptEula' $false)) {
                $issues.Add("Accept the CyberArk license agreement (EULA) for the HTML5 Gateway ($label): options.acceptEula = true")
            }
            # The gateway is entered into the PVWA configuration from a PVWA server of the same lab.
            if (-not @($c.components | Where-Object { $_ -and $_.type -eq 'PVWA' }).Count) {
                $issues.Add("The HTML5 Gateway ($label) needs a PVWA in the same lab: it is registered there")
            }
            if (-not [string](Get-PASValue (Get-PASValue $c 'options' @{}) 'pacliPackage' '')) {
                $issues.Add("The HTML5 Gateway ($label) needs the PACLI package in the media folder: it enters the gateway into the PVWA configuration")
            }
        }
        if ($type -eq 'PSMP' -and -not [bool](Get-PASValue $entryOptions 'acceptEula' $false)) {
            $issues.Add("Accept the CyberArk license agreement (EULA) for the PSMP installer ($label): options.acceptEula = true")
        }
        # pvwaTrustFrom: this CPM pins the HTTPS certificate of a PVWA of the same deployment. The run
        # controller reads that certificate from the PVWA server right before the CPM is installed.
        $trustFrom = [string](Get-PASValue $entryOptions 'pvwaTrustFrom' '')
        if ($trustFrom) {
            if ($type -notin @('CPM', 'PSM', 'HTML5GW', 'PTA')) { $issues.Add("${label}: options.pvwaTrustFrom is only valid for a CPM, a PSM, an HTML5 Gateway or PTA") }
            if (@($c.components | Where-Object { $_ -and [string]$_.id -eq $trustFrom -and $_.type -eq 'PVWA' }).Count -ne 1) {
                $issues.Add("$label trusts PVWA '$trustFrom', which is not part of this deployment")
            }
            if (Get-PASValue $entryOptions 'pvwaTrustCertificateFile' '') { $issues.Add("${label}: use either options.pvwaTrustFrom or options.pvwaTrustCertificateFile, not both") }
        }
        $entryUser = [string](Get-PASValue $entry 'user' '')
        if ($entryUser -and [string]$target.user -ne $entryUser) {
            $issues.Add("$label shares server $host with another component but uses account '$entryUser' instead of '$($target.user)'")
        }
        if ($type -in $windows -and $target.os -ne 'Windows') { $issues.Add("$type requires Windows ($host)") }
        if ($type -in $linux -and $target.os -ne 'Linux') { $issues.Add("$type requires Linux ($host)") }
        if ($type -in @('Vault', 'DRVault', 'AD') -and
            @($c.components | Where-Object { $_ -and $_.host -eq $host }).Count -gt 1) { $issues.Add("$type must have its own dedicated host ($host)") }
        if ($type -in @('Vault', 'DRVault') -and
            @($c.activeDirectory.join) -contains $host) { $issues.Add("Vault host $host must not be domain joined") }
        if ($type -eq 'AD' -and $c.activeDirectory.mode -eq 'None') { $issues.Add('AD selected but activeDirectory.mode=None') }
        if ($type -eq 'PSM') { $warnings.Add('PSM restricts untrusted creation at the Windows Temp root to protect the native TLS backup; existing child permissions are preserved. Connector compatibility requires functional qualification.') }
        if ($type -eq 'CPM') {
            $options = Get-PASValue $entry 'options' @{}
            $trustFile = [string](Get-PASValue $options 'pvwaTrustCertificateFile' '')
            $trustHash = [string](Get-PASValue $options 'pvwaTrustCertificateSHA256' '')
            if (($trustFile -or
                    $trustHash) -and
                (-not $trustFile -or
                $trustHash -notmatch '^[A-Fa-f0-9]{64}$')) { $issues.Add('CPM public trust certificate requires options.pvwaTrustCertificateFile and pvwaTrustCertificateSHA256') }
            if ($CheckMedia -and
                $trustFile -and
                -not(Test-Path -LiteralPath $trustFile -PathType Leaf)) { $issues.Add('CPM public trust certificate file is missing') }
            if ((Get-PASValue $options 'allowPinnedLeafTrust' $null) -ne $null) { $issues.Add('CPM leaf trust exception must use audited Lab security override CPM.AllowPinnedLeafTrust') }
        }
        if ($type -eq 'PSMP') { $warnings.Add("$type Linux installation requires qualification on the selected target distribution and supplied media") }
        if ($CheckMedia -and $type -notin @('Vault', 'DRVault', 'AD')) {
            $mediaPath = [string](Get-PASValue $entry 'media' '')
            if (-not $mediaPath -or
                -not(Test-Path -LiteralPath $mediaPath -PathType Leaf)) { $issues.Add("Media ZIP missing for component '$id' ($mediaPath)") }
        }
    }
    # "Who installs" goes into vendor XML files and the ASCII response file of the Vault.
    foreach ($name in @('installerName', 'installerCompany')) {
        $value = Get-PASValue (Get-PASValue $c 'options' @{}) $name $null
        if ($null -ne $value -and [string]$value -cnotmatch '^[A-Za-z0-9][A-Za-z0-9 .,_()&+-]{0,63}$') {
            $issues.Add("options.$name must be 1 to 64 characters: letters, digits, spaces and . , _ ( ) & + -")
        }
    }
    if ($CheckMedia -and $issues.Count -eq 0) {
        # The Vault needs more than its installer ZIPs. Report every missing file here, before a run is started.
        try {
            foreach ($row in @(Get-PASVaultMediaStatus -Configuration $c)) {
                if ($row.Status -eq 'Ready') {
                    continue
                }
                $hint = ''
                if ($row.Key -in @('VaultTemplate', 'DRTemplate', 'VC2013x86')) {
                    $hint = ' (it comes from the "Vault Ansible Role" ZIP of the CyberArk media; put that ZIP into the media folder)'
                }
                if ($row.Key -in @('OperatorServerKey', 'OperatorRecPubKey', 'OperatorRndBase', 'MasterRecPrvKey')) {
                    $hint = ' (the keys folder needs server.key, recpub.key and rndbase.dat of the operator keys and recprv.key of the master keys: one folder with all four, or a folder with operator and master subfolders)'
                }
                if ($row.Key -in @('VCx86', 'VCx64')) {
                    $hint = ' (put the CPM, PVWA or PSM ZIP into the media folder: it contains the runtime. Or download VC_redist.x86.exe and VC_redist.x64.exe from Microsoft and put them there)'
                }
                $issues.Add("Vault media file '$($row.Label)' is $($row.Status)$hint")
            }
        } catch {
            $issues.Add("Vault media could not be checked: $($_.Exception.Message)")
        }
    }
    # A public join-only run has no CyberArk media or Vault authentication dependency.
    # Keep empty deployments invalid unless they explicitly join eligible Windows hosts.
    $joinOnly = $c.activeDirectory.mode -eq 'Existing' -and @($c.activeDirectory.join).Count -gt 0
    if ($joinOnly) {
        foreach ($joinId in @($c.activeDirectory.join)) {
            if (-not $c.hosts.Contains([string]$joinId) -or $c.hosts[[string]$joinId].os -ne 'Windows') { $joinOnly = $false }
        }
    }
    if (@($c.components).Count -eq 0 -and
        -not $joinOnly) { $issues.Add('At least one component or an explicit Existing AD Windows domain join is required') }
    foreach ($limited in @('PVWA', 'CPM', 'PSM', 'PSMP', 'HTML5GW', 'PTA')) {
        if (@($c.components | Where-Object { $_ -and $_.type -eq $limited }).Count -gt 4) { $issues.Add("At most 4 $limited server(s) are supported") }
    }
    # One PTA per Vault: every PTA registers as the same Vault user (PTAAppUser), so a second one takes the Vault
    # connection over from the first. Only a warning here, so that a run started before this rule can still be
    # opened and finished; Start-PASDeployment refuses a new run with more than one.
    if (@($c.components | Where-Object { $_ -and $_.type -eq 'PTA' }).Count -gt 1) { $warnings.Add('Only one PTA server is supported: a new installation with more than one is refused.') }
    # 'execution' is written by New-PASDeploymentConfiguration. Parallel: the servers are installed at the
    # same time (Private\Run\Lanes.ps1). Sequential, or no key: one component after the other.
    $execution = Get-PASValue $c 'execution' $null
    if ($null -ne $execution) {
        $executionMode = [string](Get-PASValue $execution 'mode' 'Sequential')
        if ($executionMode -notin @('Sequential', 'Parallel')) { $issues.Add('execution.mode must be Sequential or Parallel') }
    }
    # Docs/OPEN-VAULT-HARDENING.md (owner's decision 2026-12-10): the vendor hardening of a new Vault takes WinRM
    # away from the built-in Administrator, so the run cannot finish its Vault. A warning, not a refusal: the
    # combination has to stay runnable for the work on that problem.
    $hardensNewVault = [bool](Get-PASValue $c.security.overrides 'Vault.ApplyHardening' $false)
    if ($hardensNewVault -and @($c.components | Where-Object { $_ -and [string]$_.type -eq 'Vault' }).Count) {
        $warnings.Add('Vendor hardening of a new Vault is not supported in this version: after the hardening the controller can no longer manage the Vault server, and the installation stops at the step harden-primary. Install the Vault without hardening (no -Hardening; window: Advanced, "Apply the vendor hardening" off).')
    }

    if ($c.activeDirectory.mode -notin @('None', 'Create', 'Existing')) { $issues.Add('activeDirectory.mode must be None, Create or Existing') }
    if ($c.activeDirectory.mode -eq 'Existing' -and @($c.activeDirectory.join).Count) {
        # The servers that join must ask a DNS server of the domain.
        $domainDns = @(Get-PASValue $c.activeDirectory 'dnsServers' @() | Where-Object { [string]$_ })
        $parsed = $null
        if (-not $domainDns.Count -or @($domainDns | Where-Object { -not [Net.IPAddress]::TryParse([string]$_, [ref]$parsed) }).Count) {
            $issues.Add('An existing domain needs the IPv4 address of one of its DNS servers (activeDirectory.dnsServers; -DomainControllerAddress)')
        }
        $warnings.Add('Existing domain: the CyberArk hardening GPOs are not imported. They are in the Hardening folder of the PVWA, CPM and PSM packages ("In Domain"); import and link them in the domain yourself.')
    }
    if ($c.activeDirectory.mode -eq 'Create' -and
        @($c.components | Where-Object { $_.type -eq 'AD' }).Count -ne 1) { $issues.Add('AD mode Create requires one AD component') }
    if ($c.activeDirectory.mode -eq 'Existing' -and
        @($c.components | Where-Object { $_.type -eq 'AD' }).Count) { $issues.Add('AD component is only for creating a new domain') }
    if (@($c.activeDirectory.join).Count -gt 0 -and $c.activeDirectory.mode -ne 'None') {
        foreach ($hName in @($c.activeDirectory.join)) {
            if (-not $c.hosts.Contains([string]$hName)) {
                $issues.Add("Domain join host does not exist: $hName")
                continue
            }
            if ($c.hosts[[string]$hName].os -ne 'Windows') { $issues.Add("Linux domain joins are not implemented: $hName") }
            if (@($c.components | Where-Object { $_.host -eq $hName -and $_.type -in @('Vault', 'DRVault', 'AD') }).Count) { $issues.Add("Vault/DC cannot be joined by deployment: $hName") }
        }
    }
    # Multiple host IDs for one literal endpoint bypass dedicated-role and join guards.
    # Co-location must use one host record so every policy sees the same identity.
    $usedHosts = @(Get-PASDeploymentHostIds $c)
    $reservedCredentialAliases = @()
    if (@($c.components | Where-Object { $_.type -eq 'Vault' }).Count) { $reservedCredentialAliases += @('PrimaryAdmin', 'DRAdmin') }
    $reservedCredentialAliases += @($c.components | Where-Object { $_.type -eq 'AD' } | ForEach-Object { ([string]$_.id) + '-domain' })
    foreach ($entry in @($c.components)) {
        if ($null -eq $entry) { continue }
        if ([string]$entry.id -in $usedHosts -and
            [string]$entry.id -ne [string]$entry.host) { $issues.Add("Component '$($entry.id)' collides with a different host's credential key; use distinct IDs") }
        if ([string]$entry.id -in $reservedCredentialAliases) { $issues.Add("Component '$($entry.id)' collides with a reserved runtime credential alias") }
    }
    foreach ($hostId in $usedHosts) {
        if ($hostId -in $reservedCredentialAliases) { $issues.Add("Host '$hostId' collides with a reserved runtime credential alias") }
    }
    $seenAddresses = @{}
    foreach ($hostId in $usedHosts) {
        if (-not $c.hosts.Contains($hostId)) { continue }
        $hostRecord = $c.hosts[$hostId]
        if ($hostRecord.Contains('credentialRef') -and
            ($hostRecord.credentialRef -isnot [string] -or
            [string]::IsNullOrWhiteSpace($hostRecord.credentialRef))) { $issues.Add("Host '$hostId' credentialRef must be a nonempty string") }
        $address = ([string]$c.hosts[$hostId].address).TrimEnd('.').ToLowerInvariant()
        $ip = $null
        if ([Net.IPAddress]::TryParse($address, [ref]$ip)) {
            if ($ip.IsIPv4MappedToIPv6) { $ip = $ip.MapToIPv4() }
            $address = $ip.ToString()
        }
        if ($seenAddresses.ContainsKey($address)) { $issues.Add("Host aliases $($seenAddresses[$address]) and $hostId use the same endpoint; use one host record for co-location") }
        else { $seenAddresses[$address] = $hostId }
    }
    $shared = @($c.components | Where-Object { $_.type -in @('PVWA', 'CPM', 'PSM') } | Group-Object -Property { [string]$_.host } | Where-Object { $_.Count -gt 1 })
    foreach ($group in $shared) { $warnings.Add("Co-located components on $($group.Name) require lab qualification; vendor Orchestrator does not qualify the combination") }
    if ($c.activeDirectory.mode -ne 'None' -and
        [string]$c.activeDirectory.domain -notmatch '^[a-zA-Z0-9][a-zA-Z0-9.-]{2,252}$') { $issues.Add('Invalid AD DNS domain name') }
    if ($c.activeDirectory.mode -eq 'Create' -and
        $c.vault.existing -and
        @($c.components | Where-Object { $_.type -notin @('AD') }).Count -gt 0) { $warnings.Add('Existing Vault configured; no new primary Vault will be installed') }
    if ($ids.ContainsKey('dr') -and -not $ids.ContainsKey('vault')) { $issues.Add('DR requires Primary Vault in the same new deployment') }
    if (@($c.components | Where-Object { $_.type -eq 'DRVault' }).Count -gt 0 -and
        (@($c.components | Where-Object { $_.type -eq 'Vault' }).Count -ne 1 -or
        [bool]$c.vault.existing)) { $issues.Add('DR is only supported with a new Primary Vault in the same deployment; attaching DR to an existing Vault is not supported') }
    if (@($c.components | Where-Object { $_.type -eq 'Vault' }).Count -gt 1) { $issues.Add('Only one new primary Vault is qualified in v2') }
    if (@($c.components | Where-Object { $_.type -eq 'DRVault' }).Count -gt 1) { $issues.Add('Only one DR Vault is qualified in v2') }
    if ($c.security.profile -notin @('Secure', 'Lab')) { $issues.Add('security.profile must be Secure or Lab') }
    if ($c.security.profile -eq 'Secure' -and
        $c.security.overrides -and
        $c.security.overrides.Count -gt 0) { $issues.Add('Security overrides require profile Lab') }
    if ($c.security.overrides) {
        foreach ($name in $c.security.overrides.Keys) {
            if ($c.security.overrides[$name] -isnot [bool]) { $issues.Add("Security override $name must be a JSON boolean") }
            if ($name -notin @('Vault.AllowRDP', 'PVWA.ValidateTLS', 'CPM.ValidatePVWA', 'CPM.AllowPinnedLeafTrust', 'WinRM.RequireHTTPS', 'WinRM.SkipCACheck', 'WinRM.SkipCNCheck', 'Vault.ApplyHardening', 'PVWA.ApplyHardening', 'CPM.ApplyHardening', 'PSM.ApplyHardening', 'PSMP.ApplyHardening')) {
                $issues.Add("Unknown/unsupported lab override '$name'")
            }
        }
    }
    foreach ($key in @($c.hosts.Keys)) {
        if ($key -notmatch '^[a-z][a-z0-9_-]{0,39}$') { $issues.Add("Invalid host id '$key'") }
        $h = $c.hosts[$key]
        if (-not $h.address -or [string]$h.address -match '[\s;`"\x00-\x1f]') { $issues.Add("Unsafe/empty address for $key") }
        if ($h.os -notin @('Windows', 'Linux')) { $issues.Add("Invalid OS for $key") }
        if ($h.os -eq 'Linux' -and -not $h.user) { $issues.Add("SSH user required for $key") }
        if ($h.os -eq 'Windows' -and $c.security.profile -eq 'Secure' -and $h.Contains('useSsl') -and -not [bool]$h.useSsl) {
            $issues.Add("Secure policy requires WinRM HTTPS on Windows host $key. Use Lab with explicit override to allow HTTP")
        }
    }
    # Do not silently persist conventional secret property names in the config.
    $raw = ($c | ConvertTo-Json -Depth 60)
    if ($raw -match '"(?:password|vaultAdminPassword|masterPassword|secretValue)"\s*:') { $issues.Add('Configuration appears to contain a plaintext password field: use credential/secret references') }
    if ($Strict -and $warnings.Count) { foreach ($w in $warnings) { $issues.Add($w) } }
    return [pscustomobject]@{
        Valid = ($issues.Count -eq 0)
        Issues = @($issues.ToArray())
        Warnings = @($warnings.ToArray())
        Configuration = $c
    }
}
