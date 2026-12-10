# One run = one deployment = one controller process. Components are installed one after the other.
function Assert-PASWindowsController {
    if ($env:OS -ne 'Windows_NT' -or $PSVersionTable.PSEdition -ne 'Desktop') {
        throw 'Qualified deployment controller requires Windows PowerShell 5.1 on Windows. Planning and diagnostics are available elsewhere.'
    }
}
function Get-PASRunDirectory {
    param([Parameter(Mandatory)][string]$RunId, [string]$DataRoot = (Get-PASDataRoot))
    if ($RunId -notmatch '^[0-9a-f]{32}$') { throw 'Invalid RunId' }
    return (Join-Path (Join-Path $DataRoot 'Runs') $RunId)
}
function Save-PASEnvelope {
    param([string]$Path, [hashtable]$Credentials, [hashtable]$Secrets)
    $null = Assert-PASWindowsIdentity
    $dir = Split-Path $Path -Parent
    Protect-PASDirectory $dir
    $data = @{schemaVersion = 2; ownerSid = (Assert-PASWindowsIdentity); credentials = @{}; secrets = @{} }
    foreach ($key in $Credentials.Keys) {
        $credential = $Credentials[$key]
        if ($credential -isnot [Management.Automation.PSCredential]) { throw "CredentialMap[$key] must be a PSCredential" }
        $data.credentials[$key] = @{user = $credential.UserName; cipher = ($credential.Password | ConvertFrom-SecureString) }
    }
    foreach ($key in $Secrets.Keys) {
        $value = $Secrets[$key]
        if ($value -isnot [Security.SecureString]) { throw "SecretMap[$key] must be a SecureString" }
        $data.secrets[$key] = $value | ConvertFrom-SecureString
    }
    if (Test-Path -LiteralPath $Path) { throw 'Refusing to replace credential envelope' }
    [IO.File]::WriteAllText($Path, ($data | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
    $sid = Assert-PASWindowsIdentity
    & icacls.exe $Path '/inheritance:r' '/grant:r' "*${sid}:F" '*S-1-5-18:F' | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
        throw 'Credential envelope ACL failed'
    }
}
function Read-PASEnvelope {
    param([string]$Path)
    $raw = Read-PASJson $Path
    if (-not $raw -or
        $raw.schemaVersion -ne 2 -or
        $raw.ownerSid -ne (Assert-PASWindowsIdentity)) { throw 'Credential envelope absent or owned by another identity' }
    $credentials = @{}
    $secrets = @{}
    foreach ($p in $raw.credentials.PSObject.Properties) {
        $credentials[$p.Name] = [Management.Automation.PSCredential]::new([string]$p.Value.user, ($p.Value.cipher | ConvertTo-SecureString))
    }
    foreach ($p in $raw.secrets.PSObject.Properties) { $secrets[$p.Name] = $p.Value | ConvertTo-SecureString }
    return @{Credentials = $credentials; Secrets = $secrets }
}
function Test-PASControllerAlive {
    # Is the controller process recorded in a run record still running? $true, $false, or $null when the
    # process list cannot be read (then nobody may conclude that it stopped).
    # A PID alone is not enough (Windows reuses PIDs): the process start time must match the recorded one.
    param($Record)
    if (-not (Get-PASValue $Record 'controllerPid' $null)) { return $false }
    try {
        $process = Get-CimInstance Win32_Process -Filter ('ProcessId = ' + [int]$Record.controllerPid) -ErrorAction Stop
    } catch {
        return $null
    }
    if (-not $process) { return $false }
    $started = [string](Get-PASValue $Record 'controllerStartedUtc' '')
    if ($started) {
        $difference = $process.CreationDate.ToUniversalTime() - [DateTime]::Parse($started).ToUniversalTime()
        return ([Math]::Abs($difference.TotalMilliseconds) -lt 1)
    }
    return ([string]$process.CommandLine).Contains([string]$Record.id)
}
function Get-PASRunRecord {
    # The run record (run.json) as stored, except that a run whose controller process is gone is reported
    # as Interrupted (or LaunchFailed when no controller ever started): a dead controller never looks alive.
    [CmdletBinding()]param([Parameter(Mandatory)][string]$RunId, [string]$DataRoot = (Get-PASDataRoot))
    $dir = Get-PASRunDirectory $RunId $DataRoot
    $run = Read-PASJson (Join-Path $dir 'run.json')
    if (-not $run) { return $null }
    if ($run.status -notin @('Running', 'Launching')) { return $run }
    if ($run.controllerPid) {
        if ((Test-PASControllerAlive $run) -eq $false) {
            $run.status = 'Interrupted'
            $run.message = 'The controller process ended without recording an outcome. Resume the run: it reconciles what happened on the servers.'
        }
        return $run
    }
    # Launching without a controller PID: the controller is starting right now, or it never started.
    $started = [DateTime]::MinValue
    $parsed = [DateTime]::TryParse([string]$run.startedUtc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal, [ref]$started)
    if (-not $parsed -or ([DateTime]::UtcNow - $started).TotalMinutes -gt 2) {
        $run.status = 'LaunchFailed'
        $run.message = 'The controller process never started for this run. Resume it or start a new run.'
    }
    return $run
}
function Get-PASRunRecords {
    [CmdletBinding()]param([string]$DataRoot = (Get-PASDataRoot))
    $dir = Join-Path $DataRoot 'Runs'
    if (-not(Test-Path $dir)) { return @() }
    return @(Get-ChildItem -LiteralPath $dir -Directory | ForEach-Object { Get-PASRunRecord -RunId $_.Name -DataRoot $DataRoot } | Where-Object { $_ } | Sort-Object startedUtc -Descending)
}
function Write-PASRunEvent {
    # One line in the run's own event journal (run root). Engine steps write theirs to <run>\<target>\events.jsonl.
    # $Stage is the step the event belongs to (shown as the event's Stage), $Level its severity.
    param([string]$Dir, [string]$Event, [string]$Message, [string]$ComponentId = '', [string]$Stage = '',
        [ValidateSet('Information', 'Warning', 'Error')][string]$Level = 'Information')
    $line = [ordered]@{
        timestampUtc = [DateTime]::UtcNow.ToString('o')
        event = $Event
        component = $ComponentId
        taskId = $Stage
        level = $Level
        message = $Message
    }
    $text = ($line | ConvertTo-Json -Compress) + "`n"
    $path = Join-Path $Dir 'events.jsonl'
    # The lanes of a parallel run write to this file too: when another one has it open, try again shortly.
    for ($attempt = 1; ; $attempt++) {
        try {
            [IO.File]::AppendAllText($path, $text, [Text.UTF8Encoding]::new($false))
            return
        } catch [IO.IOException] {
            if ($attempt -ge 50) {
                throw
            }
            Start-Sleep -Milliseconds 40
        }
    }
}
function Assert-PASEnvironmentNotRunning {
    # A new run for an environment name is refused only while another run of that name has a live controller.
    # Failed, Unknown, Interrupted, Blocked and Abandoned runs do not block: the target locks on the servers
    # (Invoke-PASRemoteLock) are what protects a half-installed server from a different run.
    param([string]$Name, [string]$DataRoot, [string]$ExcludeRunId = '')
    $live = @(Get-PASRunRecords -DataRoot $DataRoot | Where-Object { $_.name -eq $Name -and $_.id -ne $ExcludeRunId -and $_.status -in @('Launching', 'Running') })
    if ($live.Count) {
        throw "Environment '$Name' is being deployed right now by run $($live[0].id) (controller process $($live[0].controllerPid)). Wait for it, or stop it with Stop-PASRun -RunId $($live[0].id) -Force."
    }
}
function Wait-PASControllerHandover {
    # A controller that was just started writes its process id and start time into run.json once it holds the run
    # lock. Until then the record still shows the previous outcome (for a resumed run: Interrupted, Failed, ...).
    # Returns $true when the started controller has written itself in; $false when that process ended first or
    # the deadline passed (the record then shows what really happened, or the old outcome).
    param(
        [string]$RunId,
        [string]$DataRoot,
        [int]$ControllerPid,
        [datetime]$StartedAfterUtc,
        [int]$TimeoutSeconds = 60
    )
    $path = Join-Path (Get-PASRunDirectory $RunId $DataRoot) 'run.json'
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ($true) {
        $raw = Read-PASJson $path
        $stamp = [string](Get-PASValue $raw 'controllerStartedUtc' '')
        if ($raw -and [int](Get-PASValue $raw 'controllerPid' 0) -eq $ControllerPid -and $stamp -and
            [datetime]::Parse($stamp).ToUniversalTime() -ge $StartedAfterUtc) {
            return $true
        }
        if (-not (Get-Process -Id $ControllerPid -ErrorAction SilentlyContinue)) {
            return $false
        }
        if ([DateTime]::UtcNow -ge $deadline) {
            return $false
        }
        Start-Sleep -Milliseconds 200
    }
}
function Wait-PASControllerCompletion {
    param(
        [string]$RunId,
        [string]$DataRoot,
        [int]$ControllerPid = 0,
        [datetime]$ControllerStartedAfterUtc = [datetime]::MinValue
    )
    $bootstrapDeadline = [DateTime]::UtcNow.AddSeconds(60)
    do {
        $observed = Get-PASRunRecord -RunId $RunId -DataRoot $DataRoot
        if (-not $observed) { throw 'Controller run metadata disappeared' }
        if ($ControllerPid) {
            $stamp = [string](Get-PASValue $observed 'controllerStartedUtc' '')
            $newOwner = ($observed.controllerPid -eq $ControllerPid -and
                $stamp -and
                [datetime]::Parse($stamp).ToUniversalTime() -ge $ControllerStartedAfterUtc)
            if (-not $newOwner) {
                if ([DateTime]::UtcNow -ge $bootstrapDeadline) { throw 'New controller bootstrap was not observed; original run outcome is unchanged' }
                Start-Sleep -Milliseconds 100
                continue
            }
        }
        if ($observed.status -eq 'Succeeded') { return }
        if ($observed.status -notin @('Launching', 'Running')) { throw ('Deployment ' + $RunId + ' stopped: ' + [string]$observed.message) }
        if (-not $observed.controllerPid -and
            [DateTime]::UtcNow -ge $bootstrapDeadline) { throw 'Controller bootstrap was not observed; inspect the run and execution policy before resuming' }
        Start-Sleep -Seconds 1
    }while ($true)
}
function Assert-PASVaultInstallationSecrets {
    param([hashtable]$Configuration, [hashtable]$Secrets, [switch]$ReferencesResolved)
    # Only native Vault installation uses the qualified PACLI v15 text grammar.
    # Existing-Vault REST credentials and the Master recovery password are separate contracts.
    $vaults = @($Configuration.components | Where-Object { $_.type -eq 'Vault' })
    if (-not $vaults.Count) { return }
    if (-not $ReferencesResolved) { $Secrets = Resolve-PASSecretMap -Config $Configuration -SecretMap $Secrets }
    $required = @('VaultAdmin', 'VaultMaster')
    if (@($Configuration.components | Where-Object { $_.type -eq 'DRVault' }).Count) { $required += 'DRPassword' }
    foreach ($name in $required) {
        if (-not $Secrets.ContainsKey($name) -or
            $Secrets[$name] -isnot [Security.SecureString] -or
            $Secrets[$name].Length -eq 0) { throw ($name + ' SecureString is required before Vault installation') }
        $plain = $null
        try {
            $plain = Get-PASSecretPlaintext $Secrets[$name]
            if ($name -eq 'VaultMaster') {
                if ($plain -match '[^\x20-\x21\x23-\x7e]') { throw 'VaultMaster requires printable ASCII without double quotes for the supplied unescaped installer response format; no target changes were dispatched' }
                continue
            }
            if ($plain.Length -gt 4096 -or
                $plain -match '[^\x20-\x21\x23-\x7e]') { throw ($name + ' requires printable ASCII without double quotes for supplied PACLI v15; no target changes were dispatched') }
        } finally { $plain = $null }
    }
}
function Start-PASDeployment {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([string]$Config, $Configuration, [hashtable]$CredentialMap = @{}, [hashtable]$SecretMap = @{},
        [string]$DataRoot = (Get-PASDataRoot), [switch]$Foreground, [switch]$PlanOnly)
    $requested = Read-PASConfiguration -Path $Config -Configuration $Configuration
    if (@($requested.components | Where-Object { $_ -and $_.type -eq 'PTA' }).Count -gt 1) {
        throw 'Only one PTA server is supported. Every PTA registers in the Vault as the same user (PTAAppUser), so a second PTA takes the Vault connection over from the first. Keep one PTA in the configuration.'
    }
    $assessment = Test-PASConfiguration -Config $Config -Configuration $Configuration -CheckMedia
    if (-not $assessment.Valid) { throw ($assessment.Issues -join '; ') }
    $c = $assessment.Configuration
    $plan = Get-PASDeploymentPlan -Configuration $c -ResolveMedia
    if ($PlanOnly) { return $plan }
    Assert-PASWindowsController
    if (-not $PSCmdlet.ShouldProcess([string]$c.name, 'Start CyberArk deployment')) { return $plan }
    Assert-PASVaultInstallationSecrets -Configuration $c -Secrets $SecretMap
    Assert-PASEnvironmentNotRunning -Name ([string]$c.name) -DataRoot $DataRoot
    # WinRM needs an explicit local account for workgroup servers ('Administrator' -> '.\Administrator').
    $CredentialMap = ConvertTo-PASControllerCredentialMap $c $CredentialMap
    $id = [guid]::NewGuid().ToString('N')
    $dir = Get-PASRunDirectory $id $DataRoot
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    Protect-PASDirectory $dir
    Write-PASJsonAtomic (Join-Path $dir 'config.json') $c
    Write-PASJsonAtomic (Join-Path $dir 'plan.json') $plan
    $run = [ordered]@{schemaVersion = 2; id = $id; name = $c.name; status = 'Launching'; startedUtc = [DateTime]::UtcNow.ToString('o');
        finishedUtc = $null; controllerPid = $null; currentComponent = ''; message = 'Starting deployment controller'; configDigest = $plan.ConfigDigest
    }
    Write-PASJsonAtomic (Join-Path $dir 'run.json') $run
    $envelope = Join-Path $dir ('credentials-' + [guid]::NewGuid().ToString('N') + '.json')
    $consoleChild = ($Foreground -and @($c.components | Where-Object { $c.hosts[[string]$_.host].os -eq 'Linux' }).Count -gt 0)
    try {
        if ($Foreground -and -not $consoleChild) {
            Invoke-PASRunController -RunId $id -DataRoot $DataRoot -InMemoryAuth @{
                Credentials = $CredentialMap
                Secrets = $SecretMap
            }
        } else {
            Save-PASEnvelope -Path $envelope -Credentials $CredentialMap -Secrets $SecretMap
            $scriptPath = Join-Path $script:PASRoot 'Controllers/Invoke-PASRunController.ps1'
            $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
            $args = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $scriptPath + '" -RunId "' + $id + '" -DataRoot "' + $DataRoot + '" -Envelope "' + $envelope + '"'
            # Win32 OpenSSH requires a real console even with redirected stdin.
            # A fresh hidden console also works when this API is called over SSH.
            $startup = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{
                ShowWindow = [uint16]0
                CreateFlags = [uint32]16
            }
            $launchAfter = [DateTime]::UtcNow.AddSeconds(-1)
            $spawn = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{
                CommandLine = ('"' + $exe + '" ' + $args)
                CurrentDirectory = $script:PASRoot
                ProcessStartupInformation = $startup
            }
            if ($spawn.ReturnValue -ne 0 -or
                -not $spawn.ProcessId) { throw "Cannot start controller: Win32_Process.Create=$($spawn.ReturnValue)" }
            # The child owns run state after dispatch; a parent write can overwrite completion.
        }
    } catch {
        if (Test-Path $envelope) { Remove-Item $envelope -Force -ErrorAction SilentlyContinue }
        $observed = Read-PASJson (Join-Path $dir 'run.json')
        if (-not $observed -or $observed.status -eq 'Launching') {
            $why = [string]$_.Exception.Message
            if ($_.Exception -is [Security.Cryptography.CryptographicException] -or $why -match 'Access is denied') {
                $why += ' (The credentials are handed to the controller with Windows DPAPI. Start the deployment from a local session on the controller - console or RDP - not from a remote PowerShell session.)'
            }
            $run.status = 'LaunchFailed'
            $run.message = 'The controller could not be started: ' + $why
            $run.finishedUtc = [DateTime]::UtcNow.ToString('o')
            Write-PASJsonAtomic (Join-Path $dir 'run.json') $run
        }
        throw
    }
    if ($consoleChild) { Wait-PASControllerCompletion -RunId $id -DataRoot $DataRoot -ControllerPid ([int]$spawn.ProcessId) -ControllerStartedAfterUtc $launchAfter }
    return $id
}
function Resolve-PASRetrySteps {
    <# -RetryStep names steps the operator wants executed again after inspecting the server:
       '<step>' or '<component>:<step>', for example 'install' or 'cpm01:install'.
       Returns @{ <engine target> = @(<step id>, ...) } for the named steps whose journal says Failed or
       Unknown. A name that matches no such step is an error, so nothing is ever retried by accident. #>
    param([string]$RunDirectory, [string[]]$RetryStep = @())
    $result = @{}
    $journals = @(Get-ChildItem -LiteralPath $RunDirectory -Directory -ErrorAction SilentlyContinue |
            ForEach-Object { Join-Path $_.FullName 'state.json' } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
    foreach ($entry in @($RetryStep | Where-Object { $_ })) {
        if ($entry -notmatch '^(?:(?<component>[A-Za-z0-9_.-]+):)?(?<step>[A-Za-z0-9_.-]+)$') {
            throw "Invalid -RetryStep '$entry'. Use <step> or <component>:<step>."
        }
        $wantedComponent = [string]$Matches['component']
        $step = [string]$Matches['step']
        $found = $false
        foreach ($journal in $journals) {
            $target = Split-Path -Leaf (Split-Path -Parent $journal)
            if ($wantedComponent -and
                $wantedComponent -ne $target -and
                $wantedComponent -ne (ConvertTo-PASComponentId $target)) { continue }
            $state = Read-PASJournal $journal
            $stepState = Get-PASValue (Get-PASValue $state 'steps' $null) $step $null
            if ($stepState -and [string](Get-PASValue $stepState 'status' '') -in @('Failed', 'Unknown')) {
                if (-not $result.ContainsKey($target)) { $result[$target] = @() }
                if ($result[$target] -notcontains $step) { $result[$target] += $step }
                $found = $true
            }
        }
        if (-not $found) { throw "-RetryStep '$entry': this run has no step of that name that is Failed or Unknown." }
    }
    return $result
}
# ---- Components left out of a run (Resume-PASRun -LeaveOut). A server that failed can be left out, so that
#      the run finishes without it: it is not installed, nothing waits for it, and the integrations and the
#      lab check leave it out too. The ids are kept in left-out.json of the run directory.
function Get-PASRunLeftOut {
    # The ids of the components this run leaves out (empty: none).
    param([Parameter(Mandatory)][string]$RunDirectory)
    $path = Join-Path $RunDirectory 'left-out.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return @()
    }
    $data = Read-PASJson $path
    return @(@(Get-PASValue $data 'components' @()) | ForEach-Object { [string]$_ } | Where-Object { $_ })
}
function Resolve-PASLeaveOut {
    <# Checks the ids given to -LeaveOut against the run and returns every id the run leaves out from now on
       (those it left out before, then the new ones). Only a component that nothing else needs can be left
       out: not the AD forest, the Vault, the DR Vault or the first PVWA (the others sign in through it).
       A component that this run installed and verified cannot be left out. #>
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$RunDirectory, [string[]]$LeaveOut = @())
    $result = @(Get-PASRunLeftOut -RunDirectory $RunDirectory)
    $firstPvwa = [string](@($Config.components | Where-Object { [string]$_.type -eq 'PVWA' } | ForEach-Object { [string]$_.id }) | Select-Object -First 1)
    foreach ($id in @($LeaveOut | Where-Object { $_ } | ForEach-Object { [string]$_ })) {
        $component = @($Config.components | Where-Object { [string]$_.id -eq $id })[0]
        if (-not $component) {
            throw "-LeaveOut '$id': this run has no component of that name."
        }
        $type = [string]$component.type
        if ($type -in @('AD', 'Vault', 'DRVault')) {
            throw "-LeaveOut '$id': a $type cannot be left out, the lab needs it. Correct the cause and try the step again."
        }
        if ($type -eq 'PVWA' -and $id -eq $firstPvwa) {
            throw "-LeaveOut '$id': the first PVWA cannot be left out, the other components sign in through it. Correct the cause and try the step again."
        }
        $journal = Join-Path (Join-Path $RunDirectory $id) 'state.json'
        if (Test-Path -LiteralPath $journal -PathType Leaf) {
            $state = $null
            try {
                $state = Read-PASJournal $journal
            } catch {
                $state = $null
            }
            if ($state -and [string](Get-PASValue $state 'status' '') -eq 'Succeeded') {
                throw "-LeaveOut '$id': it is installed and verified, there is nothing to leave out."
            }
        }
        if ($result -notcontains $id) {
            $result += $id
        }
    }
    return @($result)
}
function Save-PASRunLeftOut {
    # Writes the ids the run leaves out (Resolve-PASLeaveOut) to left-out.json.
    param([Parameter(Mandatory)][string]$RunDirectory, [string[]]$LeftOut = @())
    Write-PASJsonAtomic (Join-Path $RunDirectory 'left-out.json') ([ordered]@{ schemaVersion = 1; components = @($LeftOut) })
}
function Remove-PASLeftOutComponent {
    # The configuration of a run without the components it leaves out. A server that has no component left
    # is not joined to the domain either (and gets no hardening GPO).
    param([Parameter(Mandatory)]$Config, [string[]]$LeftOut = @())
    $LeftOut = @($LeftOut | Where-Object { $_ })
    if (-not $LeftOut.Count) {
        return $Config
    }
    $hostsBefore = @($Config.components | Where-Object { $LeftOut -contains [string]$_.id } | ForEach-Object { [string]$_.host })
    $Config.components = @($Config.components | Where-Object { $LeftOut -notcontains [string]$_.id })
    $empty = @($hostsBefore | Where-Object {
            $name = $_
            -not @($Config.components | Where-Object { [string]$_.host -eq $name }).Count
        })
    $ad = Get-PASValue $Config 'activeDirectory' $null
    if ($ad -and $empty.Count -and $null -ne (Get-PASValue $ad 'join' $null)) {
        $ad.join = @(@($ad.join) | Where-Object { $empty -notcontains [string]$_ })
    }
    return $Config
}
function Resume-PASDeployment {
    <#
    .SYNOPSIS
    Resumes a run that stopped: finished components are revalidated, the remaining ones are installed.
    .DESCRIPTION
    Uses the run's saved configuration and plan. Remote attempts that were still running are reconciled,
    never started a second time. A step that ended Failed or Unknown is not repeated on its own: inspect
    the server, then name the step with -RetryStep to run it again.
    -RetryFailedPreflight runs a failed read-only Linux preflight again, for example after you installed a
    missing OS package on the server.
    .PARAMETER RetryStep
    Step ids to execute again, as '<step>' or '<component>:<step>' (for example 'install', 'cpm01:register').
    Only steps whose journal says Failed or Unknown are accepted.
    .PARAMETER LeaveOut
    Ids of components that failed and are left out: the run finishes without them (see Resolve-PASLeaveOut).
    .EXAMPLE
    Resume-PASDeployment -RunId 688d8e04f1874d41a75cda4441c00553 -CredentialMap $creds -SecretMap $secrets -Confirm:$false
    .EXAMPLE
    Resume-PASDeployment -RunId $id -CredentialMap $creds -SecretMap $secrets -RetryStep 'pvwa01:install' -Confirm:$false
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]param([Parameter(Mandatory)][string]$RunId,
        [hashtable]$CredentialMap = @{}, [hashtable]$SecretMap = @{}, [string]$DataRoot = (Get-PASDataRoot),
        [string[]]$RetryStep = @(), [switch]$Foreground, [switch]$RetryFailedPreflight, [string[]]$LeaveOut = @())
    $run = Get-PASRunRecord -RunId $RunId -DataRoot $DataRoot
    if (-not $run) { throw 'Run not found' }
    if ($run.status -notin @('Failed', 'Unknown', 'Interrupted', 'LaunchFailed', 'Blocked')) { throw "Cannot resume a run whose status is $($run.status)" }
    Assert-PASWindowsController
    $dir = Get-PASRunDirectory $RunId $DataRoot
    # Fail here, in the caller's console, when a name is wrong; the controller resolves the names again.
    $RetryStep = @($RetryStep | Where-Object { $_ })
    [void](Resolve-PASRetrySteps -RunDirectory $dir -RetryStep $RetryStep)
    $savedConfig = Read-PASConfiguration -Path (Join-Path $dir 'config.json')
    $leftOut = @(Resolve-PASLeaveOut -Config $savedConfig -RunDirectory $dir -LeaveOut $LeaveOut)
    $retryLeftOut = @($RetryStep | Where-Object { $_ -match '^([A-Za-z0-9_.-]+):' -and $leftOut -contains $Matches[1] })
    if ($retryLeftOut.Count) { throw "-RetryStep '$($retryLeftOut[0])': that component is left out of this run." }
    if (-not $PSCmdlet.ShouldProcess($RunId, 'Resume deployment')) { return $run }
    if (@($LeaveOut | Where-Object { $_ }).Count) {
        Save-PASRunLeftOut -RunDirectory $dir -LeftOut $leftOut
        Write-PASRunEvent $dir 'ComponentsLeftOut' ('Left out of this run, not installed: ' + ($leftOut -join ', ')) '' '' 'Warning'
    }
    $envelope = Join-Path $dir ('credentials-' + [guid]::NewGuid().ToString('N') + '.json')
    $CredentialMap = ConvertTo-PASControllerCredentialMap $savedConfig $CredentialMap
    $consoleChild = ($Foreground -and
        @($savedConfig.components | Where-Object { $savedConfig.hosts[[string]$_.host].os -eq 'Linux' }).Count -gt 0)
    if ($Foreground -and
        -not $consoleChild) {
        Invoke-PASRunController -RunId $RunId -DataRoot $DataRoot -InMemoryAuth @{
            Credentials = $CredentialMap
            Secrets = $SecretMap
        } -Resume -RetryFailedPreflight:$RetryFailedPreflight -RetryStep $RetryStep
    } else {
        Save-PASEnvelope -Path $envelope -Credentials $CredentialMap -Secrets $SecretMap
        $scriptPath = Join-Path $script:PASRoot 'Controllers/Invoke-PASRunController.ps1'
        $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $args = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $scriptPath + '" -RunId "' + $RunId + '" -DataRoot "' + $DataRoot + '" -Envelope "' + $envelope + '" -Resume'
        if ($RetryFailedPreflight) { $args += ' -RetryFailedPreflight' }
        # Step names were checked above ([A-Za-z0-9_.:-] only); they travel as one comma-separated argument.
        if ($RetryStep.Count) { $args += ' -RetryStep "' + ($RetryStep -join ',') + '"' }
        $startup = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{
            ShowWindow = [uint16]0
            CreateFlags = [uint32]16
        }
        $launchAfter = [DateTime]::UtcNow.AddSeconds(-1)
        $spawn = Invoke-CimMethod Win32_Process Create -Arguments @{
            CommandLine = ('"' + $exe + '" ' + $args)
            CurrentDirectory = $script:PASRoot
            ProcessStartupInformation = $startup
        }
        if ($spawn.ReturnValue -ne 0 -or -not $spawn.ProcessId) {
            if (Test-Path -LiteralPath $envelope) { Remove-Item -LiteralPath $envelope -Force -ErrorAction SilentlyContinue }
            throw "Cannot start the resume controller: Win32_Process.Create=$($spawn.ReturnValue)"
        }
        # Return only once the new controller owns the run: until then the record shows the old outcome, and a
        # caller that follows the run (Resume-PASRun -Wait) would take it for the end of this resume.
        if (-not $consoleChild -and
            -not (Wait-PASControllerHandover -RunId $RunId -DataRoot $DataRoot -ControllerPid ([int]$spawn.ProcessId) -StartedAfterUtc $launchAfter)) {
            Write-Warning "The resume controller (process $($spawn.ProcessId)) has not taken over run $RunId. Get-PASRun -RunId $RunId shows the state of the run."
        }
    }
    if ($consoleChild) { Wait-PASControllerCompletion -RunId $RunId -DataRoot $DataRoot -ControllerPid ([int]$spawn.ProcessId) -ControllerStartedAfterUtc $launchAfter }
    return $RunId
}
# ---- One run = one controller process. execution.mode Sequential installs the components one after the other:
#      AD forest -> domain joins -> Vault (+DR) -> PVWA, CPM, PSM, PSMP (plan order).
#      execution.mode Parallel installs the servers at the same time, with the same functions (Lanes.ps1).
#      In parallel mode gateway registration and PTA trust run when verified prerequisites are ready;
#      sequential mode performs finalizations in its established order. Domain GPOs remain final.
#      Every function below takes the run context ($Run) created by Invoke-PASRunControllerCore:
#        RunId, DataRoot, Directory, Config (in memory), Credentials, Secrets,
#        Record (content of run.json) and RecordPath, Target (engine target that is running),
#        SshReady (Linux hosts already bootstrapped by this process), RetryFailedPreflight,
#        Retry (@{ engine target = step ids the operator wants executed again }).

function Set-PASRunCurrentComponent {
    param([hashtable]$Run, [string]$ComponentId)
    $Run.Record.currentComponent = $ComponentId
    # No engine target is running until Invoke-PASRunTarget starts one (see Get-PASRunFailureStatus).
    $Run.Target = ''
    if ($Run.ContainsKey('Lane')) {
        # A lane of a parallel run (Lanes.ps1) only reports; the controller writes run.json.
        $Run.Current[[string]$Run.Lane] = $ComponentId
        return
    }
    Write-PASJsonAtomic $Run.RecordPath $Run.Record
}
function Get-PASComponentRunFiles {
    # Where one component keeps its generated workflow, its inventory and its journal inside the run directory.
    param([string]$RunDirectory, [string]$ComponentId)
    $payload = Join-Path (Join-Path $RunDirectory 'Payloads') $ComponentId
    return @{
        Workflow = Join-Path (Join-Path $payload 'Workflows') ($ComponentId + '.psd1')
        Inventory = Join-Path $payload 'inventory.psd1'
        State = Join-Path (Join-Path $RunDirectory $ComponentId) 'state.json'
    }
}
function Add-PASFrozenMedia {
    # Approves a file that was resolved at run time (captured PVWA certificate, re-selected PSMP package).
    # The Transfer step uploads only files listed in $script:PASFrozenMedia with a matching SHA-256.
    param([string]$Path, [string]$SHA256)
    if ($null -eq $script:PASFrozenMedia -or -not $Path -or -not $SHA256) { return }
    $full = [IO.Path]::GetFullPath($Path)
    if (-not $script:PASFrozenMedia.ContainsKey($full)) { $script:PASFrozenMedia[$full] = $SHA256.ToUpperInvariant() }
}
function Initialize-PASComponentRun {
    <# Prepares one component right before it runs and returns the paths of its workflow, inventory and journal.
       Pre-steps on the controller: key-based SSH for a Linux server, the PSMP package matching the server's
       distribution, the certificate of the PVWA a CPM pins. Then the component's own workflow and inventory
       are written. The inventory is written last and marks the component as prepared: on resume it is reused
       unchanged, because the engine pins a digest of workflow + inventory in the component's journal. #>
    param([hashtable]$Run, [hashtable]$Component)
    $config = $Run.Config
    $id = [string]$Component.id
    $type = [string]$Component.type
    $hostId = [string]$Component.host
    $hostRecord = $config.hosts[$hostId]
    $files = Get-PASComponentRunFiles $Run.Directory $id
    $prepared = Test-Path -LiteralPath $files.Inventory -PathType Leaf

    # Linux servers of a composed configuration carry the controller key paths; make key sign-in work first.
    $hasSshKey = ($hostRecord.os -eq 'Linux' -and
        [string](Get-PASValue $hostRecord 'identityFile' '') -and
        [string](Get-PASValue $hostRecord 'knownHostsFile' ''))
    if ($hasSshKey) {
        # One at a time on this controller: the Linux servers share the known-hosts file and the media cache.
        $prepareLock = Enter-PASVaultLock -Address ('prepare-' + [string]$Run.RunId) -TimeoutSeconds 1800
        try {
            if (-not $Run.SshReady.ContainsKey($hostId)) {
                $lab = ([string]$config.security.profile -eq 'Lab')
                $password = Get-PASHostCredential $config $Run.Credentials $hostId $id
                try {
                    Invoke-PASSshBootstrap -HostId $hostId -HostRecord $hostRecord -Credential $password -Lab $lab -Directory $Run.Directory
                } catch {
                    # A server that another run installed (and hardened) may refuse the password: the real
                    # reason is that run's lock, which cannot be read without signing in. Name it.
                    $owner = Find-PASLocalLockOwner -Address ([string]$hostRecord.address) -RunId ([string]$Run.RunId) -DataRoot ([string]$Run.DataRoot)
                    if ($owner) {
                        throw ("PAExecLocked: server $([string]$hostRecord.address) is still locked by run $owner of this controller (it did not finish there), so this run cannot sign in. " +
                            "Resume that run (Resume-PASRun -RunId $owner), or reset the server and release the lock (Stop-PASRun -RunId $owner -ReleaseLocksAfterReset -CredentialMap ...). " +
                            "Sign-in error: " + [string]$_.Exception.Message)
                    }
                    throw
                }
                $Run.SshReady[$hostId] = $true
            }
            if (-not $prepared -and $type -eq 'PSMP') {
                Select-PASPsmpMediaForHost -Component $Component -HostRecord $hostRecord -Directory $Run.Directory -DataRoot $Run.DataRoot
            }
        } finally {
            Exit-PASVaultLock $prepareLock
        }
    }
    if ($type -eq 'PTA') {
        # The PTA installer application signs in as root of its own server: the configuration step needs that password.
        $rootCredential = Get-PASHostCredential $config $Run.Credentials $hostId $id
        if (-not $rootCredential -or $rootCredential.Password.Length -eq 0) {
            throw "PTA ($id) needs the root password of its server (the PTA installer application signs in with it). Pass the account of server '$hostId' with its password."
        }
        if (-not $Run.Secrets.ContainsKey('PTARoot-' + $id)) {
            $Run.Secrets['PTARoot-' + $id] = $rootCredential.Password
        }
    }
    if (-not $prepared -and $type -in @('CPM', 'PSM', 'HTML5GW', 'PTA')) {
        $options = Get-PASValue $Component 'options' $null
        $trustFrom = [string](Get-PASValue $options 'pvwaTrustFrom' '')
        if ($trustFrom) {
            # The CPM registration checks the HTTPS certificate of every PVWA registered in the Vault, so the
            # CPM must trust all PVWAs of the deployment: one certificate, or a bundle when there are several.
            $trustLock = Enter-PASVaultLock -Address ('prepare-' + [string]$Run.RunId) -TimeoutSeconds 1800
            try {
                $trust = Get-PASPvwaTrustBundle -Configuration $config -PvwaId $trustFrom -Credentials $Run.Credentials -Directory $Run.Directory
            } finally {
                Exit-PASVaultLock $trustLock
            }
            $options.Remove('pvwaTrustFrom')
            $options.pvwaTrustCertificateFile = [string]$trust.File
            $options.pvwaTrustCertificateSHA256 = [string]$trust.SHA256
        }
    }
    if (-not $prepared) {
        [void](New-PASComponentWorkflow -Component $Component -Configuration $config -RunDirectory $Run.Directory)
        $inventory = New-PASRuntimeInventory -Config $config -RunDirectory $Run.Directory -CredentialMap $Run.Credentials -ComponentId $id
        [IO.File]::WriteAllText($files.Inventory, (ConvertTo-PASLiteral $inventory), [Text.UTF8Encoding]::new($false))
    }
    # Files named by the (new or reused) inventory are what this component may upload.
    $values = (Import-PowerShellDataFile -Path $files.Inventory).Values.Components[$id]
    Add-PASFrozenMedia ([string](Get-PASValue $values 'MediaZip' '')) ([string](Get-PASValue $values 'MediaSHA256' ''))
    Add-PASFrozenMedia ([string](Get-PASValue $values 'PVWATrustCertificateFile' '')) ([string](Get-PASValue $values 'PVWATrustCertificateSHA256' ''))
    Add-PASFrozenMedia ([string](Get-PASValue $values 'RpmKeyFile' '')) ([string](Get-PASValue $values 'RpmKeySHA256' ''))
    return $files
}
function Invoke-PASRunTarget {
    # Runs one engine workflow of the run, or resumes it when its journal already exists. A target whose
    # journal says Succeeded is only revalidated (read-only) by the engine, so a resumed run continues
    # with the first component that is not finished.
    param([hashtable]$Run, [string]$Target, [string]$WorkflowPath, [string]$InventoryPath, [string[]]$Retry = @())
    $Run.Target = $Target
    $statePath = Join-Path (Join-Path $Run.Directory $Target) 'state.json'
    $resume = Test-Path -LiteralPath $statePath -PathType Leaf
    $arguments = @{
        WorkflowPath = $WorkflowPath; InventoryPath = $InventoryPath; StateRoot = (Join-Path $Run.DataRoot 'Runs')
        RunId = $Run.RunId; Credentials = $Run.Credentials; Secrets = $Run.Secrets; Resume = $resume
    }
    # Steps to execute again: named by the operator (-RetryStep) or a failed read-only preflight.
    $retrySteps = @($Retry)
    if ($Run.Retry.ContainsKey($Target)) { $retrySteps += @($Run.Retry[$Target]) }
    $retrySteps = @($retrySteps | Where-Object { $_ } | Select-Object -Unique)
    if ($resume -and $retrySteps.Count) { $arguments.Retry = $retrySteps }
    # Steps that open a Vault session take the Vault lock of this address (Locks.ps1).
    $vaultAddress = [string](Get-PASValue (Get-PASValue $Run.Config 'vault' $null) 'address' '')
    if ($vaultAddress) { $arguments.VaultAddress = $vaultAddress }
    # A lane of a parallel run: its Vault steps wait for their turn and its steps announce themselves (Lanes.ps1).
    if ($Run.ContainsKey('VaultGate') -and $Run.VaultGate) { $arguments.VaultGate = $Run.VaultGate }
    if ($Run.ContainsKey('StepSignals') -and $Run.StepSignals.Count) { $arguments.StepSignals = $Run.StepSignals }
    Invoke-PASWorkflow @arguments | Out-Null
}
function Add-PASDomainCredentialAlias {
    # After promotion the local Administrator of the new domain controller is the domain Administrator:
    # same password, domain name. The AD target signs in with '<component id>-domain' once the local
    # account is gone. An alias supplied by the caller is kept.
    param([hashtable]$Config, [hashtable]$Credentials)
    foreach ($component in @($Config.components | Where-Object { $_.type -eq 'AD' })) {
        $id = [string]$component.id
        $domainRef = $id + '-domain'
        if ($Credentials.ContainsKey($domainRef) -or -not $Credentials.ContainsKey($id)) { continue }
        $netbios = ([string]$Config.activeDirectory.domain).Split('.')[0].ToUpperInvariant()
        $configuredNetbios = [string](Get-PASValue (Get-PASValue $component 'options' $null) 'domainNetbios' '')
        if ($configuredNetbios) { $netbios = $configuredNetbios }
        $user = ([string]$Credentials[$id].UserName).Split([char]92)[-1].Split('@')[0]
        $Credentials[$domainRef] = [pscredential]::new(($netbios + '\' + $user), $Credentials[$id].Password)
    }
}
function Invoke-PASActiveDirectoryForest {
    # Domain promotion runs before the joins and before every PAM component.
    param([hashtable]$Run)
    $components = @($Run.Config.components | Where-Object { $_.type -eq 'AD' })
    if (-not $components.Count) { return }
    $component = $components[0]
    $id = [string]$component.id
    if (-not $Run.Credentials.ContainsKey($id)) { throw 'AD host credential required' }
    Add-PASDomainCredentialAlias -Config $Run.Config -Credentials $Run.Credentials
    Set-PASRunCurrentComponent $Run $id
    Write-PASRunEvent $Run.Directory 'ADForest' 'Creating/verifying Active Directory forest' $id
    $files = Initialize-PASComponentRun -Run $Run -Component $component
    Invoke-PASRunTarget -Run $Run -Target $id -WorkflowPath $files.Workflow -InventoryPath $files.Inventory
    Write-PASRunEvent $Run.Directory 'ComponentCompleted' 'Verified AD' $id
}
function Invoke-PASDomainJoins {
    # Joins the servers to the domain. -OnlyHost: only this server (a lane of a parallel run joins its own).
    param([hashtable]$Run, [string]$OnlyHost = '')
    $config = $Run.Config
    if ($config.activeDirectory.mode -eq 'None') { return }
    foreach ($hostId in @($config.activeDirectory.join | Where-Object { -not $OnlyHost -or [string]$_ -eq $OnlyHost })) {
        $id = 'join-' + [string]$hostId
        $workflow = Join-Path (Join-Path (Join-Path (Join-Path $Run.Directory 'Payloads') $id) 'Workflows') ($id + '.psd1')
        $inventory = Join-Path $Run.Directory ($id + '-inventory.psd1')
        if (-not (Test-Path -LiteralPath $workflow) -or -not (Test-Path -LiteralPath $inventory)) {
            $join = New-PASDomainJoinWorkflow -Config $config -HostId ([string]$hostId) -RunDirectory $Run.Directory
            $workflow = $join.Workflow
            $inventory = $join.Inventory
        }
        if (-not $Run.Credentials.ContainsKey([string]$hostId)) { throw "Missing host PSCredential for domain join host $hostId" }
        if (-not $Run.Secrets.ContainsKey('DomainJoinPassword')) { throw 'DomainJoinPassword SecureString is required for domain joins' }
        Set-PASRunCurrentComponent $Run $id
        Write-PASRunEvent $Run.Directory 'DomainJoin' "Joining $hostId to $($config.activeDirectory.domain)" $id
        Invoke-PASRunTarget -Run $Run -Target $id -WorkflowPath $workflow -InventoryPath $inventory
    }
}
function Invoke-PASGatewayRegistration {
    # After the components: every HTML5 Gateway of the lab is entered into the PVWA configuration, from the
    # first PVWA server (see Private\Config\GatewayRegistration.ps1).
    # -Installed: after a parallel run in which a server failed: the ids of the components that are installed.
    # A gateway is then registered only when it, every PVWA and every PSM are among them.
    param([hashtable]$Run, [string[]]$Installed = $null)
    $gateways = @($Run.Config.components | Where-Object { $_.type -eq 'HTML5GW' })
    if ($null -ne $Installed -and $gateways.Count) {
        $needed = @($Run.Config.components | Where-Object { $_.type -in @('PVWA', 'PSM', 'HTML5GW') } | ForEach-Object { [string]$_.id })
        $missing = @($needed | Where-Object { $Installed -notcontains $_ })
        if ($missing.Count) {
            Write-PASRunEvent $Run.Directory 'Warning' ('The HTML5 Gateway is not registered in PVWA yet, because these are not installed: ' + ($missing -join ', ')) '' '' 'Warning'
            return
        }
    }
    foreach ($item in @(New-PASGatewayRegistrationWorkflow -Config $Run.Config -RunDirectory $Run.Directory)) {
        Add-PASFrozenMedia -Path $item.Archive -SHA256 (Get-FileHash -LiteralPath $item.Archive -Algorithm SHA256).Hash
        Set-PASRunCurrentComponent $Run $item.Target
        Write-PASRunEvent $Run.Directory 'GatewayRegistration' 'Registering the HTML5 Gateway in the PVWA configuration' $item.Target
        Invoke-PASRunTarget -Run $Run -Target $item.Target -WorkflowPath $item.Workflow -InventoryPath $item.Inventory
    }
}
function Invoke-PASPtaTrust {
    # After the components: the first PVWA server of the lab trusts the certificate of every PTA
    # (see Private\Config\PtaTrust.ps1). Lab profile only.
    # -Installed: after a parallel run in which a server failed: nothing is done unless every PVWA and every
    # PTA are among the installed components.
    param([hashtable]$Run, [string[]]$Installed = $null)
    if ($null -ne $Installed) {
        $needed = @($Run.Config.components | Where-Object { $_.type -in @('PVWA', 'PTA') } | ForEach-Object { [string]$_.id })
        if (@($needed | Where-Object { $Installed -notcontains $_ }).Count) {
            return
        }
    }
    foreach ($item in @(New-PASPtaTrustWorkflow -Config $Run.Config -RunDirectory $Run.Directory)) {
        Set-PASRunCurrentComponent $Run $item.Target
        Write-PASRunEvent $Run.Directory 'PtaTrust' 'Making PVWA trust the PTA certificate' $item.Target
        Invoke-PASRunTarget -Run $Run -Target $item.Target -WorkflowPath $item.Workflow -InventoryPath $item.Inventory
    }
}
function Invoke-PASDomainPolicy {
    # Last phase of a lab that created its own domain: the vendor's hardening GPOs for the joined servers
    # (see Private\Config\DomainPolicy.ps1). Runs after the components, as the vendor describes it.
    param([hashtable]$Run)
    $config = $Run.Config
    if (-not @(Get-PASDomainPolicyPlan -Config $config).Count) {
        return
    }
    $policy = New-PASDomainPolicyWorkflow -Config $config -RunDirectory $Run.Directory
    foreach ($archive in @($policy.Archives)) {
        Add-PASFrozenMedia -Path $archive -SHA256 (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash
    }
    Add-PASDomainCredentialAlias -Config $config -Credentials $Run.Credentials
    foreach ($item in @($policy.Items)) {
        Set-PASRunCurrentComponent $Run $item.Target
        Write-PASRunEvent $Run.Directory 'DomainPolicy' 'Applying the CyberArk hardening GPO' $item.Target
        Invoke-PASRunTarget -Run $Run -Target $item.Target -WorkflowPath $item.Workflow -InventoryPath $item.Inventory
    }
}
function Initialize-PASVaultFrozenRecipes {
    # Preserve exact Vault steps AND static helper source for the entire run.
    # Atomic folder publication avoids accepting a half-copied payload after a crash.
    param([Parameter(Mandatory)][string]$RunDirectory)
    $payloads = Join-Path $RunDirectory 'Payloads'
    if (-not (Test-Path -LiteralPath $payloads)) { New-Item -ItemType Directory -Path $payloads -Force | Out-Null }
    $frozen = Join-Path $payloads 'VaultFrozen'
    $manifest = Join-Path $frozen 'freeze.json'
    if (-not (Test-Path -LiteralPath $frozen -PathType Container)) {
        $source = Join-Path (Get-PASModuleRoot) 'Recipes/Vault'
        $tmp = Join-Path $payloads ('VaultFrozen-stage-' + [guid]::NewGuid().ToString('N'))
        try {
            Copy-Item -LiteralPath $source -Destination $tmp -Recurse -ErrorAction Stop
            $extra = Join-Path $tmp 'External/WindowsComponent'
            New-Item -ItemType Directory -Path $extra -Force | Out-Null
            Copy-Item -LiteralPath (Join-Path (Get-PASModuleRoot) 'Recipes/WindowsComponent/Ownership.ps1') -Destination (Join-Path $extra 'Ownership.ps1') -ErrorAction Stop
            $entries = @(Get-ChildItem -LiteralPath $tmp -Recurse -File | ForEach-Object {
                    @{
                        path = $_.FullName.Substring($tmp.Length + 1).Replace('\', '/')
                        sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
                    }
                })
            Write-PASJsonAtomic (Join-Path $tmp 'freeze.json') @{schemaVersion = 1; files = $entries }
            Move-Item -LiteralPath $tmp -Destination $frozen -ErrorAction Stop
        } finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
    if (-not (Test-Path -LiteralPath $manifest -PathType Leaf)) { throw 'Frozen Vault recipe set is incomplete; refusing resume' }
    $record = Read-PASJournal $manifest
    if ([int](Get-PASValue $record 'schemaVersion' 0) -ne 1) { throw 'Frozen Vault recipe manifest version invalid' }
    $files = @(Get-PASValue $record 'files' @())
    if ($files.Count -lt 10) { throw 'Frozen Vault recipe manifest incomplete' }
    foreach ($item in $files) {
        $relative = [string](Get-PASValue $item 'path' '')
        if ($relative -notmatch '^[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*$' -or $relative.Contains('..')) {
            throw 'Frozen Vault recipe path invalid'
        }
        $file = Join-Path $frozen ($relative.Replace('/', [IO.Path]::DirectorySeparatorChar))
        if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or
            (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -cne [string]$item.sha256) {
            throw "Frozen Vault recipe mismatch: $relative. Preserve this run and investigate the payload."
        }
    }
    return $frozen
}

function Get-PASVaultWorkflowNames {
    # The Vault workflows of one part of the sequence, in order (see Invoke-PASVaultSequence).
    param([bool]$WithDR, [ValidateSet('All', 'Prepare', 'Primary', 'PrimaryTest', 'DR')][string]$Part = 'All')
    if (-not $WithDR) {
        if ($Part -in @('All', 'Primary')) {
            return @('VaultPrimaryOnly.psd1')
        }
        return @()
    }
    switch ($Part) {
        'Prepare' { return @() }
        'Primary' { return @('VaultPrimary-Phase1.psd1') }
        'PrimaryTest' { return @('VaultPrimary-Phase2.psd1') }
        'DR' { return @('VaultDR-Phase1.psd1', 'VaultDR-Phase2.psd1') }
    }
    return @('VaultPrimary-Phase1.psd1', 'VaultDR-Phase1.psd1', 'VaultPrimary-Phase2.psd1', 'VaultDR-Phase2.psd1')
}
function Invoke-PASVaultSequence {
    # Primary Vault, or Primary + DR as four phases: primary phase 1, DR phase 1, primary phase 2, DR phase 2.
    # -Part: a parallel run (Lanes.ps1) splits the sequence over two lanes that work at the same time:
    #   Prepare  only the shared inventory file, before the lanes start
    #   Primary      primary phase 1: the Vault is ready for the other servers when it ends
    #   PrimaryTest  primary phase 2: the test safe for the replication test. With it the Primary is finished
    #   DR           DR phase 1 (it waits for the milestones of the Primary by itself), then DR phase 2: the
    #                test safe has arrived on the DR Vault
    param([hashtable]$Run, [ValidateSet('All', 'Prepare', 'Primary', 'PrimaryTest', 'DR')][string]$Part = 'All')
    $Config = $Run.Config
    $Credentials = $Run.Credentials
    $Secrets = $Run.Secrets
    $parts = @($Config.components | Where-Object { $_.type -in @('Vault', 'DRVault') })
    if (-not $parts.Count) { return }
    $primary = @($parts | Where-Object { $_.type -eq 'Vault' })[0]
    if (-not $primary) { throw 'Existing Vault mode does not run installation; missing primary' }
    $dr = @($parts | Where-Object { $_.type -eq 'DRVault' })
    $mode = if ($dr.Count) { 'PrimaryAndDR' }else { 'Primary' }
    $winHost = $Config.hosts[[string]$primary.host]
    $drHost = $null
    if ($dr.Count) { $drHost = $Config.hosts[[string]$dr[0].host] }
    $profile = New-PASProfile -Mode $mode -PrimaryIP ([string]$winHost.address) -DRIP $(if ($drHost) { [string]$drHost.address }else { '' }) `
        -ControllerIP '' -PrimaryUser ([string]$winHost.user) `
        -DRUser $(if ($drHost) { [string]$drHost.user }else { 'Administrator' }) -MediaPath ([string]$Config.mediaRoot) -MediaOverrides $Config.media `
        -InstallerName ([string](Get-PASValue (Get-PASValue $Config 'options' @{}) 'installerName' '')) `
        -InstallerCompany ([string](Get-PASValue (Get-PASValue $Config 'options' @{}) 'installerCompany' '')) `
        -KeysFolder ([string](Get-PASValue $Config.vault 'keysFolder' ''))
    $profile = Resolve-PASMediaProfile -Profile $profile -ComponentPackages (Get-PASComponentPackagePaths $Config)
    $inventoryPath = Join-Path $Run.Directory 'vault-inventory.psd1'
    if (-not(Test-Path $inventoryPath)) {
        Export-PASInventory -Profile $profile -Path $inventoryPath | Out-Null
        $inv = Import-PowerShellDataFile -Path $inventoryPath
        $secure = $true
        if ($Config.security.profile -eq 'Lab' -and
            $Config.security.overrides.Contains('WinRM.RequireHTTPS')) { $secure = [bool]$Config.security.overrides['WinRM.RequireHTTPS'] }
        $inv.Values.Settings.Management.WinRMPort = if ($secure) { 5986 }else { 5985 }
        $inv.Values.Settings.Hardening.AllowRDP = $false
        # -SkipHardening: the hardening steps of the Vault workflows stay in place and do nothing.
        $inv.Values.Settings.Hardening.Skip = -not [bool](Get-PASValue $Config.security.overrides 'Vault.ApplyHardening' $false)
        foreach ($target in @($inv.Targets.Keys)) {
            $hostRecord = if ($target -eq 'dr') { $drHost } else { $winHost }
            $inv.Targets[$target]['UseSSL'] = [bool](Get-PASValue $hostRecord 'useSsl' $secure)
            if ($hostRecord.Contains('port')) { $inv.Targets[$target]['Port'] = [int]$hostRecord.port }
            $inv.Targets[$target]['ConfigurationName'] = @('Microsoft.PowerShell')
            if ($Config.security.profile -eq 'Lab') {
                foreach ($flag in @('WinRM.SkipCACheck', 'WinRM.SkipCNCheck')) {
                    if ($Config.security.overrides.Contains($flag)) {
                        $inv.Targets[$target][$flag.Replace('WinRM.', '')] = [bool]$Config.security.overrides[$flag]
                    }
                }
            }
        }
        [IO.File]::WriteAllText($inventoryPath, (ConvertTo-PASLiteral $inv), [Text.UTF8Encoding]::new($false))
    }
    if (-not $Credentials.ContainsKey('PrimaryAdmin')) { $Credentials.PrimaryAdmin = $Credentials[[string]$primary.host] }
    if (-not $Credentials.PrimaryAdmin) { throw 'Primary Windows administrator PSCredential is required' }
    if ($dr.Count -and -not $Credentials.ContainsKey('DRAdmin')) { $Credentials.DRAdmin = $Credentials[[string]$dr[0].host] }
    if ($dr.Count -and -not $Credentials.DRAdmin) { throw 'DR Windows administrator PSCredential is required' }
    $needed = @('VaultAdmin', 'VaultMaster')
    if ($dr.Count) { $needed += 'DRPassword' }
    foreach ($key in $needed) {
        if (-not $Secrets.ContainsKey($key) -or
            $null -eq $Secrets[$key]) { throw "Missing secure secret reference: $key" }
    }
    # Extend the original frozen inventory with aliases for the sequential final phases.
    if ($dr.Count -and -not ((Import-PowerShellDataFile -Path $inventoryPath).Targets.Contains('primary_final'))) {
        $inv = Import-PowerShellDataFile -Path $inventoryPath
        $inv.Targets['primary_final'] = $inv.Targets.primary.Clone()
        $inv.Targets['dr_final'] = $inv.Targets.dr.Clone()
        [IO.File]::WriteAllText($inventoryPath, (ConvertTo-PASLiteral $inv), [Text.UTF8Encoding]::new($false))
    }
    $workflowDir = Join-Path (Initialize-PASVaultFrozenRecipes -RunDirectory $Run.Directory) 'Workflows'
    $names = @(Get-PASVaultWorkflowNames -WithDR ([bool]$dr.Count) -Part $Part)
    if ($Part -eq 'Prepare') {
        return
    }
    foreach ($name in $names) {
        $wf = Join-Path $workflowDir $name
        $plan = Get-PASWorkflowPlan -WorkflowPath $wf -InventoryPath $inventoryPath
        # The Vault journals its two roles as primary/primary_final and dr/dr_final.
        $componentId = if ($plan.TargetName -like 'dr*') { [string]$dr[0].id }else { [string]$primary.id }
        Set-PASRunCurrentComponent $Run $componentId
        Invoke-PASRunTarget -Run $Run -Target $plan.TargetName -WorkflowPath $wf -InventoryPath $inventoryPath
    }
}
function Invoke-PASComponent {
    # One PVWA, CPM, PSM or PSMP: pre-steps, then its workflow.
    param([hashtable]$Run, [hashtable]$Component)
    $id = [string]$Component.id
    $type = [string]$Component.type
    Set-PASRunCurrentComponent $Run $id
    Write-PASRunEvent $Run.Directory 'ComponentStarted' "Starting $type" $id
    $files = Initialize-PASComponentRun -Run $Run -Component $Component
    $retry = @()
    if ($Run.RetryFailedPreflight -and (Test-Path -LiteralPath $files.State)) {
        $retry = @(Get-PASFailedPreflightRetry -WorkflowPath $files.Workflow -InventoryPath $files.Inventory -StatePath $files.State -Credentials $Run.Credentials)
    }
    Invoke-PASRunTarget -Run $Run -Target $id -WorkflowPath $files.Workflow -InventoryPath $files.Inventory -Retry $retry
    if ($type -eq 'PVWA' -and [bool](Get-PASValue (Get-PASValue $Component 'options' $null) 'createLabCertificate' $false)) {
        # Keep the public certificate of a lab PVWA with the run, also when no CPM pins it:
        # Test-PASHealth needs it to reach a PVWA whose certificate is self-signed.
        try {
            $null = Get-PASPvwaCertificate -Configuration $Run.Config -PvwaId $id -Credentials $Run.Credentials -Directory $Run.Directory
        } catch {
            Write-PASRunEvent $Run.Directory 'Warning' ("The PVWA certificate could not be saved for the health check: " + $_.Exception.Message) $id -Level Warning
        }
    }
    Write-PASRunEvent $Run.Directory 'ComponentCompleted' "Verified $type" $id
}
function Get-PASFailedPreflightRetry {
    param([string]$WorkflowPath, [string]$InventoryPath, [string]$StatePath, [hashtable]$Credentials = @{})
    $state = Read-PASJournal $StatePath
    if (-not $state) { throw 'Preflight retry requires an existing component journal' }
    $step = Get-PASValue (Get-PASValue $state 'steps' @{}) 'preflight' $null
    if (-not $step -or (Get-PASValue $step 'status' '') -notin @('Failed', 'Unknown', 'Dispatched', 'Running')) { return @() }
    $plan = Get-PASWorkflowPlan -WorkflowPath $WorkflowPath -InventoryPath $InventoryPath
    if ($state.digest -ne $plan.Digest) { throw 'Preflight retry refuses changed workflow, scripts or inventory' }
    $definition = @($plan.Steps | Where-Object { $_.Id -eq 'preflight' })
    if ($plan.Target.Protocol -ne 'SSH' -or $plan.Runtime -ne 'Bash' -or $definition.Count -ne 1 -or
        (Get-PASValue $definition[0].Inputs 'Stage' '') -cne 'Preflight') {
        throw 'Explicit preflight retry currently supports only the fixed Linux preflight stage'
    }
    $attempt = [string](Get-PASValue $step 'attemptId' '')
    if ($attempt -notmatch '^[a-f0-9]{32}$') { throw 'Preflight retry requires the original durable attempt' }
    $remote = Get-PASDetachedStatus $plan.Target $Credentials $attempt
    $active = Get-PASValue $remote 'workerActive' $null
    if ((Get-PASValue $remote 'state' '') -cne 'Failed' -or (Get-PASValue $remote 'attemptId' '') -cne $attempt -or
        $active -isnot [bool] -or $active) { throw 'Preflight retry requires the same known-failed attempt with proven worker exit' }
    return @('preflight')
}
function Get-PASRunFailureStatus {
    <# The status of a run that stopped with an error. It comes from what the engine itself recorded, not
       from words in the message:
         Blocked  the server is locked by another run (message starts with PAExecLocked:)
         Unknown  the outcome on the server cannot be established (message starts with Unknown: or
                  PAExecUnknown:, or the target's journal says so); never repeated automatically
         Failed   everything else. #>
    param([string]$Message, [string]$StatePath = '')
    if ($Message -match '^PAExecLocked:') { return 'Blocked' }
    if ($Message -match '^(Unknown:|PAExecUnknown:)') { return 'Unknown' }
    if ($StatePath) {
        $state = $null
        try { $state = Read-PASJournal $StatePath } catch { $state = $null }
        $status = [string](Get-PASValue $state 'status' '')
        if ($status -in @('Unknown', 'Blocked')) { return $status }
    }
    return 'Failed'
}
function Invoke-PASRunController {
    [CmdletBinding()]param(
        [Parameter(Mandatory)][string]$RunId,
        [string]$DataRoot = (Get-PASDataRoot),
        [string]$Envelope,
        [switch]$Resume,
        [hashtable]$InMemoryAuth,
        [switch]$RetryFailedPreflight,
        [string[]]$RetryStep = @()
    )
    Assert-PASWindowsController
    $dir = Get-PASRunDirectory $RunId $DataRoot
    # Run lock: one controller process per run. Acquire it before reading/changing the run record. A second
    # Resume may race the first caller, but it must never overwrite that owner's status.
    # Keep the empty lockfile: deleting it can create two independent lock files.
    $lease = Get-PASFileLock (Join-Path $dir 'controller.lock')
    try {
        $path = Join-Path $dir 'run.json'
        $run = Read-PASJson $path
        if (-not $run) { throw 'Controller run metadata is missing' }
        $run.controllerPid = $PID
        $run |
            Add-Member NoteProperty controllerStartedUtc ([Diagnostics.Process]::GetCurrentProcess().StartTime.ToUniversalTime().ToString('o')) -Force
        $run.status = 'Launching'
        $run.message = 'Validating deployment controller'
        $run.finishedUtc = $null
        Write-PASJsonAtomic $path $run
        try {
            Invoke-PASRunControllerCore -RunId $RunId -DataRoot $DataRoot -Envelope $Envelope -Resume:$Resume -InMemoryAuth $InMemoryAuth -RetryFailedPreflight:$RetryFailedPreflight -RetryStep $RetryStep
        } catch {
            $failure = $_
            $observed = Read-PASJson $path
            if ($observed -and $observed.controllerPid -eq $PID -and $observed.status -eq 'Launching') {
                # Still Launching: nothing was sent to any server. Say why the controller stopped.
                $observed.status = 'LaunchFailed'
                $observed.message = 'The controller stopped before any server was contacted: ' + [string]$failure.Exception.Message
                $observed.finishedUtc = [DateTime]::UtcNow.ToString('o')
                Write-PASJsonAtomic $path $observed
            }
            throw $failure
        }
    } finally { $lease.Dispose() }
}
function Invoke-PASRunControllerCore {
    [CmdletBinding()]param(
        [Parameter(Mandatory)][string]$RunId,
        [string]$DataRoot = (Get-PASDataRoot),
        [string]$Envelope,
        [switch]$Resume,
        [hashtable]$InMemoryAuth,
        [switch]$RetryFailedPreflight,
        [string[]]$RetryStep = @()
    )
    Assert-PASWindowsController
    $dir = Get-PASRunDirectory $RunId $DataRoot
    $config = Read-PASConfiguration -Path (Join-Path $dir 'config.json')
    $plan = Get-PASDeploymentPlan -Configuration $config -ResolveMedia
    $saved = Read-PASJson (Join-Path $dir 'plan.json')
    # The run executes exactly what was planned. Module files may change between start and resume;
    # the configuration and the installer media may not.
    if (-not $saved) { throw 'The saved plan of this run is missing or unreadable. Refusing execution.' }
    if ([string](Get-PASValue $saved 'ConfigDigest' '') -ne $plan.ConfigDigest) {
        throw 'The configuration of this run changed since it was planned (ConfigDigest differs). Refusing execution; start a new run.'
    }
    if ([string](Get-PASValue $saved 'MediaDigest' '') -ne $plan.MediaDigest) {
        throw 'The installer media changed since this run was planned (MediaDigest differs: a media file was replaced, moved or modified). Restore the original files or start a new run.'
    }
    $script:PASFrozenMedia = @{}
    foreach ($asset in @($plan.Media)) { $script:PASFrozenMedia[[string]$asset.Path] = [string]$asset.SHA256 }
    # Components left out (Resume-PASRun -LeaveOut): from here on the run works as if they were not configured.
    $leftOut = @(Get-PASRunLeftOut -RunDirectory $dir)
    $config = Remove-PASLeftOutComponent -Config $config -LeftOut $leftOut
    $planItems = @($plan.Items | Where-Object { $leftOut -notcontains [string]$_.Id })
    if ($InMemoryAuth) { $auth = $InMemoryAuth }else {
        $auth = Read-PASEnvelope $Envelope
        Remove-Item -LiteralPath $Envelope -Force -ErrorAction Stop
    }
    # The complete credential map stays in the controller: Windows credentials for WinRM, the password
    # of a Linux server for its one-time SSH key bootstrap, task identities such as PSMDomainInstaller.
    $auth.Credentials = Resolve-PASCredentialMap -Config $config -CredentialMap $auth.Credentials
    $auth.Secrets = Resolve-PASSecretMap -Config $config -SecretMap $auth.Secrets
    $retry = Resolve-PASRetrySteps -RunDirectory $dir -RetryStep $RetryStep
    $recordPath = Join-Path $dir 'run.json'
    $record = Read-PASJson $recordPath
    $record |
        Add-Member NoteProperty controllerStartedUtc ([Diagnostics.Process]::GetCurrentProcess().StartTime.ToUniversalTime().ToString('o')) -Force
    $record.controllerPid = $PID
    $record.status = 'Running'
    $record.message = 'Executing deployment'
    $record.finishedUtc = $null
    Write-PASJsonAtomic $recordPath $record
    $run = @{RunId = $RunId
        DataRoot = $DataRoot
        Directory = $dir
        Config = $config
        Credentials = $auth.Credentials
        Secrets = $auth.Secrets
        Record = $record
        RecordPath = $recordPath
        Target = ''
        SshReady = @{}
        RetryFailedPreflight = [bool]$RetryFailedPreflight
        Retry = $retry
        LeftOut = $leftOut
    }
    try {
        Assert-PASVaultInstallationSecrets -Configuration $config -Secrets $auth.Secrets -ReferencesResolved
        $parallel = ([string](Get-PASValue (Get-PASValue $config 'execution' $null) 'mode' 'Sequential') -eq 'Parallel')
        if ($Resume) {
            if ($parallel) {
                Write-PASRunEvent $dir 'RunResumed' 'Continuing from the recorded checkpoints; uncertain operations are reconciled without starting another installer.'
            } else {
                Write-PASRunEvent $dir 'RunResumed' 'Continuing from recorded checkpoints; uncertain operations are reconciled without starting another installer.'
            }
        }
        if (-not $Resume) {
            foreach ($item in $planItems) {
                Write-PASRunEvent $dir 'TaskCompleted' 'Local configuration and media checks passed' ([string]$item.Id) 'LocalPreflight'
            }
        }

        if ($parallel) {
            # The servers are installed at the same time (Lanes.ps1). What follows them stays in order below.
            # A server that fails stops only what depends on it: the lanes end, what can still be done after
            # them is done for the components that are installed, and then the run reports the failure.
            try {
                Invoke-PASRunLanes -Run $run -PlanItems $planItems
            } catch {
                if (-not $run.ContainsKey('Installed')) {
                    throw
                }
                $laneFailure = [string]$_.Exception.Message
                $failedTarget = [string]$run.Target
                $failedComponent = [string]$record.currentComponent
                $run.Target = $failedTarget
                $record.currentComponent = $failedComponent
                throw $laneFailure
            }
        } else {
            Invoke-PASActiveDirectoryForest -Run $run
            Invoke-PASDomainJoins -Run $run
            if (@($config.components | Where-Object { $_.type -eq 'Vault' }).Count) {
                Write-PASRunEvent $dir 'VaultSequence' 'Starting primary/DR installation'
                # The whole sequence (PACLI, DR registration, replication) holds the Vault lock, so no other
                # controller on this machine opens a Vault session in between. Its steps take the same lock
                # again (re-entrant) and release only their own hold.
                $vaultLock = Enter-PASVaultLock -Address ([string]$config.vault.address)
                try { Invoke-PASVaultSequence -Run $run }finally { Exit-PASVaultLock $vaultLock }
            }
            # Plan order: every PVWA, then CPM, PSM, PSMP. A failure stops the run here; Resume-PASDeployment
            # re-enters this loop, where finished components are revalidated and the rest is installed.
            foreach ($item in @($planItems | Where-Object { $_.Type -notin @('Vault', 'DRVault', 'AD') })) {
                $component = @($config.components | Where-Object { $_.id -eq $item.Id })[0]
                Invoke-PASComponent -Run $run -Component $component
            }
        }
        if (-not $parallel) {
            Invoke-PASGatewayRegistration -Run $run
            Invoke-PASPtaTrust -Run $run
        }
        Invoke-PASDomainPolicy -Run $run
        $record.status = 'Succeeded'
        $record.message = 'All selected component workflows completed'
        if ($leftOut.Count) {
            $record.message = 'Installed without ' + ($leftOut -join ', ') + ' (left out after they failed)'
        }
        $record.currentComponent = ''
        Write-PASRunEvent $dir 'RunCompleted' $record.message
    } catch {
        $reason = [string]$_.Exception.Message
        $hide = @()
        foreach ($sec in @($auth.Secrets.Values)) { try { $hide += , (Get-PASSecretPlaintext $sec) }catch {} }
        foreach ($cred in @($auth.Credentials.Values)) { try { $hide += , (Get-PASSecretPlaintext $cred.Password) }catch {} }
        $reason = Protect-PASText $reason $hide
        # Unknown means the remote side may still be running; never auto-retry a second installer.
        $statePath = ''
        if ($run.Target) { $statePath = Join-Path (Join-Path $dir $run.Target) 'state.json' }
        $record.status = Get-PASRunFailureStatus -Message $reason -StatePath $statePath
        $record.message = $reason
        Write-PASRunEvent $dir 'RunStopped' $reason ([string]$record.currentComponent) '' 'Error'
        throw $reason
    } finally {
        $record.finishedUtc = [DateTime]::UtcNow.ToString('o')
        Write-PASJsonAtomic $recordPath $record
        $auth = $null
        $script:PASFrozenMedia = $null
    }
}

# ---- Stop or abandon a run

function Find-PASLocalLockOwner {
    # Another run of this controller that may still hold a target lock on the server with this address
    # (it started a workflow there that did not succeed, and its locks were not released). Returns its run id or ''.
    param([string]$Address, [string]$RunId, [string]$DataRoot)
    $runs = Join-Path $DataRoot 'Runs'
    if (-not $Address -or -not (Test-Path -LiteralPath $runs -PathType Container)) {
        return ''
    }
    foreach ($dir in @(Get-ChildItem -LiteralPath $runs -Directory | Sort-Object LastWriteTimeUtc -Descending)) {
        if ($dir.Name -eq $RunId) {
            continue
        }
        $record = $null
        try { $record = Read-PASJson (Join-Path $dir.FullName 'run.json') } catch { $record = $null }
        if (-not $record -or [string](Get-PASValue $record 'status' '') -eq 'Succeeded' -or
            [bool](Get-PASValue $record 'locksReleased' $false)) {
            continue
        }
        foreach ($entry in @(Get-PASRunLockedTargets -RunDirectory $dir.FullName)) {
            if ([string]$entry.Computer -eq $Address) {
                return [string]$dir.Name
            }
        }
    }
    return ''
}

function Get-PASRunLockedTargets {
    <# The servers on which a run may still hold its target lock, read from the inventories the run wrote:
       every engine target that was started and did not succeed (a successful workflow releases its lock).
       One entry per server lock: Name (engine target), Target (inventory entry), Computer, LockFolder. #>
    param([string]$RunDirectory)
    $files = @(Get-ChildItem -LiteralPath $RunDirectory -Filter '*inventory.psd1' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    $payloads = Join-Path $RunDirectory 'Payloads'
    if (Test-Path -LiteralPath $payloads -PathType Container) {
        $files += @(Get-ChildItem -LiteralPath $payloads -Directory | ForEach-Object { Join-Path $_.FullName 'inventory.psd1' } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
    }
    $seen = @{}
    foreach ($file in $files) {
        $inventory = Import-PowerShellDataFile -Path $file
        foreach ($name in @($inventory.Targets.Keys)) {
            $target = $inventory.Targets[$name]
            if ([string](Get-PASValue $target 'Protocol' '') -eq 'Local') { continue }
            $state = $null
            try { $state = Read-PASJournal (Join-Path (Join-Path $RunDirectory ([string]$name)) 'state.json') } catch { $state = @{ status = 'Unknown' } }
            if (-not $state -or [string](Get-PASValue $state 'status' '') -eq 'Succeeded') { continue }
            if (-not $target.Contains('Runtime')) { $target['Runtime'] = 'WindowsPowerShell' }
            $lockKey = [string](Get-PASValue $target 'LockKey' $name)
            $key = ([string]$target.ComputerName + '|' + $lockKey).ToLowerInvariant()
            if ($seen.ContainsKey($key)) { continue }
            $seen[$key] = $true
            [pscustomobject]@{
                Name = [string]$name
                Target = $target
                Computer = [string]$target.ComputerName
                LockFolder = (Get-PASRemoteLockFolder $target $lockKey)
            }
        }
    }
}
function Stop-PASDeployment {
    <#
    .SYNOPSIS
    Abandons a lab run. Retains target locks unless explicit VM-reset cleanup was requested.
    .DESCRIPTION
    A run that stopped (Failed, Unknown, Blocked, Interrupted, LaunchFailed) keeps a lock folder on every
    server it did not finish, so that no other run touches a half-installed server. Stop-PASDeployment is
    how you abandon the run when you will not resume it. Locks remain by default, even on -Force.
    - While the controller is still running it refuses, unless -Force is given: then it stops the
      controller process (only the process that is provably this run's controller).
    - The run is marked Abandoned and a RunStopped event is written. An Abandoned run cannot be resumed.
    - Only -ReleaseLocksAfterReset WITH -CredentialMap attempts to release owned locks; invoke this
      strictly after externally restoring/rebuilding every affected disposable lab target.
    - Without both switches nothing is contacted; retained remote locks are listed instead.
    No installed software is changed or removed. Servers may hold a partial installation.
    .PARAMETER CredentialMap
    @{ <server id> = PSCredential }, as for Start-PASDeployment. Only needed to release the locks.
    .EXAMPLE
    Stop-PASDeployment -RunId 83cf015f78bd4743a54e6d0a9d0dd301 -CredentialMap $creds
    .EXAMPLE
    Stop-PASDeployment -RunId $id -Force     # stop a running controller; lists the lock folders
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{32}$')][string]$RunId,
        [hashtable]$CredentialMap, [switch]$Force, [switch]$ReleaseLocksAfterReset,
        [string]$DataRoot = (Get-PASDataRoot))
    $record = Get-PASRunRecord -RunId $RunId -DataRoot $DataRoot
    if (-not $record) { throw "Run $RunId was not found under $DataRoot" }
    $dir = Get-PASRunDirectory $RunId $DataRoot
    $recordPath = Join-Path $dir 'run.json'
    $previous = [string]$record.status
    $running = ($previous -in @('Launching', 'Running'))
    if ($running -and -not $Force) {
        throw "Run $RunId is still running (controller process $($record.controllerPid)). Wait for it, or stop it with -Force."
    }
    if ($running -and -not $record.controllerPid) {
        throw "Run $RunId is starting and has no controller process yet. Try again in a moment."
    }
    # PID and start time must both match the run record (as in Get-PASRunRecord): a reused PID is never stopped.
    if ($running -and (Test-PASControllerAlive $record) -ne $true) {
        throw "Process $($record.controllerPid) cannot be confirmed as the controller of run $RunId; nothing was stopped."
    }
    if ($ReleaseLocksAfterReset -and -not $CredentialMap) {
        throw '-ReleaseLocksAfterReset requires -CredentialMap so the owner of each target lock can be verified'
    }
    if (-not $PSCmdlet.ShouldProcess($RunId, 'Stop the run and preserve remote locks unless the targets were reset')) { return }

    $controllerStopped = $false
    if ($running) {
        Stop-Process -Id ([int]$record.controllerPid) -Force -ErrorAction Stop
        $deadline = [DateTime]::UtcNow.AddSeconds(15)
        while ((Test-PASControllerAlive $record) -ne $false) {
            if ([DateTime]::UtcNow -ge $deadline) { throw "Controller process $($record.controllerPid) of run $RunId did not end." }
            Start-Sleep -Milliseconds 300
        }
        $controllerStopped = $true
    }
    if ($previous -notin @('Succeeded', 'Abandoned')) {
        # Read the stored record again: Get-PASRunRecord may have adjusted the status it returned.
        $stored = Read-PASJson $recordPath
        $now = [DateTime]::UtcNow.ToString('o')
        $stored.status = 'Abandoned'
        $stored.message = "Stopped by the operator (was $previous). Servers of this run may hold a partial installation."
        $stored.finishedUtc = $now
        $stored | Add-Member NoteProperty abandonedUtc $now -Force
        Write-PASJsonAtomic $recordPath $stored
        Write-PASRunEvent $dir 'RunStopped' ([string]$stored.message) '' '' 'Warning'
    }

    $locks = @()
    $targets = @(Get-PASRunLockedTargets -RunDirectory $dir)
    if ($ReleaseLocksAfterReset) {
        # A controller stop does not stop detached systemd units/scheduled tasks.
        # There is NO safe automatic proof of quiescence after a lost initialization RPC.
        # Only release after externally restoring/rebuilding ALL associated target VMs.
        $config = Read-PASConfiguration -Path (Join-Path $dir 'config.json')
        $credentials = Resolve-PASCredentialMap -Config $config -CredentialMap (ConvertTo-PASControllerCredentialMap $config $CredentialMap)
        Add-PASDomainCredentialAlias -Config $config -Credentials $credentials
        try {
            foreach ($entry in $targets) {
                $released = $false
                $note = ''
                try {
                    if ([string](Get-PASValue $entry.Target 'Runtime' '') -eq 'Bash') {
                        # A Linux server restored from a snapshot no longer trusts the controller key: authorise it
                        # again with the password of -CredentialMap, as an installation does, before the release.
                        $hostId = @($config.hosts.Keys | Where-Object { [string]$config.hosts[$_].address -eq $entry.Computer })[0]
                        if ($hostId -and [string](Get-PASValue $config.hosts[$hostId] 'identityFile' '')) {
                            Invoke-PASSshBootstrap -HostId $hostId -HostRecord $config.hosts[$hostId] `
                                -Credential (Get-PASHostCredential $config $credentials $hostId) `
                                -Lab ([string]$config.security.profile -eq 'Lab') -Directory $dir
                        }
                    }
                    # The server removes the lock only when its owner file names this RunId.
                    $answer = [string](Invoke-PASRemoteLock ([pscustomobject]@{
                                Target = $entry.Target
                                TargetName = $entry.Name
                            }) $credentials $RunId -Release)
                    if ($answer -like 'held:*') {
                        $note = "The server is locked by another run ($($answer.Substring(5))); that lock was left alone. Release it with Stop-PASRun -RunId $($answer.Substring(5)) -CredentialMap ..."
                    } elseif ($answer -eq 'none') {
                        $note = 'There was no lock on the server.'
                    } else {
                        $released = $true
                    }
                } catch {
                    $note = [string]$_.Exception.Message
                    Write-Warning "The lock of $($entry.Name) on $($entry.Computer) was not released: $note. Verify the VM was restored to a clean snapshot before any manual lock cleanup."
                }
                $locks += [pscustomobject]@{
                    Target = $entry.Name
                    Computer = $entry.Computer
                    LockFolder = $entry.LockFolder
                    Released = $released
                    Message = $note
                }
            }
        } finally {
            Clear-PASConnections
        }
    } else {
        foreach ($entry in $targets) {
            Write-Host "Lock retained on $($entry.Computer): $($entry.LockFolder). Restore/rebuild this lab target before Stop-PASRun -ReleaseLocksAfterReset -CredentialMap."
            $locks += [pscustomobject]@{
                Target = $entry.Name
                Computer = $entry.Computer
                LockFolder = $entry.LockFolder
                Released = $false
                Message = 'Lock retained: a stopped controller does not prove detached workers have stopped'
            }
        }
    }
    if ($ReleaseLocksAfterReset -and @($locks | Where-Object { -not $_.Released -and $_.Message -ne 'There was no lock on the server.' }).Count -eq 0) {
        # Every lock of this run is gone: other runs no longer name this run as the owner of a server.
        $stored = Read-PASJson $recordPath
        $stored | Add-Member NoteProperty locksReleased $true -Force
        Write-PASJsonAtomic $recordPath $stored
    }
    $status = $previous
    if ($previous -ne 'Succeeded') { $status = 'Abandoned' }
    return [pscustomobject]@{
        RunId = $RunId
        Status = $status
        PreviousStatus = $previous
        ControllerStopped = $controllerStopped
        Locks = $locks
    }
}

function Get-PASResumeHint {
    # What Wait-PASRun tells the operator after a run stopped. A Failed step is named, so the hint can be
    # copied as it is once the cause is corrected. A step whose outcome is Unknown is not named: a plain
    # resume reconciles the recorded attempt on the server and repeats only its checks, while -RetryStep
    # would run the action again (an installer that may have finished). Lab run 5a508807: the installer had
    # succeeded and only the cleanup of its check was unconfirmed.
    param([Parameter(Mandatory)]$Run)
    $id = [string]$Run.RunId
    $resume = "Resume-PASRun -RunId $id"
    $stopped = @($Run.Events | Where-Object { [string]$_.Status -in @('Failed', 'Unknown') -and [string]$_.Stage }) | Select-Object -Last 1
    if ($stopped -and [string]$stopped.Status -eq 'Unknown') {
        return "The outcome of $($stopped.Component):$($stopped.Stage) is not known. Continue with: $resume (it checks what happened on the server and does not run the step again). Use -RetryStep $($stopped.Component):$($stopped.Stage) only after you checked the server and know that the step did not complete."
    }
    if ($stopped) {
        $resume += " -RetryStep $($stopped.Component):$($stopped.Stage)"
    }
    return "Look at the failed step (Get-PASRunEvent -RunId $id -Failed), correct the cause, then continue with: $resume"
}
