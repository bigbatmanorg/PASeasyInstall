# 3.0 preview1: lab-first implementation and migration boundary

The approved architecture is a small deterministic dependency scheduler, direct execution for ordinary tasks, persistent remote jobs only when needed, independently executable recipes, one configuration and JSON journal, live logs and actual-state recovery. The preview is an incremental migration, not the finished architectural replacement. The existing proven installation engine is retained while its most problematic ordinary path is simplified.

## Active path

Desktop or public commands -> configuration normalization -> generated plan -> existing bounded parallel lanes -> recipe execution -> existing verification -> journal and events. Windows targets use standard authenticated WinRM; Linux continues to use the original SSH transport. The original host exclusion and registration serialization remain. A component's registration is gated on Vault readiness and existing vendor dependencies. No worker should wait indefinitely; status queries now use a shorter management retry budget, and actual installer time remains recipe-specific.

## Changes in this checkout

- New configurations default to no vendor hardening; `execution.hardening` is the canonical new user option. The old schema and old CLI parameters remain for compatibility, not as user-facing security policies. Existing explicit legacy hardening overrides can be recognized by normalization; verify imported configurations in the UI.
- Vault controller IP is no longer mandatory, and standard WinRM endpoints are used. Custom endpoint provisioning and hardening-specific service enforcement are excluded from active plans. No workstation-based RDP policy is applied. Existing authenticated listeners are captured for recovery; recovery can reopen captured management ports from lab sources when required. Never deploy this configuration on an untrusted network.
- Optional hardening stages and their reboots are removed from ordinary plans. Required vendor continuations remain. No automatic rewriting of vendor procedures.
- Primary readiness checks TCP 1858 and PACLI authentication on the configured address. A Windows component checks TCP 1858 from its own target before registration. Local Vault readiness is not proof of connectivity from all remote networks.
- WinRM opening defaults 10 seconds, operation defaults 30 seconds; status query uses a 10-second job wait, 2-second poll interval, 60-second disconnected observation window. These are intended bounds, not guaranteed end-to-end wall-clock deadlines; connection, cleanup and native operations can still exceed them. Long installers keep their recipe timeouts.
- Windows task host appends redacted stream output to stdout.log during execution, and the monitor surfaces recent output as events. Vendor processes may buffer output themselves; existing vendor log files remain essential. The controller result preview remains capped. Full remote vendor-log export is not implemented.
- Resume avoids repeating obsolete intermediate postconditions, preserves transfer and final-check revalidation, protects unknown worker outcomes and can retry interrupted content transfers. PSM no-op continuation passes are skipped when the previous structured result explicitly says reboot not required. Existing unknown-outcome locks remain deliberately conservative.
- `Invoke-PASRecipe` executes shipped PowerShell recipe code on the current target without the deployment scheduler, including reviewed inline Vault helpers. It takes the recipe's native parameter hashtable; it is not a new generalized workflow interface.

## Target after qualification

Replace existing lanes with one ready-operation queue and bounded runspace pool, one per-host mutation resource plus required Vault registration serialization. Make all recipes self-contained, use direct execution for operations proven to tolerate it, collapse redundant verification and configuration representations, batch media staging, and use actual state reconciliation for resume. Preserve native vendor ordering, keys, DR replication, PSM continuations, trust bundle handling, isolated WinRM uploads and all functional checks. No new runtime or cloud infrastructure. Old architecture documentation is historical where it conflicts with this file.
