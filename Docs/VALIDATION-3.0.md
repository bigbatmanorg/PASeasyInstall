# Validation status — 3.0 preview1

Base: commit 5be061c plus the lab-first refactor (see `HANDOFF.md`). Historical results in `VALIDATION.md`
describe earlier versions. This file records what was run for 3.0 preview1, on which source, and what was not.

Controller: the owner's Windows 11 workstation, Windows PowerShell 5.1, module imported from the working tree.
Lab: Proxmox VMs restored to their `clean_os_ready` snapshots before each fresh run (Windows Server 2022 for
Vault, DR, PVWA/CPM and PSM; Rocky Linux 9 for PTA; Ubuntu 24.04 for PSMP and the HTML5 Gateway). Media: PAM
Self-Hosted 15.2 bundle; the HTML5 Gateway from the 15.0 media (the 15.2 bundle's gateway ZIP is damaged).
Vault keys: the owner's own keys folder. Every run used the Lab profile and **no** vendor hardening (the 3.0
default). No custom management endpoint, no controller address.

## Local checks

| Check | Result |
| --- | --- |
| `Tools/Check-Source.ps1` | PASS: 224 files parsed, manifest 3.0.0, 27 public commands match the Public folder; PSScriptAnalyzer 36 findings (warnings) |
| Pester, whole suite (`Tools/Invoke-CITests.ps1`), not elevated | 689 passed, 92 failed, 0 skipped. All 92 failures also fail on the unchanged 2.0.19 source in the same session (93 there). Two regression tests added afterwards (empty plan, missing `security` section) were run on their own: passed, and failed with their fix undone |
| Desktop self-test walk (Mock backend), in `UIDesktop.Tests.ps1` | Passed: hardening off by default, no controller-address field, configuration applies no vendor hardening |

The failures of the non-elevated suite need rights a normal session lacks (SeRestorePrivilege for ACL owner
tests, the CertEnroll key store). The same tests fail identically on the unchanged 2.0.19 source (`5be061c`)
in the same session. **An elevated run of the whole suite has not been done for 3.0.**

## Lab runs

| Run | Scenario | Result |
| --- | --- | --- |
| 602a3aef | Primary Vault only | Succeeded, 19 steps, 16.5 min. No hardening step, no hardening reboot, no endpoint step. `verify-primary`: 4 Vault services running, server-up record of the current boot (`Server 15.2.5`), TCP 1858 reachable from the Vault host, PACLI sign-in and session closure. The controller reached TCP 1858 too. Uploads took 13 of the 16.5 minutes (fixed below). |
| 75a583f8 | Vault + DR, PVWA with co-located CPM, PSM, PSMP, HTML5 Gateway, PTA (8 parallel lanes) | Failed in two lanes, everything else installed and verified (Primary, PVWA, CPM, PSM with its restart, PSMP, PTA with its restart, PVWA trust of PTA, test Safe). **DR**: `relay-shared-keys` could not open WinRM to the Primary while the Primary's Vault installer ran (Unknown, not repeated automatically). **Gateway**: `prerequisites` failed at once because `unattended-upgrades` held the dpkg lock on the fresh Ubuntu. Both fixed in the source (below). |
| 75a583f8, resumed | `Resume-PASRun -RetryStep dr:relay-shared-keys,labgw01:prerequisites` | Succeeded. Only the two named steps were run again; DR installed, replicated the test Safe; the Gateway installed and was registered in PVWA. `Test-PASHealth -DRCredential`: Healthy, PVWA, CPM, PSM, PSMP and PTA logged on, DR replicating. |
| 5f903a2f | Same topology as 75a583f8, all VMs restored to clean snapshots, with the fixes | **Succeeded in one pass**, 21.5 min, 128 completed events, 0 error events. No hardening or endpoint step. `Test-PASHealth -DRCredential`: Healthy (PVWA login with the pinned lab certificate, 5 of 5 components logged on, DR replicating, last cycle 2 min old). On the Gateway, apt logged "Waiting for cache lock … held by unattended-upgr" and then continued: the fix was exercised. |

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

Tests that asserted deliberately removed 2.x behaviour (mandatory hardening, Vault RDP policy, management
endpoint, controller address, connect retry budget) were updated to the 3.0 behaviour; none was skipped or
removed.

## Not verified

- Elevated run of the whole Pester suite.
- Vendor hardening (`-Hardening`): not run in the lab for 3.0.
- Separate PVWA/CPM hosts, an existing Vault without WinRM to it, Active Directory (domain modes), a second
  PVWA: not run for 3.0.
- Fault injection beyond what the runs met: wrong credentials, an unreachable server, an interrupted upload or
  worker, lost connectivity, a stalled worker. The real failures above did show actionable messages, an Unknown
  step that was not repeated automatically, and a resume that ran only the named steps.
- The desktop window against the Live backend.
- Standard WinRM from a second controller.
