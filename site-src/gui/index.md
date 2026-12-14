# The window

```powershell
Start-PASeasyInstall
```

One window builds a lab in three steps and then shows the installation while it runs. It is part of the
PASeasyInstall module and is drawn with WPF, which is part of Windows, so there is nothing else to install. The
window only calls the [commands](../commands/index.md) of the module: everything it does can also be done from
the prompt, and **The same from PowerShell** on the last step shows you how.

| Page | What you do there |
|---|---|
| [Start page](#start-page) | Start a new lab, open a saved lab file, open an installation |
| [1. Lab](lab.md) | Name the lab, choose the Vault and how many of each component |
| [2. Media](media.md) | Say where your CyberArk download, license and keys lie |
| [3. Servers and install](servers.md) | Enter the servers and passwords, have them checked, read what will be installed and press **Install the lab** |
| [The installation page](run.md) | Follow the installation, continue it when it stopped, check the lab |

The navigation on the left shows where you are. **Installations** opens the start page; below it are the
installation you have open or the three steps of the lab, each with a short summary (*New Vault, 4 components*,
*5 of 5 needed parts found*, *4 servers, ready to install*). Finished steps have a check mark and can be pressed
to go back to them. At its foot are **New lab**, **Open a lab file...** and **Save the lab file...**. Every page
has its title, **Back** and the button that goes on at the top right; the line at the bottom of the window says
what the next press does or what the window is busy with. In a narrow window the navigation shows only its
icons; the button at its top shows the names again.

Nothing is changed on any server before you press **Install the lab** on step 3 and confirm.

## Start page

![The start page: the buttons to start or open a lab, and the list of installations](../assets/window/01-start.png)

- **Start a new lab** begins with step 1.
- **Open a saved lab file** reads a lab file (JSON) saved with **Save the lab file...** or written by
  `Export-PASLabConfiguration`. Its name, Vault choice, components, addresses and server names are filled in.
  Media and passwords are entered again, because a lab file never contains them.
  `Start-PASeasyInstall -Config <file>` does the same when the window opens.
- **Your installations** lists the installations started from this computer, newest first, with the time they
  started and their state (*Installing*, *Finished*, *Stopped with an error*, *Stopped by you*, ...). **Open**
  shows the page of that installation.

![The start page with installations listed](../assets/window/02-start-with-installations.png)

**Installations** in the navigation brings you back to this page from anywhere.

## More options

What most labs never need is not on the page until you ask for it. Each page has it behind one line of its own:

| Page | Line | What it holds |
|---|---|---|
| Lab | **More options: Active Directory, hardening** | A new domain or a domain you already have; *Apply the vendor hardening* |
| Servers and install | **More options: who installs** | The name and company the CyberArk installers record; the time zone of the Vault for PTA |
| Servers and install | **Every check (...)** | Every single result of the server check |
| Servers and install | **The same from PowerShell** | The lab as PowerShell commands |
| Installation page | **This installation from PowerShell** | The commands to follow, continue or stop this installation |

A part that holds a choice you made (a domain, hardening, a name) is open by itself, so a choice is never out
of sight.

## An installation runs on its own

When you press Install, the installation starts in its own process on this computer. You can close the window.
Open it again later and the start page lists the installation.

While the window stays open, it remembers the accounts and passwords you typed for the installation it started.
They are kept in memory only, never in a file. For an installation you open later, the window asks again when it
needs them, for **Try this step again**, **Finish without** ..., **Continue the installation** and **Check the lab**:

![The window asks for a password again before it goes on](../assets/window/20-accounts-dialog.png)

## Try it without servers

```powershell
Start-PASeasyInstall -Backend Mock
```

The same window with a simulated installer. It contacts no server and installs nothing, and a badge
**Simulation** at the foot of the navigation says so. Some lab names make it misbehave on purpose, so that you can try what
happens:

- a lab name that contains `unreach`: the server check finds a server that does not answer;
- a lab name that contains `fail`: the installation stops with an error, and continuing it finishes it;
- a lab name that contains `warn`: restart steps report a warning and go on.

## What was tested

The window has a self-test that presses its own buttons and saves every screen (see `Desktop/SelfTest.ps1` in
the repository). The pictures on these pages come from such walks with the simulated installer, so they show a
lab that adds components to a Vault that exists; the three steps in their present form were not yet run against
real servers (see `Docs/VALIDATION-3.0.md` in the repository). The folder and file pickers are not part of the
scripted walks. If something looks wrong, please
[report it](https://github.com/bigbatmanorg/PASeasyInstall/issues).
