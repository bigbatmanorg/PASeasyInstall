# The screens of the desktop window, built from the controls of Controls.ps1. Every function reads the state
# ($S, see Model.ps1) and fills a part of the window; none of them calls the installer.
#
#   $ui   the named parts of the shell (Window.xaml)
#   $R    the parts of the current page that are filled again on their own (the result of the server check,
#         the status of an installation, ...), by name. Set-PASUIRegion replaces what one of them shows.

function Get-PASUIFlowSteps {
    return @(
        @{ Id = 'media'; Title = 'Media' }
        @{ Id = 'lab'; Title = 'Lab' }
        @{ Id = 'servers'; Title = 'Servers' }
        @{ Id = 'review'; Title = 'Install' }
    )
}

function New-PASUIRegion {
    # A part of the page that is filled again on its own. Returns the (empty) panel and remembers it by name.
    param([string]$Name, [object[]]$Content = @())
    $panel = New-Object Windows.Controls.StackPanel
    Add-PASUIChild $panel $Content
    $R[$Name] = $panel
    return $panel
}

function Set-PASUIRegion {
    # Replaces what a part of the page shows. Nothing happens when the page that has it is not on screen.
    param([string]$Name, [object[]]$Content = @())
    if (-not $R.ContainsKey($Name)) {
        return
    }
    $R[$Name].Children.Clear()
    Add-PASUIChild $R[$Name] $Content
}

# The page area is wide enough for columns from this width on; narrower, the columns stand one under the other
# and the page scrolls as a whole. The navigation shows only its icons in a window narrower than PASUINavWidth.
$script:PASUIWideWidth = 980
$script:PASUINavWidth = 1100
# Below this width of the content, the page header drops the buttons the navigation also has.
$script:PASUIHeadNarrowWidth = 720
# Set by a page that fills the window (its panels scroll on their own); read by Show-PASUIScreen.
$script:PASUIPageFill = $false

function Test-PASUIWide {
    # Is there room for columns? Before the window is laid out (and in the tests): yes.
    if (-not $ui -or -not $ui.Page -or $ui.Page.ActualWidth -le 0) {
        return $true
    }
    return ($ui.Page.ActualWidth -ge $script:PASUIWideWidth)
}

function Test-PASUINavCompact {
    # Only the icons of the navigation: chosen with its button, or a narrow window.
    if ($S.NavCollapsed) {
        return $true
    }
    return ($window.ActualWidth -gt 0 -and $window.ActualWidth -lt $script:PASUINavWidth)
}

function Set-PASUIPageFill {
    # The page fills the window: its last part takes the height that is left, and its panels scroll on their own.
    # Only in a wide window; a narrow one scrolls the page as a whole.
    $script:PASUIPageFill = $true
}

function New-PASUIPanel {
    # A panel of a page: a heading line (title, and optional controls on its right) and the content below it.
    # -Scroll: the content scrolls inside the panel when the page fills the window. -Flush: no inner margin
    # (tables that run to the edge).
    param([string]$Title = '', [object[]]$Content = @(), [object[]]$Right = @(), [switch]$Scroll, [switch]$Flush)
    $box = New-Object Windows.Controls.Border
    $box.Style = $window.Resources['PanelBox']
    $dock = New-Object Windows.Controls.DockPanel
    if ($Title -or @($Right | Where-Object { $_ }).Count) {
        $head = New-Object Windows.Controls.Border
        $head.BorderBrush = Get-PASUIBrush 'Line'
        $head.BorderThickness = '0,0,0,1'
        $head.Padding = '14,8'
        $line = New-Object Windows.Controls.DockPanel
        $side = New-Object Windows.Controls.StackPanel
        $side.Orientation = 'Horizontal'
        $side.VerticalAlignment = 'Center'
        [Windows.Controls.DockPanel]::SetDock($side, 'Right')
        Add-PASUIChild $side $Right
        $name = New-PASUIText $Title -Bold
        $name.VerticalAlignment = 'Center'
        $name.TextWrapping = 'NoWrap'
        $name.TextTrimming = 'CharacterEllipsis'
        Add-PASUIChild $line @($side, $name)
        $head.Child = $line
        [Windows.Controls.DockPanel]::SetDock($head, 'Top')
        [void]$dock.Children.Add($head)
    }
    $body = New-Object Windows.Controls.StackPanel
    if (-not $Flush) {
        $body.Margin = '14,10,14,12'
    }
    Add-PASUIChild $body $Content
    if ($Scroll -and (Test-PASUIWide)) {
        $scroller = New-Object Windows.Controls.ScrollViewer
        $scroller.VerticalScrollBarVisibility = 'Auto'
        $scroller.Focusable = $false
        $scroller.Content = $body
        [void]$dock.Children.Add($scroller)
    } else {
        [void]$dock.Children.Add($body)
    }
    $box.Child = $dock
    return $box
}

function New-PASUIColumns {
    # Parts side by side in a wide window (Widths: '*', '2*' or pixels), one under the other in a narrow one.
    # -Scroll: in a wide window each column scrolls on its own (for a page that fills the window).
    param([object[]]$Columns, [string[]]$Widths, [switch]$Scroll)
    if (-not (Test-PASUIWide)) {
        $stack = New-Object Windows.Controls.StackPanel
        Add-PASUIChild $stack $Columns
        return $stack
    }
    $grid = New-PASUIGrid $Widths
    # One row that takes the whole height: the columns fill the page.
    [void]$grid.RowDefinitions.Add((New-Object Windows.Controls.RowDefinition))
    for ($i = 0; $i -lt $Columns.Count; $i++) {
        $column = $Columns[$i]
        if ($null -eq $column) {
            continue
        }
        if ($Scroll -and $column -isnot [Windows.Controls.Border]) {
            $scroller = New-Object Windows.Controls.ScrollViewer
            $scroller.VerticalScrollBarVisibility = 'Auto'
            $scroller.Focusable = $false
            $scroller.Content = $column
            $column = $scroller
        }
        if ($i -gt 0) {
            $column.Margin = '14,0,0,0'
        }
        Add-PASUICell $grid $column 0 $i
    }
    return $grid
}

function New-PASUIStack {
    # Parts one under the other, as one column of New-PASUIColumns.
    param([object[]]$Content = @())
    $stack = New-Object Windows.Controls.StackPanel
    Add-PASUIChild $stack $Content
    return $stack
}

function Set-PASUIHead {
    # The page header: the title, one line of lead (cut with "..." when the window is narrow; the whole text
    # is its tooltip), parts beside the title (a status pill, a progress bar) and buttons on the right.
    param([string]$Title, [string]$Lead = '', [object[]]$Extra = @(), [object[]]$Actions = @())
    $ui.PageTitle.Text = $Title
    $ui.PageLead.Text = $Lead
    $parts = @($Extra | Where-Object { $_ })
    if ($parts.Count) {
        $row = New-Object Windows.Controls.StackPanel
        $row.Orientation = 'Horizontal'
        $row.Margin = '0,0,14,0'
        Add-PASUIChild $row $parts
        $ui.HeadExtra.Content = $row
    } else {
        $ui.HeadExtra.Content = $null
    }
    $ui.HeadActions.Children.Clear()
    foreach ($action in @($Actions | Where-Object { $_ })) {
        $action.Margin = '8,0,0,0'
        [void]$ui.HeadActions.Children.Add($action)
    }
}

function New-PASUINavItem {
    # One row of the navigation: a sign (icon or step number), a name and one line of status. Reports $Id as a
    # click. In the compact navigation only the sign is shown; name and status are its tooltip.
    param([string]$Id, $Sign, [string]$Title, [string]$Sub = '', [bool]$Selected = $false, [bool]$Enabled = $true, [string]$Label = '')
    $button = New-Object Windows.Controls.Button
    $button.Style = $window.Resources['NavItem']
    $button.Uid = $Id
    $button.IsEnabled = $Enabled
    if ($Selected) {
        $button.Tag = 'selected'
    }
    $row = New-Object Windows.Controls.StackPanel
    $row.Orientation = 'Horizontal'
    $holder = New-Object Windows.Controls.Border
    $holder.Width = 22
    $holder.Height = 22
    $holder.VerticalAlignment = 'Center'
    $holder.Child = $Sign
    if ($Sign -is [Windows.FrameworkElement]) {
        $Sign.HorizontalAlignment = 'Center'
        $Sign.VerticalAlignment = 'Center'
    }
    [void]$row.Children.Add($holder)
    $texts = New-Object Windows.Controls.StackPanel
    $texts.Margin = '12,0,0,0'
    $texts.VerticalAlignment = 'Center'
    $name = New-PASUIText $Title
    $name.TextWrapping = 'NoWrap'
    $name.TextTrimming = 'CharacterEllipsis'
    $name.MaxWidth = 160
    [void]$texts.Children.Add($name)
    if ($Sub) {
        $line = New-PASUIText $Sub 'Hint'
        $line.FontSize = 11.5
        $line.TextWrapping = 'NoWrap'
        $line.TextTrimming = 'CharacterEllipsis'
        $line.MaxWidth = 160
        [void]$texts.Children.Add($line)
    }
    if (Test-PASUINavCompact) {
        $texts.Visibility = 'Collapsed'
        $button.HorizontalContentAlignment = 'Center'
        $button.ToolTip = (@($Title, $Sub) | Where-Object { $_ }) -join ': '
    }
    [void]$row.Children.Add($texts)
    $button.Content = $row
    if (-not $Label) {
        $Label = $Title
    }
    [Windows.Automation.AutomationProperties]::SetName($button, $Label)
    $button.Add_Click({
            param($sender, $eventArgs)
            $id = [string]$sender.Uid
            Invoke-PASUISafe { Invoke-PASUIClick $id }
        })
    return $button
}

function New-PASUINavHeading {
    param([string]$Text)
    $heading = New-PASUIText $Text.ToUpperInvariant() 'Hint' -Margin '10,12,6,4'
    $heading.FontSize = 11
    $heading.TextWrapping = 'NoWrap'
    $heading.TextTrimming = 'CharacterEllipsis'
    if (Test-PASUINavCompact) {
        $heading.Visibility = 'Collapsed'
    }
    return $heading
}

function New-PASUIStepSign {
    # The circle of a step: filled for the current step, a check mark for a finished one, else its number.
    param([int]$Number, [string]$State)
    $dot = New-Object Windows.Controls.Border
    $dot.Width = 22
    $dot.Height = 22
    $dot.CornerRadius = '11'
    $dot.BorderThickness = '1.5'
    switch ($State) {
        'current' {
            $dot.Background = Get-PASUIBrush 'Accent'
            $dot.BorderBrush = Get-PASUIBrush 'Accent'
            $mark = New-PASUIText ([string]$Number) -Bold
            $mark.Foreground = [Windows.Media.Brushes]::White
        }
        'done' {
            $dot.Background = Get-PASUIBrush 'OkBg'
            $dot.BorderBrush = Get-PASUIBrush 'OkLine'
            $mark = New-PASUIIcon 0xE73E 'OkFg' 10
        }
        default {
            $dot.BorderBrush = Get-PASUIBrush 'LineStrong'
            $mark = New-PASUIText ([string]$Number) -Brush 'Muted' -Bold
        }
    }
    if ($mark.FontSize -gt 11) {
        $mark.FontSize = 11
    }
    $mark.HorizontalAlignment = 'Center'
    $mark.VerticalAlignment = 'Center'
    $dot.Child = $mark
    return $dot
}

function Get-PASUIStepStatus {
    # The line under a step in the navigation: what was chosen there.
    param([string]$Step)
    switch ($Step) {
        'media' {
            if ($S.Scanning) {
                return 'looking through the media...'
            }
            if (-not $S.MediaScanned) {
                return 'add the installers'
            }
            $rows = @(Get-PASUIMediaRows $S)
            $found = @($rows | Where-Object { $_.Found }).Count
            return "$found of $($rows.Count) parts found"
        }
        'lab' {
            $vault = 'New Vault'
            if ($S.VaultMode -eq 'PrimaryDR') {
                $vault = 'Vault with DR'
            } elseif ($S.VaultMode -eq 'Existing') {
                $vault = 'existing Vault'
            }
            $count = 0
            foreach ($value in $S.Counts.Values) {
                $count += [int]$value
            }
            return "$vault, $count components"
        }
        'servers' {
            $count = @(Get-PASUIServerSlots $S).Count
            $text = "$count servers"
            if ($count -eq 1) {
                $text = '1 server'
            }
            if ($S.Checking) {
                return "$text, checking..."
            }
            return $text
        }
        'review' {
            return 'about ' + (Get-PASUIEstimateMinutes $S) + ' min'
        }
    }
    return ''
}

function Show-PASUINav {
    # The navigation: Installations, the installation that is open, the four steps of the lab being prepared,
    # and at the bottom New lab, Open, Save and the Advanced switch.
    $compact = Test-PASUINavCompact
    if ($compact) {
        $ui.Nav.Width = 56
        $ui.BrandText.Visibility = 'Collapsed'
        $ui.NavToggle.Visibility = 'Collapsed'
        $ui.SimText.Visibility = 'Collapsed'
        $ui.NavAdvancedIcon.Visibility = 'Collapsed'
        $ui.OptAdvanced.Content = $null
        $ui.NavAdvanced.Margin = '4,8,0,2'
    } else {
        $ui.Nav.Width = 232
        $ui.BrandText.Visibility = 'Visible'
        $ui.NavToggle.Visibility = 'Visible'
        $ui.SimText.Visibility = 'Visible'
        $ui.NavAdvancedIcon.Visibility = 'Visible'
        $ui.OptAdvanced.Content = 'Advanced'
        $ui.NavAdvanced.Margin = '10,8,6,2'
    }
    # In the compact navigation the button to show the names again is the first row.
    $items = @()
    if ($compact -and $S.NavCollapsed) {
        $items += New-PASUINavItem 'nav-toggle' (New-PASUIIcon 0xE700 'Muted' 14) 'Show the names' -Label 'Show or hide the navigation names'
    }
    $runs = @($S.Runs).Count
    $runsText = 'none yet'
    if ($runs -eq 1) {
        $runsText = '1 on this computer'
    } elseif ($runs -gt 1) {
        $runsText = "$runs on this computer"
    }
    $items += New-PASUINavItem 'nav-installations' (New-PASUIIcon 0xE80F 'TextSoft' 15) 'Installations' $runsText ([string]$S.Screen -eq 'home')
    if ($S.Run -and [string]$S.RunId) {
        $status = [string]$S.Run.Status
        $kind = Get-PASUIStatusKind $status
        if (Test-PASUIRunActive $status) {
            $sign = New-PASUISpinner 'AccentFg' 15
        } elseif ($kind -eq 'ok') {
            $sign = New-PASUIIcon 0xE930 'OkFg' 15
        } elseif ($kind -eq 'bad') {
            $sign = New-PASUIIcon 0xE783 'BadFg' 15
        } else {
            $sign = New-PASUIIcon 0xE7BA 'WarnFg' 15
        }
        $items += New-PASUINavItem ('run-' + [string]$S.RunId) $sign ([string]$S.Run.Name) (Get-PASUIStatusText $status) ([string]$S.Screen -eq 'run') -Label ('Installation ' + [string]$S.Run.Name)
    }
    $steps = @(Get-PASUIFlowSteps)
    $ids = @($steps | ForEach-Object { $_.Id })
    $position = [array]::IndexOf($ids, [string]$S.Screen)
    if ($position -ge 0) {
        $S.LabStarted = $true
        $S.StepReached = [Math]::Max([int]$S.StepReached, $position)
    }
    if ($S.LabStarted) {
        $items += New-PASUINavHeading ('Lab: ' + [string]$S.LabName)
        for ($i = 0; $i -lt $steps.Count; $i++) {
            $state = 'ahead'
            if ($i -eq $position) {
                $state = 'current'
            } elseif ($i -lt $position -or ($position -lt 0 -and $i -lt [int]$S.StepReached)) {
                $state = 'done'
            }
            # A step that was finished can be opened again; the steps ahead only with Next, which checks the
            # entries first. Away from the steps (installations), every step up to the servers that was reached.
            $enabled = ($i -le $position)
            if ($position -lt 0) {
                $enabled = ($i -le [Math]::Min([int]$S.StepReached, 2))
            }
            $items += New-PASUINavItem ('step-' + $steps[$i].Id) (New-PASUIStepSign ($i + 1) $state) $steps[$i].Title (Get-PASUIStepStatus $steps[$i].Id) ($i -eq $position) $enabled -Label ('Step ' + ($i + 1) + ': ' + $steps[$i].Title)
        }
    }
    $ui.NavItems.Children.Clear()
    Add-PASUIChild $ui.NavItems $items

    $save = New-PASUINavItem 'act-save' (New-PASUIIcon 0xE74E 'TextSoft' 15) 'Save the lab file...' 'passwords are never saved' $false ([bool]$S.LabStarted) -Label 'Save the lab file...'
    $ui.NavActions.Children.Clear()
    Add-PASUIChild $ui.NavActions @(
        (New-PASUINavItem 'act-new' (New-PASUIIcon 0xE710 'TextSoft' 15) 'New lab' -Label 'New lab'),
        (New-PASUINavItem 'act-open' (New-PASUIIcon 0xE8E5 'TextSoft' 15) 'Open a lab file...' -Label 'Open a lab file...'),
        $save
    )
    $ui.OptAdvanced.IsChecked = [bool]$S.Advanced
    if (Test-PASUIAdvancedApplies $S) {
        $ui.NavAdvanced.Visibility = 'Visible'
    } else {
        $ui.NavAdvanced.Visibility = 'Collapsed'
    }
}

function Show-PASUIBar {
    # Back and Next in the page header on the four steps, and the hint in the status bar.
    $ui.NextBusy.Visibility = 'Collapsed'
    $ui.NextBusy.Content = $null
    $ui.NextArrow.Visibility = 'Visible'
    $ui.BtnNext.Visibility = 'Visible'
    $ui.BtnBack.Visibility = 'Visible'
    $ui.BtnNext.IsEnabled = $true
    $ui.BarText.Text = 'Nothing is changed on any server before you press Install.'
    switch ([string]$S.Screen) {
        'media' {
            $ui.NextText.Text = 'Next: lab'
        }
        'lab' {
            $ui.NextText.Text = 'Next: servers'
        }
        'servers' {
            if ($S.Checking) {
                $ui.NextText.Text = 'Checking...'
                $ui.BarText.Text = 'Checking the servers. Nothing is installed yet.'
                $ui.BtnNext.IsEnabled = $false
                $ui.NextArrow.Visibility = 'Collapsed'
                $ui.NextBusy.Content = New-PASUISpinner 'TextSoft' 14
                $ui.NextBusy.Visibility = 'Visible'
            } else {
                $ui.NextText.Text = 'Next: check the servers'
                $ui.BarText.Text = 'Next checks that every server answers and that the accounts work. Nothing is installed yet.'
            }
        }
        'review' {
            $ui.BtnNext.Visibility = 'Collapsed'
        }
        default {
            $ui.BtnNext.Visibility = 'Collapsed'
            $ui.BtnBack.Visibility = 'Collapsed'
            $ui.BarText.Text = 'An installation runs in its own process: it goes on when this window is closed.'
        }
    }
    [Windows.Automation.AutomationProperties]::SetName($ui.BtnNext, [string]$ui.NextText.Text)
    $null = Update-PASUIHeadFit
}

function Update-PASUIHeadFit {
    # A narrow window: the buttons of the page header that the navigation also has (New lab, Open, Save) are
    # left out, Back shows only its arrow and Next only "Next" (its full name stays its accessible name), so
    # that the title and Next keep their room.
    $narrow = ($ui.Content.ActualWidth -gt 0 -and $ui.Content.ActualWidth -lt $script:PASUIHeadNarrowWidth)
    $name = [string][Windows.Automation.AutomationProperties]::GetName($ui.BtnNext)
    if ($narrow) {
        $ui.HeadActions.Visibility = 'Collapsed'
        $ui.BackText.Visibility = 'Collapsed'
        $ui.Bar.Padding = '12,12,12,11'
        if ($name -like 'Next:*') {
            $ui.NextText.Text = 'Next'
        }
    } else {
        $ui.HeadActions.Visibility = 'Visible'
        $ui.BackText.Visibility = 'Visible'
        $ui.Bar.Padding = '20,12,20,11'
        if ($name) {
            $ui.NextText.Text = $name
        }
    }
    return $narrow
}

function Show-PASUINotice {
    # The message in the status bar, from $S.Notice (Kind: busy, ok, error, info, warn; Text). Without one, the
    # status bar shows the hint of the page.
    if (-not $S.Notice) {
        $ui.Notice.Visibility = 'Collapsed'
        $ui.NoticeIcon.Content = $null
        $ui.NoticeText.Text = ''
        $ui.BarText.Visibility = 'Visible'
        return
    }
    $kind = [string]$S.Notice.Kind
    if ($kind -eq 'error') {
        $kind = 'bad'
    }
    if (-not $script:PASUITones.ContainsKey($kind)) {
        $kind = 'info'
    }
    $tone = $script:PASUITones[$kind]
    $ui.Notice.Background = Get-PASUIBrush $tone.Bg
    $ui.NoticeIcon.Content = New-PASUIToneIcon $kind 15
    $ui.NoticeText.Text = [string]$S.Notice.Text
    $ui.Notice.Visibility = 'Visible'
    $ui.BarText.Visibility = 'Hidden'
}

function New-PASUIIssueBox {
    # A red box with what is missing, or nothing when nothing is.
    param([string[]]$Issues, [string]$Title = 'Before you continue')
    $list = @($Issues | Where-Object { $_ })
    if (-not $list.Count) {
        return $null
    }
    return New-PASUIBox 'bad' $Title '' $list
}

# ------------------------------------------------------------------ start page

function Add-PASUIHomePage {
    param($Page)
    Set-PASUIHead 'Build a CyberArk PAM lab' 'Media, lab, servers, install. Nothing is changed on any server before you press Install.' -Actions @(
        (New-PASUIButton 'act-open' 'Open a saved lab file' 'Btn'),
        (New-PASUIButton 'act-new' 'Start a new lab' 'Primary')
    )
    Set-PASUIPageFill
    Add-PASUIChild $Page @((New-PASUIPanel 'Your installations' @((New-PASUIRegion 'Runs')) -Scroll -Flush))
    Show-PASUIRunList
}

function Show-PASUIRunList {
    # The installations of this computer on the start page, newest first.
    if ($S.RunsLoading) {
        Set-PASUIRegion 'Runs' @((New-PASUIText 'Looking for earlier installations...' 'Hint' -Margin '14,12'))
        return
    }
    $runs = @($S.Runs)
    if (-not $runs.Count) {
        $empty = New-Object Windows.Controls.StackPanel
        $empty.Margin = '14,40,14,40'
        $empty.HorizontalAlignment = 'Center'
        $icon = New-PASUIIcon 0xE8F1 'AccentFg' 40
        $icon.HorizontalAlignment = 'Center'
        $first = New-PASUIText 'No installation has been started from this computer yet.' -Bold -Margin '0,14,0,4'
        $first.HorizontalAlignment = 'Center'
        $how = New-PASUIText 'Start a new lab: four steps (media, lab, servers, install). An installation runs in its own process and goes on when this window is closed.' 'Hint'
        $how.TextAlignment = 'Center'
        $how.MaxWidth = 460
        Add-PASUIChild $empty @($icon, $first, $how)
        Set-PASUIRegion 'Runs' @($empty)
        return
    }
    $grid = New-PASUIGrid @('*', 'Auto', 'Auto')
    $number = 0
    foreach ($run in ($runs | Select-Object -First 50)) {
        $name = New-Object Windows.Controls.StackPanel
        $name.VerticalAlignment = 'Center'
        Add-PASUIChild $name @(
            (New-PASUIText ([string]$run.Name) -Bold),
            (New-PASUIText ('started ' + (Format-PASUIWhen ([string]$run.StartedUtc))) 'Hint')
        )
        $pill = New-PASUIPill (Get-PASUIStatusText ([string]$run.Status)) (Get-PASUIStatusKind ([string]$run.Status))
        $pill.Margin = '14,0'
        $open = New-PASUIButton ('run-' + [string]$run.RunId) 'Open' 'Small' -Margin '0' -Label ('Open ' + [string]$run.Name)
        $open.VerticalAlignment = 'Center'
        Add-PASUITableRow $grid $number @($name, $pill, $open)
        $number++
    }
    Set-PASUIRegion 'Runs' @($grid)
}

function Add-PASUITableRow {
    # One row of a table that runs to the edges of its panel: a line under it, the cells with room on both sides.
    param([Windows.Controls.Grid]$Grid, [int]$Row, [object[]]$Cells, [double]$Height = 40)
    $line = New-Object Windows.Controls.Border
    $line.BorderBrush = Get-PASUIBrush 'Line'
    $line.BorderThickness = '0,0,0,1'
    $line.MinHeight = $Height
    Add-PASUICell $Grid $line $Row 0 $Grid.ColumnDefinitions.Count
    for ($i = 0; $i -lt $Cells.Count; $i++) {
        $cell = $Cells[$i]
        if ($null -eq $cell) {
            continue
        }
        $left = 6
        $right = 6
        if ($i -eq 0) {
            $left = 14
        }
        if ($i -eq $Cells.Count - 1) {
            $right = 14
        }
        $cell.Margin = "$left,5,$right,5"
        if ($cell.VerticalAlignment -eq 'Stretch') {
            $cell.VerticalAlignment = 'Center'
        }
        Add-PASUICell $Grid $cell $Row $i
    }
}

function Add-PASUITableHead {
    # The column names of a table that runs to the edges of its panel (row 0).
    param([Windows.Controls.Grid]$Grid, [string[]]$Names)
    $line = New-Object Windows.Controls.Border
    $line.BorderBrush = Get-PASUIBrush 'Line'
    $line.BorderThickness = '0,0,0,1'
    Add-PASUICell $Grid $line 0 0 $Grid.ColumnDefinitions.Count
    for ($i = 0; $i -lt $Names.Count; $i++) {
        $left = 6
        if ($i -eq 0) {
            $left = 14
        }
        Add-PASUICell $Grid (New-PASUIText $Names[$i] 'ColHead' -Margin "$left,7,6,7") 0 $i
    }
}

# ------------------------------------------------------------------ step 1: media

function New-PASUIFold {
    # A line that can be unfolded: a small button with the title; the content below it is hidden at first.
    param([string]$Title, [object[]]$Content = @())
    $panel = New-Object Windows.Controls.StackPanel
    $body = New-Object Windows.Controls.StackPanel
    $body.Margin = '2,6,0,0'
    $body.Visibility = 'Collapsed'
    Add-PASUIChild $body $Content
    $toggle = New-Object Windows.Controls.Button
    $toggle.Style = $window.Resources['Ghost']
    $toggle.Height = 28
    $toggle.Padding = '6,0'
    $toggle.HorizontalAlignment = 'Left'
    $toggle.Foreground = Get-PASUIBrush 'AccentFg'
    $toggle.Content = $Title
    $toggle.Tag = $body
    [Windows.Automation.AutomationProperties]::SetName($toggle, $Title)
    $toggle.Add_Click({
            param($sender, $eventArgs)
            Invoke-PASUISafe {
                if ([string]$sender.Tag.Visibility -eq 'Visible') {
                    $sender.Tag.Visibility = 'Collapsed'
                } else {
                    $sender.Tag.Visibility = 'Visible'
                }
            }
        })
    Add-PASUIChild $panel @($toggle, $body)
    return $panel
}

function Add-PASUIMediaPage {
    # Media is added by path only: a folder or files chosen in a dialog, or a path typed or pasted.
    # Left: where to look and the Vault keys; right: what was found, one line per part.
    param($Page)
    Set-PASUIHead 'Where is the installer media?' 'What you downloaded from CyberArk and your license file: add as many folders and single files as you need.'
    Set-PASUIPageFill
    $line = New-Object Windows.Controls.DockPanel
    $add = New-PASUIButton 'act-media-add' 'Add' 'Primary' -Margin '0,3,0,3' -Label 'Add this path'
    [Windows.Controls.DockPanel]::SetDock($add, 'Right')
    $path = New-PASUITextBox 'f-mediapath' ([string]$S.MediaPath) 'Path of a folder or a file' -Placeholder 'For example D:\CyberArkMedia or D:\Licenses\license.xml'
    $path.Margin = '0,3,8,3'
    $R['MediaPathBox'] = $path
    Add-PASUIChild $line @($add, $path)
    $pick = New-PASUIRow @(
        (New-PASUIButton 'act-browse' 'Choose a folder...' 'Small' -Margin '0,0,8,0'),
        (New-PASUIButton 'act-browse-files' 'Choose files...' 'Small' -Margin '0')
    ) -Margin '0,6,0,0'

    $bullet = [string][char]0x2022 + ' '
    $looksFor = New-PASUIFold 'What the window looks for' @(
        (New-PASUIText 'You do not have to sort anything. The window looks through every place you add and works out which file is what:' 'Hint' -Margin '0,0,0,6'),
        (New-PASUIText ($bullet + 'the installers of the Vault, PVWA, CPM, PSM, PSMP and the other components: the one big ZIP from CyberArk, or the separate ZIP files') 'Hint'),
        (New-PASUIText ($bullet + 'the Vault license (license.xml)') 'Hint'),
        (New-PASUIText ($bullet + 'the Visual C++ runtimes for the Vault (also taken from the PVWA, CPM or PSM package)') 'Hint'),
        (New-PASUIText 'A folder is searched four levels deep. ZIP files are looked into; nothing is unpacked, moved or changed. If a part was found in the wrong version, use "Change..." on its row.' 'Hint' -Margin '0,6,0,0')
    )
    $left = New-PASUIStack @(
        (New-PASUIPanel 'Add a folder or a file' @(
                (New-PASUIText 'Path of a folder or a file' 'Label'),
                $line,
                $pick)),
        (New-PASUIRegion 'MediaSources'),
        (New-PASUIRegion 'MediaKeys'),
        $looksFor
    )
    $right = New-PASUIStack @((New-PASUIRegion 'MediaResult'))
    Add-PASUIChild $Page @((New-PASUIColumns @($left, $right) @('380', '*') -Scroll))
    Show-PASUIMediaSources
    Show-PASUIMediaResult
    Show-PASUIMediaKeys
}

function Show-PASUIMediaKeys {
    # The Vault keys: a new Vault is installed with the operator's own keys, taken from a folder.
    if ($S.VaultMode -eq 'Existing') {
        Set-PASUIRegion 'MediaKeys'
        return
    }
    $line = New-Object Windows.Controls.DockPanel
    $browse = New-PASUIButton 'act-keys-browse' 'Choose...' 'Btn' -Margin '0,3,0,3' -Label 'Choose the keys folder...'
    [Windows.Controls.DockPanel]::SetDock($browse, 'Right')
    $box = New-PASUITextBox 'f-keysfolder' ([string]$S.KeysFolder) 'Folder with your Vault keys' -Placeholder 'For example D:\VaultKeys'
    $box.Margin = '0,3,8,3'
    Add-PASUIChild $line @($browse, $box)
    $content = @(
        (New-PASUIText 'Folder with your Vault keys' 'Label'),
        $line,
        (New-PASUIText 'server.key, recpub.key, rndbase.dat and recprv.key, or a folder with operator and master subfolders. They are copied to C:\Keys on the Vault server and checked there.' 'Hint' -Margin '0,6,0,0')
    )
    Set-PASUIRegion 'MediaKeys' @((New-PASUIPanel 'Vault keys' $content))
}

function New-PASUIMediaChangeRow {
    # The row that replaces "Change..." while a file is being chosen for one kind of media.
    param([string]$Kind)
    $panel = New-Object Windows.Controls.StackPanel
    $panel.Margin = '0,2,14,10'
    $label = [string]$script:PASUIMediaNames[$Kind]
    $box = New-PASUITextBox 'f-media-override' ([string]$S.MediaOverridePath) ('File to use for ' + $label) -Placeholder 'Path of the ZIP or the file'
    $buttons = @(
        (New-PASUIButton 'act-media-use' 'Use this file' 'Primary' -Margin '0,0,8,0' -Label ('Use this file for ' + $label)),
        (New-PASUIButton 'act-media-pick-file' 'Choose a file...' 'Btn' -Margin '0,0,8,0')
    )
    $buttons += New-PASUIButton 'act-media-cancel' 'Cancel' 'Btn' -Margin '0' -Label 'Cancel the change'
    Add-PASUIChild $panel @(
        (New-PASUIField ('File to use for ' + $label) $box -Margin '0'),
        (New-PASUIRow $buttons -Margin '0,6,0,0')
    )
    return $panel
}

function Show-PASUIMediaSources {
    # The folders and files that were added, each with what was found in it and a button to remove it.
    $rows = @(Get-PASUIMediaSourceRows $S)
    if (-not $rows.Count) {
        Set-PASUIRegion 'MediaSources'
        return
    }
    $grid = New-PASUIGrid @('*', 'Auto')
    $number = 0
    foreach ($row in $rows) {
        $what = New-Object Windows.Controls.StackPanel
        $found = 'Being looked through...'
        if ($S.MediaScanned) {
            $found = 'Nothing recognised here'
            if ($row.Count) {
                $found = 'Found here: ' + ($row.Labels -join ', ')
            }
        }
        $note = New-PASUIText $found 'Hint'
        $note.MaxHeight = 34
        $note.TextTrimming = 'CharacterEllipsis'
        $note.ToolTip = $found
        if ($S.MediaScanned -and $row.Missing) {
            $note = New-PASUIText 'This folder or file does not exist. Remove it and add the right path.' -Brush 'BadFg'
        }
        $where = New-PASUIText ([string]$row.Path)
        $where.TextWrapping = 'NoWrap'
        $where.TextTrimming = 'CharacterEllipsis'
        $where.ToolTip = [string]$row.Path
        Add-PASUIChild $what @($where, $note)
        # A place Windows cannot read (red) or that is risky (amber), with what to do. At most three per row.
        $issues = @($row.Issues)
        $shown = 0
        foreach ($issue in $issues) {
            if ($shown -ge 3) {
                break
            }
            $brush = 'WarnFg'
            $text = [string]$issue.Message
            if ($issue.Level -eq 'Error') {
                $brush = 'BadFg'
            }
            if ($issue.Where) {
                $place = Get-PASUIShortTail ([string]$issue.Where) 70
                if ($place -ne [string]$issue.Where) {
                    $place = '...\' + $place
                }
                $text = 'In ' + $place + ': ' + $text
            }
            Add-PASUIChild $what @((New-PASUIText $text -Brush $brush -Margin '0,4,0,0'))
            $shown++
        }
        if ($issues.Count -gt $shown) {
            Add-PASUIChild $what @((New-PASUIText ('And ' + [string]($issues.Count - $shown) + ' more places like these.') 'Hint' -Margin '0,4,0,0'))
        }
        $remove = New-PASUIButton ('act-media-remove-' + [string]$row.Index) 'Remove' 'Small' -Margin '0' -Label ('Remove ' + [string]$row.Path)
        Add-PASUITableRow $grid $number @($what, $remove)
        $number++
    }
    Set-PASUIRegion 'MediaSources' @((New-PASUIPanel ('Where the window looks (' + [string]$rows.Count + ')') @($grid) -Flush))
}

function Show-PASUIMediaResult {
    # What was recognised in everything that was added: one line per kind of media, with the place it came from.
    if ($S.Scanning) {
        Set-PASUIRegion 'MediaResult' @((New-PASUIBox 'busy' 'Looking for installers.' 'Folders and ZIP files are looked through. This takes a few seconds.'))
        return
    }
    if (-not $S.MediaScanned) {
        $empty = New-Object Windows.Controls.StackPanel
        $empty.Margin = '14,40,14,40'
        $empty.HorizontalAlignment = 'Center'
        $icon = New-PASUIIcon 0xE8B7 'AccentFg' 36
        $icon.HorizontalAlignment = 'Center'
        $first = New-PASUIText 'Nothing added yet.' -Bold -Margin '0,12,0,4'
        $first.HorizontalAlignment = 'Center'
        $how = New-PASUIText 'Add the folder with the ZIP files as downloaded from CyberArk and your license file, and enter the folder with your Vault keys. What was found is listed here.' 'Hint'
        $how.TextAlignment = 'Center'
        $how.MaxWidth = 420
        Add-PASUIChild $empty @($icon, $first, $how)
        Set-PASUIRegion 'MediaResult' @((New-PASUIPanel 'What was found' @($empty) -Flush))
        return
    }
    $rows = @(Get-PASUIMediaRows $S)
    Show-PASUIMediaKeys
    if (-not @($rows | Where-Object { $_.Found }).Count) {
        Set-PASUIRegion 'MediaResult' @((New-PASUIBox 'bad' 'No CyberArk installer was recognised.' 'Add the folder with the ZIP files as downloaded from CyberArk, not an unpacked copy.'))
        return
    }
    # One row per part: a check box includes the part in the lab, "Change..." uses another file for it.
    $all = New-PASUICheck 'media-all' 'Include every part that was found' (Test-PASUIAllFoundIncluded $S)
    $all.Margin = '0'
    $grid = New-PASUIGrid @('Auto', 'Auto', 'Auto', '3*', '2*', 'Auto')
    Add-PASUITableHead $grid @('Use', '', 'What', 'File', 'Found in', '')
    $number = 1
    foreach ($row in $rows) {
        $use = $null
        if ($row.Part) {
            $use = New-PASUICheck ('media-use-' + [string]$row.Kind) ('Include ' + [string]$row.Label) ([bool]$row.Included)
            # The text is the accessible name only: the label is in the next column.
            $use.Content = $null
            $use.IsEnabled = ([bool]$row.Found -or [bool]$row.Included)
            $use.VerticalAlignment = 'Center'
        }
        $pill = New-PASUIPill 'not found' 'idle'
        if ($row.Manual) {
            $pill = New-PASUIPill 'your choice' 'run'
        } elseif ($row.Found) {
            $pill = New-PASUIPill 'found' 'ok'
        }
        $what = New-PASUIText ([string]$row.Label) -Bold
        $what.TextWrapping = 'NoWrap'
        $detail = New-PASUIText ([string]$row.Detail) -Brush 'TextSoft'
        $detail.ToolTip = [string]$row.Detail
        # A long note (a damaged file) is shown in full; a file name is cut to one line.
        if (-not ([string]$row.Detail -match 'DAMAGED|Not used')) {
            $detail.TextWrapping = 'NoWrap'
            $detail.TextTrimming = 'CharacterEllipsis'
        }
        $source = ''
        $tip = ''
        if ($row.Manual) {
            $source = [string]$S.MediaManual[[string]$row.Kind].Path
            $tip = $source
        } elseif ([string]$row.Source) {
            $source = [string]$row.Source
            $tip = $source
            if ([string]$row.Inside) {
                $tip += ', inside ' + [string]$row.Inside
            }
        }
        $where = New-PASUIText $source 'Hint'
        $where.TextWrapping = 'NoWrap'
        $where.TextTrimming = 'CharacterEllipsis'
        if ($tip) {
            $where.ToolTip = $tip
        }
        # One button wide: "Use found" stands under "Change...", so the File and Found in columns keep their room.
        $actions = New-Object Windows.Controls.StackPanel
        $actions.Margin = '0,4,0,4'
        if ([string]$row.Kind -ne 'Prerequisite') {
            Add-PASUIChild $actions @((New-PASUIButton ('act-media-change-' + [string]$row.Kind) 'Change...' 'Small' -Margin '0' -Label ('Change the file for ' + [string]$row.Label)))
            if ($row.Manual) {
                Add-PASUIChild $actions @((New-PASUIButton ('act-media-auto-' + [string]$row.Kind) 'Use found' 'Small' -Margin '0,4,0,0' -Label ('Use the file that was found for ' + [string]$row.Label)))
            }
        }
        Add-PASUITableRow $grid $number @($use, $pill, $what, $detail, $where, $actions) -Height 38
        $number++
        if ($S.MediaEditing -eq [string]$row.Kind) {
            $change = New-PASUIMediaChangeRow ([string]$row.Kind)
            Add-PASUICell $grid $change $number 2 4
            $number++
        }
    }
    $found = @($rows | Where-Object { $_.Found }).Count
    $summary = New-PASUIPill "$found of $($rows.Count) found" 'ok'
    $summary.Margin = '14,0,0,0'
    $content = @((New-PASUIPanel 'What was found' @($grid) -Right @($all, $summary) -Flush))
    $missing = @(Get-PASUIMissingMedia $S)
    if ($missing.Count) {
        $content += New-PASUIBox 'warn' 'Not found yet for the lab that is chosen:' 'Add the folder or file that holds them, or leave these parts out of the lab on the next step.' $missing
    } else {
        $content += New-PASUIBox 'ok' 'Everything the chosen lab needs was found.' 'You can still add more. Parts that are not found can be left out of the lab on the next step.'
    }
    Set-PASUIRegion 'MediaResult' $content
    # The line under "Media" in the navigation counts what was found.
    Show-PASUINav
}

# ------------------------------------------------------------------ step 2: lab

# The name and the short description of each component on its tile.
$script:PASUITileNames = @{
    PVWA = @('PVWA', 'Web portal')
    CPM = @('CPM', 'Password changes')
    PSM = @('PSM', 'Session recording')
    PSMP = @('PSMP', 'SSH sessions')
    HTML5GW = @('HTML5 Gateway', 'Sessions in the browser')
    PTA = @('PTA', 'Threat analytics')
}

function Add-PASUILabPage {
    # Left: the Vault, the components, the name of the lab; right: the servers this lab needs.
    param($Page)
    Set-PASUIHead 'Choose the lab components' 'A Primary Vault, optionally with Disaster Recovery, and the number of each component. There are no predefined deployment workflows.'
    $left = New-PASUIStack @((New-PASUIVaultPanel), (New-PASUIComponentPanel))

    $name = New-PASUIPanel -Content @((New-PASUIField 'Name of the lab' (New-PASUITextBox 'f-labname' ([string]$S.LabName) 'Name of the lab' 260) `
                'Installations are listed under this name. Letters, digits, dot, dash, underscore.' -Margin '0'))
    $bottom = @($name)
    if ($S.Advanced) {
        $domains = New-Object Windows.Controls.Primitives.UniformGrid
        $domains.Columns = 3
        $options = @(
            @{ Id = 'None'; Title = 'No domain'; What = 'The servers stay as they are.' }
            @{ Id = 'New'; Title = 'New domain'; What = 'One more server becomes the domain controller. PVWA, CPM and PSM servers join it and get the CyberArk hardening GPOs.' }
            @{ Id = 'Existing'; Title = 'A domain I already have'; What = 'PVWA, CPM and PSM servers join it. Its GPOs are not touched.' }
        )
        foreach ($option in $options) {
            $choice = New-PASUIChoice ('domain-' + $option.Id) $option.Title $option.What ($S.Domain -eq $option.Id)
            $choice.Width = [double]::NaN
            Add-PASUIChild $domains @($choice)
        }
        $domainContent = @($domains)
        if ($S.Domain -ne 'None') {
            $domainContent += New-PASUIField 'DNS name of the domain' (New-PASUITextBox 'f-domainname' ([string]$S.DomainName) 'DNS name of the domain' 260) `
                'For example pam.lab. The servers restart once when they join. Vault servers are never joined.' -Margin '0,4,0,0'
        }
        $bottom += New-PASUIPanel 'Active Directory' $domainContent
    }
    $left.Children.Add((New-PASUIStack $bottom)) | Out-Null
    $left.Children.Add((New-PASUIRegion 'LabIssues' @((New-PASUIIssueBox (Get-PASUIInputIssues $S 'lab'))))) | Out-Null
    Add-PASUIChild $Page @((New-PASUIColumns @($left, (New-PASUILabServersPanel)) @('*', '300')))
}

function New-PASUIVaultPanel {
    # New Vault, Vault with DR, or (advanced) a Vault that exists already.
    $modes = New-Object Windows.Controls.Primitives.UniformGrid
    $modes.Rows = 1
    $options = @(
        @{ Id = 'Primary'; Title = 'New Vault'; What = 'One Vault server.' }
        @{ Id = 'PrimaryDR'; Title = 'New Vault with DR'; What = 'A Vault and a DR Vault that replicates it.' }
        @{ Id = 'Existing'; Title = 'Use existing Vault (advanced)'; What = 'Only add components to it.' }
    )
    foreach ($option in $options) {
        if ($option.Id -eq 'Existing' -and -not $S.Advanced -and $S.VaultMode -ne 'Existing') {
            continue
        }
        $choice = New-PASUIChoice ('vault-' + $option.Id) $option.Title $option.What ($S.VaultMode -eq $option.Id)
        $choice.Width = [double]::NaN
        Add-PASUIChild $modes @($choice)
    }
    return New-PASUIPanel 'Vault' @($modes)
}

function New-PASUIComponentPanel {
    # One tile per component with its number, and where two share a server, the choice to give one its own.
    $max = Get-PASUIMaxCount $S
    $tiles = New-Object Windows.Controls.Primitives.UniformGrid
    $tiles.Columns = 3
    if (-not (Test-PASUIWide)) {
        $tiles.Columns = 2
    }
    foreach ($type in $script:PASUIComponentTypes) {
        $count = [int]$S.Counts[$type]
        $tile = New-Object Windows.Controls.Border
        $tile.Background = Get-PASUIBrush 'CardAlt'
        $tile.BorderBrush = Get-PASUIBrush 'Line'
        $tile.BorderThickness = '1'
        $tile.CornerRadius = '7'
        $tile.Padding = '12,9'
        $tile.Margin = '0,0,8,8'
        if (-not $count) {
            $tile.Opacity = 0.7
        }
        $line = New-Object Windows.Controls.DockPanel
        $counter = New-Object Windows.Controls.StackPanel
        $counter.Orientation = 'Horizontal'
        $counter.VerticalAlignment = 'Top'
        [Windows.Controls.DockPanel]::SetDock($counter, 'Right')
        $value = New-PASUIText ([string]$count) -Bold
        $value.Width = 26
        $value.TextAlignment = 'Center'
        $value.VerticalAlignment = 'Center'
        $fewer = New-PASUIButton "cnt-$type-dec" '-' 'Small' -Margin '0' -Label "Fewer $type"
        $more = New-PASUIButton "cnt-$type-inc" '+' 'Small' -Margin '0' -Label "More $type"
        foreach ($button in @($fewer, $more)) {
            $button.Padding = '9,0'
        }
        Add-PASUIChild $counter @($fewer, $value, $more)
        $what = New-Object Windows.Controls.StackPanel
        $names = $script:PASUITileNames[$type]
        $title = New-PASUIText ([string]$names[0]) -Bold
        $title.TextWrapping = 'NoWrap'
        $title.TextTrimming = 'CharacterEllipsis'
        $os = 'Windows'
        if ($type -in @('PSMP', 'HTML5GW', 'PTA')) {
            $os = 'Linux'
        }
        Add-PASUIChild $what @($title, (New-PASUIText ([string]$names[1] + ', ' + $os) 'Hint'))
        if (-not $S.MediaSelection.ContainsKey($type) -and $S.MediaScanned) {
            Add-PASUIChild $what @((New-PASUIText 'no installer in the media folder' -Brush 'WarnFg' -Margin '0,2,0,0'))
        }
        if ($type -eq 'PTA') {
            Add-PASUIChild $what @((New-PASUIText 'one per lab' 'Hint'))
        }
        [Windows.Automation.AutomationProperties]::SetName($tile, [string]$script:PASUITypeNames[$type])
        Add-PASUIChild $line @($counter, $what)
        $tile.Child = $line
        Add-PASUIChild $tiles @($tile)
    }
    $content = @($tiles)
    $shared = New-Object Windows.Controls.WrapPanel
    if ([int]$S.Counts.PVWA -gt 0 -and [int]$S.Counts.CPM -gt 0) {
        # In every lab that has both: CPM next to PVWA, or on a server of its own.
        $check = New-PASUICheck 'f-colocate' 'Install CPM on the PVWA server (one server less)' ([bool]$S.Colocate)
        $check.Margin = '0,4,28,0'
        $check.ToolTip = 'Switch it off to give CPM a server of its own. The Servers step then has one more line.'
        Add-PASUIChild $shared @($check)
    }
    if ([int]$S.Counts.PSMP -gt 0 -and [int]$S.Counts['HTML5GW'] -gt 0) {
        # In every lab that has both: the gateway next to PSM for SSH, or on a server of its own.
        $check = New-PASUICheck 'f-colocate-gw' 'Install the HTML5 Gateway on the PSM for SSH server (one server less)' ([bool]$S.ColocateGw)
        $check.Margin = '0,4,28,0'
        $check.ToolTip = 'Switch it off to give the gateway a Linux server of its own. The Servers step then has one more line.'
        Add-PASUIChild $shared @($check)
    }
    if ($shared.Children.Count) {
        $content += $shared
    }
    $limit = New-PASUIText "Up to $max of each (PTA: one). Two of each were tested; the Vault license decides how many can register." 'Hint'
    $limit.TextWrapping = 'NoWrap'
    $limit.TextTrimming = 'CharacterEllipsis'
    $limit.ToolTip = $limit.Text
    $limit.MaxWidth = 520
    return New-PASUIPanel 'Components' $content -Right @($limit)
}

function New-PASUILabServersPanel {
    # The servers the lab needs as it is chosen now, with how long the installation takes.
    $slots = @(Get-PASUIServerSlots $S)
    $rows = @()
    foreach ($slot in $slots) {
        $row = New-Object Windows.Controls.Border
        $row.Background = Get-PASUIBrush 'CardAlt'
        $row.BorderBrush = Get-PASUIBrush 'Line'
        $row.BorderThickness = '1'
        $row.CornerRadius = '6'
        $row.Padding = '10,6'
        $row.Margin = '0,0,0,6'
        $line = New-Object Windows.Controls.DockPanel
        $os = New-PASUIText ([string]$slot.Os) 'Hint'
        [Windows.Controls.DockPanel]::SetDock($os, 'Right')
        $icon = New-PASUIIcon 0xE7F4 'Muted' 13
        $icon.Margin = '0,2,10,0'
        [Windows.Controls.DockPanel]::SetDock($icon, 'Left')
        $role = New-PASUIText ([string]$slot.Roles)
        $role.TextTrimming = 'CharacterEllipsis'
        $role.TextWrapping = 'NoWrap'
        Add-PASUIChild $line @($os, $icon, $role)
        $row.Child = $line
        $rows += $row
    }
    $windows = @($slots | Where-Object { $_.Os -eq 'Windows' }).Count
    $linux = @($slots | Where-Object { $_.Os -eq 'Linux' }).Count
    $facts = New-PASUIGrid @('Auto', '*')
    $number = 0
    foreach ($fact in @(@('Install time', ('about ' + (Get-PASUIEstimateMinutes $S) + ' minutes')), @('Windows', [string]$windows), @('Linux', [string]$linux))) {
        Add-PASUICell $facts (New-PASUIText $fact[0] 'Hint' -Margin '0,2,14,2') $number 0
        Add-PASUICell $facts (New-PASUIText $fact[1] -Margin '0,2,0,2') $number 1
        $number++
    }
    $facts.Margin = '0,8,0,0'
    $count = New-PASUIText ([string]$slots.Count + ' servers') -Bold
    if ($slots.Count -eq 1) {
        $count.Text = '1 server'
    }
    return New-PASUIPanel 'This lab needs' (@($rows) + @($facts)) -Right @($count)
}

# ------------------------------------------------------------------ step 3: servers

function Add-PASUIServersPage {
    # One table of servers with the result of the server check in its last column; below it the Vault
    # passwords and, in the advanced view, the settings most labs never need.
    param($Page)
    Set-PASUIHead 'Which servers?' 'Freshly installed machines this computer can reach: Windows with WinRM over HTTPS, Linux with SSH. For each one, the account that may administer it.' -Actions @(
        (New-PASUIButton 'act-save' 'Save the lab file...' 'Btn' -Label 'Save the lab file...')
    )
    # A wide window: one row per server. A narrow one: one block per server, its fields two by two.
    $wide = Test-PASUIWide
    if ($wide) {
        $grid = New-PASUIGrid @('Auto', '*', '*', '*', '*', 'Auto')
        Add-PASUITableHead $grid @('Server for', 'Computer name', 'Address', 'Account', 'Password', 'Check')
    } else {
        $grid = New-Object Windows.Controls.StackPanel
    }
    $row = 1
    foreach ($slot in Get-PASUIServerSlots $S) {
        $key = [string]$slot.Key
        $role = [string]$slot.Roles
        $roleCell = New-Object Windows.Controls.WrapPanel
        $roleCell.MaxWidth = 210
        $roleCell.HorizontalAlignment = 'Left'
        $name = New-PASUIText $role -Bold -Margin '0,0,8,0'
        $name.VerticalAlignment = 'Center'
        $osTag = New-PASUIPill ([string]$slot.Os) 'idle'
        $osTag.Padding = '6,0,6,1'
        Add-PASUIChild $roleCell @($name, $osTag)
        if ($slot.Named) {
            $nameBox = New-PASUITextBox "srv-$key-name" (Get-PASUISlotValue $S $slot 'Name') "Computer name of the $role server"
        } else {
            $nameBox = New-PASUIText 'not needed' -Brush 'Muted'
            $nameBox.FontStyle = 'Italic'
        }
        $address = New-PASUITextBox "srv-$key-addr" (Get-PASUISlotValue $S $slot 'Address') "Address of the $role server" -Placeholder 'IP address or DNS name'
        $user = New-PASUITextBox "srv-$key-user" (Get-PASUISlotValue $S $slot 'User') "Account on the $role server"
        $password = Get-PASUIPasswordBox "srv-$key-pass" "Password on the $role server"
        foreach ($box in @($nameBox, $address, $user, $password)) {
            $box.MinWidth = 90
        }
        $check = New-Object Windows.Controls.ContentControl
        $check.Focusable = $false
        $check.MinWidth = 96
        $check.Content = New-PASUIText '-' 'Hint'
        $R['Check-' + $key] = @{ Cell = $check; Slot = $slot }
        if ($wide) {
            Add-PASUITableRow $grid $row @($roleCell, $nameBox, $address, $user, $password, $check) -Height 42
        } else {
            $head = New-Object Windows.Controls.DockPanel
            $check.HorizontalAlignment = 'Right'
            [Windows.Controls.DockPanel]::SetDock($check, 'Right')
            Add-PASUIChild $head @($check, $roleCell)
            $fields = New-Object Windows.Controls.Primitives.UniformGrid
            $fields.Columns = 2
            $fields.Margin = '0,8,0,0'
            Add-PASUIChild $fields @(
                (New-PASUIField 'Computer name' $nameBox),
                (New-PASUIField 'Address' $address),
                (New-PASUIField 'Account' $user),
                (New-PASUIField 'Password' $password)
            )
            $block = New-Object Windows.Controls.Border
            $block.BorderBrush = Get-PASUIBrush 'Line'
            $block.BorderThickness = '0,0,0,1'
            $block.Padding = '14,10,14,4'
            $block.Child = New-PASUIStack @($head, $fields)
            Add-PASUIChild $grid @($block)
        }
        $row++
    }
    $notes = @((New-PASUIText 'Computer name: the name the server already has. PVWA is reached under this name. Account: a local administrator on Windows, root on Linux.' 'Hint'))
    if ($S.Domain -eq 'New') {
        $notes += New-PASUIText 'Domain controller: its administrator becomes the administrator of the new domain, with the same password. That password is also set as the restore mode password of the domain.' 'Hint' -Margin '0,4,0,0'
    }
    if ($S.Domain -eq 'Existing') {
        $notes += New-PASUIText 'Existing domain: the address of one of its DNS servers (usually a domain controller), and a domain account that may join computers.' 'Hint' -Margin '0,4,0,0'
    }
    $notePanel = New-PASUIStack $notes
    $notePanel.Margin = '14,8,14,10'
    $R['ServersGrid'] = $grid
    $lock = New-Object Windows.Controls.StackPanel
    $lock.Orientation = 'Horizontal'
    $lockIcon = New-PASUIIcon 0xE72E 'Muted' 12
    $lockIcon.Margin = '0,2,7,0'
    Add-PASUIChild $lock @($lockIcon, (New-PASUIText 'Passwords are kept in memory only, never in a file.' 'Hint'))
    $servers = New-PASUIPanel 'Servers' @($grid, $notePanel) -Right @($lock) -Flush

    $vaultContent = @()
    if ($S.VaultMode -eq 'Existing') {
        $vaultContent += New-PASUIField 'Address of the Vault you already have' (New-PASUITextBox 'f-existing' ([string]$S.ExistingVault) 'Address of the Vault you already have' 260)
    }
    $fields = New-Object Windows.Controls.Primitives.UniformGrid
    $fields.Rows = 1
    foreach ($field in Get-PASUIVaultSecrets $S) {
        Add-PASUIChild $fields @((New-PASUIField ([string]$field.Label) (Get-PASUIPasswordBox ('sec-' + [string]$field.Key) ([string]$field.Label)) ([string]$field.Hint)))
    }
    $vaultContent += $fields
    $R['VaultFields'] = $fields
    if ([int]$S.Counts.PSMP -gt 0 -or [int]$S.Counts['HTML5GW'] -gt 0 -or [int]$S.Counts['PTA'] -gt 0) {
        $vaultContent += New-PASUICheck 'f-eula' 'I have read and accept the CyberArk end user license agreement of the Linux installers (PSMP, HTML5 Gateway, PTA)' ([bool]$S.AcceptEula)
    }
    $vault = New-PASUIPanel 'Vault' $vaultContent

    $columns = @($vault)
    $widths = @('*')
    if ($S.Advanced) {
        $settings = New-Object Windows.Controls.Primitives.UniformGrid
        $settings.Columns = 2
        Add-PASUIChild $settings @(
            (New-PASUIField 'User name' (New-PASUITextBox 'f-installer-name' ([string]$S.InstallerName) 'User name') 'Registered user the installers record. Empty: the CyberArk default.'),
            (New-PASUIField 'Company' (New-PASUITextBox 'f-installer-company' ([string]$S.InstallerCompany) 'Company') 'Registered company. Empty: the CyberArk default.')
        )
        if ([int]$S.Counts['PTA'] -gt 0) {
            Add-PASUIChild $settings @((New-PASUIField 'Time zone of the Vault server' (New-PASUITextBox 'f-vault-timezone' ([string]$S.VaultTimezone) 'Time zone of the Vault server' -Placeholder 'UTC') `
                        'A tz database name such as Europe/Berlin, for PTA. Empty: UTC.'))
        }
        $hardening = New-PASUICheck 'f-hardening' 'Apply the vendor hardening' ([bool]$S.Hardening)
        $why = New-PASUIText 'Off by default: everything is installed and registered, and the servers keep their Windows and Linux settings. On: every server is also hardened the way CyberArk prescribes (the Vault firewall and services, PVWA, CPM, PSM, PSMP, and the hardening GPOs of a new domain), after the installation works.' 'Hint' -Margin '27,2,0,0'
        # Locked with the rest of the form while the servers are checked (Show-PASUIPreflight): the check and
        # the installation after it use the lab as it was planned when the check began.
        $R['AdvancedFields'] = New-PASUIPanel 'Advanced' @($settings, $hardening, $why)
        $columns += $R['AdvancedFields']
        $widths = @('*', '*')
    }
    Add-PASUIChild $Page @(
        $servers,
        (New-PASUIColumns $columns $widths),
        (New-PASUIRegion 'ServersIssues'),
        (New-PASUIRegion 'PreflightResult')
    )
    Show-PASUIPreflight
}

function Show-PASUICheckColumn {
    # The last column of the servers table: what the server check found for each server.
    foreach ($name in @($R.Keys | Where-Object { $_ -like 'Check-*' })) {
        $entry = $R[$name]
        $address = Get-PASUISlotValue $S $entry.Slot 'Address'
        $mark = New-PASUIText '-' 'Hint'
        if ($S.Checking) {
            $mark = New-PASUISpinner 'AccentFg' 14
        } elseif ($S.Preflight -and $address) {
            $rows = @($S.Preflight | Where-Object { [string]$_.Address -eq $address })
            $failed = @($rows | Where-Object { $_.Passed -is [bool] -and -not $_.Passed })
            $passed = @($rows | Where-Object { $_.Passed -is [bool] -and $_.Passed })
            if ($failed.Count) {
                $mark = New-PASUIPill 'problem' 'bad'
                $mark.ToolTip = (@($failed | ForEach-Object { [string]$_.Detail }) -join "`n")
            } elseif ($passed.Count) {
                $mark = New-PASUIPill 'ready' 'ok'
            }
        }
        $entry.Cell.Content = $mark
    }
}

function Show-PASUIPreflight {
    # The server check on the Servers step: which part is running, or its result. Problems in full; what
    # passed as a count, and every check line by line in the advanced view.
    if ($R.ContainsKey('ServersGrid')) {
        $R['ServersGrid'].IsEnabled = -not $S.Checking
        $R['VaultFields'].IsEnabled = -not $S.Checking
    }
    if ($R.ContainsKey('AdvancedFields')) {
        $R['AdvancedFields'].IsEnabled = -not $S.Checking
    }
    Show-PASUICheckColumn
    if ($S.Checking) {
        # The servers of a configuration are a table keyed by their id.
        $count = 0
        if ($S.Configuration -and $S.Configuration.hosts -is [System.Collections.IDictionary]) {
            $count = $S.Configuration.hosts.Count
        }
        $servers = 'the servers'
        if ($count -eq 1) {
            $servers = 'the server'
        } elseif ($count -gt 1) {
            $servers = "the $count servers"
        }
        $box = New-PASUIBox 'busy' 'Checking the servers, part 2 of 2.' "All of them answer. Now signing in to $servers and checking that each is ready. This takes up to a minute per server; nothing is installed."
        if ([string]$S.CheckPhase -eq 'plan') {
            $box = New-PASUIBox 'busy' 'Checking the servers.' 'Getting ready...'
        } elseif ([string]$S.CheckPhase -eq 'reach') {
            $box = New-PASUIBox 'busy' 'Checking the servers, part 1 of 2.' "Looking whether $servers answer. This takes a few seconds."
        }
        Set-PASUIRegion 'PreflightResult' @($box)
        return
    }
    if (-not $S.Preflight) {
        Set-PASUIRegion 'PreflightResult'
        return
    }
    $rows = @($S.Preflight)
    $failed = @($rows | Where-Object { $_.Passed -is [bool] -and -not $_.Passed })
    $passed = @($rows | Where-Object { $_.Passed -is [bool] -and $_.Passed })
    $content = @()
    if ($failed.Count) {
        $items = @($failed | ForEach-Object { (([string]$_.Address + ' ' + [string]$_.Server).Trim()) + ': ' + [string]$_.Detail })
        $content += New-PASUIBox 'bad' 'The servers are not ready.' 'Correct this, then press Next again.' $items
    } else {
        $content += New-PASUIBox 'ok' 'All servers answered and look ready.' "$($passed.Count) checks passed."
    }
    if ($S.Advanced) {
        $list = New-PASUIList 'CheckRow' @($rows | ForEach-Object {
                $result = 'skipped'
                if ($_.Passed -is [bool] -and $_.Passed) {
                    $result = 'ok'
                } elseif ($_.Passed -is [bool]) {
                    $result = 'problem'
                }
                [pscustomobject]@{ Result = $result; Server = [string]$_.Server; Address = [string]$_.Address; Check = [string]$_.Check; Detail = [string]$_.Detail }
            })
        $card = New-PASUICard -Flat -Content @($list)
        [Windows.Controls.Grid]::SetIsSharedSizeScope($card.Child, $true)
        $content += $card
    }
    Set-PASUIRegion 'PreflightResult' $content
}

# ------------------------------------------------------------------ step 4: review and install

function Add-PASUIReviewPage {
    # Left: the plan, one line per component; right: what the lab is, how long it takes, and Install.
    param($Page)
    $save = New-PASUIButton 'act-save' 'Save the lab file...' 'Btn' -Label 'Save the lab file...'
    $check = $S.Check
    if (-not $check) {
        Set-PASUIHead 'Review and install' 'Nothing has been changed on any server yet.' -Actions @($save)
        Add-PASUIChild $Page @((New-PASUIBox 'bad' 'The plan could not be prepared.' 'Go back and check the entries.'))
        return
    }
    $issues = @($check.Issues)
    if ($issues.Count) {
        Set-PASUIHead 'Review and install' 'The plan has problems. Nothing can be installed until they are solved.' -Actions @($save)
        Add-PASUIChild $Page @((New-PASUIIssueBox $issues 'To solve'))
        return
    }
    $minutes = Get-PASUIEstimateMinutes $S
    Set-PASUIHead 'Review and install' "Below is what will be installed. It takes about $minutes minutes and needs no attention while it runs." -Actions @($save)
    Set-PASUIPageFill

    $grid = New-PASUIGrid @('Auto', 'Auto', 'Auto', 'Auto', '*')
    Add-PASUITableHead $grid @('#', 'What', 'On server', '', 'Installer')
    $number = 0
    foreach ($item in @($S.Plan.Items)) {
        $number++
        $media = ''
        if ([string]$item.Media) {
            $media = [IO.Path]::GetFileName([string]$item.Media)
        }
        $installer = New-PASUIText $media 'Hint'
        $installer.TextWrapping = 'NoWrap'
        $installer.TextTrimming = 'CharacterEllipsis'
        $installer.ToolTip = $media
        Add-PASUITableRow $grid $number @(
            (New-PASUIText ([string]$number) -Brush 'Muted'),
            (New-PASUIText ([string]$script:PASUITypeNames[[string]$item.Type]) -Bold),
            (New-PASUIText ([string]$item.Address)),
            (New-PASUIText ([string]$item.Name) 'Hint'),
            $installer
        ) -Height 36
    }
    $plan = New-PASUIPanel 'Plan' @($grid) -Right @((New-PASUIText "$number steps, in this order" 'Hint')) -Scroll -Flush

    $vault = 'New Vault'
    if ($S.VaultMode -eq 'PrimaryDR') {
        $vault = 'New Vault with DR'
    } elseif ($S.VaultMode -eq 'Existing') {
        $vault = 'Existing Vault'
    }
    $hardened = 'on'
    if (-not (Test-PASUIPlanHardened $S)) {
        $hardened = 'off'
    }
    $domain = 'none'
    if ($S.Domain -eq 'New') {
        $domain = 'new: ' + [string]$S.DomainName
    } elseif ($S.Domain -eq 'Existing') {
        $domain = 'existing: ' + [string]$S.DomainName
    }
    $facts = New-PASUIGrid @('Auto', '*')
    $row = 0
    foreach ($fact in @(
            @('Lab', [string]$S.LabName),
            @('Vault', $vault),
            @('Servers', [string]@(Get-PASUIServerSlots $S).Count),
            @('Hardening', $hardened),
            @('Domain', $domain),
            @('Takes', "about $minutes minutes"))) {
        Add-PASUICell $facts (New-PASUIText $fact[0] 'Hint' -Margin '0,3,16,3') $row 0
        Add-PASUICell $facts (New-PASUIText $fact[1] -Margin '0,3,0,3') $row 1
        $row++
    }
    # The Install button is in view without scrolling, however long the plan is.
    $install = New-PASUIButton 'act-install' 'Install the lab' 'PrimaryBig' -Margin '0,14,0,0'
    $install.HorizontalAlignment = 'Stretch'
    $R['InstallButton'] = $install
    $side = @()
    if (-not $S.Hardening) {
        $side += New-PASUIRegion 'ReviewHardening' @((New-PASUIBox 'info' 'The servers will NOT be hardened.' 'The components are installed and registered; the Vault, PVWA, CPM, PSM and PSMP servers keep their Windows and Linux settings. To apply the vendor hardening as well, switch on "Apply the vendor hardening" (Advanced).'))
    }
    $side += New-PASUIPanel -Content @(
        $facts,
        $install,
        (New-PASUIText 'The installation runs in its own process. You can close this window and open it again later.' 'Hint' -Margin '0,8,0,0')
    )
    # The notes of the plan check (Warnings) are not shown: the window shows only what must be corrected
    # (Issues) and what failed. Test-PASLabConfiguration still returns them for the prompt.
    if ($S.Advanced) {
        $side += New-PASUIPanel 'The same from PowerShell' @(
            (New-PASUIText 'Everything this window does can be done from the prompt. The lab file holds the choices, never a password.' 'Hint'),
            (New-PASUIPre (Get-PASUICommandText $S))
        )
    }
    Add-PASUIChild $Page @((New-PASUIColumns @($plan, (New-PASUIStack $side)) @('*', '340') -Scroll))
}

# ------------------------------------------------------------------ the page of one installation

function Add-PASUIRunPage {
    # Built from parts that are filled again on their own, so a refresh leaves the scroll position and the
    # opened activity log as they are.
    param($Page)
    if (-not $S.Run) {
        Add-PASUIChild $Page @((New-PASUIBox 'bad' 'This installation could not be read.'))
        return
    }
    # The header carries the name, the status and the progress; below it what to do next, then the servers
    # next to the activity log. In a wide window the log is always open and fills the height.
    Set-PASUIPageFill
    $wide = Test-PASUIWide
    if ($S.Advanced -or $wide) {
        $S.LogOpen = $true
    }
    $last = New-PASUIText '' 'Hint'
    $last.VerticalAlignment = 'Center'
    $last.TextTrimming = 'CharacterEllipsis'
    $last.TextWrapping = 'NoWrap'
    $last.MaxWidth = 320
    $R['RunLast'] = $last
    $logTitle = 'Activity'
    $logRight = @($last)
    if (-not $wide) {
        # A narrow window: the log is opened with a button, under the servers.
        $toggle = New-PASUIButton 'act-log' 'Activity log' 'Ghost' -Margin '8,0,0,0'
        $toggle.Height = 26
        $toggle.Padding = '6,0'
        $logRight += $toggle
    }
    $log = New-PASUIPanel $logTitle @((New-PASUIRegion 'RunLog')) -Right $logRight -Scroll -Flush
    $left = New-PASUIStack @(
        (New-PASUIRegion 'RunHealth'),
        (New-PASUIPanel 'Servers' @((New-PASUIRegion 'RunComps')) -Flush),
        (New-PASUIRegion 'RunAdvanced')
    )
    Add-PASUIChild $Page @(
        (New-PASUIRegion 'RunStatus'),
        (New-PASUIColumns @($left, $log) @('*', '*') -Scroll)
    )
    Show-PASUIRunParts
}

function Show-PASUIRunParts {
    # Fills every part of the installation page from $S.Run.
    Show-PASUIRunStatus
    Show-PASUIRunComponents
    Show-PASUIRunLog
    Show-PASUIRunAdvanced
}

function Show-PASUIRunStatus {
    # Name, status, progress bar and what to do next; below it the result of the lab check.
    $run = $S.Run
    $status = [string]$run.Status
    $kind = Get-PASUIStatusKind $status
    $progress = Get-PASUIRunProgress -Snapshot $run -Catalog (Get-PASUIRunCatalog $run $Catalog $HardenedCatalog) -PlanItems $S.RunPlan
    $elapsed = ''
    if ($run.PSObject.Properties['StartedUtc']) {
        $finished = ''
        if ($run.PSObject.Properties['FinishedUtc']) {
            $finished = [string]$run.FinishedUtc
        }
        $elapsed = Format-PASUIDuration ([string]$run.StartedUtc) $finished
    }
    $line = "$($progress.Done) of $($progress.Total) steps"
    if ($elapsed) {
        $line += ", $elapsed"
    }
    $pill = New-PASUIPill (Get-PASUIStatusText $status) $kind
    $pill.Margin = '0,0,14,0'
    $meter = New-PASUIMeter $progress.Percent $kind 8
    $meter.Width = 220
    $meter.VerticalAlignment = 'Center'
    $count = New-PASUIText $line -Brush 'TextSoft' -Margin '12,0,0,0'
    $count.TextWrapping = 'NoWrap'
    $count.VerticalAlignment = 'Center'
    $lead = ''
    if (Test-PASUIRunActive $status) {
        $lead = 'Running on its own: you can close this window and open it again later.'
    }
    Set-PASUIHead ([string]$run.Name) $lead -Extra @($pill, $meter, $count)
    $content = @()

    if (Test-PASUIRunActive $status) {
        # The header says that it runs on its own; nothing to do here.
    } elseif ($status -eq 'Succeeded') {
        $health = New-PASUIButton 'act-health' 'Check the lab' 'Primary' -Margin '0,12,0,0'
        $health.HorizontalAlignment = 'Left'
        $leftOut = @(Get-PASUIRunLeftOut $run)
        if ($leftOut.Count) {
            $why = 'They failed and were left out: they are not installed and not connected to the Vault.'
            if ($leftOut.Count -eq 1) {
                $why = 'It failed and was left out: it is not installed and not connected to the Vault.'
            }
            $content += New-PASUIBox 'warn' ('The lab is installed without ' + ($leftOut -join ', ') + '.') ($why + ' Everything else is finished. Check that every component is connected to the Vault before you use it.') -Content @($health)
        } else {
            $content += New-PASUIBox 'ok' 'The lab is installed.' 'Check that every component is connected to the Vault before you use it.' -Content @($health)
        }
    } elseif ($status -eq 'Abandoned') {
        $content += New-PASUIBox 'warn' 'This installation was stopped.' 'The servers keep what was installed until then.'
    } else {
        $failures = @(Get-PASUIFailures $run)
        $leave = @(Get-PASUILeaveOutCandidates $run $progress)
        $text = [string]$run.Message
        $inner = @()
        foreach ($failure in $failures) {
            $inner += New-PASUIText ('It stopped at "' + (Get-PASUIStageText $failure.Stage) + '" of ' + [string]$failure.Component + '.') -Margin '0,6,0,4'
            $inner += New-PASUIPre ([string]$failure.Message)
        }
        if ($failures.Count) {
            $text = 'Correct the cause on the server, then try again. Steps that are finished are not repeated.'
        }
        if ($leave.Count) {
            $them = 'they are'
            if ($leave.Count -eq 1) {
                $them = 'it is'
            }
            $inner += New-PASUIText ('Or finish the lab without ' + ($leave -join ', ') + ': ' + $them + ' left out, not installed and not connected to the Vault. Add a left-out server later with a new installation.') -Brush 'TextSoft' -Margin '0,10,0,10'
        } elseif (-not $failures.Count) {
            # With a failed step the text of the box says this already.
            $inner += New-PASUIText 'Steps that are finished are not repeated.' -Brush 'TextSoft' -Margin '0,10,0,10'
        }
        # Only results that are unclear (Unknown): continuing checks on the server what happened and does not
        # run the step again, so it is the main button; running the step again may repeat an installer that
        # finished (lab run 5a508807).
        $unclear = ($failures.Count -and -not @($failures | Where-Object { $_.Status -eq 'Failed' }).Count)
        if ($unclear) {
            $text = 'The result is unclear. Continue the installation: it checks on the server what happened and does not run the step again. Try the step again only when you know it did not complete.'
        }
        $retryKind = 'Primary'
        if ($unclear) {
            $retryKind = 'Btn'
        }
        $actions = @()
        if ($unclear) {
            $actions += New-PASUIButton 'act-resume' 'Continue the installation' 'Primary' -Margin '0,0,10,6'
        }
        if ($failures.Count -gt 1) {
            $actions += New-PASUIButton 'act-retry' 'Try the failed steps again' $retryKind -Margin '0,0,10,6'
        } elseif ($failures.Count) {
            $actions += New-PASUIButton 'act-retry' 'Try this step again' $retryKind -Margin '0,0,10,6'
        }
        if ($leave.Count) {
            $actions += New-PASUIButton 'act-leaveout' ('Finish without ' + ($leave -join ', ')) 'Btn' -Margin '0,0,10,6'
        }
        # A step that failed is not repeated on its own: continuing without it would only stop there again.
        # Continuing helps when nothing failed (an interrupted run) or a step's result is unclear (Unknown).
        if (-not $failures.Count) {
            $actions += New-PASUIButton 'act-resume' 'Continue the installation' 'Btn' -Margin '0,0,10,6'
        }
        $actions += New-PASUIButton 'act-diag' 'Save the logs as a ZIP' 'Btn' -Margin '0,0,10,6'
        $row = New-PASUIRow $actions
        if ($failures.Count -and -not $leave.Count) {
            # No line of text between the error and the buttons: the same space as with one.
            $row.Margin = '0,14,0,0'
        }
        $inner += $row
        $content += New-PASUIBox 'bad' 'The installation stopped.' $text -Content $inner
    }
    Set-PASUIRegion 'RunStatus' $content
    # The result of "Check the lab" stands above the servers, next to the activity log.
    if ($S.Health) {
        Set-PASUIRegion 'RunHealth' @((New-PASUIHealthCard))
    } else {
        Set-PASUIRegion 'RunHealth'
    }
    # The installation in the navigation shows its status: drawn again only when the status changes.
    if ($script:PASUINavRunStatus -ne ([string]$run.RunId + $status)) {
        $script:PASUINavRunStatus = [string]$run.RunId + $status
        Show-PASUINav
    }
}

function Show-PASUIRunComponents {
    # One line per component: state, where, progress bar, current step. Several can be installing at once.
    $progress = Get-PASUIRunProgress -Snapshot $S.Run -Catalog (Get-PASUIRunCatalog $S.Run $Catalog $HardenedCatalog) -PlanItems $S.RunPlan
    $active = Test-PASUIRunActive ([string]$S.Run.Status)
    $grid = New-PASUIGrid @('Auto', '2*', '3*', 'Auto')
    $number = 0
    foreach ($row in @($progress.Components)) {
        $now = Get-PASUIStatusText $row.Status
        if ($row.Kind -eq 'run' -and $row.Current) {
            $now = Get-PASUIStageText $row.Current
        } elseif ($row.Kind -eq 'bad' -and $row.Current) {
            $now = 'Stopped at: ' + (Get-PASUIStageText $row.Current)
            if ($active) {
                # The buttons to try again come when the run has ended: the other servers finish first.
                $now += '. The other servers go on; you can try this step again when they are finished.'
            }
        } elseif ($row.Kind -eq 'ok' -and [string]$row.Type -eq 'HTML5GW' -and $active) {
            # The gateway itself needs no Vault. Its entry in the PVWA configuration is made after PVWA and PSM.
            $now = 'Installed. It is entered into PVWA when PVWA and PSM are finished.'
        }
        if ($row.Checking -and $active) {
            $now = 'Checking what is already installed'
        }
        if ($row.GaveUp) {
            $now = 'Not continued: a server it depends on failed'
        }
        if ($row.Status -eq 'LeftOut') {
            $now = 'Left out: not installed'
        }
        $waiting = ($row.Waiting -and $active)
        if ($waiting) {
            $now = [string]$row.Waiting
        }
        $sign = New-Object Windows.Controls.ContentControl
        $sign.Width = 16
        $sign.Height = 16
        $sign.VerticalAlignment = 'Center'
        $sign.Focusable = $false
        if ($waiting) {
            $sign.Content = New-PASUIIcon 0xE823 'WarnFg' 14
        } elseif ($row.Kind -eq 'run' -and $active) {
            $sign.Content = New-PASUISpinner 'AccentFg' 14
        } elseif ($row.Kind -eq 'ok') {
            $sign.Content = New-PASUIIcon 0xE930 'OkFg' 14
        } elseif ($row.Kind -eq 'bad') {
            $sign.Content = New-PASUIIcon 0xE783 'BadFg' 14
        } else {
            $sign.Content = New-PASUIIcon 0xEA3A 'Muted' 14
        }
        $who = New-Object Windows.Controls.StackPanel
        $typeName = [string]$row.Type
        if ($script:PASUITypeNames.ContainsKey([string]$row.Type)) {
            $typeName = [string]$script:PASUITypeNames[[string]$row.Type]
        } elseif ([string]$row.Type -eq 'DomainJoin') {
            $typeName = 'Joining the domain'
        }
        Add-PASUIChild $who @((New-PASUIText $typeName -Bold), (New-PASUIText (([string]$row.Address + ' ' + [string]$row.Id).Trim()) 'Hint'))
        $prog = New-Object Windows.Controls.StackPanel
        $meterKind = $row.Kind
        if ($waiting) {
            $meterKind = 'idle'
        }
        $nowText = New-PASUIText $now 'Hint' -Margin '0,4,0,0'
        Add-PASUIChild $prog @((New-PASUIMeter $row.Percent $meterKind 6), $nowText)
        $count = New-PASUIText "$($row.Done) / $($row.Total)" -Brush 'TextSoft'
        $count.FontFamily = 'Consolas'
        Add-PASUITableRow $grid $number @($sign, $who, $prog, $count) -Height 46
        $number++
    }
    Set-PASUIRegion 'RunComps' @($grid)
}

function Show-PASUIRunLog {
    # The newest 200 events, newest first, when the log is open; next to its title always the newest event.
    $events = @($S.Run.Events)
    $text = ''
    if ($events.Count) {
        $newest = $events[-1]
        $message = [string]$newest.Message
        if ($message.Length -gt 90) {
            $message = $message.Substring(0, 90) + '...'
        }
        $text = "$($events.Count) events, latest " + (Format-PASUITime ([string]$newest.TimestampUtc)) + ': ' + $message
    }
    if ($R.ContainsKey('RunLast')) {
        $R['RunLast'].Text = $text
    }
    if (-not $S.LogOpen) {
        Set-PASUIRegion 'RunLog'
        return
    }
    $shown = @($events | Select-Object -Last 200)
    [array]::Reverse($shown)
    $rows = @($shown | ForEach-Object {
            [pscustomobject]@{
                Kind = (Get-PASUIEventKind $_)
                Time = (Format-PASUITime ([string]$_.TimestampUtc))
                Component = [string]$_.Component
                Step = (Get-PASUIStageText ([string]$_.Stage))
                Message = [string]$_.Message
            }
        })
    $list = New-PASUIList 'LogRow' $rows
    $list.Margin = '0,8,0,2'
    Set-PASUIRegion 'RunLog' @($list)
}

function Show-PASUIRunAdvanced {
    # The PowerShell commands for this installation, and Stop. Only in the advanced view.
    if (-not $S.Advanced) {
        Set-PASUIRegion 'RunAdvanced'
        return
    }
    $id = [string]$S.Run.RunId
    $content = @(
        (New-PASUIText 'Follow, continue or stop this installation from a PowerShell prompt on this computer. It keeps running when the window is closed.' 'Hint' -Margin '0,0,0,6'),
        (New-PASUIPre ("Get-PASRun -RunId $id`nGet-PASRunEvent -RunId $id -Failed`nResume-PASRun -RunId $id`nStop-PASRun -RunId $id`nExport-PASDiagnostics -RunId $id -Path .\logs.zip"))
    )
    if (Test-PASUIRunActive ([string]$S.Run.Status)) {
        $stop = New-PASUIButton 'act-stop' 'Stop the installation' 'Danger' -Margin '0,12,0,0'
        $stop.HorizontalAlignment = 'Left'
        $content += $stop
    }
    Set-PASUIRegion 'RunAdvanced' @((New-PASUICard 'This installation from PowerShell' $content))
}

function New-PASUIHealthCard {
    # The result of "Check the lab": healthy or what is wrong, and one line per component.
    $health = $S.Health
    $content = @()
    if ($health.Healthy) {
        $content += New-PASUIBox 'ok' 'Healthy.' ([string]$health.Message)
    } else {
        $content += New-PASUIBox 'bad' 'Not healthy yet' '' @($health.Issues)
    }
    $rows = @($health.Components)
    if ($rows.Count) {
        $grid = New-PASUIGrid @('Auto', '2*', '2*', '*')
        $column = 0
        foreach ($header in @('', 'Component', 'Server', 'Version')) {
            Add-PASUICell $grid (New-PASUIText $header 'ColHead' -Margin '0,0,14,6') 0 $column
            $column++
        }
        $number = 0
        foreach ($row in $rows) {
            $number++
            $pill = New-PASUIPill 'not connected' 'bad'
            if ($row.LoggedOn) {
                $pill = New-PASUIPill 'connected' 'ok'
            }
            $pill.Margin = '0,4,14,4'
            Add-PASUICell $grid $pill $number 0
            Add-PASUICell $grid (New-PASUIText ([string]$row.User) -Margin '0,4,14,4') $number 1
            Add-PASUICell $grid (New-PASUIText ([string]$row.Address) -Brush 'TextSoft' -Margin '0,4,14,4') $number 2
            Add-PASUICell $grid (New-PASUIText ([string]$row.Version) -Brush 'TextSoft' -Margin '0,4,0,4') $number 3
        }
        $content += $grid
    }
    return New-PASUICard 'Lab check' $content
}
