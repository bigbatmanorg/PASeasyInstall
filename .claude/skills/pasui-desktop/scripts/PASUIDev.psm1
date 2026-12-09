# Development helpers for the PASeasyInstall desktop window (WPF). Windows PowerShell 5.1.
# Nothing here ships: it starts the window from the source checkout, drives it from outside through
# UI Automation (no mouse, no keyboard), takes screenshots of it and stops it again.
#
#   Import-Module .\.claude\skills\pasui-desktop\scripts\PASUIDev.psm1 -Force
#   $w = Start-PASUIDev                       # Mock backend, isolated data folder, returns the process
#   Get-PASUIDevTree $w.Id                    # what is on screen: type, name, enabled
#   Invoke-PASUIDev $w.Id 'Start a new lab'   # press a button / toggle a check box by its accessible name
#   Set-PASUIDevText $w.Id 'Lab name' 'Lab01' # type into a text box (or a password box) by its name
#   Save-PASUIDevShot $w.Id                   # PNG of the window, returns the path
#   Stop-PASUIDev $w.Id
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing

if (-not ('PASUIDev.Native' -as [type])) {
    Add-Type -Namespace PASUIDev -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
[DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
[DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr hwnd, int x, int y, int width, int height, bool repaint);
[StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
'@
}
# Real pixels, not the scaled coordinates Windows gives a DPI-unaware process.
[void][PASUIDev.Native]::SetProcessDPIAware()

$script:Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..')).ProviderPath
$script:Desktop = Join-Path $script:Repo 'PASeasyInstall\Desktop'
# What a person can press, tick or type into.
$script:ActiveTypes = @('Button', 'CheckBox', 'RadioButton', 'Edit', 'ComboBox', 'Hyperlink', 'ListItem')

function Get-PASUIDevFolder {
    # The working folder of these helpers: <repo>\.scratch\ui (gitignored).
    param([string]$Name = '')
    $folder = Join-Path $script:Repo '.scratch\ui'
    if ($Name) {
        $folder = Join-Path $folder $Name
    }
    if (-not (Test-Path -LiteralPath $folder)) {
        $null = New-Item -ItemType Directory -Path $folder -Force
    }
    return $folder
}

function Start-PASUIDev {
    <# Starts the window from the source checkout in its own STA Windows PowerShell process and waits until it
       is on screen. Mock backend by default. Its data folder (runs, logs) is .scratch\ui\data, never the
       user's %LOCALAPPDATA%\PASeasyInstall. Returns the process; stdout/stderr go to .scratch\ui\window.*.log. #>
    param(
        [ValidateSet('Mock', 'Live')][string]$Backend = 'Mock',
        [string]$Config = '',
        # Seconds every simulated stage takes (Mock). 1 is the product default; 0.05 makes a run end in seconds.
        [double]$StageSeconds = 0.2,
        [string]$DataRoot = '',
        [int]$TimeoutSeconds = 60
    )
    if (-not $DataRoot) {
        $DataRoot = Get-PASUIDevFolder 'data'
    }
    # One dev window at a time: the one started before (recorded in window.pid) is stopped first.
    Stop-PASUIDev
    $folder = Get-PASUIDevFolder
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = @('-NoProfile', '-NonInteractive', '-STA', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Join-Path $script:Desktop 'App.ps1') + '"'),
        '-Backend', $Backend, '-StartDirectory', ('"' + $script:Repo + '"'))
    if ($Config) {
        $arguments += @('-Config', ('"' + (Resolve-Path -LiteralPath $Config).ProviderPath + '"'))
    }
    $saved = @{ Root = $env:PAS_EASY_DATA_ROOT; Seconds = $env:PASUI_MOCK_STAGE_SECONDS }
    $env:PAS_EASY_DATA_ROOT = $DataRoot
    $env:PASUI_MOCK_STAGE_SECONDS = [string]$StageSeconds
    try {
        $process = Start-Process -FilePath $exe -ArgumentList $arguments -PassThru -WindowStyle Hidden `
            -RedirectStandardOutput (Join-Path $folder 'window.out.log') -RedirectStandardError (Join-Path $folder 'window.err.log')
        $null = $process.Handle
    } finally {
        $env:PAS_EASY_DATA_ROOT = $saved.Root
        $env:PASUI_MOCK_STAGE_SECONDS = $saved.Seconds
    }
    Set-Content -LiteralPath (Join-Path $folder 'window.pid') -Value $process.Id
    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([datetime]::UtcNow -lt $deadline) {
        if ($process.HasExited) {
            $reason = Get-Content -LiteralPath (Join-Path $folder 'window.err.log') -Raw -ErrorAction SilentlyContinue
            throw "The window ended at start (exit code $($process.ExitCode)): $reason"
        }
        $root = Get-PASUIDevRoot $process.Id -Quiet
        if ($root -and @(Find-PASUIDevElements $root 'Button').Count) {
            return $process
        }
        Start-Sleep -Milliseconds 250
    }
    throw "The window of process $($process.Id) did not appear within $TimeoutSeconds seconds; see $folder\window.err.log"
}

function Stop-PASUIDev {
    # Stops a window process started by Start-PASUIDev (by its recorded id; nothing else is touched).
    param([int]$ProcessId = 0)
    $pidFile = Join-Path (Get-PASUIDevFolder) 'window.pid'
    if (-not $ProcessId -and (Test-Path -LiteralPath $pidFile)) {
        $ProcessId = [int](Get-Content -LiteralPath $pidFile)
    }
    if (-not $ProcessId) {
        return
    }
    $process = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if ($process -and $process.Path -like '*WindowsPowerShell*powershell.exe') {
        Stop-Process -Id $ProcessId -Force
        $null = $process.WaitForExit(10000)
    }
    Remove-Item -LiteralPath $pidFile -ErrorAction SilentlyContinue
}

function Get-PASUIDevRoot {
    # The UI Automation element of the window of this process.
    param([int]$ProcessId, [switch]$Quiet)
    $condition = New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::ProcessIdProperty, $ProcessId)
    $root = [Windows.Automation.AutomationElement]::RootElement.FindFirst([Windows.Automation.TreeScope]::Children, $condition)
    if (-not $root -and -not $Quiet) {
        throw "Process $ProcessId has no window on screen"
    }
    return $root
}

function Find-PASUIDevElements {
    param($Root, [string]$Type = '', [string]$Name = '')
    $conditions = @()
    if ($Type) {
        $conditions += New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::ControlTypeProperty, ([Windows.Automation.ControlType]::$Type))
    }
    if ($Name) {
        $conditions += New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::NameProperty, $Name)
    }
    $condition = [Windows.Automation.Condition]::TrueCondition
    if ($conditions.Count -eq 1) {
        $condition = $conditions[0]
    } elseif ($conditions.Count -gt 1) {
        $condition = New-Object Windows.Automation.AndCondition($conditions)
    }
    return @($Root.FindAll([Windows.Automation.TreeScope]::Descendants, $condition))
}

function Get-PASUIDevTree {
    <# What the window shows now, as UI Automation sees it: type, name, enabled, and the value of text boxes.
       -All lists the plain texts too; by default only what can be pressed, ticked or typed into. #>
    param([int]$ProcessId, [switch]$All)
    $root = Get-PASUIDevRoot $ProcessId
    foreach ($element in Find-PASUIDevElements $root) {
        $current = $element.Current
        $type = $current.ControlType.ProgrammaticName -replace '^ControlType\.', ''
        if (-not $All -and $script:ActiveTypes -notcontains $type) {
            continue
        }
        $value = ''
        $pattern = $null
        if ($type -eq 'Edit' -and -not $current.IsPassword -and $element.TryGetCurrentPattern([Windows.Automation.ValuePattern]::Pattern, [ref]$pattern)) {
            $value = $pattern.Current.Value
        }
        $state = ''
        if ($element.TryGetCurrentPattern([Windows.Automation.TogglePattern]::Pattern, [ref]$pattern)) {
            $state = [string]$pattern.Current.ToggleState
        }
        [pscustomobject]@{
            Type = $type
            Name = $current.Name
            Enabled = $current.IsEnabled
            Offscreen = $current.IsOffscreen
            Value = $value
            Toggle = $state
        }
    }
}

function Get-PASUIDevElement {
    # Exactly one element by accessible name (and type); a clear error when there is none or more than one.
    param([int]$ProcessId, [string]$Name, [string]$Type = '', [int]$TimeoutSeconds = 10)
    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        $found = @(Find-PASUIDevElements (Get-PASUIDevRoot $ProcessId) $Type $Name)
        if (-not $Type -and $found.Count -gt 1) {
            # The text inside a button carries the button's name too: keep what can be acted on.
            $found = @($found | Where-Object { $script:ActiveTypes -contains ($_.Current.ControlType.ProgrammaticName -replace '^ControlType\.', '') })
        }
        if ($found.Count -eq 1) {
            return $found[0]
        }
        if ($found.Count -gt 1) {
            throw "'$Name' matches $($found.Count) elements; pass -Type (Button, CheckBox, Edit, ...)"
        }
        Start-Sleep -Milliseconds 200
    } while ([datetime]::UtcNow -lt $deadline)
    throw "No element named '$Name' on screen within $TimeoutSeconds seconds; list them with Get-PASUIDevTree"
}

function Invoke-PASUIDev {
    # Presses a button, or toggles a check box, by its accessible name. It must be enabled.
    param([int]$ProcessId, [string]$Name, [string]$Type = '')
    $element = Get-PASUIDevElement $ProcessId $Name $Type
    if (-not $element.Current.IsEnabled) {
        throw "'$Name' is disabled"
    }
    $pattern = $null
    if ($element.TryGetCurrentPattern([Windows.Automation.InvokePattern]::Pattern, [ref]$pattern)) {
        $pattern.Invoke()
        return
    }
    if ($element.TryGetCurrentPattern([Windows.Automation.TogglePattern]::Pattern, [ref]$pattern)) {
        $pattern.Toggle()
        return
    }
    if ($element.TryGetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern, [ref]$pattern)) {
        $pattern.Select()
        return
    }
    throw "'$Name' can be neither pressed nor toggled"
}

function Set-PASUIDevText {
    # Types into a text box or password box by its accessible name (as a person typing: the change events fire).
    param([int]$ProcessId, [string]$Name, [string]$Value)
    $element = Get-PASUIDevElement $ProcessId $Name 'Edit'
    $pattern = $null
    if (-not $element.TryGetCurrentPattern([Windows.Automation.ValuePattern]::Pattern, [ref]$pattern)) {
        throw "'$Name' takes no text"
    }
    $pattern.SetValue($Value)
}

function Wait-PASUIDevText {
    # Waits until an element with a name matching -Pattern (regex) is on screen. Returns its name.
    param([int]$ProcessId, [string]$Pattern, [int]$TimeoutSeconds = 30)
    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        foreach ($element in Find-PASUIDevElements (Get-PASUIDevRoot $ProcessId)) {
            $name = $element.Current.Name
            if ($name -and $name -match $Pattern) {
                return $name
            }
        }
        Start-Sleep -Milliseconds 300
    } while ([datetime]::UtcNow -lt $deadline)
    throw "Nothing matching /$Pattern/ appeared within $TimeoutSeconds seconds"
}

function Set-PASUIDevSize {
    <# Resizes the window to check a layout at another size. Width and height are in the units of Window.xaml
       (900 x 660 by default, at least 520 x 380); they are scaled to the display's DPI here. #>
    param([int]$ProcessId, [int]$Width, [int]$Height)
    $handle = (Get-Process -Id $ProcessId).MainWindowHandle
    $scale = [PASUIDev.Native]::GetDpiForWindow($handle) / 96.0
    $rect = New-Object PASUIDev.Native+RECT
    [void][PASUIDev.Native]::GetWindowRect($handle, [ref]$rect)
    [void][PASUIDev.Native]::MoveWindow($handle, $rect.Left, $rect.Top, [int]($Width * $scale), [int]($Height * $scale), $true)
}

function Save-PASUIDevShot {
    <# Saves the window as a PNG (PrintWindow: works while the window is covered by others) and returns the
       path. Default: .scratch\ui\shots\<name or time>.png. #>
    param([int]$ProcessId, [string]$Name = '', [string]$Path = '')
    if (-not $Path) {
        if (-not $Name) {
            $Name = Get-Date -Format 'HHmmss-fff'
        }
        $Path = Join-Path (Get-PASUIDevFolder 'shots') ($Name + '.png')
    }
    $process = Get-Process -Id $ProcessId
    $process.Refresh()
    $handle = $process.MainWindowHandle
    if ($handle -eq [IntPtr]::Zero) {
        throw "Process $ProcessId has no main window"
    }
    $rect = New-Object PASUIDev.Native+RECT
    [void][PASUIDev.Native]::GetWindowRect($handle, [ref]$rect)
    $bitmap = New-Object Drawing.Bitmap(($rect.Right - $rect.Left), ($rect.Bottom - $rect.Top))
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    try {
        $hdc = $graphics.GetHdc()
        # 2 = PW_RENDERFULLCONTENT: needed for the hardware-rendered content of a WPF window.
        $ok = [PASUIDev.Native]::PrintWindow($handle, $hdc, 2)
        $graphics.ReleaseHdc($hdc)
        if (-not $ok) {
            throw "PrintWindow failed for process $ProcessId"
        }
        $bitmap.Save($Path, [Drawing.Imaging.ImageFormat]::Png)
    } finally {
        $graphics.Dispose()
        $bitmap.Dispose()
    }
    return $Path
}

function New-PASUIDevMedia {
    <# Synthetic installer media for the Mock backend (the same file names the real media has, with a few bytes
       inside): enough for the media step to find PVWA, CPM, PSM and PSMP, and a VaultKeys folder with four synthetic key files. No real Vault installer is
       needed when the walk adds components to an existing Vault. Returns the folder. #>
    param([string]$Path = '')
    if (-not $Path) {
        $Path = Get-PASUIDevFolder 'media'
    }
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $zips = [ordered]@{
        'CorePAS/Vault/Server-Rls-v15.0.zip' = @('setup.exe')
        'CorePAS/Vault/PACLI-Rls-v15.0.zip' = @('pacli.exe')
        'CorePAS/Vault/Disaster Recovery-Rls-v15.0.zip' = @('setup.exe')
        'CorePAS/Password Vault Web Access/Password Vault Web Access-Rls-v15.0.zip' = @('x')
        'Privileged Access Manager Self-Hosted_15.0.zip' = @(
            'CorePAS/Central Policy Manager/Central Policy Manager-Rls-v15.0.zip',
            'CorePAS/Privileged Session Manager/Privileged Session Manager-Rls-v15.0.zip',
            'CorePAS/Privileged Session Manager for SSH/PrivilegedSessionManagerSSHProxy-Ubuntu24-Intel64-Rls-v15.0.zip')
    }
    foreach ($relative in $zips.Keys) {
        $file = Join-Path $Path $relative
        if (Test-Path -LiteralPath $file) {
            continue
        }
        $null = New-Item -ItemType Directory -Path ([IO.Path]::GetDirectoryName($file)) -Force
        $stream = [IO.File]::Open($file, [IO.FileMode]::Create)
        $zip = New-Object IO.Compression.ZipArchive($stream, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($entry in $zips[$relative]) {
                $writer = New-Object IO.StreamWriter($zip.CreateEntry($entry).Open())
                $writer.Write('synthetic ' + $entry)
                $writer.Dispose()
            }
        } finally {
            $zip.Dispose()
            $stream.Dispose()
        }
    }
    foreach ($plain in @('license.xml', 'VC_redist.x86.exe')) {
        $file = Join-Path $Path $plain
        if (-not (Test-Path -LiteralPath $file)) {
            [IO.File]::WriteAllText($file, 'synthetic')
        }
    }
    # Synthetic Vault keys for the "Folder with your Vault keys" box (scenario key keysFolder).
    $keys = Join-Path $Path 'VaultKeys'
    $null = New-Item -ItemType Directory -Path $keys -Force
    foreach ($name in @('server.key', 'recpub.key', 'rndbase.dat', 'recprv.key')) {
        $file = Join-Path $keys $name
        if (-not (Test-Path -LiteralPath $file)) {
            [IO.File]::WriteAllText($file, 'synthetic')
        }
    }
    return $Path
}

function Invoke-PASUIDevSelfTest {
    <# Runs the window's own scripted walk (App.ps1 -SelfTest, see Desktop\SelfTest.ps1) and returns its result:
       the PASS/FAIL lines, the failure count and the folder with one PNG per screen.
       -Scenario: a hashtable or a JSON file. 'media' and 'snapshots' are filled in when left out.
       Mock backend, synthetic media, an isolated data folder, fast simulated stages. #>
    param(
        $Scenario = @{},
        [string]$Name = 'walk',
        [ValidateSet('Mock', 'Live')][string]$Backend = 'Mock',
        [double]$StageSeconds = 0.05,
        [int]$TimeoutSeconds = 300
    )
    $folder = Get-PASUIDevFolder $Name
    if ($Scenario -is [string]) {
        $Scenario = Get-Content -LiteralPath $Scenario -Raw -Encoding UTF8 | ConvertFrom-Json
        $table = @{}
        foreach ($property in $Scenario.PSObject.Properties) {
            $table[$property.Name] = $property.Value
        }
        $Scenario = $table
    }
    if (-not $Scenario.ContainsKey('media')) {
        $Scenario.media = New-PASUIDevMedia
        if (-not $Scenario.ContainsKey('keysFolder')) {
            $Scenario.keysFolder = Join-Path $Scenario.media 'VaultKeys'
        }
    }
    if (-not $Scenario.ContainsKey('snapshots')) {
        $Scenario.snapshots = Join-Path $folder 'screens'
    }
    if (-not $Scenario.ContainsKey('labName')) {
        $Scenario.labName = 'DevWalk'
    }
    if (Test-Path -LiteralPath $Scenario.snapshots) {
        Remove-Item -LiteralPath $Scenario.snapshots -Recurse -Force
    }
    $scenarioFile = Join-Path $folder 'scenario.json'
    $Scenario | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $scenarioFile -Encoding UTF8
    $out = Join-Path $folder 'selftest.out.log'
    $err = Join-Path $folder 'selftest.err.log'
    $arguments = @('-NoProfile', '-NonInteractive', '-STA', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Join-Path $script:Desktop 'App.ps1') + '"'),
        '-Backend', $Backend, '-StartDirectory', ('"' + $folder + '"'), '-SelfTest', ('"' + $scenarioFile + '"'))
    $saved = @{ Root = $env:PAS_EASY_DATA_ROOT; Seconds = $env:PASUI_MOCK_STAGE_SECONDS }
    $env:PAS_EASY_DATA_ROOT = Join-Path $folder 'data'
    $env:PASUI_MOCK_STAGE_SECONDS = [string]$StageSeconds
    try {
        $process = Start-Process powershell.exe -ArgumentList $arguments -PassThru -WindowStyle Hidden -RedirectStandardOutput $out -RedirectStandardError $err
        # Without an open handle, Start-Process -PassThru reports no exit code.
        $null = $process.Handle
    } finally {
        $env:PAS_EASY_DATA_ROOT = $saved.Root
        $env:PASUI_MOCK_STAGE_SECONDS = $saved.Seconds
    }
    if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
        Stop-Process -Id $process.Id -Force
        throw "The walk did not finish within $TimeoutSeconds seconds; see $out"
    }
    $lines = @(Get-Content -LiteralPath $out -ErrorAction SilentlyContinue)
    $errors = Get-Content -LiteralPath $err -Raw -ErrorAction SilentlyContinue
    $summary = @($lines | Where-Object { $_ -match '^SELFTEST failures=' })
    [pscustomobject]@{
        Passed = ($process.ExitCode -eq 0 -and $summary.Count -eq 1 -and $summary[0] -eq 'SELFTEST failures=0')
        ExitCode = $process.ExitCode
        Failures = @($lines | Where-Object { $_ -match '^FAIL' })
        Lines = $lines
        Errors = $errors
        Screens = @(Get-ChildItem -LiteralPath $Scenario.snapshots -Filter *.png -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object FullName)
        Folder = $folder
    }
}

Export-ModuleMember -Function Start-PASUIDev, Stop-PASUIDev, Get-PASUIDevTree, Invoke-PASUIDev, Set-PASUIDevText, Wait-PASUIDevText,
    Set-PASUIDevSize, Save-PASUIDevShot, New-PASUIDevMedia, Invoke-PASUIDevSelfTest, Get-PASUIDevFolder
