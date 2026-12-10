# PASeasyInstall 3.0 preview1 — local qualification handoff

This is a full source checkout derived from 5be061c, with an incremental lab-first refactor already applied. It is not a verified release or a completed replacement of the entire engine. Do not present it as such. Start with the actual code and run it; avoid redesigning the whole installer again before qualifying the first scenario.

Qualification status (2026-12-10): the elevated test suite passes (788/0/0), and without hardening every lab
scenario run passed (full lab with DR, AD, separate hosts and a second PVWA, existing Vault, injected faults).
With `-Hardening` a new Vault cannot be finished: the vendor hardening takes away WinRM for the built-in
Administrator, and the restricted endpoint 2.x used for that is no longer in the plans. Owner's decision
(2026-12-10): no fix in 3.0 for now, `-Hardening` of a new Vault is unsupported; details in
`Docs/OPEN-VAULT-HARDENING.md`.
Run ids, times, fixes and what is not verified: `Docs/VALIDATION-3.0.md`.

## Start here (Windows PowerShell 5.1 controller)

Extract into a new directory. Do not overwrite an active v2 checkout or reuse v2 frozen run directories. Use clean disposable VMs for the first qualification. Vendor media, keys and credentials are supplied locally, never committed. Isolate the network; management ports must not be exposed outside the lab.

```powershell
Set-Location <extracted-directory>
.\Tools\Check-Source.ps1
.\Start-PASeasyInstall.ps1 -Backend Mock
.\Start-PASeasyInstall.ps1
```

The `.cmd` launcher is also included. For automated runs import the module by its local manifest path, not a previously installed Gallery version. `Get-Command Install-PASVault -Syntax`, `Get-Command New-PASLabConfiguration -Syntax` and `Get-Command Invoke-PASRecipe -Syntax` show the actual current surface. `-Hardening` opts in; omit it for the first run. Legacy `-SkipHardening` remains accepted. Do not use legacy security profiles as new policy settings.

## First qualification, mandatory

1. Run parser/module/export checks. Fix actual parse/import issues first. The historical tests assert some deleted behavior (mandatory hardening, custom endpoints, security overrides, stage counts, old retry behavior); update only assertions that conflict with an intentional change. Do not simply exclude all failing tests.
2. Run Pester locally with `Tools/Invoke-CITests.ps1`; inspect each failure. Run mock desktop and existing UI automation. Verify hardening defaults off and no workstation IP field.
3. Read `.claude/skills/paslab-proxmox/SKILL.md` if present, plus `LabValidation/README.md`. Use the owner's authorized lab only. Restore clean Windows VM snapshots. Keep prior run logs, do not delete real installed data or overwrite existing Vault keys.
4. Install primary Vault only; record elapsed time, events, vendor logs, TCP 1858 and authenticated health. Check no hardening step or hardening reboot and no new custom endpoint. Check standard WinRM from a second authorized controller if available.
5. Restore clean targets and run Vault + PVWA + co-located CPM. Confirm actual registrations and product health; inspect parallel progress and host exclusion. Then test separate hosts and existing Vault without WinRM to the Vault.
6. Qualify DR, PSM (including mandatory reboot continuation), PSMP, PTA, HTML5GW and optional AD, following the original vendor recipes and historical validation scenarios. Verify all real product integration checks.
7. Inject failed credentials, unavailable server, interrupted worker/upload, lost connectivity and stalled worker. Verify the error is actionable, the remote job is not duplicated and logs survive. Do not rerun unknown registration or key installation blindly. Use resume, or explicitly inspect the target and reset a disposable VM.
8. Qualify vendor hardening separately only after functional installation succeeds. Check vendor-required ordering and management recovery. A failure is not evidence that the actual Vault installation failed. If recovery cannot reconnect, inspect target console and collect vendor logs.

## Debugging

Use `Get-PASRun`, `Get-PASRunEvent`, `Get-PASRunLog`, `Export-PASDiagnostics`, and `Test-PASHealth` (see command help). Windows worker logs remain in their per-attempt directories, even if a worker fails. For disconnected workers use the VM console; inspect scheduled tasks, status.json, stdout.log, vendor installer logs, services, listeners and firewall state. Never export raw passwords, keys, or unreviewed vendor logs. `Invoke-PASRecipe` can execute a single shipped PowerShell recipe on an idle target with the actual native parameters. Use it for targeted troubleshooting, not concurrent with the controller.

## Remaining work — explicit gaps, not completed features

- The old lane scheduler, pinned recipe payloads, durable verifier, multiple internal configuration representations and run-state format still exist. The proposed full central scheduler and unified recipe contract are not implemented. Do not add a competing engine alongside them. Replace only after core lab scenarios pass, with one active implementation and equivalent functional tests.
- Batch transfer/caching, full bounded wall-clock timeouts on every SSH/WinRM operation, independent recovery watchdog, unified diagnostics collector and all-component network readiness are incomplete. Windows registration now probes TCP 1858; Linux relies on existing vendor registration checks. The existing remote job metadata and ownership checks are retained to avoid duplicate installation.
- Some old policy helpers and documentation are still in the tree. The normal workflow no longer dispatches the custom endpoint or custom hardening service policy. Remove remaining unused policy code only after checking static references and qualification. Do not reintroduce a mandatory source-IP policy.
- Direct execution is available for targeted local troubleshooting, but existing persistent task contexts for installer, certificate, extraction and TLS operations are deliberately retained pending qualification. This preserves vendor execution identity and avoids introducing untested behavior.
- No PowerShell parser, Pester, WPF or actual CyberArk execution was available when preparing the preview. Static Python/package checks are not a substitute. See Docs/VALIDATION-3.0.md.

## Agent output required

Return exact source fixes, actual test results (not planned results), run IDs, per-stage elapsed times, sanitized failure evidence, remaining limitations and a freshly built portable ZIP. Do not use cloud CI. Use `Tools/Build-PortableRelease.ps1` only after local checks pass. The end goal is a small, reliable installer, not an orchestration framework.
