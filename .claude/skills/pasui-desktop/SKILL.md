---
name: pasui-desktop
description: Change, run, drive, screenshot and test the PASeasyInstall desktop window (WPF/XAML in PASeasyInstall/Desktop) on this Windows machine - the whole loop for a UI change, from where to edit to the tests and the documentation screenshots. Use whenever the task touches the desktop window, its screens, texts, layout, Mock backend or self-test, or when asked to "run the UI", "look at the window" or "take a screenshot".
---

# Working on the desktop window

The window is Windows PowerShell 5.1 + WPF (part of Windows). It runs on this machine as it is: no build step.
Read `AGENTS.md` (rules) first; this file is the procedure. Helpers: `scripts/PASUIDev.psm1` (this folder).

## 1. Where to change what

| Change | File |
| --- | --- |
| Colours, fonts, button and card styles, the shell (top bar, step line, bottom bar, dialog) | `PASeasyInstall/Desktop/Window.xaml` |
| What the user chose and what follows from it (pure data, no WPF) | `Desktop/Model.ps1` (`New-PASUIState`, `Get-PASUIServerSlots`, `Get-PASUIInputIssues`, ...) |
| One kind of control (button, text box, card, pill, meter, ...) and `Start-PASUITask` | `Desktop/Controls.ps1` |
| A screen and its texts (`Add-PASUI<Name>Page`, `Show-PASUI<Part>` regions in `$R`) | `Desktop/Views.ps1` |
| What a button does (`Invoke-PASUIClick` switch on the id), fields (`Set-PASUIField`), toggles (`Set-PASUIToggle`), calls to the installer | `Desktop/App.ps1` |
| The scripted walk and its scenario keys | `Desktop/SelfTest.ps1` (header lists every key) |
| Simulated installer (lab name with `fail`, `unreach`, `warn` picks the scenario) | `Desktop/Backend/Mock/PASeasyInstall.Mock.psm1` |
| Commands the window may call | `Desktop/Backend/Backend.Contract.ps1` (keep Mock in sync) |

Facts that save time:
- A control's **id** is its `Tag` (`New-PASUIButton -Id 'act-next'`). `Invoke-PASUIClick` and the self-test use the id.
  Its **accessible name** (`AutomationProperties.Name`, the button text by default) is what the helpers below use from outside.
- A new button: `New-PASUIButton -Id 'act-x' -Text '...'` in the view, a `'act-x' { ... }` branch in `Invoke-PASUIClick` (App.ps1).
- Anything that can take time (every backend call) goes through `Start-PASUITask -ScriptBlock -ArgumentList -OnCompleted`; the
  script block sees no window variable, only its arguments and the backend commands.
- Passwords stay in `PasswordBox`es as SecureString; the model only stores `'set'`. Never put a password into `$S`.
- New code: one statement per line; a file with non-ASCII characters must be UTF-8 **with BOM**.
- The shell (Window.xaml): navigation on the left (`Show-PASUINav`: Installations, the open run or the three `step-*`
  items lab, media, servers, then New/Open/Save; ids in `Uid`), a page header (`Set-PASUIHead` title, extra, buttons;
  Back and the button that goes on, `act-next`, from `Show-PASUIBar`), the page, and a status bar with the notice.
- The flow is Lab -> Media -> Servers (`Get-PASUIFlowSteps`). There is no review page: when the server check passed
  (`Test-PASUIReadyToInstall`), the Servers page shows the summary on top and `act-next` becomes "Install the lab".
  Any change of a Servers entry clears the check (`Reset-PASUIServerCheck`).
- What most labs never need sits behind `New-PASUIMore -Id <id>` on its page (button `more-<id>`, body
  `$R['More-<id>']`, state `$S.Open[<id>]`); there is no Advanced switch. Ids in use: `lab`, `servers`, `checks`,
  `commands`, `run`. `Find-PASUIControl` only finds visible controls, so a closed part hides its controls from tests.
- Servers of one kind share an account (`$S.Shared`, boxes `all-windows-*`, `all-linux-*`); a server line holds only
  what differs (`Get-PASUISlotValue ... -Own`). A page is built from `New-PASUIPanel`,
  `New-PASUIColumns` and table rows (`Add-PASUITableRow`); `Set-PASUIPageFill` makes its last part take the height
  left, so its panels scroll and the page does not.
- Layout that depends on width: `Test-PASUIWide` (page below 980 px: columns stack, the page scrolls; the screen is
  drawn again when this flips), `Test-PASUINavCompact` (window below 1100 px or the nav collapsed: icons only),
  `Update-PASUIHeadFit` (content below 720 px: the header drops what the nav has and shortens Back/Next). A Pester
  test can lay out the never-shown shell itself: `$ui.Shell.Measure(size)` + `$ui.Shell.Arrange(rect)`, then
  `$ui.Shell.UpdateLayout()` after changing a child - a second `Measure` with the same size changes nothing.
- The window only shows what must be corrected (`Issues`) and what failed; the notes of the plan check (`Warnings`)
  are not shown (owner decision, 2026-12-09).

## 2. The loop for a small change

1. `git status` and read the files you change. Mode line: `Mode: implementation`.
2. Edit. There is nothing to build: every start reads the files again.
3. **Look at it** in the real window (section 3) - the screen you changed, plus a narrow size (`Set-PASUIDevSize 520 380`) when it is about layout. Read every screenshot with the Read tool before saying it looks right.
4. **Walk it** (section 4): `Invoke-PASUIDevSelfTest` must end `Passed = True`. If your change is on the main path, add an assert or step to `SelfTest.ps1` (`Assert-PASUIShown 'view' '<regex>' '<what>'`, `Invoke-PASUITestClick '<id>'`, `Save-PASUISnapshot '<name>'`).
5. **Test** (section 5): add an `It` for the behaviour to `Tests/UIDesktop.Tests.ps1` (a model test, or a screen test with `Get-TestPage $state '<screen>'` and `Test-PageControl $page '<id>'`), run the UI tests, then `Tools/Check-Source.ps1`.
6. If a screen in the documentation changed, refresh its picture (section 6).
7. `Stop-PASUIDev`, commit with `git add <paths>`, report with the screenshots (`SendUserFile`, `display: render`).

## 3. Run, drive and screenshot the live window

```powershell
Import-Module .\.claude\skills\pasui-desktop\scripts\PASUIDev.psm1 -Force
$w = Start-PASUIDev                         # Mock backend; waits until the window is up (about 5 s)
Get-PASUIDevTree $w.Id | Format-Table       # every button, check box and text box: name, enabled, value, toggle
Invoke-PASUIDev $w.Id 'Start a new lab'     # press / toggle by accessible name (-Type Button|CheckBox when ambiguous)
Set-PASUIDevText $w.Id 'Path of a folder or a file' (New-PASUIDevMedia)   # also works for password boxes
Invoke-PASUIDev $w.Id 'Add this path'
Wait-PASUIDevText $w.Id 'Found here' 30     # wait for a text (regex) with a deadline; never a fixed sleep
Save-PASUIDevShot $w.Id -Name '02-media'    # -> .scratch\ui\shots\02-media.png
Set-PASUIDevSize $w.Id 520 380              # XAML units (default 900 x 660, minimum 520 x 380)
Stop-PASUIDev                               # stops only the recorded process
```

- Every PowerShell tool call is a new process: import the module again in each call; the window id is in
  `.scratch\ui\window.pid` (`$p = [int](Get-Content .scratch\ui\window.pid)`). Keep the window open across calls.
- The window opens **on the user's desktop**. UI Automation does not move the mouse or take the keyboard; screenshots
  use PrintWindow, so they work while the window is covered. Stop it when done.
- Start options: `-StageSeconds 0.05` (fast simulated run, default 0.2), `-Config <lab.json>` (opens a saved lab file),
  `-Backend Live` (real installer: only against the lab, see the `paslab-proxmox` skill; never customer servers).
- Data (runs, logs) go to `.scratch\ui\data` (`PAS_EASY_DATA_ROOT`), never to the user's `%LOCALAPPDATA%\PASeasyInstall`.
  The window's stderr is `.scratch\ui\window.err.log`; errors inside the window show as the red notice line (read it in the tree with `-All` or on the screenshot).
- **Never press** `Choose a folder...`, `Choose files...`, `Open a saved lab file`, `Save the lab file...`: they open a
  native Windows dialog that blocks. Type the path into the field, or use `-Config` / the `labFile` scenario key.
- Screenshots are real pixels at the display's DPI (this machine: 150 %) and include the title bar.
- Hand-driving is for looking and exploring; anything worth keeping becomes a self-test step or a Pester test.

## 4. The scripted walk (self-test)

`App.ps1 -SelfTest <scenario.json>` makes the window press its own buttons through UI Automation, check what it
shows (PASS/FAIL lines) and save every screen as a PNG rendered from WPF (96 DPI, no title bar). The helper wraps it:

```powershell
$r = Invoke-PASUIDevSelfTest -Scenario @{ existingVault = '192.0.2.5' } -Name 'walk-basic'
$r.Passed; $r.Failures; $r.Screens        # PNGs in .scratch\ui\walk-basic\screens; full output in $r.Lines
```

- About 15 s with the Mock. `media` (synthetic installers from `New-PASUIDevMedia`), `keysFolder` (its synthetic `VaultKeys`), `snapshots` and `labName` are filled in.
- `existingVault` is needed with the synthetic media (a new Vault passes the Media step, then the plan check on the
  Servers step misses the Vault response template and VC++ files).
- Useful scenario keys (full list at the top of `SelfTest.ps1`): `counts` (`@{ PSMP = 1 }`),
  `domain = @{ mode = 'New'; name = 'pam.lab' }`, `hardening = $true`, `labName = 'DevFail'` +
  `retryAfterFailure = $true` (failure screen and retry), `labName = 'fail-PSMP'` + `leaveOutAfterFailure = $true`,
  `labName = 'x-unreach'` + `expectServerProblem = 'answer'` (server check refuses), `stopAfter = 'review'|'stopped'`,
  `forgetAccounts` (accounts dialog), `width`/`height`, `hideBadge`.
- `leaveOutAfterFailure` only works when the failed component may be left out (`Get-PASUILeaveOutCandidates`: never
  the Vault, DR, AD or the first PVWA). The Mock fails the first install step, which is the first PVWA in the default
  lab; a lab name `fail-<Type>` (for example `fail-PSMP` with `counts = @{ PSMP = 1 }`) fails that component instead.
- `stopAfter = 'stopped'` presses Stop while the run is active: give the run time with `-StageSeconds 1.5`.
- In a narrow window (`width = 520`) the header button reads "Check" / "Install"; the walk accepts both forms.
- A failing walk ends with `FAIL the walk stopped: ...` and a `stopped-here.png`: read that screen first.
- The password of the walk is `$env:PASEASY_LAB_PASSWORD` or a fixed test value; it is never written anywhere.

## 5. Tests

```powershell
Import-Module Pester -MinimumVersion 5.0      # Windows ships Pester 3.4; the suite needs 5 (5.7.1 is installed)
Invoke-Pester -Path .\Tests\UIDesktop.Tests.ps1, .\Tests\UIMockLanes.Tests.ps1 -Output Detailed   # about 65 s
.\Tools\Check-Source.ps1                      # parser, manifest, export list, analyzer; about 30 s; must print PASS
```

`UIDesktop.Tests.ps1` already starts the window once and runs one full Mock walk. Before a commit that touches more than
the desktop, run `.\Tools\Invoke-CITests.ps1` once (the CI set).

## 6. Documentation screenshots

`site-src/assets/window/*.png` are real screens from a walk with `snapshots` and `hideBadge = $true`: Live backend
against lab servers for the normal path, Mock for screens a good run does not show (failed step, left-out server,
accounts dialog). The pictures of 2026-12-14 are all from Mock walks (the lab was down): take the normal path again
with the Live backend when the lab is up. Never let a personal path into a picture: show the media under a neutral
drive letter (`subst P: <folder>`, scenario key `media = 'P:\CyberArk'`, `subst P: /D` afterwards). The walk names (`1-start.png`) differ from the site names (`01-start.png`): copy by hand to the
name the page uses (`git grep <file> site-src`). Documentation addresses (192.0.2.x) or lab addresses only.
Then `python3 Tools/Check-DocLinks.py .`.

## 7. Done means

Screens looked at (screenshots read), walk `Passed = True`, UI tests and `Check-Source` green, new behaviour has a
test, doc pictures refreshed when a documented screen changed, window stopped. Say what was not checked
(for example: Live backend, other DPI, Windows Server).
