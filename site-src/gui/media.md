# Step 1: Media

*Where is the installer media?* Say where your CyberArk download and your license file lie, and where your Vault keys are.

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

![The places that were added, each with what was found there](../assets/window/04-media-sources.png)

## What was found

The card **What was found** has one line per part: *found* or *not found*, what it is with its version and file
name, and where it was found (the place you added, and the ZIP it lies inside).

- **The check box in front of a part** includes it in the lab or leaves it out: the Vault (off: you add
  components to a Vault you already have), Disaster Recovery, PVWA, CPM, PSM, PSMP, the HTML5 Gateway and PTA.
  On the Lab step you can still set how many of each.
- **Include every part that was found** switches on every part that has an installer.
- **Change...** uses another file for that line: type or paste its path and press **Use this file**, or press
  **Choose a file...**.
  The line then says *your choice*. Your choice stays when the window looks through the media again; **Use
  found** under **Change...** goes back to what the window found.

The table keeps each file name and place to one line; point at it to read it in full.

![What was found, with every part included and one file chosen with Change...](../assets/window/05-media-found.png)

The window looks for:

| Part | File |
|---|---|
| Vault server, PACLI, Disaster Recovery | from the big ZIP, or `Server-Rls-...zip`, `PACLI-Rls-...zip` and `Disaster Recovery-Rls-...zip` |
| PVWA, CPM, PSM | `Password Vault Web Access-Rls-...zip`, `Central Policy Manager-Rls-...zip`, `Privileged Session Manager-Rls-...zip` |
| PSMP | `PrivilegedSessionManagerSSHProxy-<distribution>-Intel64-Rls-...zip` |
| HTML5 Gateway, PTA | `HTML5 Gateway-Rls-...zip`, `PTA-Installer-Rls-...zip` |
| Vault license | `license.xml` |
| Visual C++ runtimes for the Vault | `VC_redist.x64.exe`, `VC_redist.x86.exe`; also taken from the PVWA, CPM or PSM package |

When several versions of a part are found, the highest version is used. A package that is not a complete ZIP
file (cut off or damaged) is not used when
another copy is there. Its line then says *Not used, because damaged*; when it is the only copy it says
*DAMAGED* and you should download it again. Use **Change...** to pick another file; see also
[HTML5 Gateway: media](../components/html5gw.md#media).

## Vault keys

A new Vault is always installed with your own Vault keys. In the card **Vault keys**, type or choose
(**Choose...**) the folder with your keys. It holds `server.key`, `recpub.key`, `rndbase.dat` and `recprv.key`,
or `operator` and `master` subfolders (`server.key`, `recpub.key` and `rndbase.dat` from `operator`, `recprv.key`
from `master`). The files are copied to the Vault server, checked there against the files you chose, and only
then placed in `C:\Keys`. Keys that are already in `C:\Keys` are never replaced: the step stops instead. A DR
Vault gets the same keys from the Primary Vault.

Whether the lab gets a new Vault is chosen on the next step, so **Next** does not wait for the folder here; a
folder that does not exist is refused at once. The Lab step does not let a new Vault go on without the keys
folder: it asks you to enter it here. When you add components to a Vault you already have, no keys are needed
and the card is not shown.

## What is still missing

A box says whether the lab chosen on the next step has everything: *Everything the chosen lab needs was found*,
or *Not found yet for the lab that is chosen:* with the parts that are missing. Add the folder or file that
holds them, or leave those parts out of the lab on the next step.

**Next: lab** goes on as soon as at least one CyberArk installer was recognised. The Lab step then
does not let you go on with a component that has no installer, or with a new Vault without the keys folder. **Back** brings you here again.

If nothing is recognised (*No CyberArk installer was recognised*), the usual cause is an unpacked copy: add the
folder with the ZIP files as downloaded from CyberArk.

## From the prompt

```powershell
Get-PASMediaInventory -Path D:\CyberArk, D:\Licenses | Format-Table Component, Version, Name, Container
$media = Get-PASMediaInventory -Path D:\CyberArk, D:\Licenses | Get-PASMediaSelection
```

See [Media commands](../commands/media.md).

Next: [Step 2: Lab](lab.md).
