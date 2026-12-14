# Validation status — 3.0 preview1

Base: commit 5be061c plus the lab-first refactor (see `HANDOFF.md`). Historical results in `VALIDATION.md`
describe earlier versions. This file records what was run for 3.0 preview1, on which source, and what was not.

Controller: the owner's Windows 11 workstation, Windows PowerShell 5.1, module imported from the working tree.
Lab: Proxmox VMs restored to their `clean_os_ready` snapshots before each fresh run (Windows Server 2022 for
Vault, DR, PVWA/CPM and PSM; Rocky Linux 9 for PTA; Ubuntu 24.04 for PSMP and the HTML5 Gateway). Media: PAM
Self-Hosted 15.2 bundle; the HTML5 Gateway from the 15.0 media (the 15.2 bundle's gateway ZIP is damaged).
Vault keys: the owner's own keys folder. Every run used the Lab profile and **no** vendor hardening (the 3.0
default), except the hardening walk a16dd69a. No custom management endpoint, no controller address.

**Summary:** without hardening, every scenario that was run installs and passes `Test-PASHealth`, and every
injected fault stopped safely and was recovered with `Resume-PASRun`. **With `-Hardening` a new Vault cannot be
finished**: the vendor hardening completes, but the controller loses WinRM to the Vault (see "Vendor hardening").

## Local checks

| Check | Result |
| --- | --- |
| `Tools/Check-Source.ps1` | PASS: 224 files parsed, manifest 3.0.0, 27 public commands match the Public folder; PSScriptAnalyzer 36 findings (warnings) |
| Pester, whole suite (`Tools/Invoke-CITests.ps1`), not elevated | 689 passed, 92 failed, 0 skipped. All 92 failures also fail on the unchanged 2.0.19 source in the same session (93 there). Two regression tests added afterwards (empty plan, missing `security` section) were run on their own: passed, and failed with their fix undone |
| Desktop self-test walk (Mock backend), in `UIDesktop.Tests.ps1` | Passed: hardening off by default, no controller-address field, configuration applies no vendor hardening |
| Pester, whole suite (`Tools/Invoke-CITests.ps1`), **elevated**, on the final source of this round | First run: 781 passed, 1 failed (a stale version 1 workspace fixture, fixed below). Final run: Check-Source PASS (226 files), **788 passed, 0 failed, 0 skipped**, 217 s |
| Documentation link and command-name check (`Tools/Check-DocLinks.py`, Python 3.12 via uv) | 0 problems, after the command pages were regenerated |

The failures of the non-elevated suite need rights a normal session lacks (SeRestorePrivilege for ACL owner
tests, the CertEnroll key store); the elevated run passes all of them.

Why the tests need elevation although the product does not: installing a lab needs no elevation on the
controller. Every lab run above was started from a normal, non-elevated PowerShell; the controller only opens
WinRM and SSH sessions and signs in on the servers with their own administrator or root account. Many tests,
however, run the **server-side** code on the controller to check it without a lab: setting a file's owner to
SYSTEM and protecting folders, the detached runner that starts work as a SYSTEM scheduled task, certificates in
the machine store, and recipe checks that require an administrator. On a real run these execute on the target
with its administrator account; in a test they need the same rights on the controller. Hence the suite is run
elevated once per release gate (`AGENTS.md`); a non-elevated run cannot exercise those tests.

## Lab runs

| Run | Scenario | Result |
| --- | --- | --- |
| 602a3aef | Primary Vault only | Succeeded, 19 steps, 16.5 min. No hardening step, no hardening reboot, no endpoint step. `verify-primary`: 4 Vault services running, server-up record of the current boot (`Server 15.2.5`), TCP 1858 reachable from the Vault host, PACLI sign-in and session closure. The controller reached TCP 1858 too. Uploads took 13 of the 16.5 minutes (fixed below). |
| 75a583f8 | Vault + DR, PVWA with co-located CPM, PSM, PSMP, HTML5 Gateway, PTA (8 parallel lanes) | Failed in two lanes, everything else installed and verified (Primary, PVWA, CPM, PSM with its restart, PSMP, PTA with its restart, PVWA trust of PTA, test Safe). **DR**: `relay-shared-keys` could not open WinRM to the Primary while the Primary's Vault installer ran (Unknown, not repeated automatically). **Gateway**: `prerequisites` failed at once because `unattended-upgrades` held the dpkg lock on the fresh Ubuntu. Both fixed in the source (below). |
| 75a583f8, resumed | `Resume-PASRun -RetryStep dr:relay-shared-keys,labgw01:prerequisites` | Succeeded. Only the two named steps were run again; DR installed, replicated the test Safe; the Gateway installed and was registered in PVWA. `Test-PASHealth -DRCredential`: Healthy, PVWA, CPM, PSM, PSMP and PTA logged on, DR replicating. |
| 5f903a2f | Same topology as 75a583f8, all VMs restored to clean snapshots, with the fixes | **Succeeded in one pass**, 21.5 min, 128 completed events, 0 error events. No hardening or endpoint step. `Test-PASHealth -DRCredential`: Healthy (PVWA login with the pinned lab certificate, 5 of 5 components logged on, DR replicating, last cycle 2 min old). On the Gateway, apt logged "Waiting for cache lock … held by unattended-upgr" and then continued: the fix was exercised. |
| fc555a3c | S04: Primary Vault, PVWA with co-located CPM, PSM, a new forest on a separate domain controller (`-DomainMode New`) | Succeeded, 20.2 min. Forest created, PVWA and PSM joined with their restarts, the Vault stayed in its workgroup. `Test-PASHealth`: Healthy, 3 of 3 components logged on. |
| cfcccedb | S05: Primary Vault, two PVWAs on separate hosts, two CPMs (one co-located, one on its own host), PSM | Succeeded, 18.6 min. The Vault lock let one registration sign in at a time (PVWAs first, then the CPMs, then PSM). `Test-PASHealth`: Healthy, 5 of 5 components logged on (two PVWA application users, `PasswordManager`, `PasswordManager2`, PSM). |
| c924e3be | Existing Vault (no Vault target, no WinRM to it), PSMP, with the server's root password wrong | Failed before any installation step: "Password sign-in to root@… failed …" (message made clearer afterwards, below). Password corrected, `Resume-PASRun` without `-RetryStep`: Succeeded; `Test-PASHealth` shows the PSMP logged on. |
| — | A server that does not answer (a stopped VM as PSM) | Refused before anything started: "Nothing was started. These servers do not answer: … no answer on WinRM HTTPS port 5986." |
| 5a508807 | Existing Vault, PSMP on the Gateway VM. Controller process killed during `media-upload` | `Get-PASRun`: Interrupted ("The controller process ended without recording an outcome"). Resume repeated the upload (SHA-256 verified) and continued. The orphaned `scp.exe` of the killed controller finished its copy on its own (see Known limitations). |
| 5a508807 | Same run: the VM's network link cut for 13 s during `install` | The installer had finished; the cleanup of its check task could not be confirmed: `install` Unknown, not repeated. A plain `Resume-PASRun` (no `-RetryStep`) reconciled the recorded attempt: Succeeded, **one** installer launch in the journal. The hint printed after the stop proposed `-RetryStep`, which would have run the installer again: fixed (below). |
| ef12efec | Existing Vault, PSMP. The VM suspended for 92 s during `install` (stalled worker) | After 60 s without management: `install` Unknown, "remote attempt … may still be running". Plain resume: the attempt was reconciled as Succeeded, **one** installer launch. |
| 818f4f57 | S08: PSMP, `Stop-PASRun -Force` during `install` | Run Abandoned, controller stopped, the target lock kept ("a stopped controller does not prove detached workers have stopped"). A new run on the same server (c15f06b9) was Blocked and named the owning run. After restoring the VM: `Stop-PASRun -ReleaseLocksAfterReset -CredentialMap` first failed on this PC (two `ssh.exe` on PATH, fixed below), then completed ("There was no lock on the server": the snapshot had removed it). |

Lane times of 5f903a2f (parallel, wall clock 21.5 min): Primary 11.2 min (server upload 405 s, installer
132 s), DR 14.3 min (installer 146 s, first replication 18 s), PVWA 11.8 min, CPM 3.5 min (starts after PVWA),
PSM 14.5 min (vendor passes with restart), PSMP 15.7 min, PTA 17.1 min (with restart), Gateway 6.3 min.
Most of the `register` times (PSMP 786 s, PTA 630 s) is waiting for the Vault: registrations sign in one at a
time.

Both Vault installers (Primary and DR) make WinRM unavailable for some seconds: every run logged one
"status query exceeded 10 seconds" warning during `install-server`; the status poll recovered each time.

## Source fixes made during qualification

| Problem seen | Fix | Test |
| --- | --- | --- |
| Uploads protected the whole `%TEMP%` folder (re-stamping its ACL over every entry: 9–40 s per upload, and the user's temp folder lost its inherited permissions) | Each upload works in a fresh folder of its own, protected and removed afterwards (`Private/Engine/Adapters.ps1`) | `IsolatedUpload.Tests.ps1` |
| A configuration without a `security` section stopped planning under strict mode | `Private/Config/Planning.ps1` reads the overrides with a default | `Planning.Tests.ps1` |
| A join-only or empty plan failed to bind `PlanItems` | `[AllowEmptyCollection()]` in `Private/Run/Lanes.ps1` | `Lanes.Tests.ps1` |
| `verify-primary` threw inside the PACLI block when TCP 1858 was closed | TCP 1858 is checked first and reported as a normal issue (`Test-PAVaultTcpPort`) | `VaultPacliRecipes.Tests.ps1` |
| DR key relay raced the Primary's Vault installer (run 75a583f8) | `primary-keys` is published by `install-server`, not `install-keys` (Vault primary workflows) | `StageCatalog.Tests.ps1` |
| Gateway apt calls failed on the dpkg lock of a fresh Ubuntu (run 75a583f8) | `apt-get -o DPkg::Lock::Timeout=600` in `Recipes/Html5Gateway/Task.sh`, as the PSMP recipe already did | `LinuxRecipeApt.Tests.ps1` |
| `-ControllerAddress` help still said it was needed | Help and command pages say it is a legacy parameter | — |
| Examples in the docs, the README and the generated command pages still passed `-ControllerAddress`; the generator's intro example lacked `-KeysFolder` | Examples without it; `Tools/Build-CommandPages.py` writes `-KeysFolder`; command pages regenerated | Doc link check |
| After a step of unknown outcome, `Wait-PASRun` proposed `-RetryStep`, which repeats the action (run 5a508807: the installer had already finished) | The hint proposes a plain resume for an Unknown step, and `-RetryStep` only after the operator checked the server (`Get-PASResumeHint`); the window makes "Continue the installation" its main button for an unclear result | `ResumeHint.Tests.ps1`, `UIDesktop.Tests.ps1` |
| `Stop-PASRun -ReleaseLocksAfterReset` on a Linux server failed with "The system cannot find the file specified" when Git for Windows and Windows OpenSSH were both on PATH | The first `ssh`/`scp` on PATH is used, as cmd.exe finds it for the sign-in steps (`Get-PASSshExecutable`) | `SshExecutable.Tests.ps1` |
| A wrong Linux password gave "the server may refuse password logins" | The message names both causes: a wrong password, or password logins refused for that account | — |
| `VaultWorkspace.Tests.ps1` used a version 1 workspace marker; 3.0 writes and requires version 2 (the one elevated failure) | Fixture updated to the version 2 marker | Elevated run |

Tests that asserted deliberately removed 2.x behaviour (mandatory hardening, Vault RDP policy, management
endpoint, controller address, connect retry budget) were updated to the 3.0 behaviour; none was skipped or
removed.

## Vendor hardening and the desktop window against the Live backend (a16dd69a)

The desktop window walked itself (`-SelfTest`, Live backend) through a new lab with Advanced options and
"vendor hardening" switched on: Vault, PVWA with CPM, PSM. The first attempt stopped correctly at the server
check: two VMs freshly restored from their snapshots reported a pending restart (pending file rename
operations); after restarting them the walk passed 46 checks up to and during the installation.

- Vault: installed, then `harden-primary` ran the vendor `CAVaultHarden.exe StandardVault`. Its log ends with
  "Hardening process was completed successfully!", all seven modules hardened; the Vault services run.
- PVWA: its hardening stage Succeeded. PSM: installed with its vendor restarts.
- **Failed:** 9 s after the vendor hardening started, WinRM to the Vault refused the sign-in ("Access is
  denied"); after 60 s `harden-primary` became Unknown and the run stopped. PVWA, CPM and PSM never registered.
  Cause (read on the VM through the Proxmox guest agent): the vendor hardening sets `FilterAdministratorToken=1`
  with `LocalAccountTokenFilterPolicy=0`, so the built-in Administrator gets a filtered token over the network
  and the standard `Microsoft.PowerShell` endpoint refuses it. `Recover-Management.ps1` repairs listeners and the
  WinRM service, not this. 2.x avoided it with a restricted endpoint that runs as a virtual account
  (`Recipes/Vault/Tasks/Common/Register-ManagementEndpoint.ps1`, still in the tree), which 3.0 removed from active
  plans. **Owner's decision (2026-12-10):** 3.0 stays without a fix for now; `-Hardening` of a new Vault is not
  supported until it is solved. Cause, 2.x leads and reproduction: `Docs/OPEN-VAULT-HARDENING.md`.

## Fixes from the code review of 2026-12-14 (local checks only, no lab run)

The lab was not available. Nothing below was run against a server; the recipe changes in particular are
checked by reading and by running the changed shell lines on this controller, not on a PTA or gateway server.

| Fix | Test |
| --- | --- |
| `-Hardening` with a new Vault gives a warning that names the open problem (`Docs/OPEN-VAULT-HARDENING.md`); it is not refused | `LabFirstDefaults.Tests.ps1` |
| `-SecurityProfile Secure` gives a warning that it is not applied; the help says so | `LabFirstDefaults.Tests.ps1` |
| PTA verify: a refused connection no longer ends the retry loop (`pipefail`) | `LinuxRecipeChecks.Tests.ps1` (text) |
| PTA: the passwords are no longer arguments of `sed` when the log excerpt is cleaned | `LinuxRecipeChecks.Tests.ps1` (text) |
| HTML5 Gateway: an image without a readable SHA-512 file is refused (it was accepted) | `LinuxRecipeChecks.Tests.ps1` (text) |
| HTML5 Gateway: `apt-get install` with `--no-upgrade`, `NEEDRESTART_SUSPEND=1` and the needrestart exemption | `LinuxRecipeChecks.Tests.ps1` (text) |
| Gateway registration: a PVWA application pool restart that failed is repeated on the next run | `GatewayRegistration.Tests.ps1` (the script runs with a pretended Vault and IIS) |
| Window: the Advanced settings are locked during the server check; review and confirmation show the planned lab | `UIDesktop.Tests.ps1` |
| Window: the server check and the reads of a run are given up after a time limit instead of locking the window | `UIDesktop.Tests.ps1` |
| Window: a hardened run is counted against the steps with hardening (`Get-PASRun` returns `Hardening`) | `UIDesktop.Tests.ps1`, Mock walk with hardening: 28 of 28 steps |

Checks on this source: `Tools/Check-Source.ps1` PASS (228 files, 36 analyzer warnings). Pester, whole suite,
not elevated: 713 passed, 92 failed; the same suite on the unchanged commit abd593f in the same session:
696 passed, 92 failed, the same 92 tests (they need elevation, see above). The 17 added tests pass. The
elevated suite was not run. `Tools/Check-DocLinks.py`: 0 problems after the command pages were regenerated.

## The window in three steps (2026-12-14, simulated installer only, no lab run)

The window was reordered: Lab, Media, Servers and install. The Media step lists what the chosen lab needs, the
Servers step takes one account for all servers of a kind, the review page is merged into the Servers step (the
summary and **Install the lab** appear on it when the server check passed), and the Advanced switch is replaced
by a "More options" line on the page it belongs to. The lab was down, so nothing here ran against a server.

| Checked | How |
|---|---|
| The walk through all three steps to a finished and checked lab, with a new domain and the accounts dialog | `UIDesktop.Tests.ps1` (the window walks itself with the Mock backend) |
| Model and screens of the new flow: what a lab needs from the media, shared accounts, ready-to-install and its invalidation, activity lines with durations, the PVWA address, More options | `UIDesktop.Tests.ps1`: 105 passed with `UIMockLanes.Tests.ps1`, 0 failed |
| Ten Mock walks, each `Passed = True`: default lab, with hardening, failed step and retry, two PVWA and two PSMP (one account per kind), new domain, window 520 x 380, a server that does not answer, stopped by the user, accounts forgotten, stop before installing | `Invoke-PASUIDevSelfTest`, screens read |
| Three more Mock walks for the documentation pictures (normal path, failed step, a failed PSMP left out) | the same, `hideBadge`, media under a neutral drive letter |

Found by the walks and fixed: the domain controller of a new domain did not get the password typed for all
Windows servers (the server check asked for it again); the suite's own walk now has a new domain.

An independent review of the change (read-only, another agent) found, and these are fixed with a test each: a
server check that was still running when the user left the step could make an older plan installable (its
result is now thrown away, and a media scan that ends late clears the check too; covered by a step of the walk);
after opening a lab file the account for all servers had no effect, because every server carried its own
(`Set-PASUISharedFromSlots`); a step that ended Unknown stayed "running" in the activity list, and a skipped
step had two lines. Found by the review, older than this change and not fixed: opening a lab file does not
restore the domain choice or the domain controller's line (`Set-PASUILabFromFile`); **Save the lab file...**
pressed while a check lays out its plan can make that check fail; the handler for the removed field
`f-controller` in `App.ps1` is dead code.

Checks on this source: `Tools/Check-Source.ps1` PASS (228 files, 36 analyzer warnings, as before). Pester, whole
suite, not elevated: 720 passed, 92 failed, the same 92 tests in the same nine files as before (they need
elevation; none is a test of the window). `Tools/Check-DocLinks.py`: 0 problems. The site was not built.

Not verified for this change: the Live backend and real servers, a lab with a new Vault past the Media step
(the simulated installer's media has no Vault response template, so its plan check stops there, as before), the
elevated suite, other display scaling than 150 %, Windows Server as the controller. The pictures in
`site-src/assets/window/` are from Mock walks and show a lab on an existing Vault; take the normal path again
with the Live backend when the lab is up. Known gap: the Media step cannot see the extra files a new Vault needs
(response templates, VC++ 2013 from the "Vault Ansible Role" ZIP); a missing one is reported by the plan check
on the Servers step, after the passwords were typed.

## Known limitations found

- A killed controller does not stop its `scp.exe` child: the orphan finishes its copy (run 5a508807). The
  resumed upload overwrites it with the same bytes and verifies the SHA-256, so nothing is corrupted. A Job
  Object around the child would stop it with the controller; not done.
- An Unknown caused only by an unconfirmed cleanup of a finished check (run 5a508807) is very conservative: the
  operator has to resume, although the action itself had succeeded.
- Uploads over WinRM run at about 1–1.7 MB/s (476 MiB Vault server package: 545 s, PSM package: 330 s); they
  are the longest part of a Vault lane. Repeated uploads are skipped when the target already has the same
  SHA-256 (`TransferSkipped`).

## Not verified

- Vendor hardening to the end, the hardened Vault's health, and the hardening of CPM and PSM (run a16dd69a
  stopped before them).
- A new run on a server whose lock was released, after `Stop-PASRun -ReleaseLocksAfterReset` (the release was
  run, the lock was already gone with the snapshot).
- The DR Vault with `-Hardening`; AD with an existing domain (`-DomainMode Existing`).
- Standard WinRM from a second controller.
