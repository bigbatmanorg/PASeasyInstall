# PowerShell Gallery

PASeasyInstall is published as **one module**. It holds the commands (`Install-PASLab`, `Get-PASRun`, ...) and
the window (`Start-PASeasyInstall`). It needs no other module.

```powershell
Install-Module PASeasyInstall -Scope CurrentUser
Start-PASeasyInstall
```

Use `-Scope AllUsers` from an elevated prompt to install it for everybody on the controller.

`Start-PASeasyInstall` opens the window in its own process and returns at once, so the prompt stays usable.
Closing the prompt does not close the window.

## A fresh Windows Server

A new Windows Server may need TLS 1.2 and the NuGet provider before its first `Install-Module`:

```powershell
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope CurrentUser
Set-PSRepository -Name PSGallery -InstallationPolicy Trusted   # optional: no "untrusted repository" question
Install-Module PASeasyInstall -Scope CurrentUser
```

## Look around

```powershell
Get-Command -Module PASeasyInstall          # the 26 commands
Get-Help Install-PASLab -Full               # every command has help with examples
Get-Help about_PASeasyInstall               # an overview
```

## Update and remove

Close the window and every PowerShell window that loaded the module first, and do not update while an
installation is running. Finish or give up a run that stopped **before** you update: a run is never continued
with changed scripts (see [Runs and resume](../concepts/durable-runs.md)).

The clean way: remove every installed version, then install the new one.

```powershell
Uninstall-Module PASeasyInstall -AllVersions -Force
Install-Module PASeasyInstall -Scope CurrentUser -Force
Get-InstalledModule PASeasyInstall          # shows the version now installed
```

`Update-Module PASeasyInstall` also works, but keeps the older versions next to the new one. If the module was
installed with `-Scope AllUsers`, run these from an elevated prompt with `-Scope AllUsers`. To remove it:
`Uninstall-Module PASeasyInstall -AllVersions`.

Your installations keep their journals in `%LOCALAPPDATA%\PASeasyInstall`; an update or removal does not touch
them.

Next: [Your first lab](first-lab.md).
