# Media commands

Find the CyberArk installers and the license in files, folders and ZIP files. Both commands
only read. Give `Get-PASMediaInventory` every folder and file where a part lies; they do not have to be in one
place.

The text of every command below is its own help (`Get-Help <command> -Full`).

| Command | What it does |
|---|---|
| [`Get-PASMediaInventory`](#get-pasmediainventory) | Finds CyberArk installer media in files, folders and ZIP bundles. Read-only. |
| [`Get-PASMediaSelection`](#get-pasmediaselection) | Picks one installer per component from the output of Get-PASMediaInventory. |

## Get-PASMediaInventory

Finds CyberArk installer media in files, folders and ZIP bundles. Read-only.

Recognises the installers by file name. Folders are searched four levels deep. A ZIP bundle (the CyberArk distribution ZIP that contains the installer ZIPs) is looked into through its directory only; nothing is extracted.

Returns one object per installer with Component, Name, Version, Variant, Path, Entry, Source, Container and Damaged. Damaged is true for a package that is not a complete ZIP file (cut off or damaged); Get-PASMediaSelection does not choose it when another copy is there. Component is Vault, PACLI, DR, KeyGen, PVWA, CPM, PSM, PSMP, HTML5GW, PTA, License, Prerequisite, Unknown, or Missing for a path that does not exist. Entry is the path inside a bundle and empty for a plain file. Variant is the Linux distribution of a PSMP package.

A place that is a problem is returned as Component PathIssue with Level (Error or Warning), Name (the reason) and Message. Errors: TooLong (a path longer than Windows reads without long paths: 259 characters for a file, 247 for a folder; nothing in it is found) and Unreadable (a folder that could not be listed). Warnings: LongFolder (a media path longer than 80 characters: the installers of a bundle, once extracted, need about 170 more) and OneDrive (online-only files, extraction problems). The plan check and the installation refuse a Vault media folder with an error of this kind, with its reason, and print the warnings.

| Parameter | Meaning |
|---|---|
| `-Path` | One or more files or folders to look at. |

```powershell
Get-PASMediaInventory -Path D:\CyberArkMedia | Format-Table Component, Version, Variant, Name
```

```powershell
'D:\CyberArkMedia', 'D:\Licenses\license.xml' | Get-PASMediaInventory | Where-Object Component -eq 'Unknown'
```

Shows the files that were not recognised.

## Get-PASMediaSelection

Picks one installer per component from the output of Get-PASMediaInventory.

Returns a hashtable @{ &lt;Component&gt; = &lt;inventory item&gt; } with one entry for each of Vault, PACLI, DR, KeyGen, PVWA, CPM, PSM, PSMP, HTML5GW, PTA and License that was found. It is the form the -Media parameter of New-PASLabConfiguration expects.

Per component the highest version wins. PSMP prefers the Ubuntu 24 package, then RHEL 9, then RHEL 8 (at install time the package that matches the server is used if it lies next to it). A plain PAM license is preferred to a Conjur license. At equal versions a plain file is preferred to the same installer inside a bundle, which would have to be extracted first.

To use another file than the one that was chosen, replace the entry before you pass the selection on: `$media.HTML5GW = <inventory item>`.

| Parameter | Meaning |
|---|---|
| `-Inventory` | Objects returned by Get-PASMediaInventory. |

```powershell
$media = Get-PASMediaSelection -Inventory (Get-PASMediaInventory -Path D:\CyberArkMedia)
```

```powershell
$media = Get-PASMediaInventory -Path D:\CyberArkMedia | Get-PASMediaSelection
$media.GetEnumerator() | ForEach-Object { '{0,-12} {1}' -f $_.Key, $_.Value.Name }
```

Shows which file was chosen for each component.
