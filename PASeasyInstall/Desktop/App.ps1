# PASeasyInstall desktop window (WPF, part of Windows; no other module is needed).
#
# How it is built:
#   Window.xaml    the shell of the window and every style
#   Model.ps1      what the user chose and what follows from it (plain data, testable)
#   Controls.ps1   one function per kind of control, and the helper that runs work away from the window's thread
#   Views.ps1      the screens, built from those controls
#   App.ps1        this file: the window, the events and the calls to the installer
# The window talks to the installer ONLY through the public commands listed in Backend/Backend.Contract.ps1,
# and every such call that can take time runs away from the window's thread (Start-PASUITask), so the window
# never stops reacting. It is started by Start-PASeasyInstall and is part of the PASeasyInstall module.
[CmdletBinding()]
param(
    [string]$Config = '',
    [ValidateSet('Live', 'Mock')][string]$Backend = 'Live',
    [string]$StartDirectory = '',
    # A scenario file (JSON). The window then walks through its own screens as described there, checks
    # what it shows and quits. For automated tests; see SelfTest.ps1.
    [string]$SelfTest = ''
)
$ErrorActionPreference = 'Stop'
if (-not $StartDirectory) {
    $StartDirectory = (Get-Location).ProviderPath
}

# WPF needs a single-threaded apartment. Windows PowerShell 5.1 starts that way; anything else starts again.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $relaunch = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', $PSCommandPath, '-Backend', $Backend, '-StartDirectory', $StartDirectory)
    if ($Config) {
        $relaunch += @('-Config', $Config)
    }
    if ($SelfTest) {
        $relaunch += @('-SelfTest', $SelfTest)
    }
    & $exe @relaunch
    exit $LASTEXITCODE
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, UIAutomationProvider, UIAutomationTypes

. (Join-Path $PSScriptRoot 'Backend/Backend.Contract.ps1')
. (Join-Path $PSScriptRoot 'Model.ps1')
$null = Import-PASUIBackend -Kind $Backend

function Get-PASUILocalAddress {
    # Best guess at this computer's LAN address: an interface that is up and has a default gateway.
    try {
        $nics = @([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object {
                $_.OperationalStatus -eq 'Up' -and $_.NetworkInterfaceType -ne 'Loopback' })
        $withGateway = @($nics | Where-Object { @($_.GetIPProperties().GatewayAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' }).Count })
        foreach ($nic in @($withGateway) + @($nics)) {
            foreach ($unicast in $nic.GetIPProperties().UnicastAddresses) {
                if ($unicast.Address.AddressFamily -eq 'InterNetwork' -and -not [Net.IPAddress]::IsLoopback($unicast.Address)) {
                    return $unicast.Address.ToString()
                }
            }
        }
    } catch {
        return ''
    }
    return ''
}

$S = New-PASUIState -Backend $Backend -StartDirectory $StartDirectory
# The steps of every component type, by name: the run page counts only these, so that the number of steps
# of a component is known from the start and does not change while it is installed.
$Catalog = @{}
$HardenedCatalog = @{}
foreach ($type in @('Vault', 'DR', 'PVWA', 'CPM', 'PSM', 'PSMP', 'HTML5GW', 'PTA', 'AD', 'DomainJoin')) {
    $Catalog[$type] = @(Get-PASStageCatalog -Component $type | Sort-Object -Property Order | ForEach-Object { [string]$_.Stage })
    $HardenedCatalog[$type] = @(Get-PASStageCatalog -Component $type -Hardening | Sort-Object -Property Order | ForEach-Object { [string]$_.Stage })
}

# ------------------------------------------------------------------ window

$window = [Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Window.xaml')))
$ui = @{}
foreach ($name in @('Shell', 'Main', 'Nav', 'NavToggle', 'NavHome', 'BrandIcon', 'BrandText', 'NavItems', 'NavActions',
        'SimBadge', 'SimText', 'Content', 'TopBar', 'PageTitle', 'HeadExtra', 'HeadActions', 'StatusBar',
        'Notice', 'NoticeIcon', 'NoticeText', 'Bar', 'BtnBack', 'BackText', 'BtnNext', 'NextBusy', 'NextText', 'NextArrow', 'BarText', 'Page', 'PageHost',
        'Overlay', 'DialogTitle', 'DialogText', 'DialogFields', 'DialogHint', 'DialogNo', 'DialogYes')) {
    $ui[$name] = $window.FindName($name)
}
# The parts of the current page that are filled again on their own (Views.ps1).
$R = @{}
# The password boxes by id (srv-<server>-pass, sec-<Vault password>). They outlive a page: what was typed
# stays in the box, as a SecureString, and is read from there when it is needed. Nothing else holds it.
$PasswordBoxes = @{}
# The password boxes of the accounts dialog, in the order of $S.DialogRequirements.
$DialogBoxes = New-Object System.Collections.ArrayList

$iconPath = Join-Path $PSScriptRoot 'PASeasyInstall.ico'
if (Test-Path -LiteralPath $iconPath) {
    $window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create([Uri]$iconPath)
    $ui.BrandIcon.Source = $window.Icon
}
if ($Backend -eq 'Mock') {
    $ui.SimBadge.Visibility = 'Visible'
}
# The dialog buttons answer Enter and Esc only while the dialog is shown.
$ui.DialogYes.IsDefault = $false
$ui.DialogNo.IsCancel = $false

# Two things Windows is asked directly, because WPF has no setting for them. Both are cosmetic or a safety
# net, so a failure is ignored.
#   - A dark title bar to match the window (Windows 10 20H1 / Server 2022 and later; older ones keep theirs).
#   - Start-PASeasyInstall starts this process with a hidden console. Should Windows apply "hidden" to the
#     first window of the process as well, the window is shown once more, which Windows then does.
$native = @'
[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd, int command);
'@
$window.Add_SourceInitialized({
        try {
            if (-not ('PASeasyInstall.NativeWindow' -as [type])) {
                Add-Type -Namespace PASeasyInstall -Name NativeWindow -MemberDefinition $native
            }
            $handle = (New-Object Windows.Interop.WindowInteropHelper($window)).Handle
            $on = 1
            if ([PASeasyInstall.NativeWindow]::DwmSetWindowAttribute($handle, 20, [ref]$on, 4) -ne 0) {
                [void][PASeasyInstall.NativeWindow]::DwmSetWindowAttribute($handle, 19, [ref]$on, 4)
            }
        } catch {
            $null = $_
        }
    })
$window.Add_Loaded({
        $null = $window.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::ContextIdle, [Action]{
                try {
                    $handle = (New-Object Windows.Interop.WindowInteropHelper($window)).Handle
                    if (-not [PASeasyInstall.NativeWindow]::IsWindowVisible($handle)) {
                        [void][PASeasyInstall.NativeWindow]::ShowWindow($handle, 5)
                    }
                } catch {
                    $null = $_
                }
            })
    })

. (Join-Path $PSScriptRoot 'Controls.ps1')
. (Join-Path $PSScriptRoot 'Views.ps1')

# ------------------------------------------------------------------ drawing

function Set-PASUINotice {
    # The one message line under the top bar. Kind: info, ok, error, busy. Empty text removes it.
    param([string]$Kind = 'info', [string]$Text = '')
    if ($Text) {
        $S.Notice = @{ Kind = $Kind; Text = $Text }
    } else {
        $S.Notice = $null
    }
    Show-PASUINotice
}

function Show-PASUIScreen {
    # Draws one screen completely: the navigation, the page header, the page and the status bar.
    param([string]$Screen)
    $changed = ([string]$S.Screen -ne $Screen)
    if ($changed -and ($Screen -eq 'servers' -or [string]$S.Screen -eq 'servers')) {
        # Leaving the last step or coming back to it: the lab or the media may change or have changed, so the
        # servers are checked again before anything is installed.
        Clear-PASUIServerCheck
    }
    $S.Screen = $Screen
    $R.Clear()
    $ui.PageHost.Children.Clear()
    $ui.HeadActions.Children.Clear()
    $ui.HeadExtra.Content = $null
    $script:PASUIPageFill = $false
    $script:PASUILastWide = Test-PASUIWide
    switch ($Screen) {
        'home' { Add-PASUIHomePage $ui.PageHost }
        'lab' { Add-PASUILabPage $ui.PageHost }
        'media' { Add-PASUIMediaPage $ui.PageHost }
        'servers' { Add-PASUIServersPage $ui.PageHost }
        'run' { Add-PASUIRunPage $ui.PageHost }
    }
    # A page that fills the window gives its last part the height that is left, and that part scrolls on its
    # own; any other page (or a narrow window) scrolls as a whole.
    $fill = ($script:PASUIPageFill -and $script:PASUILastWide)
    foreach ($part in $ui.PageHost.Children) {
        [Windows.Controls.DockPanel]::SetDock($part, 'Top')
    }
    $ui.PageHost.LastChildFill = $fill
    if ($fill) {
        $ui.Page.VerticalScrollBarVisibility = 'Disabled'
    } else {
        $ui.Page.VerticalScrollBarVisibility = 'Auto'
    }
    Show-PASUINav
    Show-PASUIBar
    if ($changed) {
        $ui.Page.ScrollToHome()
    }
}

function Invoke-PASUISafe {
    # Runs an action; an error becomes the red message line instead of ending the window.
    param([scriptblock]$Action)
    try {
        & $Action
    } catch {
        Set-PASUINotice 'error' ([string]$_.Exception.Message)
    }
}

function Show-PASUIIssues {
    # Shows what is missing on the current step. Returns $true when nothing is.
    param([string]$Screen)
    if ($Screen -eq 'servers') {
        $issues = @(Get-PASUIFormIssues)
        Set-PASUIRegion 'ServersIssues' @((New-PASUIIssueBox $issues))
        $script:PASUIFormIssuesShown = [bool]$issues.Count
        if ($issues.Count) {
            Set-PASUIRegion 'PreflightResult'
            $ui.Page.ScrollToHome()
        }
        return (-not $issues.Count)
    }
    $issues = @(Get-PASUIInputIssues $S $Screen)
    if ($Screen -eq 'media') {
        if ($issues.Count) {
            Set-PASUINotice 'error' ($issues -join ' ')
        }
        return (-not $issues.Count)
    }
    Set-PASUIRegion 'LabIssues' @((New-PASUIIssueBox $issues))
    if ($issues.Count) {
        $ui.Page.ScrollToEnd()
    }
    return (-not $issues.Count)
}

# ------------------------------------------------------------------ passwords: SecureString only

function Get-PASUITypedSecret {
    # A protected copy of what was typed into a password box, or $null when it is empty.
    param([string]$Id)
    if (-not $PasswordBoxes.ContainsKey($Id) -or -not $PasswordBoxes[$Id].SecurePassword.Length) {
        return $null
    }
    $copy = $PasswordBoxes[$Id].SecurePassword.Copy()
    $copy.MakeReadOnly()
    return $copy
}

function Test-PASUISecureText {
    # Does a SecureString match a pattern? The text is unprotected only inside this function, as a BSTR
    # that is zeroed at once. Used for the character rule of the Vault passwords.
    param([Security.SecureString]$Secure, [string]$Pattern)
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try {
        return ([Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) -match $Pattern)
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
    }
}

$script:PASUIFormIssuesShown = $false

function Clear-PASUIServerCheck {
    # The result of the server check does not stand any more, because the lab or the media can have changed.
    # A check that is still running is for the lab as it was: its result is thrown away when it arrives.
    if ($S.Checking) {
        $S['CheckStale'] = $true
    }
    $S.Preflight = $null
}

function Reset-PASUIServerCheck {
    # An entry of the Servers step changed: the result of the server check does not stand for it any more.
    # The summary leaves the page and the button of the header checks the servers again, so that nothing is
    # installed with entries that were not checked. Nothing of the form is drawn again: the caret stays put.
    if (-not $S.Preflight -or $S.Checking) {
        return
    }
    $S.Preflight = $null
    if ($S.Screen -eq 'servers') {
        Show-PASUIPreflight
        Show-PASUIBar
        Show-PASUINav
    }
}

function Update-PASUIFormIssues {
    # An entry of the Servers step changed (every text and password box of it reports here). The servers are
    # checked again before an installation (Reset-PASUIServerCheck). While the list of what is missing is
    # shown, an entry that is filled in leaves it at once: the list never names something that was already
    # corrected. It is not shown before the button is pressed.
    Reset-PASUIServerCheck
    if (-not $script:PASUIFormIssuesShown -or $S.Screen -ne 'servers') {
        return
    }
    if (-not $R.ContainsKey('ServersIssues') -or -not $R['ServersIssues'].Children.Count) {
        $script:PASUIFormIssuesShown = $false
        return
    }
    $issues = @(Get-PASUIFormIssues)
    Set-PASUIRegion 'ServersIssues' @((New-PASUIIssueBox $issues))
    $script:PASUIFormIssuesShown = [bool]$issues.Count
}

function Get-PASUIFormIssues {
    # What is missing on the Servers step: the list of the model, and the character rule of the Vault
    # passwords, which the model cannot check because it never sees them.
    $issues = @(Get-PASUIInputIssues $S 'servers')
    foreach ($field in Get-PASUIVaultSecrets $S) {
        $secure = Get-PASUITypedSecret ('sec-' + [string]$field.Key)
        if ($secure -and -not (Test-PASUISecureText $secure '^[\x21\x23-\x7E]+$')) {
            $issues += "The $($field.Label) may hold letters, digits and the usual signs, but no space and no double quote."
        }
    }
    return @($issues)
}

function Clear-PASUIPasswords {
    # Forgets every password that was typed into the Servers form.
    foreach ($box in @($PasswordBoxes.Values)) {
        $box.Clear()
    }
    foreach ($key in @($S.Slots.Keys)) {
        $S.Slots[$key].Remove('Password')
    }
    foreach ($kind in @($S.Shared.Keys)) {
        $S.Shared[$kind].Password = ''
    }
    $S.Secrets = @{}
}

function Get-PASUISlotSecret {
    # The password typed for a line of the Servers form: its own, or the one given for all servers of its kind.
    param($Slot)
    $password = Get-PASUITypedSecret ('srv-' + [string]$Slot.Key + '-pass')
    if (-not $password -and (Get-PASUISharedAccount $S $Slot)) {
        $password = Get-PASUITypedSecret ('all-' + ([string]$Slot.Os).ToLowerInvariant() + '-pass')
    }
    return $password
}

function Get-PASUIFormAccounts {
    # The accounts and Vault passwords typed on the Servers step, as Install-PASLab and Test-PASPreflight want them:
    # @{ Credentials = @{ key = PSCredential }; Secrets = @{ key = SecureString } }. Needs the plan ($S.Requirements).
    $credentials = @{}
    $secrets = @{}
    $slots = @(Get-PASUIServerSlots $S)
    $domainSlot = Get-PASUIDomainSlot $S
    foreach ($requirement in @($S.Requirements)) {
        $key = [string]$requirement.Key
        # The domain line of the form answers three things: the password the servers join with, the domain
        # account that installs PSM on a domain member, and (new domain) the restore mode password.
        if ($domainSlot -and $key -in @('DomainJoinPassword', 'ADSafeMode', 'PSMDomainInstaller')) {
            $domainPassword = Get-PASUISlotSecret $domainSlot
            if (-not $domainPassword) {
                throw "Enter the password for: $($domainSlot.Roles)"
            }
            if ($key -eq 'PSMDomainInstaller') {
                $credentials[$key] = New-Object pscredential ([string]$requirement.User, $domainPassword)
            } else {
                $secrets[$key] = $domainPassword
            }
            continue
        }
        if ([string]$requirement.Kind -eq 'Secret') {
            $secret = Get-PASUITypedSecret ('sec-' + $key)
            if (-not $secret) {
                throw "Enter: $($requirement.Label)"
            }
            $secrets[$key] = $secret
            continue
        }
        # A server account: the form line with the address of that server.
        $address = [string]$S.Configuration.hosts[[string]$requirement.HostId].address
        $slot = @($slots | Where-Object { (Get-PASUISlotValue $S $_ 'Address') -eq $address }) | Select-Object -First 1
        $password = $null
        if ($slot) {
            $password = Get-PASUISlotSecret $slot
        }
        if (-not $password) {
            throw "Enter the password for: $($requirement.Label)"
        }
        $credentials[$key] = New-Object pscredential ((Get-PASUISlotValue $S $slot 'User'), $password)
    }
    return @{ Credentials = $credentials; Secrets = $secrets }
}

# ------------------------------------------------------------------ dialogs

function Show-PASUIDialog {
    param([string]$Title, [string]$Text, [string]$Yes)
    $ui.DialogTitle.Text = $Title
    $ui.DialogText.Text = $Text
    $ui.DialogYes.Content = $Yes
    $ui.Main.IsEnabled = $false
    $ui.DialogYes.IsDefault = $true
    $ui.DialogNo.IsCancel = $true
    $ui.Overlay.Visibility = 'Visible'
    if ($DialogBoxes.Count) {
        [void]$DialogBoxes[0].Focus()
    } else {
        [void]$ui.DialogYes.Focus()
    }
}

function Close-PASUIDialog {
    $ui.Overlay.Visibility = 'Collapsed'
    $ui.DialogYes.IsDefault = $false
    $ui.DialogNo.IsCancel = $false
    foreach ($box in @($DialogBoxes)) {
        $box.Clear()
    }
    $DialogBoxes.Clear()
    $ui.DialogFields.Children.Clear()
    $ui.DialogHint.Visibility = 'Collapsed'
    $ui.Main.IsEnabled = $true
}

function Show-PASUIConfirm {
    # Asks a yes/no question. $Action runs when the user confirms.
    param([string]$Title, [string]$Text, [string]$Yes, [scriptblock]$Action)
    $S.Pending = $Action
    $S.DialogRequirements = @()
    Show-PASUIDialog $Title $Text $Yes
}

function Request-PASUIAccounts {
    # Runs $Action with the accounts and Vault passwords of the installation on screen:
    # @{ Credentials = @{ key = PSCredential }; Secrets = @{ key = SecureString } }.
    # They are still in memory when the installation was started from this window. Otherwise a dialog
    # asks for them: one password per entry of $Requirements (Kind, Key, User, Label).
    param([string]$Title, [string]$Text, [object[]]$Requirements, [scriptblock]$Action)
    if ($S.Kept -and [string]$S.Kept.RunId -eq [string]$S.RunId) {
        & $Action $S.Kept
        return
    }
    if (-not @($Requirements).Count) {
        throw "This window does not know the accounts of this installation any more. Continue it from PowerShell: Resume-PASRun -RunId $($S.RunId)"
    }
    $S.Pending = $Action
    $S.DialogRequirements = @($Requirements)
    $DialogBoxes.Clear()
    $ui.DialogFields.Children.Clear()
    foreach ($requirement in @($Requirements)) {
        $box = New-Object Windows.Controls.PasswordBox
        [Windows.Automation.AutomationProperties]::SetName($box, [string]$requirement.Label)
        [void]$DialogBoxes.Add($box)
        [void]$ui.DialogFields.Children.Add((New-PASUIField ([string]$requirement.Label) $box -Margin '0,0,0,8'))
    }
    $ui.DialogHint.Visibility = 'Visible'
    Show-PASUIDialog $Title $Text 'Continue'
}

function Submit-PASUIDialog {
    # The dialog was confirmed: close it and run what was waiting, for the accounts dialog with what was typed.
    $action = $S.Pending
    $requirements = @($S.DialogRequirements)
    $S.Pending = $null
    $S.DialogRequirements = @()
    if (-not $requirements.Count) {
        Close-PASUIDialog
        if ($action) {
            & $action
        }
        return
    }
    $credentials = @{}
    $secrets = @{}
    $missing = $false
    for ($index = 0; $index -lt $requirements.Count; $index++) {
        $requirement = $requirements[$index]
        if (-not $DialogBoxes[$index].SecurePassword.Length) {
            $missing = $true
            continue
        }
        $secure = $DialogBoxes[$index].SecurePassword.Copy()
        $secure.MakeReadOnly()
        if ([string]$requirement.Kind -eq 'Secret') {
            $secrets[[string]$requirement.Key] = $secure
        } else {
            $credentials[[string]$requirement.Key] = New-Object pscredential ([string]$requirement.User, $secure)
        }
    }
    Close-PASUIDialog
    if ($missing) {
        throw 'Every password is needed. Nothing was done.'
    }
    if ($action) {
        & $action @{ RunId = [string]$S.RunId; Credentials = $credentials; Secrets = $secrets }
    }
}

function Get-PASUIRunRequirements {
    # What an installation opened from the list needs to continue: read from the configuration stored with it.
    # -Only limits the list to these keys.
    param([string[]]$Only = @())
    $requirements = @()
    try {
        $requirements = @(Get-PASCredentialRequirement -Path (Join-Path ([string]$S.Run.RunDirectory) 'config.json'))
    } catch {
        $requirements = @()
    }
    if ($Only.Count) {
        $requirements = @($requirements | Where-Object { [string]$_.Key -in $Only })
    }
    return @($requirements)
}

# The folder dialog. WPF on .NET Framework has only file dialogs, and the WinForms FolderBrowserDialog is the old
# tree. Windows' own file dialog (IFileOpenDialog) also picks folders (FOS_PICKFOLDERS), so files and folders are
# chosen in the same dialog. Pick returns the folder, or null when cancelled.
$script:PASUIFolderPickerSource = @'
using System;
using System.Runtime.InteropServices;
namespace PASeasyInstall {
    [ComImport, Guid("d57c7288-d4ad-4768-be02-9d969532d960"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint count, IntPtr filterSpec);
        void SetFileTypeIndex(uint index);
        void GetFileTypeIndex(out uint index);
        void Advise(IntPtr events, out uint cookie);
        void Unadvise(uint cookie);
        void SetOptions(uint options);
        void GetOptions(out uint options);
        void SetDefaultFolder(IShellItem item);
        void SetFolder(IShellItem item);
        void GetFolder(out IShellItem item);
        void GetCurrentSelection(out IShellItem item);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string name);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string name);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string title);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string text);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string label);
        void GetResult(out IShellItem item);
        void AddPlace(IShellItem item, int place);
        void SetDefaultExtension([MarshalAs(UnmanagedType.LPWStr)] string extension);
        void Close(int result);
        void SetClientGuid(ref Guid guid);
        void ClearClientData();
        void SetFilter(IntPtr filter);
        void GetResults(out IntPtr items);
        void GetSelectedItems(out IntPtr items);
    }
    [ComImport, Guid("43826d1e-e718-42ee-bc55-a1e261c37bfe"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem {
        void BindToHandler(IntPtr context, ref Guid handler, ref Guid iid, out IntPtr result);
        void GetParent(out IShellItem parent);
        void GetDisplayName(uint kind, [MarshalAs(UnmanagedType.LPWStr)] out string name);
        void GetAttributes(uint mask, out uint attributes);
        void Compare(IShellItem other, uint hint, out int order);
    }
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")]
    internal class FileOpenDialogClass {
    }
    public static class FolderPicker {
        const uint PickFolders = 0x20;
        const uint ForceFileSystem = 0x40;
        const uint PathMustExist = 0x800;
        const uint FileSystemPath = 0x80058000;
        const int Cancelled = unchecked((int)0x800704C7);
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        static extern void SHCreateItemFromParsingName(string path, IntPtr context, ref Guid iid, out IShellItem item);
        public static string Pick(IntPtr owner, string title, string startFolder) {
            IFileOpenDialog dialog = (IFileOpenDialog)new FileOpenDialogClass();
            try {
                uint options;
                dialog.GetOptions(out options);
                dialog.SetOptions(options | PickFolders | ForceFileSystem | PathMustExist);
                if (!string.IsNullOrEmpty(title)) {
                    dialog.SetTitle(title);
                }
                if (!string.IsNullOrEmpty(startFolder) && System.IO.Directory.Exists(startFolder)) {
                    try {
                        Guid iid = typeof(IShellItem).GUID;
                        IShellItem folder;
                        SHCreateItemFromParsingName(startFolder, IntPtr.Zero, ref iid, out folder);
                        dialog.SetFolder(folder);
                    } catch (COMException) {
                    }
                }
                int result = dialog.Show(owner);
                if (result == Cancelled) {
                    return null;
                }
                if (result != 0) {
                    Marshal.ThrowExceptionForHR(result);
                }
                IShellItem chosen;
                dialog.GetResult(out chosen);
                string path;
                chosen.GetDisplayName(FileSystemPath, out path);
                return path;
            } finally {
                Marshal.ReleaseComObject(dialog);
            }
        }
    }
}
'@

function Select-PASUIFolder {
    # Asks for a folder in Windows' own file dialog. Returns the folder, or '' when cancelled. Only when that dialog
    # cannot be shown at all, the WinForms folder dialog is used instead.
    param([string]$Title)
    $start = ''
    if ($S.StartDirectory -and (Test-Path -LiteralPath $S.StartDirectory -PathType Container)) {
        $start = [string]$S.StartDirectory
    }
    try {
        if (-not ('PASeasyInstall.FolderPicker' -as [type])) {
            Add-Type -TypeDefinition $script:PASUIFolderPickerSource -Language CSharp
        }
        $owner = (New-Object Windows.Interop.WindowInteropHelper($window)).Handle
        $chosen = [PASeasyInstall.FolderPicker]::Pick($owner, $Title, $start)
        if (-not $chosen) {
            return ''
        }
        return [string]$chosen
    } catch {
        $null = $_
    }
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = $Title
    $dialog.ShowNewFolderButton = $false
    if ($start) {
        $dialog.SelectedPath = $start
    }
    if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) {
        return ''
    }
    return [string]$dialog.SelectedPath
}

function Select-PASUIFile {
    # Asks for a file to open or to save, for several files (Kind OpenMany) or for a folder (Kind Folder).
    # Returns the path (OpenMany: the paths), or '' when cancelled.
    param([ValidateSet('Open', 'OpenMany', 'Save', 'Folder')][string]$Kind, [string]$Title, [string]$Filter = '', [string]$FileName = '')
    if ($Kind -eq 'Folder') {
        return (Select-PASUIFolder -Title $Title)
    }
    if ($Kind -in @('Open', 'OpenMany')) {
        $dialog = New-Object Microsoft.Win32.OpenFileDialog
        $dialog.Multiselect = ($Kind -eq 'OpenMany')
    } else {
        $dialog = New-Object Microsoft.Win32.SaveFileDialog
        $dialog.FileName = $FileName
    }
    $dialog.Title = $Title
    $dialog.Filter = $Filter
    if ($S.StartDirectory -and (Test-Path -LiteralPath $S.StartDirectory -PathType Container)) {
        $dialog.InitialDirectory = [string]$S.StartDirectory
    }
    if (-not $dialog.ShowDialog($window)) {
        return ''
    }
    if ($Kind -eq 'OpenMany') {
        return @($dialog.FileNames | ForEach-Object { [string]$_ })
    }
    return [string]$dialog.FileName
}

# ------------------------------------------------------------------ installer calls

function Get-PASUIPlanArguments {
    # The entries of the window as the parameters of New-PASLabConfiguration.
    $arguments = @{
        Environment = ([string]$S.LabName).Trim()
        VaultMode = [string]$S.VaultMode
        Instances = @(Get-PASUIInstances $S)
        Username = 'Administrator'
        LinuxUsername = 'root'
        Media = $S.MediaSelection
        KeysFolder = ''
        InstallerName = ([string]$S.InstallerName).Trim()
        InstallerCompany = ([string]$S.InstallerCompany).Trim()
    }
    $domainSlot = Get-PASUIDomainSlot $S
    if ($domainSlot) {
        $arguments.DomainMode = [string]$S.Domain
        $arguments.DomainName = ([string]$S.DomainName).Trim()
        $arguments.DomainControllerAddress = Get-PASUISlotValue $S $domainSlot 'Address'
        $arguments.DomainUsername = Get-PASUISlotValue $S $domainSlot 'User'
    }
    foreach ($slot in Get-PASUIServerSlots $S) {
        if ($slot.Key -eq 'vault') {
            $arguments.PrimaryAddress = Get-PASUISlotValue $S $slot 'Address'
            $arguments.PrimaryUsername = Get-PASUISlotValue $S $slot 'User'
        }
        if ($slot.Key -eq 'dr') {
            $arguments.DRAddress = Get-PASUISlotValue $S $slot 'Address'
            $arguments.DRUsername = Get-PASUISlotValue $S $slot 'User'
        }
    }
    if ($S.VaultMode -eq 'Existing') {
        $arguments.ExistingVaultAddress = ([string]$S.ExistingVault).Trim()
    }
    if ($S.AcceptEula) {
        $arguments.AcceptEula = $true
    }
    if ($S.VaultMode -ne 'Existing') {
        $arguments.KeysFolder = ([string]$S.KeysFolder).Trim().Trim('"')
    }
    if ($S.Hardening) { $arguments.Hardening = $true }
    return $arguments
}

function Start-PASUIPlan {
    # Has the installer build the configuration from the entries, validate it and lay out the plan, in the
    # background. Fills $S.Configuration, $S.Check, $S.Plan and $S.Requirements, then runs $Then. Contacts no server.
    # One plan at a time: a request while one is being laid out (for example "Save the lab file" and then Next)
    # waits for it and then gets a plan of its own, from the entries as they are then. Two at once would both
    # unpack the media into the same cache and hand their results to each other's $Then.
    param([scriptblock]$Then)
    if ($null -eq $S.PlanQueue) {
        $S.PlanQueue = New-Object System.Collections.ArrayList
    }
    [void]$S.PlanQueue.Add($Then)
    if ($S.PlanBusy) {
        return
    }
    Start-PASUIPlanTask
}

function Start-PASUIPlanTask {
    # Lays out one plan for every $Then that is waiting (Start-PASUIPlan).
    $S.PlanBusy = $true
    $S.AfterPlan = @($S.PlanQueue)
    $S.PlanQueue.Clear()
    $S.Configuration = $null
    $S.Plan = $null
    $S.Requirements = @()
    Start-PASUITask -ArgumentList @(, (Get-PASUIPlanArguments)) -ScriptBlock {
        param([hashtable]$Arguments)
        $configuration = New-PASLabConfiguration @Arguments
        $check = Test-PASLabConfiguration -Configuration $configuration -CheckMedia
        $plan = $null
        $requirements = @()
        if ($check.Valid) {
            $plan = Get-PASLabPlan -Configuration $configuration
            $requirements = @(Get-PASCredentialRequirement -Configuration $configuration)
        }
        @{ Configuration = $configuration; Valid = [bool]$check.Valid; Issues = @($check.Issues); Warnings = @($check.Warnings); Plan = $plan; Requirements = $requirements }
    } -OnCompleted {
        param($result)
        $answer = @($result)[-1]
        $S.Check = @{ Valid = [bool]$answer.Valid; Issues = @($answer.Issues); Warnings = @($answer.Warnings) }
        $S.Configuration = $answer.Configuration
        $S.Plan = $answer.Plan
        $S.Requirements = @($answer.Requirements)
        Complete-PASUIPlanTask
    } -OnFailed {
        param($failure)
        $S.Check = @{ Valid = $false; Issues = @([string]$failure.Message); Warnings = @() }
        Complete-PASUIPlanTask
    }
}

function Complete-PASUIPlanTask {
    # The plan is there: runs what waited for it, then lays out the next plan if more was asked for meanwhile.
    $thens = @($S.AfterPlan)
    $S.AfterPlan = @()
    $S.PlanBusy = $false
    try {
        foreach ($then in $thens) {
            if ($then) {
                & $then
            }
        }
    } finally {
        if (-not $S.PlanBusy -and $S.PlanQueue -and $S.PlanQueue.Count) {
            Start-PASUIPlanTask
        }
    }
}

function Save-PASUILabFile {
    # Writes the lab of the window as a lab file (no password is in it). When the server check passed, the
    # configuration exists already; otherwise it is built from what is in the form now. No server is contacted.
    param([string]$Path)
    $S.SavePath = $Path
    $saveIt = {
        if (-not $S.Configuration) {
            $why = @($S.Check.Issues | Where-Object { $_ }) -join ' '
            Set-PASUINotice 'error' ('The lab file was not saved: fill in the servers first. ' + $why)
            return
        }
        Start-PASUITask -ArgumentList @($S.Configuration, [string]$S.SavePath) -ScriptBlock {
            param($Configuration, [string]$Path)
            Export-PASLabConfiguration -Configuration $Configuration -Path $Path -Force
        } -OnCompleted {
            param($result)
            Set-PASUINotice 'ok' ('Saved: ' + [string](@($result)[-1]) + '. It holds no password.')
        }
    }
    # While the servers are checked the form is locked and the check uses $S.Configuration: save that one and
    # lay out no new plan, which would take the configuration away from the running check.
    if ($S.Configuration -and ((Test-PASUIReadyToInstall $S) -or ($S.Checking -and -not $S.PlanBusy))) {
        & $saveIt
    } else {
        Start-PASUIPlan $saveIt
    }
}

function Invoke-PASUIMediaScan {
    # Looks for installers in every folder and file that was added, in the background. $Then runs afterwards.
    # The page says at once that it is looking; the window stays usable meanwhile.
    param([scriptblock]$Then = $null)
    $paths = @(Get-PASUIMediaPaths $S)
    if (-not $paths.Count) {
        throw 'Add a folder or a file first: type its path, or choose it.'
    }
    if ($S.Scanning) {
        # A scan is under way: look again when it is done, with what was added meanwhile.
        $S.ScanAgain = $true
        if ($Then) {
            $S.AfterScan = $Then
        }
        return
    }
    $S.Scanning = $true
    $S.ScanAgain = $false
    $S.AfterScan = $Then
    Set-PASUINotice 'busy' 'Looking for installers...'
    if ($S.Screen -eq 'media') {
        Show-PASUIMediaSources
        Show-PASUIMediaResult
    }
    Start-PASUITask -ArgumentList @(, $paths) -ScriptBlock {
        param([string[]]$Paths)
        $items = @(Get-PASMediaInventory -Path $Paths)
        $selection = @{}
        if ($items.Count) {
            $selection = Get-PASMediaSelection -Inventory $items
        }
        @{ Items = $items; Selection = $selection }
    } -OnCompleted {
        param($result)
        $answer = @($result)[-1]
        $S.Scanning = $false
        $S.MediaItems = @($answer.Items)
        $S.MediaAuto = $answer.Selection
        $S.MediaSelection = Merge-PASUIMediaSelection $S $answer.Selection
        $S.MediaScanned = $true
        # What the installers are read from changed: a server check from before does not stand for it.
        Clear-PASUIServerCheck
        Set-PASUINotice
        $then = $S.AfterScan
        $S.AfterScan = $null
        if ($S.ScanAgain -and @(Get-PASUIMediaPaths $S).Count) {
            $S.MediaScanned = $false
            Invoke-PASUIMediaScan -Then $then
            return
        }
        if ($S.Screen -eq 'media') {
            Show-PASUIMediaSources
            Show-PASUIMediaResult
        }
        if ($then) {
            & $then
        }
    } -OnFailed {
        param($failure)
        $S.Scanning = $false
        $S.AfterScan = $null
        Set-PASUINotice 'error' ('The media could not be read: ' + [string]$failure.Message)
        if ($S.Screen -eq 'media') {
            Show-PASUIMediaSources
            Show-PASUIMediaResult
        }
    }
}

function Add-PASUIMedia {
    # Adds folders or files to the media sources and looks through everything again.
    param([string[]]$Paths)
    $added = Add-PASUIMediaSource -State $S -Paths $Paths
    if (-not $added) {
        if (@($Paths | Where-Object { ([string]$_).Trim() }).Count) {
            Set-PASUINotice 'info' 'That folder or file is in the list already.'
        }
        return
    }
    if ($S.Screen -eq 'media') {
        Show-PASUIMediaSources
    }
    Invoke-PASUIMediaScan
}

function Use-PASUIMediaOverride {
    # Uses the file typed or chosen for the row being changed. What lies at the path is read in the background
    # (a folder can be large); a file the inventory does not know by name is used as the user chose it.
    $kind = [string]$S.MediaEditing
    $path = ([string]$S.MediaOverridePath).Trim().Trim('"')
    if (-not $kind) {
        return
    }
    if (-not $path) {
        Set-PASUINotice 'info' 'Type or paste the path of the file to use first, or choose it.'
        return
    }
    if ($S.MediaPending) {
        Set-PASUINotice 'info' 'The file chosen before is still being read. Try again in a moment.'
        return
    }
    if (-not (Test-Path -LiteralPath $path)) {
        Set-PASUINotice 'error' "Not found: $path"
        return
    }
    Set-PASUINotice 'busy' 'Reading the file you chose...'
    # The task's callbacks see the window's state only: what they work on is kept there.
    $S.MediaPending = @{ Kind = $kind; Path = $path }
    Start-PASUITask -ArgumentList @($path) -ScriptBlock {
        param([string]$Path)
        @{ Items = @(Get-PASMediaInventory -Path @($Path)) }
    } -OnCompleted {
        param($result)
        $answer = @($result)[-1]
        $items = @($answer.Items)
        $kind = [string]$S.MediaPending.Kind
        $path = [string]$S.MediaPending.Path
        $S.MediaPending = $null
        if ((Test-Path -LiteralPath $path -PathType Container) -and -not @($items | Where-Object { [string]$_.Component -eq $kind }).Count) {
            Set-PASUINotice 'error' ('No ' + [string]$script:PASUIMediaNames[$kind] + ' was recognised in ' + $path + '. Choose the file itself.')
            return
        }
        $item = New-PASUIManualMediaItem -Kind $kind -Path $path -Items $items
        Set-PASUIManualMedia -State $S -Kind $kind -Item $item
        Set-PASUINotice 'info' ([string]$script:PASUIMediaNames[$kind] + ': ' + [string]$item.Name + ' is used now. It stays when the media is looked through again.')
        if ($S.Screen -eq 'media') {
            Show-PASUIMediaResult
        }
    } -OnFailed {
        param($failure)
        $S.MediaPending = $null
        Set-PASUINotice 'error' ('The file could not be read: ' + [string]$failure.Message)
    }
}

function Add-PASUITypedMedia {
    # Takes the path that is typed into the field over into the list. Returns $true when there was one.
    $typed = ([string]$S.MediaPath).Trim().Trim('"')
    if (-not $typed) {
        return $false
    }
    $S.MediaPath = ''
    if ($R.ContainsKey('MediaPathBox')) {
        $R['MediaPathBox'].Text = ''
    }
    Add-PASUIMedia @($typed)
    return $true
}

function Start-PASUIServerCheck {
    # "Check the servers" on the Servers step. The window says at once that it is checking and stays usable:
    # everything runs in the background. First the plan is laid out from the entries. Part 1, within seconds:
    # does every server answer at all? Part 2: sign in to each one and check that it is ready. Only when
    # everything passed, the page shows what will be installed and its button becomes Install.
    $S.Preflight = $null
    $S['CheckStale'] = $false
    Show-PASUIServerCheckPhase 'plan'
    Start-PASUIPlan {
        if ($S['CheckStale']) {
            Show-PASUIServerCheckPhase ''
            return
        }
        if (-not $S.Check.Valid) {
            Show-PASUIServerCheckPhase ''
            Set-PASUIRegion 'ServersIssues' @((New-PASUIIssueBox @($S.Check.Issues) 'The plan has problems'))
            $script:PASUIFormIssuesShown = $false
            return
        }
        try {
            $S.CheckAccounts = Get-PASUIFormAccounts
        } catch {
            Show-PASUIServerCheckPhase ''
            throw
        }
        Start-PASUIServerCheckPart 'reach'
    }
}

function Start-PASUIServerCheckPart {
    # Runs one part of the server check in the background: 'reach' or 'signin'.
    param([string]$Phase)
    Show-PASUIServerCheckPhase $Phase
    $credentials = $null
    if ($Phase -eq 'signin') {
        $credentials = $S.CheckAccounts.Credentials
    }
    # The check only reads. A check that never answers must not leave the form locked for good: looking
    # whether the servers answer gets 5 minutes, signing in to each of them 15.
    $limit = 300
    if ($Phase -eq 'signin') {
        $limit = 900
    }
    Start-PASUITask -TimeoutSeconds $limit -ArgumentList @($S.Configuration, $credentials) -ScriptBlock {
        param($Configuration, [hashtable]$CredentialMap)
        if ($CredentialMap) {
            Test-PASPreflight -Configuration $Configuration -CredentialMap $CredentialMap
        } else {
            Test-PASPreflight -Configuration $Configuration -ConnectivityOnly
        }
    } -OnCompleted {
        param($result)
        # One part is done. After part 1 without a problem, part 2 follows; otherwise the result is shown.
        $rows = @($result)
        if ($S['CheckStale']) {
            # The user left the step while the servers were checked: this result is for the lab as it was.
            $S.CheckAccounts = $null
            $S.Preflight = $null
            Show-PASUIServerCheckPhase ''
            return
        }
        $problems = @($rows | Where-Object { $_.Passed -is [bool] -and -not $_.Passed }).Count
        if ([string]$S.CheckPhase -eq 'reach' -and -not $problems) {
            Start-PASUIServerCheckPart 'signin'
            return
        }
        $S.CheckAccounts = $null
        $S.Preflight = $rows
        Show-PASUIServerCheckPhase ''
        if ($S.Screen -eq 'servers') {
            # The result (the problems, or what will be installed) is at the top of the page.
            $ui.Page.ScrollToHome()
        }
    } -OnFailed {
        param($failure)
        $S.CheckAccounts = $null
        Show-PASUIServerCheckPhase ''
        Set-PASUINotice 'error' ('The servers could not be checked: ' + [string]$failure.Message)
    }
}

function Show-PASUIServerCheckPhase {
    # Shows which part of the server check is running: 'plan', 'reach', 'signin', or '' when none is.
    param([string]$Phase)
    $S.Checking = [bool]$Phase
    $S.CheckPhase = $Phase
    # Also in the line at the top, which is in view wherever the page is scrolled to.
    switch ($Phase) {
        'plan' { Set-PASUINotice 'busy' 'Checking the servers...' }
        'reach' { Set-PASUINotice 'busy' 'Checking the servers: looking whether they answer...' }
        'signin' { Set-PASUINotice 'busy' 'Checking the servers: signing in to each one...' }
        default { Set-PASUINotice }
    }
    if ($S.Screen -eq 'servers') {
        Show-PASUIPreflight
        Show-PASUIBar
        Show-PASUINav
        if ($Phase -eq 'plan') {
            $ui.Page.ScrollToHome()
        }
    }
}

function Start-PASUIInstall {
    # Starts the installation in the background, so that the window stays usable for the half minute the
    # installer needs to check the plan and start its own process.
    if ($S.Starting) {
        return
    }
    $accounts = Get-PASUIFormAccounts
    $S.Starting = $accounts
    Set-PASUINotice 'busy' 'Starting the installation...'
    # The button of the header is locked while the installation starts (Show-PASUIBar).
    Show-PASUIBar
    Start-PASUITask -ArgumentList @($S.Configuration, $accounts.Credentials, $accounts.Secrets) -ScriptBlock {
        param($Configuration, [hashtable]$CredentialMap, [hashtable]$SecretMap)
        Install-PASLab -Configuration $Configuration -CredentialMap $CredentialMap -SecretMap $SecretMap -Confirm:$false
    } -OnCompleted {
        param($result)
        $runId = [string](@($result)[-1])
        $accounts = $S.Starting
        $S.Starting = $null
        if ($runId -notmatch '^[0-9a-fA-F]{32}$') {
            Show-PASUIBar
            throw "The installation was not started: the installer returned no run id ($runId)."
        }
        # The installer process has the passwords now. The window keeps them only as protected objects, for
        # "Try again" and "Check the lab", until it is closed. What was typed is forgotten.
        $S.Kept = @{ RunId = $runId; Credentials = $accounts.Credentials; Secrets = $accounts.Secrets }
        Clear-PASUIPasswords
        $S.Preflight = $null
        $S.RunPlan = @{}
        foreach ($item in @($S.Plan.Items)) {
            $S.RunPlan[[string]$item.Id] = @{ Address = [string]$item.Address; Name = [string]$item.Name }
        }
        Set-PASUINotice
        Open-PASUIRun $runId
    } -OnFailed {
        param($failure)
        $S.Starting = $null
        Show-PASUIBar
        Set-PASUINotice 'error' ('The installation was not started: ' + [string]$failure.Message)
    }
}

function Open-PASUIRun {
    # Shows the page of one installation and keeps it up to date while it runs.
    param([string]$RunId)
    if ($S.RunId -ne $RunId) {
        $S.Health = $null
        $S.LogOpen = $false
    }
    $S.RunId = $RunId
    $S.Opening = $true
    # An installation that was not started in this window: where its servers are is read from the
    # configuration stored with it (for the addresses in the list of servers and for "Open PVWA").
    $needPlan = -not ($S.RunPlan -is [System.Collections.IDictionary] -and $S.RunPlan.Count)
    Start-PASUITask -TimeoutSeconds 60 -ArgumentList @($RunId, $needPlan) -ScriptBlock {
        param([string]$RunId, [bool]$NeedPlan)
        $run = Get-PASRun -RunId $RunId -Tail 1000
        $items = @()
        $planError = ''
        if ($NeedPlan -and $run -and [string]$run.RunDirectory) {
            try {
                $configuration = Import-PASLabConfiguration -Path (Join-Path ([string]$run.RunDirectory) 'config.json')
                $items = @((Get-PASLabPlan -Configuration $configuration).Items)
            } catch {
                $planError = [string]$_.Exception.Message
            }
        }
        @{ Run = $run; Items = $items; PlanError = $planError }
    } -OnCompleted {
        param($result)
        $S.Opening = $false
        $answer = @($result)[-1]
        $S.Run = $answer.Run
        if (@($answer.Items).Count) {
            $S.RunPlan = @{}
            foreach ($item in @($answer.Items)) {
                $S.RunPlan[[string]$item.Id] = @{ Address = [string]$item.Address; Name = [string]$item.Name }
            }
        }
        $planError = [string]$answer.PlanError
        # An installation started in this window is not in the list read by the start page: count it now.
        $known = @($S.Runs | Where-Object { $_ -and [string]$_.RunId -eq [string]$S.Run.RunId })
        if ($S.Run -and -not $known.Count) {
            $S.Runs = @($S.Run) + @($S.Runs | Where-Object { $_ })
        }
        $S.RunSignature = Get-PASUIRunSignature
        if ($S.Notice -and [string]$S.Notice.Kind -eq 'busy') {
            Set-PASUINotice
        }
        if ($planError) {
            Set-PASUINotice 'warn' ('The addresses of the servers of this installation could not be read: ' + $planError)
        }
        Show-PASUIScreen 'run'
    } -OnFailed {
        param($failure)
        $S.Opening = $false
        Set-PASUINotice 'error' ('This installation could not be read: ' + [string]$failure.Message)
    }
}

function Get-PASUIRunSignature {
    # Changes whenever the run page has something new to show.
    $events = @($S.Run.Events)
    $last = ''
    if ($events.Count) {
        $last = [string]$events[-1].TimestampUtc + [string]$events[-1].Event
    }
    return ([string]$S.Run.Status + '|' + $events.Count + '|' + $last)
}

function Update-PASUIRun {
    # Reads the installation again, in the background, and fills the parts of its page that show it.
    if ($S.Screen -ne 'run' -or -not $S.RunId -or $S.Polling) {
        return
    }
    $S.Polling = $true
    # Reading the files of a run takes a moment. One read that hangs is given up, so that the next one starts.
    Start-PASUITask -TimeoutSeconds 60 -ArgumentList @([string]$S.RunId) -ScriptBlock {
        param([string]$RunId)
        Get-PASRun -RunId $RunId -Tail 1000
    } -OnCompleted {
        param($result)
        $S.Polling = $false
        $snapshot = @($result)[-1]
        if ($S.Screen -ne 'run' -or [string]$snapshot.RunId -ne [string]$S.RunId) {
            return
        }
        $S.Run = $snapshot
        $signature = Get-PASUIRunSignature
        if ($signature -eq $S.RunSignature) {
            return
        }
        $S.RunSignature = $signature
        if ($S.ResumeUntil -and (Test-PASUIRunActive ([string]$S.Run.Status))) {
            # The installer process has the installation again.
            $S.ResumeUntil = $null
            Set-PASUINotice
        }
        Show-PASUIRunParts
    } -OnFailed {
        param($failure)
        $S.Polling = $false
    }
}

function Test-PASUIRunWatched {
    # Is there an installation on screen that can still change? After "continue" it still reads as stopped
    # for a few seconds, until the installer process has taken it over again: keep looking for a while.
    if ($S.Screen -ne 'run' -or -not $S.Run) {
        return $false
    }
    if (Test-PASUIRunActive ([string]$S.Run.Status)) {
        return $true
    }
    return [bool]($S.ResumeUntil -and [datetime]::UtcNow -lt $S.ResumeUntil)
}

function Resume-PASUIRun {
    # Continues a stopped installation, in the background; -RetryStep repeats the step that failed.
    # -LeaveOut finishes it without the components named.
    param([hashtable]$Accounts, [string[]]$RetryStep = @(), [string[]]$LeaveOut = @())
    $arguments = @{ RunId = [string]$S.RunId; CredentialMap = $Accounts.Credentials; SecretMap = $Accounts.Secrets }
    if (@($RetryStep | Where-Object { $_ }).Count) {
        $arguments.RetryStep = @($RetryStep | Where-Object { $_ })
    }
    if (@($LeaveOut | Where-Object { $_ }).Count) {
        $arguments.LeaveOut = @($LeaveOut | Where-Object { $_ })
    }
    Set-PASUINotice 'busy' 'Continuing the installation...'
    Start-PASUITask -ArgumentList @(, $arguments) -ScriptBlock {
        param([hashtable]$Arguments)
        $null = Resume-PASRun @Arguments -Confirm:$false
    } -OnCompleted {
        $S.ResumeUntil = [datetime]::UtcNow.AddSeconds(90)
        $S.Health = $null
        Set-PASUINotice 'info' 'The installation continues on the servers that are not finished; finished servers are left alone. This page updates by itself.'
        $S.RunSignature = ''
        Update-PASUIRun
    } -OnFailed {
        param($failure)
        Set-PASUINotice 'error' ('The installation was not continued: ' + [string]$failure.Message)
    }
}

function Invoke-PASUIHealth {
    # "Check the lab": asks the Vault through PVWA which components are connected, in the background.
    param([hashtable]$Accounts)
    if (-not $Accounts.Secrets.ContainsKey('VaultAdmin')) {
        throw 'The lab check needs the password of the Vault user Administrator.'
    }
    $arguments = @{ VaultCredential = (New-Object pscredential ('Administrator', $Accounts.Secrets['VaultAdmin'])) }
    if ($S.Configuration) {
        $arguments.Configuration = $S.Configuration
    } else {
        $arguments.Path = Join-Path ([string]$S.Run.RunDirectory) 'config.json'
    }
    if ($Accounts.Credentials.ContainsKey('dr01')) {
        $arguments.DRCredential = $Accounts.Credentials['dr01']
    }
    Set-PASUINotice 'busy' 'Checking the lab...'
    Start-PASUITask -ArgumentList @(, $arguments) -ScriptBlock {
        param([hashtable]$Arguments)
        Test-PASHealth @Arguments
    } -OnCompleted {
        param($result)
        $S.Health = @($result)[-1]
        Set-PASUINotice
        if ($S.Screen -eq 'run') {
            Show-PASUIRunStatus
        }
    } -OnFailed {
        param($failure)
        if ([string]$failure.Message -match 'configuration has no PVWA') {
            Set-PASUINotice 'error' 'This installation has no PVWA of its own, and the lab check asks the Vault through PVWA. Check the lab from the installation that has the PVWA.'
            return
        }
        Set-PASUINotice 'error' ('The lab could not be checked: ' + [string]$failure.Message)
    }
}

function Open-PASUILabFile {
    # Fills the choices from a saved lab file, read in the background. Media and passwords are not in it.
    param([string]$Path)
    Set-PASUINotice 'busy' 'Opening the lab file...'
    Start-PASUITask -ArgumentList @($Path) -ScriptBlock {
        param([string]$Path)
        $configuration = Import-PASLabConfiguration -Path $Path
        @{ Configuration = $configuration; Plan = (Get-PASLabPlan -Configuration $configuration) }
    } -OnCompleted {
        param($result)
        $answer = @($result)[-1]
        Set-PASUILabFromFile $answer.Configuration $answer.Plan
        Set-PASUINotice 'info' 'Lab file opened. Choose the media folder again; passwords are never stored in a lab file.'
        Show-PASUIScreen 'media'
    } -OnFailed {
        param($failure)
        Set-PASUINotice 'error' ('The lab file could not be opened: ' + [string]$failure.Message)
    }
}

function Set-PASUILabFromFile {
    # The choices of a saved lab, from its configuration and plan.
    param($Configuration, $Plan)
    $S.LabName = [string]$Configuration['name']
    $S.Preset = 'custom'
    $S.Slots = @{}
    $types = @($Plan.Items | ForEach-Object { [string]$_.Type })
    $S.VaultMode = 'Existing'
    if ($types -contains 'Vault') {
        $S.VaultMode = 'Primary'
    }
    if ($types -contains 'DRVault') {
        $S.VaultMode = 'PrimaryDR'
    }
    foreach ($type in $script:PASUIComponentTypes) {
        $S.Counts[$type] = @($types | Where-Object { $_ -eq $type }).Count
    }
    # An older lab file may name more PTA servers than the one a lab can have: only the first is kept.
    if ([int]$S.Counts['PTA'] -gt 1) {
        $S.Counts['PTA'] = 1
    }
    # A CPM that shares its address with a PVWA was installed on the PVWA server.
    $pvwaAddresses = @($Plan.Items | Where-Object { [string]$_.Type -eq 'PVWA' } | ForEach-Object { [string]$_.Address })
    $cpmAddresses = @($Plan.Items | Where-Object { [string]$_.Type -eq 'CPM' } | ForEach-Object { [string]$_.Address })
    $S.Colocate = [bool]@($cpmAddresses | Where-Object { $pvwaAddresses -contains $_ }).Count -or -not $cpmAddresses.Count
    # The same for an HTML5 Gateway and the PSM for SSH servers.
    $psmpAddresses = @($Plan.Items | Where-Object { [string]$_.Type -eq 'PSMP' } | ForEach-Object { [string]$_.Address })
    $gatewayAddresses = @($Plan.Items | Where-Object { [string]$_.Type -eq 'HTML5GW' } | ForEach-Object { [string]$_.Address })
    $S.ColocateGw = [bool]@($gatewayAddresses | Where-Object { $psmpAddresses -contains $_ }).Count -or -not $gatewayAddresses.Count
    $numbers = @{}
    foreach ($item in @($Plan.Items)) {
        $type = [string]$item.Type
        $account = [string]$Configuration['hosts'][[string]$item.Host]['user']
        if ($type -eq 'Vault') {
            Set-PASUISlotValue $S 'vault' 'Address' ([string]$item.Address)
            Set-PASUISlotValue $S 'vault' 'User' $account
            continue
        }
        if ($type -eq 'DRVault') {
            Set-PASUISlotValue $S 'dr' 'Address' ([string]$item.Address)
            Set-PASUISlotValue $S 'dr' 'User' $account
            continue
        }
        if ($type -eq 'CPM' -and $S.Colocate -and $pvwaAddresses -contains [string]$item.Address) {
            continue
        }
        if ($type -eq 'HTML5GW' -and $S.ColocateGw -and $psmpAddresses -contains [string]$item.Address) {
            continue
        }
        $numbers[$type] = 1 + [int]$numbers[$type]
        $key = $type.ToLowerInvariant() + $numbers[$type]
        if ($type -eq 'HTML5GW') {
            # Gateway servers of their own are numbered after the shared ones (see Get-PASUIServerSlots).
            $shared = 0
            if ($S.ColocateGw) {
                $shared = $psmpAddresses.Count
            }
            $key = 'gw' + ($shared + $numbers[$type])
        }
        Set-PASUISlotValue $S $key 'Address' ([string]$item.Address)
        Set-PASUISlotValue $S $key 'Name' ([string]$item.Name)
        Set-PASUISlotValue $S $key 'User' $account
    }
    if ($S.VaultMode -eq 'Existing') {
        $S.ExistingVault = [string]$Configuration['vault']['address']
    }
    Set-PASUISharedFromSlots $S
    # A lab that was saved without hardening (-SkipHardening) stays without it.
    $S.Hardening = $false
    if ($Configuration['execution'] -and $Configuration['execution'].Contains('hardening')) { $S.Hardening = [bool]$Configuration['execution']['hardening'] }
    $overrides = $Configuration['security']['overrides']
    if ($overrides) {
        foreach ($name in @($overrides.Keys)) {
            if ([string]$name -like '*.ApplyHardening' -and -not [bool]$overrides[$name]) {
                $S.Hardening = $false
            }
        }
    }
}

function Show-PASUIHome {
    # The start page; the list of installations is read in the background.
    $S.RunsLoading = $true
    Show-PASUIScreen 'home'
    Start-PASUITask -ScriptBlock {
        Get-PASRun
    } -OnCompleted {
        param($result)
        $S.RunsLoading = $false
        $S.Runs = @($result | Where-Object { $_ })
        if ($S.Screen -eq 'home') {
            Show-PASUIRunList
        }
        Show-PASUINav
    } -OnFailed {
        param($failure)
        $S.RunsLoading = $false
        $S.Runs = @()
        if ($S.Screen -eq 'home') {
            Show-PASUIRunList
        }
        Set-PASUINotice 'error' ('The earlier installations could not be read: ' + [string]$failure.Message)
    }
}

# ------------------------------------------------------------------ events

function Invoke-PASUIClick {
    # A button was pressed: $Id is its id.
    param([string]$Id)
    switch -Regex ($Id) {
        '^nav-(home|installations)$' {
            Set-PASUINotice
            Show-PASUIHome
            return
        }
        '^nav-toggle$' {
            # Only the icons, or the icons with their names. A narrow window shows only the icons either way.
            $S.NavCollapsed = -not $S.NavCollapsed
            Show-PASUINav
            return
        }
        '^act-new$' {
            Show-PASUIScreen 'lab'
            return
        }
        '^more-(\w+)$' {
            # "More options" of a page: opened or closed, and remembered for when the page is drawn again.
            $part = 'More-' + $Matches[1]
            if ($R.ContainsKey($part)) {
                $open = ([string]$R[$part].Visibility -ne 'Visible')
                $S.Open[$Matches[1]] = $open
                $R[$part].Visibility = 'Collapsed'
                if ($open) {
                    $R[$part].Visibility = 'Visible'
                }
            }
            return
        }
        '^act-open-pvwa$' {
            # The web portal of the finished lab, in the user's browser.
            $url = Get-PASUIPvwaUrl $S.Run $S.RunPlan
            if ($url) {
                Start-Process $url
            }
            return
        }
        '^act-open$' {
            $path = Select-PASUIFile -Kind Open -Title 'Open a lab file' -Filter 'Lab files (*.json)|*.json'
            if ($path) {
                Open-PASUILabFile $path
            }
            return
        }
        '^act-browse$' {
            $path = Select-PASUIFile -Kind Folder -Title 'A folder with CyberArk installer media, a license or keys'
            if ($path) {
                Add-PASUIMedia @($path)
            }
            return
        }
        '^act-browse-files$' {
            $paths = @(Select-PASUIFile -Kind OpenMany -Title 'Installer ZIP files, the license, the recovery key' -Filter 'Media (*.zip;*.xml;*.key;*.exe)|*.zip;*.xml;*.key;*.exe|All files (*.*)|*.*' | Where-Object { $_ })
            if ($paths.Count) {
                Add-PASUIMedia $paths
            }
            return
        }
        '^act-media-add$' {
            if (-not (Add-PASUITypedMedia)) {
                Set-PASUINotice 'info' 'Type or paste the path of a folder or a file first, or choose one.'
            }
            return
        }
        '^act-media-change-(\w+)$' {
            $S.MediaEditing = $Matches[1]
            $S.MediaOverridePath = ''
            Show-PASUIMediaResult
            return
        }
        '^act-media-cancel$' {
            $S.MediaEditing = ''
            $S.MediaOverridePath = ''
            Show-PASUIMediaResult
            return
        }
        '^act-media-auto-(\w+)$' {
            Set-PASUIManualMedia -State $S -Kind $Matches[1] -Item $null
            Set-PASUINotice
            Show-PASUIMediaResult
            return
        }
        '^act-media-use$' {
            Use-PASUIMediaOverride
            return
        }
        '^act-media-pick-file$' {
            $path = Select-PASUIFile -Kind Open -Title ('The file to use for ' + [string]$script:PASUIMediaNames[[string]$S.MediaEditing]) -Filter 'Media (*.zip;*.xml;*.exe)|*.zip;*.xml;*.exe|All files (*.*)|*.*'
            if ($path) {
                $S.MediaOverridePath = $path
                Use-PASUIMediaOverride
            }
            return
        }
        '^act-keys-browse$' {
            $path = Select-PASUIFile -Kind Folder -Title 'The folder with your Vault keys'
            if ($path) {
                $S.KeysFolder = $path
                Show-PASUIMediaKeys
            }
            return
        }
        '^act-media-remove-(\d+)$' {
            Remove-PASUIMediaSource -State $S -Index ([int]$Matches[1])
            Set-PASUINotice
            Show-PASUIMediaSources
            if (@(Get-PASUIMediaPaths $S).Count) {
                Invoke-PASUIMediaScan
            } else {
                Show-PASUIMediaResult
            }
            return
        }
        '^act-back$' {
            $order = @('home', 'lab', 'media', 'servers')
            $position = [array]::IndexOf($order, [string]$S.Screen)
            if ($position -eq 1) {
                Set-PASUINotice
                Show-PASUIHome
            } elseif ($position -gt 1) {
                Set-PASUINotice
                Show-PASUIScreen $order[$position - 1]
            }
            return
        }
        '^act-next$' {
            Invoke-PASUINext
            return
        }
        '^step-(lab|media|servers)$' {
            Set-PASUINotice
            Show-PASUIScreen $Matches[1]
            return
        }
        '^vault-(Primary|PrimaryDR|Existing)$' {
            $S.VaultMode = $Matches[1]
            Show-PASUIScreen 'lab'
            return
        }
        '^domain-(None|New|Existing)$' {
            $S.Domain = $Matches[1]
            Show-PASUIScreen 'lab'
            return
        }
        '^cnt-(PVWA|CPM|PSM|PSMP|HTML5GW|PTA)-(inc|dec)$' {
            $count = [int]$S.Counts[$Matches[1]]
            if ($Matches[2] -eq 'inc' -and $count -lt (Get-PASUIMaxCount $S $Matches[1])) {
                $count++
            }
            if ($Matches[2] -eq 'dec' -and $count -gt 0) {
                $count--
            }
            $S.Counts[$Matches[1]] = $count
            Show-PASUIScreen 'lab'
            return
        }
        '^act-save$' {
            $path = Select-PASUIFile -Kind Save -Title 'Save the lab file' -Filter 'Lab files (*.json)|*.json' -FileName ("PASeasyInstall-$($S.LabName).json")
            if (-not $path) {
                return
            }
            Save-PASUILabFile $path
            return
        }
        '^act-install$' {
            if (-not (Test-PASUIReadyToInstall $S)) {
                throw 'Check the servers first.'
            }
            $null = Get-PASUIFormAccounts
            $count = @(Get-PASUIServerSlots $S).Count
            $what = "This installs CyberArk on $count server(s) and applies the vendor hardening. It cannot be undone from here."
            if (-not (Test-PASUIPlanHardened $S)) {
                $what = "This installs CyberArk on $count server(s). The servers will NOT be hardened (Lab step, More options: Apply the vendor hardening). It cannot be undone from here."
            }
            Show-PASUIConfirm 'Install the lab?' $what 'Install' { Start-PASUIInstall }
            return
        }
        '^run-([0-9a-fA-F]{32})$' {
            $S.RunPlan = @{}
            $S.Configuration = $null
            Set-PASUINotice 'busy' 'Opening the installation...'
            Open-PASUIRun $Matches[1]
            return
        }
        '^act-log$' {
            $S.LogOpen = -not $S.LogOpen
            Show-PASUIRunLog
            return
        }
        '^act-retry$' {
            # Every step that stopped the run is tried again, on each server that failed.
            $S.RetryStep = @(Get-PASUIFailures $S.Run | ForEach-Object { [string]$_.RetryStep })
            Request-PASUIAccounts 'Try again' 'The accounts are needed again to continue the installation.' (Get-PASUIRunRequirements) {
                param($accounts)
                Resume-PASUIRun -Accounts $accounts -RetryStep @($S.RetryStep)
            }
            return
        }
        '^act-leaveout$' {
            $progress = Get-PASUIRunProgress -Snapshot $S.Run -Catalog (Get-PASUIRunCatalog $S.Run $Catalog $HardenedCatalog) -PlanItems $S.RunPlan
            $S.LeaveOut = @(Get-PASUILeaveOutCandidates $S.Run $progress)
            if (-not $S.LeaveOut.Count) {
                return
            }
            $names = $S.LeaveOut -join ', '
            $what = $names + ' are left out of this lab: they are not installed and not connected to the Vault, and the lab check leaves them out.'
            if ($S.LeaveOut.Count -eq 1) {
                $what = $names + ' is left out of this lab: it is not installed and not connected to the Vault, and the lab check leaves it out.'
            }
            Show-PASUIConfirm ('Finish without ' + $names + '?') ($what + ' Everything else is finished. This cannot be undone for this installation; add a left-out server later with a new one.') 'Finish without them' {
                Request-PASUIAccounts 'Finish the installation' 'The accounts are needed again to finish the installation.' (Get-PASUIRunRequirements) {
                    param($accounts)
                    Resume-PASUIRun -Accounts $accounts -LeaveOut @($S.LeaveOut)
                }
            }
            return
        }
        '^act-resume$' {
            Request-PASUIAccounts 'Continue the installation' 'The accounts are needed again to continue the installation.' (Get-PASUIRunRequirements) {
                param($accounts)
                Resume-PASUIRun -Accounts $accounts
            }
            return
        }
        '^act-health$' {
            Request-PASUIAccounts 'Check the lab' 'The lab check signs in to the Vault through PVWA.' (Get-PASUIRunRequirements -Only @('VaultAdmin', 'dr01')) {
                param($accounts)
                Invoke-PASUIHealth -Accounts $accounts
            }
            return
        }
        '^act-diag$' {
            $path = Select-PASUIFile -Kind Save -Title 'Save the logs' -Filter 'ZIP (*.zip)|*.zip' -FileName ("PASeasyInstall-logs-$(([string]$S.RunId).Substring(0, 8)).zip")
            if ($path) {
                Export-PASUILogs $path
            }
            return
        }
        '^act-stop$' {
            Show-PASUIConfirm 'Stop the installation?' 'The installation ends now and cannot be continued later. A step that is already running on a server may still finish, and the servers stay locked for other installations. Restore the servers (for example from a snapshot) before you install them again.' 'Stop' {
                Start-PASUITask -ArgumentList @([string]$S.RunId) -ScriptBlock {
                    param([string]$RunId)
                    # A running installation is stopped only with -Force (its controller process is ended; the locks stay).
                    $null = Stop-PASRun -RunId $RunId -Force -Confirm:$false
                } -OnCompleted {
                    $S.RunSignature = ''
                    Update-PASUIRun
                }
            }
            return
        }
        '^dlg-yes$' {
            Submit-PASUIDialog
            return
        }
        '^dlg-no$' {
            $S.Pending = $null
            $S.DialogRequirements = @()
            Close-PASUIDialog
            return
        }
    }
}

function Export-PASUILogs {
    # Saves the logs of the installation on screen as a ZIP, in the background.
    param([string]$Path)
    Set-PASUINotice 'busy' 'Collecting the logs...'
    Start-PASUITask -ArgumentList @([string]$S.RunId, $Path) -ScriptBlock {
        param([string]$RunId, [string]$Path)
        $null = Export-PASDiagnostics -RunId $RunId -Path $Path -Force
        $Path
    } -OnCompleted {
        param($result)
        Set-PASUINotice 'ok' ('Logs saved: ' + [string](@($result)[-1]) + '. Passwords are not part of them.')
    } -OnFailed {
        param($failure)
        Set-PASUINotice 'error' ('The logs could not be saved: ' + [string]$failure.Message)
    }
}

function Invoke-PASUINext {
    # The button of the page header: the step must be complete, then the following screen is drawn. On the
    # last step it checks the servers, and installs when the check passed for the entries as they are.
    switch ([string]$S.Screen) {
        'lab' {
            if (Show-PASUIIssues 'lab') {
                Show-PASUIScreen 'media'
            }
        }
        'media' {
            # A path that is typed but not added yet is added first.
            $null = Add-PASUITypedMedia
            if (($S.Scanning -or -not $S.MediaScanned) -and @(Get-PASUIMediaPaths $S).Count) {
                Invoke-PASUIMediaScan -Then {
                    if ($S.Screen -eq 'media' -and (Show-PASUIIssues 'media')) {
                        Show-PASUIScreen 'servers'
                    }
                }
                return
            }
            if (Show-PASUIIssues 'media') {
                Show-PASUIScreen 'servers'
            }
        }
        'servers' {
            if ($S.Checking -or $S.Starting) {
                return
            }
            if (Test-PASUIReadyToInstall $S) {
                Invoke-PASUIClick 'act-install'
                return
            }
            if (Show-PASUIIssues 'servers') {
                Start-PASUIServerCheck
            }
        }
    }
}

function Set-PASUIField {
    # A text field changed: remember what was typed. Nothing is drawn again, so the caret stays put.
    param([string]$Id, [string]$Value)
    # The grey note over a box that may stay empty ("as above") shows only while it is empty.
    if ($R.ContainsKey('EmptyHint-' + $Id)) {
        $R['EmptyHint-' + $Id].Visibility = 'Visible'
        if ($Value.Trim()) {
            $R['EmptyHint-' + $Id].Visibility = 'Collapsed'
        }
    }
    switch -Regex ($Id) {
        '^f-mediapath$' {
            # Only remembered: the path counts when it is added (Add, or Next).
            $S.MediaPath = $Value
            return
        }
        '^f-media-override$' {
            $S.MediaOverridePath = $Value
            return
        }
        '^f-keysfolder$' {
            $S.KeysFolder = $Value
            $S.Preflight = $null
            return
        }
        '^f-labname$' {
            $S.LabName = $Value
            return
        }
        '^f-existing$' {
            $S.ExistingVault = $Value
            Update-PASUIFormIssues
            return
        }
        '^all-(windows|linux)-user$' {
            $kind = 'Windows'
            if ($Matches[1] -eq 'linux') {
                $kind = 'Linux'
            }
            $S.Shared[$kind].User = $Value
            Update-PASUIFormIssues
            return
        }
        '^f-domainname$' {
            $S.DomainName = $Value
            return
        }
        '^f-controller$' {
            $S.Controller = $Value
            return
        }
        '^f-installer-name$' {
            $S.InstallerName = $Value
            Reset-PASUIServerCheck
            return
        }
        '^f-vault-timezone$' {
            $S.VaultTimezone = $Value
            Reset-PASUIServerCheck
            return
        }
        '^f-installer-company$' {
            $S.InstallerCompany = $Value
            Reset-PASUIServerCheck
            return
        }
        '^srv-([a-z0-9]+)-name$' {
            Set-PASUISlotValue $S $Matches[1] 'Name' $Value
            Update-PASUIFormIssues
            return
        }
        '^srv-([a-z0-9]+)-user$' {
            Set-PASUISlotValue $S $Matches[1] 'User' $Value
            Update-PASUIFormIssues
            return
        }
        '^srv-([a-z0-9]+)-addr$' {
            Set-PASUISlotValue $S $Matches[1] 'Address' $Value
            Update-PASUIFormIssues
            return
        }
    }
}

function Set-PASUIToggle {
    # A check box changed.
    param([string]$Id, [bool]$Checked)
    switch ($Id) {
        'f-colocate' {
            if ([bool]$S.Colocate -ne $Checked) {
                $S.Colocate = $Checked
                $S.Preflight = $null
                # The ready-made labs show their number of servers.
                Show-PASUIScreen 'lab'
            }
        }
        'f-colocate-gw' {
            if ([bool]$S.ColocateGw -ne $Checked) {
                $S.ColocateGw = $Checked
                $S.Preflight = $null
                Show-PASUIScreen 'lab'
            }
        }
        'f-hardening' {
            $S.Hardening = $Checked
            $S.Preflight = $null
        }
        'f-eula' {
            $S.AcceptEula = $Checked
            Update-PASUIFormIssues
        }
    }
}

$ui.NavHome.Add_Click({ Invoke-PASUISafe { Invoke-PASUIClick 'nav-home' } })
$ui.NavToggle.Add_Click({ Invoke-PASUISafe { Invoke-PASUIClick 'nav-toggle' } })
$ui.NavToggle.Tag = 'nav-toggle'
$ui.BtnBack.Add_Click({ Invoke-PASUISafe { Invoke-PASUIClick 'act-back' } })
$ui.BtnNext.Add_Click({ Invoke-PASUISafe { Invoke-PASUIClick 'act-next' } })
$ui.DialogYes.Add_Click({ Invoke-PASUISafe { Invoke-PASUIClick 'dlg-yes' } })
$ui.DialogNo.Add_Click({ Invoke-PASUISafe { Invoke-PASUIClick 'dlg-no' } })
$ui.NavHome.Tag = 'nav-home'
$ui.BtnBack.Tag = 'act-back'
$ui.BtnNext.Tag = 'act-next'
$ui.DialogYes.Tag = 'dlg-yes'
$ui.DialogNo.Tag = 'dlg-no'
# A narrower or wider window: the navigation shows only its icons below a width, and a page that has columns
# draws them one under the other below another (the page is drawn again when it crosses that width).
$script:PASUILastCompact = $false
$window.Add_SizeChanged({
        param($sender, $eventArgs)
        if (-not $eventArgs.WidthChanged) {
            return
        }
        $compact = Test-PASUINavCompact
        if ($compact -ne $script:PASUILastCompact) {
            $script:PASUILastCompact = $compact
            Invoke-PASUISafe { Show-PASUINav }
        }
    })
$ui.Content.Add_SizeChanged({
        param($sender, $eventArgs)
        if ($eventArgs.WidthChanged) {
            Invoke-PASUISafe { $null = Update-PASUIHeadFit }
        }
    })
$ui.Page.Add_SizeChanged({
        param($sender, $eventArgs)
        if ($eventArgs.WidthChanged -and (Test-PASUIWide) -ne $script:PASUILastWide -and $ui.Overlay.Visibility -ne 'Visible') {
            Invoke-PASUISafe { Show-PASUIScreen ([string]$S.Screen) }
        }
    })

# While a running installation is on screen, it is read again every two seconds.
$PollTimer = New-Object Windows.Threading.DispatcherTimer
$PollTimer.Interval = [TimeSpan]::FromSeconds(2)
$PollTimer.Add_Tick({
        if (Test-PASUIRunWatched) {
            Invoke-PASUISafe { Update-PASUIRun }
        }
    })

# Last line of defence: an exception that escaped a handler is shown, not fatal.
$window.Dispatcher.Add_UnhandledException({
        param($sender, $eventArgs)
        $eventArgs.Handled = $true
        Set-PASUINotice 'error' ([string]$eventArgs.Exception.Message)
    })

# ------------------------------------------------------------------ run

$TestFailures = 0
if ($SelfTest) {
    . (Join-Path $PSScriptRoot 'SelfTest.ps1')
}
$window.Add_ContentRendered({
        if ($script:PASUIStarted) {
            return
        }
        $script:PASUIStarted = $true
        $PollTimer.Start()
        if ($SelfTest) {
            $null = $window.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::ApplicationIdle, [Action]{
                    $script:TestFailures = Invoke-PASUISelfTest -ScenarioPath $SelfTest
                    $window.Close()
                })
            return
        }
        if ($Config) {
            Invoke-PASUISafe { Open-PASUILabFile $Config }
        }
    })
try {
    Show-PASUIHome
    $null = $window.ShowDialog()
} finally {
    $PollTimer.Stop()
    Stop-PASUITasks
}
if ($TestFailures) {
    exit 1
}
