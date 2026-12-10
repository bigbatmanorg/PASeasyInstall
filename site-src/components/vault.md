# Vault

Installs a **new Primary Vault** on a dedicated Windows Server 2022 that is not member of a domain.

```powershell
Install-PASVault -ComputerName 192.0.2.11 -MediaPath D:\CyberArk -KeysFolder D:\VaultKeys -SecurityProfile Lab -Wait
```

In a lab configuration: `-VaultMode Primary -PrimaryAddress 192.0.2.11 -KeysFolder D:\VaultKeys`. In the window: **New Vault** or
**New Vault with DR** on the Lab step.

## What it needs

- The Vault server and PACLI packages and `Vault Ansible Role-Rls-...zip` (all are in the big ZIP), and
  `license.xml`.
- Your Vault keys, made beforehand: `-KeysFolder` (in the window: **Vault keys** on the Media step) is the folder
  with `server.key`, `recpub.key`, `rndbase.dat` and `recprv.key`, or with `operator` and `master` subfolders.
  PASeasyInstall does not generate keys. A DR Vault gets the same keys.
- The Visual C++ runtimes. They are taken from the PVWA, CPM or PSM package; only a Vault on its own needs
  `VC_redist.x64.exe` and `VC_redist.x86.exe` as files.
- Two passwords to set: for the Vault users **Administrator** and **Master**. Printable ASCII without double
  quotes.

## Steps

| Step | What it does |
|---|---|
| `preflight` | Checks the server: identity, address, operating system, no Vault installed yet |
| `management-endpoint` | Registers a restricted WinRM endpoint that only the configured administrator may use |
| `prepare-paths` | Protected work folders, and a rule that limits WinRM to the controller address |
| `upload-...` | Copies the Vault server, PACLI, your four Vault keys (to a staging folder, never into `C:\Keys`), the license and the runtimes; each file is verified by its SHA-256 on the server |
| `prerequisites` | Visual C++ runtimes and a .NET check |
| `extract` | Unpacks the Vault server and PACLI |
| `install-keys` | Admits your keys into `C:\Keys` after their SHA-256 matched the files chosen on the controller, with a protected receipt. Keys already in `C:\Keys` are never replaced; a mismatch writes nothing, so the step can be retried after choosing the right folder. Key content is never logged |
| `install-server` | Runs the Vault installer silently |
| `configure-primary` | Starts the Vault services, checks that the server is up and that a sign-in with PACLI works |
| `harden-primary` | Runs the vendor's Vault hardening |
| `hardening-reboot` | Restarts the server |
| `hardening-services` | Disables the Windows update services again if Windows switched them back on during the restart, then verifies the hardening |
| `verify-primary` | After the restart: the server is up, the Vault services run, a sign-in with PACLI works |

The other servers of a lab are installed while this runs. Their registrations start when `verify-primary` has
finished. They do not wait for a [DR Vault](dr.md). With a DR Vault, the Primary also creates a small test safe
(`create-test-safe`) once the DR Vault replicates, to prove the replication.

!!! warning "3.0 preview1: vendor hardening of a new Vault does not finish"
    In 3.0 preview1 a Vault is not hardened unless you ask for it (`-Hardening`), and the steps
    `management-endpoint` and `hardening-services` are not run. With `-Hardening` the vendor hardening completes,
    but afterwards the Vault refuses the controller's WinRM sign-in, so `harden-primary` ends Unknown and the
    other servers are not registered. Install a new Vault without `-Hardening` until this is solved. The
    section below describes the behaviour of 2.x.

## After the installation

The hardened Vault server serves the Vault port 1858. Management connections are accepted only from the
controller:

- **WinRM** over HTTPS through a restricted endpoint (`PAExec.Management`), for the administrator account you
  entered. A normal remote PowerShell session to the hardened Vault is refused.
- **Remote desktop** only with the Lab profile (`Vault.AllowRDP`), and only from the controller.

To look at a Vault log from the controller:

```powershell
Get-PASRunLog -Path .\MyLab.json -Component vault -LogName italog -Credential (Get-Credential Administrator) -Tail 100
```

## Without hardening

With `-SkipHardening` (window: *Apply the vendor hardening* off) the steps `harden-primary` and
`hardening-services` do nothing; the restart still happens. The Vault is installed and works, but the server
keeps its Windows settings. For tests only.

## Limits

- Vault clusters and distributed Vaults are not supported.
- A Vault server must never be joined to a domain; PASeasyInstall refuses that.
