# Step 2: Media

*Where is the installer media?* Say where your CyberArk download and your license file lie, and for a new Vault
where your Vault keys are. The lab was chosen on the step before, so this step knows what it needs: before
anything is added it says *This lab needs: ...*.

![The Media step before anything is added](../assets/window/03-media-empty.png)

## Add folders and files

In the card **Add a folder or a file**:

- type or paste a path into **Path of a folder or a file** and press **Add**, or
- press **Choose a folder...** or **Choose files...** and pick them. Several files can be picked at once.

You do not have to sort anything, and nothing has to be in one folder or one ZIP. Add every place where a part
lies, one after the other, for example:

- the folder with the download from CyberArk (the one big ZIP, or the separate ZIPs);
- the folder with `license.xml`.

After every **Add** the window looks through all places again. That takes a few seconds; the window says
*Looking for installers* meanwhile and stays usable. A folder is searched four levels deep. ZIP files are looked
into. Nothing is unpacked, moved or changed.

There is no drag and drop: media is added by path. A path that is typed but not added yet is added when you
press Next.

## Where the window looks

The card **Where the window looks** lists every place you added, with what was found in it (*Found here: ...*
or *Nothing recognised here*). **Remove** takes a place out again. A path that does not exist is marked in red,
so that you can remove it and add the right one.

Below a place the card also says when Windows cannot read part of it, in red: a path longer than 259 characters
(247 for a folder) while Windows long paths are off, or a folder that could not be listed. Nothing in there is
found, so move or extract the media to a short folder such as `C:\CyberArkMedia`. In amber it warns about a
place that is likely to cause trouble: a path longer than 80 characters (the installers of a bundle, once
extracted, add about 170 characters below it) or a folder inside OneDrive.

![A place that was added, and on the right what the lab needs from it](../assets/window/04-media-sources.png)

## What this lab needs

The card **What this lab needs** has one line for every part the chosen lab cannot be installed without: the
installer of the Vault, of a DR Vault and of every component you set to one or more. PTA also needs a PSMP
package (it holds the CyberArk package signing key), and an HTML5 Gateway needs the PACLI package. For a new
Vault the license (`license.xml`) and the Visual C++ runtimes have a line too.

Each line says *found*, *your choice* or *missing* (*not found* on the license and runtime lines), what the file is with its version and name, and where it was
found (the place you added, and the ZIP it lies inside). The card's heading counts them, for example *4 of 4
needed parts found*. There is nothing to tick: what the lab has is decided on the Lab step. To leave a part out,
go **Back** and set it to zero.

**Change...** is shown only on a line that needs you:

- the part was not found: point at its file;
- several different files were found for it: pick another one than the window took;
- a copy of it is damaged;
- you chose its file yourself: **Use found** under **Change...** goes back to what the window found.

Type or paste the path and press **Use this file**, or press **Choose a file...**. The line then says *your
choice*, and your choice stays when the window looks through the media again.

Under the card a box says *Everything this lab needs was found.*, or *Not found for this lab:* with the parts
that are missing. What was found and is no part of this lab is named in one line below it (*Also found, not part
of this lab: ...*).

![What the lab needs, each part with its file and the place it was found in](../assets/window/05-media-found.png)

The table keeps each file name and place to one line; point at it to read it in full.

The window looks for:

| Part | File |
|---|---|
| Vault server, PACLI, Disaster Recovery | from the big ZIP, or `Server-Rls-...zip`, `PACLI-Rls-...zip` and `Disaster Recovery-Rls-...zip` |
| PVWA, CPM, PSM | `Password Vault Web Access-Rls-...zip`, `Central Policy Manager-Rls-...zip`, `Privileged Session Manager-Rls-...zip` |
| PSMP | `PrivilegedSessionManagerSSHProxy-<distribution>-Intel64-Rls-...zip` |
| HTML5 Gateway, PTA | `HTML5 Gateway-Rls-...zip`, `PTA-Installer-Rls-...zip` |
| Vault license | `license.xml` |
| Visual C++ runtimes for the Vault | `VC_redist.x64.exe`, `VC_redist.x86.exe`; also taken from the PVWA, CPM or PSM package |

The list is also in the window, behind **What the window looks for**.

When several versions of a part are found, the highest version is used. A package that is not a complete ZIP
file (cut off or damaged) is not used when
another copy is there. Its line then says *Not used, because damaged*; when it is the only copy it says
*DAMAGED* and you should download it again. Use **Change...** to pick another file; see also
[HTML5 Gateway: media](../components/html5gw.md#media).

A new Vault needs a few more files than this step can see: the response templates and the Visual C++ 2013
runtime from the "Vault Ansible Role" ZIP of the CyberArk media. Keep that ZIP in the folder you add. When one
of these files is missing, the plan check on the next step says so (*The plan has problems*), with the file and
where it comes from.

## Vault keys

A new Vault is always installed with your own Vault keys. In the card **Vault keys**, type or choose
(**Choose...**) the folder with your keys. It holds `server.key`, `recpub.key`, `rndbase.dat` and `recprv.key`,
or `operator` and `master` subfolders (`server.key`, `recpub.key` and `rndbase.dat` from `operator`, `recprv.key`
from `master`). The files are copied to the Vault server, checked there against the files you chose, and only
then placed in `C:\Keys`. Keys that are already in `C:\Keys` are never replaced: the step stops instead. A DR
Vault gets the same keys from the Primary Vault.

The card is shown only for a lab with a new Vault, and **Next** then waits for the folder (*A new Vault needs
your Vault keys: enter their folder.*). When you add components to a Vault you already have, no keys are needed.

## When Next goes on

**Next: servers** goes on when everything the lab needs was found and, for a new Vault, the keys folder is
given. Otherwise the page lists what is missing: add the folder or file that holds it, or go **Back** and leave
that part out of the lab.

If nothing is recognised (*No CyberArk installer was recognised*), the usual cause is an unpacked copy: add the
folder with the ZIP files as downloaded from CyberArk.

## From the prompt

```powershell
Get-PASMediaInventory -Path D:\CyberArk, D:\Licenses | Format-Table Component, Version, Name, Container
$media = Get-PASMediaInventory -Path D:\CyberArk, D:\Licenses | Get-PASMediaSelection
```

See [Media commands](../commands/media.md).

Next: [Step 3: Servers and install](servers.md).
