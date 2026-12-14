# Scripted walk through the desktop window, for automated tests. Loaded by App.ps1 only with -SelfTest.
#
# The walk does what a user does, in that order: it presses the buttons of the window through UI Automation
# (so a button that is missing, hidden or disabled fails the walk), types into the fields, and checks what
# the window shows after each step. Between the steps the window keeps working (Wait-PASUIPump), exactly as
# it does for a person. It needs no desktop session: it also runs in an SSH session, against the Mock
# backend and against real servers.
#
# Scenario file (JSON):
#   media            folder with the installer media
#   mediaSources     more folders or files that are added after 'media', one after the other
#   removedMedia     a folder or file that is added and then removed again (its items must go with it)
#   mediaChange      { "kind": "License", "path": "..." }: "Change..." on that row, the path typed, "Use this file".
#                    A row with one good file offers no "Change...": the walk then adds the path as media first
#   keysFolder       the folder with the Vault keys, typed into the Vault keys box (needed for a new Vault)
#   separateCpm      true: CPM gets a server of its own (the check box of the Lab step is switched off)
#   separateGateway  true: the HTML5 Gateway gets a server of its own (the check box of the Lab step is switched off)
#   hardening        true: 'Apply the vendor hardening' (Lab step, More options) is switched on. Default (3.0):
#                    off, and the summary and the confirmation must say that the servers will not be hardened
#   labFile          a saved lab file: it is opened first, as "Open a saved lab file" does, and the walk goes on
#                    with the choices of that file (preset, counts and the lab name are then left out)
#   labName          name of the lab (Mock backend: a name with "fail" makes the first install step fail)
#   preset           legacy mock fixture only; mapped to counter clicks (no preset tiles in the UI)
#   existingVault    address of a Vault that exists already ("Vault I already have" on the Lab step)
#   domain           { "mode": "New" or "Existing", "name": "pam.lab" }; its form line is servers.dc or servers.domain
#   counts           desired component counters: { "PVWA": 1, "CPM": 0, "PSM": 0, "PSMP": 1, "HTML5GW": 0, "PTA": 0 }
#   advanced         no longer used: the window has no Advanced switch; the walk always opens "More options"
#   servers          { "<slot key>": { "name": "...", "address": "..." } }; slot keys as in Get-PASUIServerSlots.
#                    Left out: made-up addresses 192.0.2.x (Mock backend only)
#   servers.<key>.password   a password for that one server (default: the walk's password, typed once for all
#                    servers of a kind when the lab has two or more of them)
#   expectServerProblem  a pattern: the server check must fail and show it; the walk ends there
#   stopAfter        'review': end the walk when the servers are checked and ready, install nothing
#                    'stopped': press "Stop the installation" while it runs, check that it stopped, end
#   timeoutMinutes   how long to wait for the installation (default 5)
#   openRun          a run id: only open that installation from the start page and check the lab
#   retryAfterFailure  true: when the installation stops with an error, press "Try this step again" at once
#   continueFile     when the installation stops with an error: wait until this file exists (somebody
#                    corrected the cause), then press "Try this step again". Left out: an error ends the walk
#   forgetAccounts   true: before the lab check the window forgets the accounts, as if it had been closed and
#                    opened again, so the accounts dialog is walked too
#   log              file that receives the PASS / FAIL lines as well
#   snapshots        folder that receives every screen as a PNG file
#   width, height    size of the window for the walk (default: the size of Window.xaml, 1280 x 800; a walk
#                    never runs maximized)
#   controller       the address of this computer (default: the real one)
#   hideBadge        true: the Simulation badge is not drawn (screenshots for the documentation)
#   midShotSeconds   wait this long on the installation page, then keep the screen as 6-run-midway
# One password is used for every account and Vault password of the walk. It comes from
# $env:PASEASY_LAB_PASSWORD and is never written anywhere.

function Write-PASUITestLine {
    param([string]$Text)
    [Console]::Out.WriteLine($Text)
    if ($script:PASUITest.Log) {
        Add-Content -LiteralPath $script:PASUITest.Log -Value ((Get-Date -Format 'HH:mm:ss') + ' ' + $Text) -Encoding UTF8
    }
}

function Wait-PASUITestIdle {
    # Lets the window work until nothing it started in the background is still under way.
    param([int]$Seconds = 300)
    $deadline = [datetime]::UtcNow.AddSeconds($Seconds)
    Wait-PASUIPump 60
    while ($script:PASUIPending -gt 0 -and [datetime]::UtcNow -lt $deadline) {
        Wait-PASUIPump 100
    }
    if ($script:PASUIPending -gt 0) {
        throw "The window was still working after $Seconds seconds"
    }
}

function Get-PASUITestRegion {
    # A part of the window by name: view (the page), notice, dialog, or a part of the page (see $R).
    param([string]$Name)
    switch ($Name) {
        'view' { return $ui.Content }
        'notice' { return $ui.Notice }
        'dialog' { return $ui.Overlay }
        'bar' { return $ui.Bar }
    }
    if ($R.ContainsKey($Name)) {
        return $R[$Name]
    }
    return $null
}

function Assert-PASUIShown {
    # The text shown in a part of the window must match a pattern (case-sensitive).
    param([string]$Region, [string]$Pattern, [string]$What)
    $text = Get-PASUIShownText (Get-PASUITestRegion $Region)
    if ($text -cmatch $Pattern) {
        Write-PASUITestLine "PASS $What"
        return
    }
    $script:PASUITest.Failures++
    Write-PASUITestLine ("FAIL $What :: expected /$Pattern/ in: " + $text.Substring(0, [Math]::Min(400, $text.Length)))
}

function Assert-PASUITest {
    param([bool]$Passed, [string]$What)
    if ($Passed) {
        Write-PASUITestLine "PASS $What"
        return
    }
    $script:PASUITest.Failures++
    Write-PASUITestLine "FAIL $What"
}

function Invoke-PASUITestClick {
    # Presses the button (or check box) with this id the way a screen reader does: through UI Automation.
    # It must be on screen and enabled. Then the window works until it is idle again.
    param([string]$Id, [switch]$NoWait)
    $control = Find-PASUIControl $ui.Shell $Id
    if (-not $control) {
        throw "There is no control '$Id' on screen"
    }
    if (-not $control.IsEnabled) {
        throw "The control '$Id' is disabled"
    }
    if ($control -is [Windows.Controls.CheckBox]) {
        $peer = New-Object Windows.Automation.Peers.CheckBoxAutomationPeer($control)
        $peer.GetPattern([Windows.Automation.Peers.PatternInterface]::Toggle).Toggle()
    } else {
        $peer = New-Object Windows.Automation.Peers.ButtonAutomationPeer($control)
        $peer.GetPattern([Windows.Automation.Peers.PatternInterface]::Invoke).Invoke()
    }
    if ($NoWait) {
        Wait-PASUIPump 60
        return
    }
    Wait-PASUITestIdle
}

function Set-PASUITestField {
    # Types into the text box with this id.
    param([string]$Id, [string]$Value)
    $control = Find-PASUIControl $ui.Shell $Id
    if ($control -isnot [Windows.Controls.TextBox]) {
        throw "There is no text box '$Id' on screen"
    }
    $control.Text = $Value
}

function Set-PASUITestPassword {
    # Types into the password box with this id.
    param([string]$Id, [string]$Value)
    $control = Find-PASUIControl $ui.Shell $Id
    if ($control -isnot [Windows.Controls.PasswordBox]) {
        throw "There is no password box '$Id' on screen"
    }
    $control.Password = $Value
}

function Save-PASUISnapshot {
    # Keeps what the window shows now as a PNG file. -Bottom: scrolled to the end of the page first.
    # -Region: that part of the page (see $R) is scrolled to the top of the window first.
    param([string]$Name, [switch]$Bottom, [string]$Region = '')
    $test = $script:PASUITest
    if (-not $test.Snapshots) {
        return
    }
    if ($Bottom) {
        $ui.Page.ScrollToEnd()
    }
    if ($Region -and $R.ContainsKey($Region)) {
        $window.UpdateLayout()
        $offset = $R[$Region].TransformToAncestor($ui.PageHost).Transform((New-Object Windows.Point(0, 0))).Y
        $ui.Page.ScrollToVerticalOffset([Math]::Max(0, $offset - 6))
    }
    Wait-PASUIPump 80
    $badge = $ui.SimBadge.Visibility
    if ($test.HideBadge) {
        $ui.SimBadge.Visibility = 'Collapsed'
    }
    $window.UpdateLayout()
    $root = $ui.Shell
    $bitmap = New-Object Windows.Media.Imaging.RenderTargetBitmap([int]$root.ActualWidth, [int]$root.ActualHeight, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($root)
    $encoder = New-Object Windows.Media.Imaging.PngBitmapEncoder
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream = [IO.File]::Create((Join-Path $test.Snapshots ($Name + '.png')))
    try {
        $encoder.Save($stream)
    } finally {
        $ui.SimBadge.Visibility = $badge
        $stream.Dispose()
    }
}

function Wait-PASUITestRun {
    # Follows the installation on its page until it is no longer running.
    param([int]$Minutes)
    $deadline = [datetime]::UtcNow.AddMinutes($Minutes)
    $pause = 400
    if ($Minutes -gt 10) {
        $pause = 5000
    }
    $lastLine = ''
    while ((Test-PASUIRunWatched) -and [datetime]::UtcNow -lt $deadline) {
        Wait-PASUIPump $pause
        Update-PASUIRun
        Wait-PASUITestIdle
        $line = [string]$S.Run.CurrentComponent + ' ' + [string]$S.Run.LastStep
        if ($line -ne $lastLine -and $Minutes -gt 10) {
            $lastLine = $line
            Write-PASUITestLine "INFO installing: $line"
        }
    }
}

function Submit-PASUITestAccounts {
    # What the accounts dialog needs from the user: every password, then Continue.
    # Nothing to do when the window still had the accounts and went on at once.
    param([string]$Password)
    if ($ui.Overlay.Visibility -ne 'Visible') {
        Wait-PASUITestIdle
        return
    }
    foreach ($box in @($DialogBoxes)) {
        $box.Password = $Password
    }
    Invoke-PASUITestClick 'dlg-yes'
}

function Invoke-PASUISelfTest {
    # Walks the scenario and returns the number of failed checks.
    param([string]$ScenarioPath)
    $script:PASUITest = @{ Failures = 0; Log = ''; Snapshots = ''; Ticks = 0; HideBadge = $false }
    # A tick of the window's thread every 100 ms: it stops when the window does not react.
    $heartbeat = New-Object Windows.Threading.DispatcherTimer
    $heartbeat.Interval = [TimeSpan]::FromMilliseconds(100)
    $heartbeat.Add_Tick({ $script:PASUITest.Ticks++ })
    $heartbeat.Start()
    try {
        $scenario = Get-Content -LiteralPath $ScenarioPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($name in @('Log', 'Snapshots')) {
            $property = $scenario.PSObject.Properties[$name.Substring(0, 1).ToLowerInvariant() + $name.Substring(1)]
            if ($property -and [string]$property.Value) {
                $script:PASUITest[$name] = [string]$property.Value
            }
        }
        if ($script:PASUITest.Snapshots -and -not (Test-Path -LiteralPath $script:PASUITest.Snapshots)) {
            $null = New-Item -ItemType Directory -Path $script:PASUITest.Snapshots -Force
        }
        # A walk has a fixed size, so that its screens look the same on every display: the size of
        # Window.xaml (1280 x 800) unless the scenario gives one.
        $window.WindowState = 'Normal'
        if ($scenario.PSObject.Properties['width']) {
            $window.Width = [double]$scenario.width
        }
        if ($scenario.PSObject.Properties['height']) {
            $window.Height = [double]$scenario.height
        }
        if ($scenario.PSObject.Properties['controller']) {
            $S.Controller = [string]$scenario.controller
        }
        $script:PASUITest.HideBadge = ($scenario.PSObject.Properties['hideBadge'] -and [bool]$scenario.hideBadge)
        Wait-PASUITestIdle
        Invoke-PASUITestWalk $scenario
    } catch {
        $script:PASUITest.Failures++
        Write-PASUITestLine ('FAIL the walk stopped: ' + $_.Exception.Message + ' @ ' + $_.ScriptStackTrace)
        try {
            Save-PASUISnapshot 'stopped-here'
        } catch {
            $null = $_
        }
    } finally {
        $heartbeat.Stop()
    }
    Write-PASUITestLine "SELFTEST failures=$($script:PASUITest.Failures)"
    return [int]$script:PASUITest.Failures
}

function Invoke-PASUITestWalk {
    param($Scenario)
    $password = [string]$env:PASEASY_LAB_PASSWORD
    if (-not $password) {
        $password = 'SelfTest-Password-1'
    }
    $labName = [string]$Scenario.labName
    $timeout = 5
    if ($Scenario.PSObject.Properties['timeoutMinutes']) {
        $timeout = [int]$Scenario.timeoutMinutes
    }

    Assert-PASUIShown 'view' 'Build a CyberArk PAM lab' 'start page'
    Assert-PASUITest (($ui.SimBadge.Visibility -eq 'Visible') -eq ([string]$S.Backend -eq 'Mock')) 'the Simulation badge is shown only with the simulated installer'
    Save-PASUISnapshot '1-start'
    if ($Scenario.PSObject.Properties['openRun']) {
        # Short walk: open an installation from the list on the start page and check the lab.
        $runId = [string]$Scenario.openRun
        Invoke-PASUITestClick "run-$runId"
        Assert-PASUIShown 'RunStatus' 'The lab is installed' 'an earlier installation opens from the list'
        Invoke-PASUITestClick 'act-health'
        Submit-PASUITestAccounts $password
        Assert-PASUIShown 'RunHealth' 'Healthy\.' 'lab check'
        Save-PASUISnapshot '8-lab-checked'
        return
    }

    $fromFile = [bool]$Scenario.PSObject.Properties['labFile']
    if ($fromFile) {
        # What "Open a saved lab file" does once the file is chosen: the choices of the file are made, and
        # the window asks for the media. The walk looks at the Lab step first, as a user may.
        Open-PASUILabFile ([string]$Scenario.labFile)
        Wait-PASUITestIdle
        Assert-PASUIShown 'notice' 'Lab file opened' 'a saved lab file opens'
        Assert-PASUIShown 'view' 'Where is the installer media' 'a saved lab file opens on the media step'
        $labName = [string]$S.LabName
        Invoke-PASUITestClick 'act-back'
    } else {
        Invoke-PASUITestClick 'act-new'
    }

    # ---- step 1: what the lab has
    Assert-PASUIShown 'view' 'What should the lab have' 'lab step'
    Assert-PASUITest ([string]$S.Preset -eq 'custom') 'the lab wizard always uses direct component selection'
    Assert-PASUITest (-not (Find-PASUIControl $ui.Shell 'opt-advanced')) 'there is no Advanced switch'
    if (-not $fromFile) {
        Set-PASUITestField 'f-labname' $labName
    }
    if (-not $fromFile -and $Scenario.PSObject.Properties['preset']) {
        # Older mock fixtures use a preset name to describe their desired topology;
        # exercise the real user-facing counters instead of removed preset buttons.
        $legacyPreset = @((Get-PASUIPresets) | Where-Object { $_.Id -eq [string]$Scenario.preset })
        if ($legacyPreset.Count -and $legacyPreset[0].Counts) {
            $legacy = $legacyPreset[0]
            if ($S.VaultMode -ne $legacy.VaultMode) {
                Invoke-PASUITestClick ('vault-' + [string]$legacy.VaultMode)
            }
            foreach ($type in $script:PASUIComponentTypes) {
                $wanted = [int]$legacy.Counts[$type]
                while ([int]$S.Counts[$type] -lt $wanted) {
                    Invoke-PASUITestClick "cnt-$type-inc"
                }
                while ([int]$S.Counts[$type] -gt $wanted) {
                    Invoke-PASUITestClick "cnt-$type-dec"
                }
            }
        }
    }
    $existing = ''
    if ($Scenario.PSObject.Properties['existingVault']) {
        $existing = [string]$Scenario.existingVault
    }
    if ($existing) {
        Invoke-PASUITestClick 'vault-Existing'
        Assert-PASUITest ($S.VaultMode -eq 'Existing') 'a Vault that exists already can be chosen'
    }
    if ($Scenario.PSObject.Properties['counts']) {
        foreach ($type in $script:PASUIComponentTypes) {
            if (-not $Scenario.counts.PSObject.Properties[$type]) {
                continue
            }
            $wanted = [int]$Scenario.counts.PSObject.Properties[$type].Value
            while ([int]$S.Counts[$type] -lt $wanted) {
                Invoke-PASUITestClick "cnt-$type-inc"
            }
            while ([int]$S.Counts[$type] -gt $wanted) {
                Invoke-PASUITestClick "cnt-$type-dec"
            }
        }
    }
    if ($Scenario.PSObject.Properties['separateCpm'] -and [bool]$Scenario.separateCpm) {
        Assert-PASUIShown 'view' 'Install CPM on the PVWA server' 'every lab with PVWA and CPM offers a server of its own for CPM'
        Invoke-PASUITestClick 'f-colocate'
        Assert-PASUITest (@(Get-PASUIServerSlots $S | Where-Object { $_.Key -eq 'cpm1' }).Count -eq 1) 'CPM has a server of its own'
    }
    if ($Scenario.PSObject.Properties['separateGateway'] -and [bool]$Scenario.separateGateway) {
        Assert-PASUIShown 'view' 'Install the HTML5 Gateway on the PSM for SSH server' 'a lab with PSM for SSH and a gateway offers a server of its own for the gateway'
        Invoke-PASUITestClick 'f-colocate-gw'
        Assert-PASUITest (@(Get-PASUIServerSlots $S | Where-Object { $_.Key -eq 'gw1' }).Count -eq 1) 'the HTML5 Gateway has a server of its own'
    }
    Save-PASUISnapshot '2-lab'
    # The domain and the vendor hardening are behind "More options"; it is closed while both are the default.
    if ([string]$R['More-lab'].Visibility -ne 'Visible') {
        Assert-PASUITest (-not ((Get-PASUIShownText (Get-PASUITestRegion 'view')) -cmatch 'Apply the vendor hardening')) 'the choices most labs never need are not shown at first'
        Invoke-PASUITestClick 'more-lab'
    }
    Assert-PASUIShown 'view' 'Apply the vendor hardening' 'More options offers the vendor hardening'
    Assert-PASUIShown 'view' 'New domain' 'More options offers a domain'
    if ($Scenario.PSObject.Properties['domain']) {
        Invoke-PASUITestClick ('domain-' + [string]$Scenario.domain.mode)
        Assert-PASUIShown 'view' 'DNS name of the domain' 'domain chosen, and More options stays open'
        Set-PASUITestField 'f-domainname' ([string]$Scenario.domain.name)
    }
    # 3.0: the vendor hardening is off unless the operator switches it on.
    $hardened = ($Scenario.PSObject.Properties['hardening'] -and [bool]$Scenario.hardening)
    $unhardened = -not $hardened
    if ([bool]$S.Hardening -ne $hardened) {
        Invoke-PASUITestClick 'f-hardening'
    }
    Assert-PASUITest ([bool]$S.Hardening -eq $hardened) ('the vendor hardening is switched ' + $(if ($hardened) { 'on' } else { 'off' }))
    Save-PASUISnapshot '2-lab-more' -Bottom

    # ---- step 2: the media this lab needs
    Invoke-PASUITestClick 'act-next'
    Assert-PASUIShown 'view' 'Where is the installer media' 'media step'
    Assert-PASUIShown 'MediaResult' 'This lab needs: ' 'the media step says what the chosen lab needs'
    Assert-PASUITest ([bool](Find-PASUIControl $ui.Shell 'f-keysfolder') -eq ($S.VaultMode -ne 'Existing')) 'the Vault keys are asked for a new Vault only'
    Save-PASUISnapshot '3-media-empty'
    # A path is typed (or pasted) and added. The click must end at once, with the page saying that it looks.
    Set-PASUITestField 'f-mediapath' ([string]$Scenario.media)
    $mediaWatch = [Diagnostics.Stopwatch]::StartNew()
    Invoke-PASUITestClick 'act-media-add' -NoWait
    Write-PASUITestLine ("INFO the click on Add returned after {0:N0} ms" -f $mediaWatch.Elapsed.TotalMilliseconds)
    Assert-PASUITest ([bool]$S.Scanning -or [bool]$S.MediaScanned) 'the window says at once that it looks for installers'
    Wait-PASUITestIdle
    Assert-PASUITest (@($S.MediaSources).Count -eq 1 -and -not [string]$S.MediaPath) 'the typed path is in the list and the field is empty again'
    Assert-PASUIShown 'MediaSources' 'Found here' 'the list says what was found in the folder'
    if ($Scenario.PSObject.Properties['mediaSources']) {
        foreach ($more in @($Scenario.mediaSources)) {
            Set-PASUITestField 'f-mediapath' ([string]$more)
            Invoke-PASUITestClick 'act-media-add'
        }
        Assert-PASUITest (@($S.MediaSources).Count -eq 1 + @($Scenario.mediaSources).Count) 'more folders and files are added one after the other'
    }
    if ($Scenario.PSObject.Properties['removedMedia']) {
        $before = @($S.MediaItems).Count
        Set-PASUITestField 'f-mediapath' ([string]$Scenario.removedMedia)
        Invoke-PASUITestClick 'act-media-add'
        $position = @($S.MediaSources).Count - 1
        Assert-PASUITest (@($S.MediaItems).Count -gt $before) 'the added source brought more items'
        Save-PASUISnapshot '3-media-more'
        Invoke-PASUITestClick ('act-media-remove-' + [string]$position)
        Assert-PASUITest (@($S.MediaSources).Count -eq $position -and @($S.MediaItems).Count -eq $before) 'a removed source takes its items with it'
    }
    Assert-PASUIShown 'MediaResult' 'What this lab needs' 'the media step lists what the lab needs'
    Assert-PASUIShown 'MediaResult' 'Found in' 'the result names the place every item was found in'
    Assert-PASUITest (-not [bool]$window.AllowDrop) 'nothing can be dropped on the window'
    Assert-PASUITest (-not (Find-PASUIControl $ui.Shell 'media-all') -and -not (Find-PASUIControl $ui.Shell 'media-use-PVWA')) 'the media step has no boxes to tick: the Lab step decides what the lab has'
    $shownKinds = @(Get-PASUIMediaRows $S | Where-Object { -not $_.Needed -and $_.Found -and [string]$_.Kind -notin @('License', 'Prerequisite') })
    foreach ($row in $shownKinds) {
        Assert-PASUITest (-not (Find-PASUIControl $ui.Shell ('act-media-change-' + [string]$row.Kind))) "$($row.Label) is not part of the lab and has no row"
    }
    if ($Scenario.PSObject.Properties['mediaChange']) {
        $kind = [string]$Scenario.mediaChange.kind
        if (-not (Find-PASUIControl $ui.Shell ('act-media-change-' + $kind))) {
            # One file was found and nothing is wrong with it: there is nothing to change. The other file is
            # added like any media; with two files to choose from, the row offers "Change...".
            Set-PASUITestField 'f-mediapath' ([string]$Scenario.mediaChange.path)
            Invoke-PASUITestClick 'act-media-add'
        }
        Invoke-PASUITestClick ('act-media-change-' + $kind)
        Set-PASUITestField 'f-media-override' ([string]$Scenario.mediaChange.path)
        Save-PASUISnapshot '3-media-change' -Region 'MediaResult'
        Invoke-PASUITestClick 'act-media-use'
        Assert-PASUITest ($S.MediaManual.ContainsKey($kind) -and [string]$S.MediaSelection[$kind].Path -like ([string]$Scenario.mediaChange.path + '*')) "the file chosen for $kind is used"
        Assert-PASUIShown 'MediaResult' 'your choice' 'the row says that the file was chosen by hand'
    }
    if ($S.VaultMode -ne 'Existing') {
        Assert-PASUITest (@(Get-PASUIInputIssues $S 'media') -match 'Vault keys').Count 'a new Vault needs the keys folder'
        if ($Scenario.PSObject.Properties['keysFolder']) {
            Set-PASUITestField 'f-keysfolder' ([string]$Scenario.keysFolder)
            Assert-PASUITest (-not (@(Get-PASUIInputIssues $S 'media') -match 'keys').Count) 'the keys folder is accepted'
            Assert-PASUITest ([string](Get-PASUIPlanArguments).KeysFolder -eq [string]$Scenario.keysFolder) 'the keys folder goes to the installer'
        }
    } else {
        Assert-PASUITest (-not (@(Get-PASUIInputIssues $S 'media') -match 'keys').Count) 'a lab with a Vault that exists asks for no keys'
    }
    Save-PASUISnapshot '3-media'
    Save-PASUISnapshot '3-media-found' -Region 'MediaResult'

    # ---- step 3: the servers, the check, and Install
    Invoke-PASUITestClick 'act-next'
    Assert-PASUIShown 'view' 'Which servers' 'servers step'
    Assert-PASUIShown 'bar' 'Check the servers|\bCheck$' 'the button of the last step checks the servers first'
    # Saving is always in the navigation (only its icon in a narrow window), and in the page header when there is room.
    $save = Find-PASUIControl $ui.NavActions 'act-save'
    Assert-PASUITest ($save -and $save.IsEnabled -and $save.IsVisible) 'the Servers step offers to save the entries'
    Invoke-PASUITestClick 'act-next'
    Assert-PASUIShown 'ServersIssues' 'Enter the (address|password)' 'missing entries are listed'
    # 3.0: no address of this computer is asked (no controller-scoped firewall or RDP policy).
    Invoke-PASUITestClick 'more-servers'
    Assert-PASUIShown 'view' 'Registered company' 'More options of the Servers step holds who installs'
    Assert-PASUITest (-not ((Get-PASUIShownText (Get-PASUITestRegion 'view')) -cmatch 'Address of this computer')) 'no address of this computer is asked'
    Invoke-PASUITestClick 'more-servers'
    if ($existing) {
        Set-PASUITestField 'f-existing' $existing
    }
    $number = 10
    foreach ($slot in Get-PASUIServerSlots $S) {
        $number++
        $address = "192.0.2.$number"
        if ($fromFile) {
            # The addresses of the file are in the form already.
            $address = Get-PASUISlotValue $S $slot 'Address'
            Assert-PASUITest ([bool]$address) "the lab file filled in the address of the $($slot.Roles) server"
        }
        $entry = $null
        if ($Scenario.PSObject.Properties['servers'] -and $Scenario.servers.PSObject.Properties[$slot.Key]) {
            $entry = $Scenario.servers.PSObject.Properties[$slot.Key].Value
            $address = [string]$entry.address
        }
        Set-PASUITestField "srv-$($slot.Key)-addr" $address
        if ($entry -and $entry.PSObject.Properties['name'] -and $slot.Named) {
            Set-PASUITestField "srv-$($slot.Key)-name" ([string]$entry.name)
        }
    }
    # Two or more servers of a kind: one password for all of them, typed once. A server gets a password of
    # its own only when the scenario gives it one, or when it is the only one of its kind.
    $sharedKinds = @(Get-PASUISharedKinds $S)
    foreach ($kind in $sharedKinds) {
        Set-PASUITestPassword ('all-' + $kind.ToLowerInvariant() + '-pass') $password
    }
    foreach ($slot in Get-PASUIServerSlots $S) {
        $own = $null
        if ($Scenario.PSObject.Properties['servers'] -and $Scenario.servers.PSObject.Properties[$slot.Key] -and
            $Scenario.servers.PSObject.Properties[$slot.Key].Value.PSObject.Properties['password']) {
            $own = [string]$Scenario.servers.PSObject.Properties[$slot.Key].Value.password
        }
        if ($null -eq $own -and (Get-PASUISharedAccount $S $slot)) {
            Assert-PASUITest ((Get-PASUISlotValue $S $slot 'Password') -eq 'set' -and -not (Get-PASUISlotValue $S $slot 'Password' -Own)) "the $($slot.Roles) server uses the password given for all $($slot.Os) servers"
            continue
        }
        if ($null -eq $own) {
            $own = $password
        }
        Set-PASUITestPassword "srv-$($slot.Key)-pass" $own
    }
    foreach ($field in Get-PASUIVaultSecrets $S) {
        Set-PASUITestPassword "sec-$($field.Key)" $password
    }
    if ([int]$S.Counts.PSMP -gt 0 -or [int]$S.Counts['HTML5GW'] -gt 0 -or [int]$S.Counts['PTA'] -gt 0) {
        Invoke-PASUITestClick 'f-eula'
        Assert-PASUITest ([bool]$S.AcceptEula) 'the license agreement of the Linux installers is accepted'
    }
    Assert-PASUITest (-not $R['ServersIssues'].Children.Count) 'the list of missing entries goes away once they are filled in'
    # The pictures of the filled-in form, before the lab file is saved (its notice names a temporary path).
    $ui.Page.ScrollToTop()
    Save-PASUISnapshot '4-servers'
    Save-PASUISnapshot '4-servers-bottom' -Bottom
    # What "Save the lab file..." does once a file name is chosen: on this step, before any server is checked.
    $labFilePath = Join-Path ([IO.Path]::GetTempPath()) ('pasui-selftest-' + [guid]::NewGuid().ToString('N') + '.json')
    try {
        Save-PASUILabFile $labFilePath
        Wait-PASUITestIdle
        Assert-PASUIShown 'notice' 'Saved: ' 'the entries of the Servers step are saved as a lab file'
        $savedText = ''
        if (Test-Path -LiteralPath $labFilePath) {
            $savedText = Get-Content -LiteralPath $labFilePath -Raw
        }
        Assert-PASUITest ($savedText -match [regex]::Escape($labName)) 'the lab file names the lab'
        Assert-PASUITest (-not ($savedText -match [regex]::Escape($password))) 'the lab file holds no password'
    } finally {
        Remove-Item -LiteralPath $labFilePath -ErrorAction SilentlyContinue
    }
    $ui.Page.ScrollToTop()
    $typed = (@($S.Slots.Values | ForEach-Object { [string]$_['Password'] }) + @($S.Secrets.Values | ForEach-Object { [string]$_ }) + @($S.Shared.Values | ForEach-Object { [string]$_['Password'] })) | Where-Object { $_ -and $_ -ne 'set' }
    Assert-PASUITest (-not @($typed).Count) 'the window keeps no typed password as text'
    Assert-PASUITest (-not (Test-PASUIReadyToInstall $S)) 'nothing can be installed before the servers were checked'

    $watch = [Diagnostics.Stopwatch]::StartNew()
    $ticks = $script:PASUITest.Ticks
    Invoke-PASUITestClick 'act-next' -NoWait
    # The click must end at once, with the window saying that it checks the servers.
    Write-PASUITestLine ("INFO the click on Check the servers returned after {0:N0} ms" -f $watch.Elapsed.TotalMilliseconds)
    Assert-PASUITest ([bool]$S.Checking -or [bool]$S.Preflight) 'the window says at once that it checks the servers'
    if ($S.Checking) {
        Assert-PASUIShown 'notice' 'Checking the servers' 'the message line names the server check'
        Assert-PASUITest (-not $ui.BtnNext.IsEnabled) 'the button is disabled while the servers are checked'
        Save-PASUISnapshot '4-servers-checking'
    }
    Wait-PASUITestIdle 900
    $seconds = [Math]::Max(0.1, $watch.Elapsed.TotalSeconds)
    $perSecond = ($script:PASUITest.Ticks - $ticks) / $seconds
    Write-PASUITestLine ("INFO the server check took {0:N1} seconds; the window's thread ticked {1:N1} times a second meanwhile" -f $seconds, $perSecond)
    Assert-PASUITest ($perSecond -ge 3) 'the window kept reacting while the servers were checked'
    if ($Scenario.PSObject.Properties['expectServerProblem']) {
        # The walk ends here: the check must refuse to go on and say why.
        Assert-PASUIShown 'view' 'Which servers' 'the window stays on the servers step'
        Assert-PASUIShown 'PreflightResult' ([string]$Scenario.expectServerProblem) 'the server problem is shown'
        Assert-PASUITest (-not (Test-PASUIReadyToInstall $S)) 'nothing can be installed while a server has a problem'
        Assert-PASUIShown 'bar' 'Check the servers|\bCheck$' 'the button still checks the servers'
        Save-PASUISnapshot '4-servers-problem'
        return
    }
    if (-not (Test-PASUIReadyToInstall $S)) {
        Write-PASUITestLine ('INFO server check result: ' + (Get-PASUIShownText (Get-PASUITestRegion 'PreflightResult')) + ' | ' + (Get-PASUIShownText $ui.Notice) + ' | ' + (Get-PASUIShownText (Get-PASUITestRegion 'ServersIssues')))
    }
    Assert-PASUIShown 'view' 'Ready to install' 'server check passed: the same page is ready to install'
    Assert-PASUIShown 'PreflightResult' 'What will be installed' 'the page shows what will be installed'
    Assert-PASUIShown 'bar' 'Install the lab|\bInstall$' 'the button of the page installs now'
    # An entry that changes takes the result away: the servers are checked again before anything is installed.
    $firstSlot = @(Get-PASUIServerSlots $S)[0]
    $firstAddress = Get-PASUISlotValue $S $firstSlot 'Address'
    Set-PASUITestField "srv-$($firstSlot.Key)-addr" ($firstAddress + '9')
    Wait-PASUIPump 60
    Assert-PASUITest (-not (Test-PASUIReadyToInstall $S)) 'a changed entry takes the result of the check away'
    Assert-PASUIShown 'bar' 'Check the servers|\bCheck$' 'after a change the button checks the servers again'
    Set-PASUITestField "srv-$($firstSlot.Key)-addr" $firstAddress
    # Leaving the step while the servers are checked: the lab can change meanwhile, so the result that
    # arrives is thrown away and the servers are checked again.
    Invoke-PASUITestClick 'act-next' -NoWait
    if ($S.Checking) {
        Invoke-PASUITestClick 'step-lab' -NoWait
        Assert-PASUIShown 'view' 'What should the lab have' 'the steps can be opened while the servers are checked'
        Invoke-PASUITestClick 'act-next' -NoWait
        Invoke-PASUITestClick 'act-next' -NoWait
        Wait-PASUITestIdle 900
        Assert-PASUIShown 'view' 'Which servers' 'back on the servers step'
        Assert-PASUITest (-not (Test-PASUIReadyToInstall $S)) 'a check that ran while the step was left does not make the lab ready'
        Assert-PASUIShown 'bar' 'Check the servers|\bCheck$' 'after leaving the step the button checks the servers again'
        Invoke-PASUITestClick 'act-next' -NoWait
    }
    Wait-PASUITestIdle 900
    Assert-PASUIShown 'view' 'Ready to install' 'the servers are checked again and are ready'
    if ($Scenario.PSObject.Properties['stopAfter'] -and [string]$Scenario.stopAfter -eq 'review') {
        Save-PASUISnapshot '5-ready'
        return
    }
    if ($unhardened) {
        Assert-PASUIShown 'PreflightResult' 'Hardening off: the servers keep their settings' 'the summary says that the servers will not be hardened'
        $applied = @($S.Configuration.security.overrides.Keys | Where-Object { [string]$_ -like '*.ApplyHardening' -and [bool]$S.Configuration.security.overrides[$_] })
        $execution = $S.Configuration['execution']
        $requested = ($execution -and $execution.Contains('hardening') -and [bool]$execution['hardening'])
        Assert-PASUITest (-not $applied.Count -and -not $requested) 'the configuration applies no vendor hardening'
    } else {
        Assert-PASUIShown 'PreflightResult' 'Hardening on: the vendor hardening is applied' 'the summary says that the servers will be hardened'
    }
    Save-PASUISnapshot '5-ready'
    Assert-PASUITest (-not ((Get-PASUIShownText (Get-PASUITestRegion 'view')) -cmatch 'New-PASLabConfiguration')) 'the PowerShell commands are not shown at first'
    Invoke-PASUITestClick 'more-commands'
    Assert-PASUIShown 'view' 'New-PASLabConfiguration' 'the same from PowerShell is one click away'
    Invoke-PASUITestClick 'more-checks'
    Assert-PASUIShown 'PreflightResult' 'ok' 'every check can be looked at line by line'
    Save-PASUISnapshot '5-ready-more'
    Save-PASUISnapshot '5-ready-bottom' -Bottom

    Invoke-PASUITestClick 'act-next'
    Assert-PASUIShown 'dialog' 'Install the lab\?' 'Install asks before it starts'
    if ($unhardened) {
        Assert-PASUIShown 'dialog' 'NOT be hardened' 'the confirmation says that the servers will not be hardened'
    }
    Save-PASUISnapshot '5-install-confirm'
    $watch = [Diagnostics.Stopwatch]::StartNew()
    Invoke-PASUITestClick 'dlg-yes' -NoWait
    Write-PASUITestLine ("INFO the window was free again {0:N1} seconds after Install" -f $watch.Elapsed.TotalSeconds)
    Wait-PASUITestIdle 600
    Write-PASUITestLine ("INFO the installation was started after {0:N0} seconds" -f $watch.Elapsed.TotalSeconds)
    Assert-PASUIShown 'view' ([regex]::Escape($labName)) 'run page'
    Assert-PASUITest (-not @($ui.NavItems.Children | Where-Object { [string]$_.Uid -like 'step-*' }).Count) 'the steps of the lab are not listed while an installation is open'
    $kept = @($PasswordBoxes.Values | Where-Object { $_.SecurePassword.Length }).Count + $S.Secrets.Count + @($S.Slots.Values | Where-Object { $_.ContainsKey('Password') }).Count + @($S.Shared.Values | Where-Object { [string]$_['Password'] }).Count
    Assert-PASUITest (-not $kept) 'no typed password is kept after the installation started'
    Write-PASUITestLine "INFO run id $($S.RunId)"
    Wait-PASUIPump 1200
    Update-PASUIRun
    Wait-PASUITestIdle
    if (-not $S.LogOpen) {
        Invoke-PASUITestClick 'act-log'
    }
    Assert-PASUITest ($R['RunLog'].Children.Count -gt 0) 'the activity log opens'
    Save-PASUISnapshot '6-run-installing'
    # The PowerShell commands of this installation stand under the servers, behind a button.
    $column = $R['RunAdvanced'].Parent.Children
    Assert-PASUITest ($column.IndexOf($R['RunComps'].Parent.Parent.Parent) -ge 0 -and $column.IndexOf($R['RunAdvanced']) -gt $column.IndexOf($R['RunComps'].Parent.Parent.Parent)) 'the commands of this installation stand under the servers'
    Assert-PASUITest (-not ((Get-PASUIShownText (Get-PASUITestRegion 'RunAdvanced')) -cmatch 'Resume-PASRun')) 'the commands of this installation are not shown at first'
    Invoke-PASUITestClick 'more-run'
    Assert-PASUIShown 'RunAdvanced' 'Resume-PASRun' 'one click shows how to continue the installation from PowerShell'
    Save-PASUISnapshot '6-run-commands' -Region 'RunAdvanced'
    Invoke-PASUITestClick 'more-run'
    $ui.Page.ScrollToTop()
    if ($Scenario.PSObject.Properties['midShotSeconds']) {
        Wait-PASUIPump ([int](1000 * [double]$Scenario.midShotSeconds))
        Update-PASUIRun
        Wait-PASUITestIdle
        Save-PASUISnapshot '6-run-midway'
    }
    if ($Scenario.PSObject.Properties['stopAfter'] -and [string]$Scenario.stopAfter -eq 'stopped') {
        Invoke-PASUITestClick 'act-stop'
        Assert-PASUIShown 'dialog' 'Stop the installation\?' 'Stop asks before it stops'
        Invoke-PASUITestClick 'dlg-yes'
        Wait-PASUIPump 500
        Update-PASUIRun
        Wait-PASUITestIdle
        Assert-PASUIShown 'RunStatus' 'This installation was stopped' 'the installation stops when asked'
        Save-PASUISnapshot '6-run-stopped-by-user'
        return
    }
    Wait-PASUITestRun -Minutes $timeout

    $round = 0
    $retry = ($Scenario.PSObject.Properties['retryAfterFailure'] -and [bool]$Scenario.retryAfterFailure)
    # leaveOutAfterFailure: the run is finished without the servers that failed (Finish without ...).
    if ([string]$S.Run.Status -ne 'Succeeded' -and $Scenario.PSObject.Properties['leaveOutAfterFailure'] -and [bool]$Scenario.leaveOutAfterFailure) {
        Assert-PASUIShown 'RunStatus' 'Finish without' 'a failed server can be left out'
        Save-PASUISnapshot '6-run-stopped-leave-out'
        Invoke-PASUITestClick 'act-leaveout'
        Assert-PASUIShown 'dialog' 'Finish without' 'leaving out asks first'
        Save-PASUISnapshot '6-leave-out-confirm'
        Invoke-PASUITestClick 'dlg-yes'
        Submit-PASUITestAccounts $password
        Write-PASUITestLine 'INFO finished without the failed servers'
        Wait-PASUITestRun -Minutes $timeout
        Assert-PASUIShown 'RunStatus' 'The lab is installed without' 'the run finishes without the left-out servers'
        Assert-PASUIShown 'RunComps' 'Left out' 'the left-out server is shown as left out'
    }
    while ([string]$S.Run.Status -ne 'Succeeded' -and ($retry -or $Scenario.PSObject.Properties['continueFile']) -and $round -lt 3) {
        $round++
        Assert-PASUIShown 'RunStatus' 'The installation stopped' "the error is shown (stop $round)"
        Save-PASUISnapshot "6-run-stopped-$round"
        $failure = Get-PASUIFailure $S.Run
        if ($failure) {
            Write-PASUITestLine ("INFO stopped at $($failure.RetryStep): " + $failure.Message.Substring(0, [Math]::Min(300, $failure.Message.Length)))
        } else {
            Write-PASUITestLine ('INFO stopped: ' + [string]$S.Run.Message)
        }
        if (-not $retry) {
            $flag = [string]$Scenario.continueFile
            $deadline = [datetime]::UtcNow.AddMinutes(30)
            while (-not (Test-Path -LiteralPath $flag) -and [datetime]::UtcNow -lt $deadline) {
                Wait-PASUIPump 3000
            }
            if (-not (Test-Path -LiteralPath $flag)) {
                throw 'Nobody corrected the cause within 30 minutes'
            }
            Remove-Item -LiteralPath $flag -Force
        }
        if ($failure) {
            Invoke-PASUITestClick 'act-retry'
        } else {
            Invoke-PASUITestClick 'act-resume'
        }
        Submit-PASUITestAccounts $password
        Write-PASUITestLine 'INFO continued from the window'
        Wait-PASUITestRun -Minutes $timeout
    }

    Assert-PASUIShown 'RunStatus' 'The lab is installed' 'run finished'
    Assert-PASUIShown 'RunLog' ' done( in \d|\b)' 'the activity shows one line per step with how it ended'
    $hasPvwa = [bool](Get-PASUIPvwaUrl $S.Run $S.RunPlan)
    Assert-PASUITest ([bool](Find-PASUIControl $ui.Shell 'act-open-pvwa') -eq $hasPvwa) 'a finished lab with a PVWA offers to open it'
    # A narrow window (a small screen) shows only the icons of the navigation; the count is then the tooltip.
    $navText = Get-PASUIShownText $ui.NavItems
    $installations = @($ui.NavItems.Children | Where-Object { [string]$_.Uid -eq 'nav-installations' }) | Select-Object -First 1
    if ($installations -and $installations.ToolTip) {
        $navText += ' ' + [string]$installations.ToolTip
    }
    Assert-PASUITest ($navText -match '\d+ on this computer') 'the navigation counts the installation started in this window'
    Save-PASUISnapshot '7-run-finished'
    if ($Scenario.PSObject.Properties['forgetAccounts'] -and [bool]$Scenario.forgetAccounts) {
        $S.Kept = $null
        $S.Configuration = $null
    }
    Invoke-PASUITestClick 'act-health'
    if ($ui.Overlay.Visibility -eq 'Visible') {
        Assert-PASUIShown 'dialog' 'Check the lab' 'the accounts dialog asks for the Vault password'
        Save-PASUISnapshot '8-accounts-dialog'
    } elseif ($Scenario.PSObject.Properties['forgetAccounts'] -and [bool]$Scenario.forgetAccounts) {
        Assert-PASUITest $false 'the accounts dialog is shown when the window forgot the accounts'
    }
    Submit-PASUITestAccounts $password
    Assert-PASUIShown 'RunHealth' 'Healthy\.' 'lab check'
    Save-PASUISnapshot '8-lab-checked'
    Invoke-PASUITestClick 'more-run'
    Assert-PASUIShown 'RunAdvanced' 'Resume-PASRun' 'the commands of this installation are still one click away when it is finished'
    Save-PASUISnapshot '8-lab-checked-bottom' -Bottom
    Invoke-PASUITestClick 'more-run'

    $runId = [string]$S.RunId
    Invoke-PASUITestClick 'nav-home'
    Assert-PASUIShown 'view' ([regex]::Escape($labName)) 'start page lists the installation'
    Save-PASUISnapshot '9-start-with-installation'
    Invoke-PASUITestClick "run-$runId"
    Assert-PASUIShown 'RunStatus' 'The lab is installed' 'the installation can be opened again from the list'
}
