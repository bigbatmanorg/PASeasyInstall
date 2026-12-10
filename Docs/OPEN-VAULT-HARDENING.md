# Open issue: a hardened Vault cannot be managed in 3.0 preview1

Status: **open**. Found 2026-12-10 in lab run a16dd69a. Owner's decision (2026-12-10): 3.0 stays without a fix
for now; vendor hardening of a new Vault (`-Hardening`) is not supported until this is solved. The owner
believes an earlier version solved it; the leads below point to where.

## What happens

`New-PASLabConfiguration -Hardening` (window: Advanced, "vendor hardening" on) with a new Vault, PVWA with CPM
and PSM. The Vault installs, then `harden-primary` runs the vendor tool `CAVaultHarden.exe StandardVault`.

- The vendor hardening **completes**: its log ends "Hardening process was completed successfully!", all seven
  modules hardened (services, network devices, group policy, local users, audit policy, firewall, registry).
  The Vault services (PrivateArk Server, Database, Logic Container) run.
- 9 s after the step started, every WinRM status poll to the Vault failed: "Connecting to remote server …
  failed … Access is denied". WinRM still listens on 5986; the sign-in is refused.
- After 60 s without management `harden-primary` became **Unknown** ("management unavailable for 60 seconds;
  remote attempt … may still be running") and the run stopped. PVWA (whose own hardening Succeeded), CPM and PSM
  were waiting for the Vault and never registered. The steps after it (`hardening-reboot`, `verify-primary`)
  did not run.
- A resume cannot help: every later Vault step needs the same WinRM sign-in.

## Cause

Read on the Vault through the Proxmox guest agent (`qm guest exec`), because WinRM was refused:

| Setting after the vendor hardening | Value |
| --- | --- |
| `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\FilterAdministratorToken` | 1 |
| `…\LocalAccountTokenFilterPolicy` | 0 |
| `EnableLUA` | 1 |
| `SeNetworkLogonRight` | Administrators (S-1-5-32-544) |
| `SeDenyNetworkLogonRight` | Guests (S-1-5-32-546) |

With `FilterAdministratorToken=1` the built-in Administrator (RID 500) gets a filtered, non-admin token over the
network, like any other local account under `LocalAccountTokenFilterPolicy=0`. The standard
`Microsoft.PowerShell` endpoint requires an administrator token, so it refuses the session. The network logon
right itself is still granted. `Recipes/Vault/Tasks/Common/Recover-Management.ps1` (the step's RecoveryScript)
repairs only the HTTP.sys binding, the WinRM service and the captured listeners, not this.

Weakening the vendor settings (setting `LocalAccountTokenFilterPolicy=1` or `FilterAdministratorToken=0`) would
undo part of the hardening; 2.x explicitly checked that this never happens (`Verify-Hardening.ps1`:
"FilterAdministratorToken not 1", "LocalAccountTokenFilterPolicy weakened").

## How 2.x solved it (leads)

Last 2.x commit: `5be061c` (2.0.19). There, the Vault was hardened by default and stayed manageable:

1. **A restricted WinRM endpoint that runs as a virtual account.** Step `management-endpoint`, first in the
   Vault workflows, ran `Recipes/Vault/Tasks/Common/Register-ManagementEndpoint.ps1` (still in the tree). It
   registers a session configuration with `-RunAsVirtualAccount`, whose security descriptor allows only the
   configured management account. A session through it runs as a temporary virtual administrator, so the
   filtered token does not matter and the vendor settings stay as they are. Verified by
   `Recipes/Vault/Tasks/Common/Verify-ManagementEndpoint.ps1`; tests in `Tests/ManagementEndpoint.Tests.ps1`.
2. **The controller used that endpoint first.** In `5be061c`:
   - `Private/Config/Planning.ps1` (around lines 489 and 681):
     `ConfigurationName = @('PASeasyInstall.Management', 'PAExec.Management', 'Microsoft.PowerShell')`, and the
     component setting `ManagementEndpoint = 'PASeasyInstall.Management'`.
   - `Private/Media/VaultProfile.ps1` (lines 128–145): Vault and DR targets with
     `ConfigurationName = @('PAExec.Management', 'Microsoft.PowerShell')` and `Endpoint = 'PAExec.Management'`.
   - `Private/Engine/Adapters.ps1` tries the names in order (a preferred restricted endpoint, then fallbacks).
3. **Windows components** had the same mechanism: `Recipes/WindowsComponent/PrepareManagement.ps1` and
   `VerifyManagement.ps1`.
4. **`hardening-services`** (`Recipes/Vault/Tasks/Vault/Restore-HardenedServices.ps1`, verify
   `Verify-Hardening.ps1`) disabled the Windows update services again after the hardening restart.
5. The user documentation of that behaviour is still in `site-src/components/vault.md` ("After the
   installation": WinRM over HTTPS through the restricted endpoint `PAExec.Management`; a normal remote
   PowerShell session to the hardened Vault is refused).
6. 2.x lab records in `Docs/VALIDATION.md` include hardened runs (for example S06, the hardening verifier
   interruption, run 440d8cd1).

## Where 3.0 removed it

- `Private/Engine/Manifest.ps1` (around line 37): when the Vault settings contain `Hardening`, the steps
  `management-endpoint` and `hardening-services` are always filtered out, also with `-Hardening`.
- `Private/Config/Planning.ps1` (around lines 481 and 516) and `Private/Media/VaultProfile.ps1`:
  `ConfigurationName = @('Microsoft.PowerShell')` only, `ManagementEndpoint = 'Microsoft.PowerShell'`.
- `Docs/ARCHITECTURE-3.0.md`: "standard WinRM endpoints are used. Custom endpoint provisioning and
  hardening-specific service enforcement are excluded from active plans."

A likely fix direction (not decided, not implemented): when a Vault is hardened, plan `management-endpoint`
before `harden-primary` and prefer that endpoint in `ConfigurationName`, keeping standard WinRM for unhardened
labs. Check the same question for the DR Vault and for hardened Windows components.

## Reproduce

1. Restore labvault01, labpvwa01 and labpsm01 to `clean_os_ready` and start them. Restart them once if the
   preflight reports a pending restart (pending file rename operations right after the restore).
2. `New-PASLabConfiguration … -Hardening` with a new Vault, PVWA + CPM and PSM, then `Install-PASLab`, or the
   window with Advanced options and vendor hardening on.
3. Expected today: `harden-primary` Unknown about 70 s after it started, the event journal of the Vault target
   showing repeated `DetachedPollError` "Access is denied". `Get-PASRunEvent -RunId <id> -Failed` shows it.
4. Inspect without WinRM: `qm guest exec <vmid> -- powershell -NoProfile -Command "<command>"` on the Proxmox
   node, or the VM console.

Evidence of run a16dd69a (journals, walk log and screenshots) is kept by the owner outside the repository.
After that run labvault01 is hardened, and labpvwa01 and labpsm01 are partly installed; restore them before the
next test.
