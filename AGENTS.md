# 3.0 preview1 — current instructions (take precedence over historical notes below)

Read `HANDOFF.md` and `Docs/ARCHITECTURE-3.0.md` first. The current lab-first refactor is executable source for local qualification, not an already qualified release. Do not invent further security policy, static controller IP restrictions, custom endpoint requirements or new abstraction layers. Hardening is opt-in except for truly necessary vendor stages. Keep secrets protected and authenticated management; do not overwrite Vault keys or repeat uncertain installers. Fix the actual failing recipe or transport, retain proven vendor workarounds, and collect live evidence. Run all validation locally; no GitHub cloud CI, publishing or release workflows. The old core remains; complete migration only by replacing old mechanisms rather than adding parallel systems. Document actual test results and outstanding gaps.

Open (2026-12-10, owner's decision: no fix in 3.0 for now): `-Hardening` of a new Vault loses WinRM to it after the vendor hardening. Read `Docs/OPEN-VAULT-HARDENING.md` (cause, the 2.x mechanism that solved it, reproduction) before working on hardening.

# PASeasyInstall: contributor and coding-agent notes

PASeasyInstall builds **CyberArk PAM self-hosted labs** (Vault, DR, PVWA, CPM, PSM, PSMP, HTML5 Gateway, PTA, AD) from one Windows
PowerShell 5.1 controller, with PowerShell commands or a desktop wizard. It is intended for labs. Production
use is at your own risk. Read `Docs/DESIGN.md` first: it explains the layout and what a run does.

## Layout

- `PASeasyInstall/` is the **one core module**. It has **no dependency**. Importing it loads no window code:
  WPF is loaded only by the window process that `Start-PASeasyInstall` starts.
- `PASeasyInstall/Desktop/` is the desktop window, opened by the public command `Start-PASeasyInstall`. There is one module.
- `Start-PASeasyInstall.ps1` at the repository root opens the desktop from a source checkout.

## Rules

- **No vendor material in the repository.** Installation media, `license.xml`, keys, recovery files, credentials
  and customer data are supplied locally by the operator. Never commit or upload them.
- **No secrets in code, logs, journals, project JSON or rendered UI text.** Passwords exist only as SecureString in
  process memory. A lab-mode password prefill may come only from `$env:PASEASY_LAB_PASSWORD`.
- **The UI calls only the public commands** listed in `PASeasyInstall/Desktop/Backend/Backend.Contract.ps1`. It never
  calls a private function and implements no installer logic. Keep the Mock backend and the contract in sync.
  It is written on WPF, which is part of Windows (no other module, no UI framework, no C# project): `Window.xaml` is the
  shell and every style, `Model.ps1` the data, `Controls.ps1` one function per kind of control and the background
  task helper, `Views.ps1` the screens, `App.ps1` the window and events. Every installer call that can take time goes
  through `Start-PASUITask`, so the window's thread never waits. The few Windows features WPF lacks (dark title bar, the
  folder dialog: Windows' file dialog with `FOS_PICKFOLDERS`) are small `Add-Type` definitions in `App.ps1`. Passwords stay in their password boxes as SecureString;
  the model only knows that one was typed.
- **One function prefix: `PAS`.** No `PASeasy`, `PAExec` or `PAE` prefixes in new function names.
- **One public command per file** in `PASeasyInstall/Public/`, named after the command, with comment-based help
  (synopsis, description, parameters, at least one example). `FunctionsToExport` in `PASeasyInstall.psd1` must
  list exactly these files. `Tests/PublicSurface.Tests.ps1` and `Tools/Check-Source.ps1` enforce it.
- **New code: one statement per line.** No `;`-joined statements, no one-line `if(){}else{}` chains. Older
  dense code is tidied only when it is changed anyway.
- **Windows PowerShell 5.1 compatibility:** files containing non-ASCII characters must be saved as UTF-8 *with* BOM.
- **The modules are not Authenticode-signed.** Every PowerShell process the toolkit starts must pass
  `-ExecutionPolicy Bypass`, which `Tests/ExecutionPolicyLaunch.Tests.ps1` enforces.
- **Never blindly rerun an installer whose outcome is uncertain.** A step that ended Failed or Unknown is not
  repeated automatically. Resume reconciles the recorded attempt; only the operator repeats a step, by name
  (`Resume-PASRun -RetryStep`).
- A successful process exit is not proof that a component works. Use the verify step and `Test-PASHealth`.
- **Three locks only** (`PASeasyInstall/Private/Engine/Locks.ps1`): run lock, target lock, Vault mutex. A
  parallel run adds only what lives inside its own controller process (`Private/Run/Lanes.ps1`): the signals
  its lanes wait for and one short-lived mutex while they prepare shared files. Do not add another
  coordination mechanism, and nothing that leaves files or outlives the controller.
- **PTA, the HTML5 Gateway and the domain steps are normal recipes** (`Recipes/Pta`, `Recipes/Html5Gateway`,
  `Recipes/ActiveDirectory`). Keep it that way: a new component gets its own small recipe folder and a type
  name, not special cases in the controller.

## Build and test

```powershell
.\Tools\Check-Source.ps1                      # parser, manifest, export list == Public folder (no remote operations)
.\Tools\Invoke-CITests.ps1                    # Check-Source, then the Pester suite (run it elevated before a release:
                                              # tests run server-side code locally; the product itself needs no elevation)
Invoke-Pester -Path .\Tests                   # Pester 5; some tests are Windows-only
.\Tools\Build-PortableRelease.ps1             # the Gallery package and the portable ZIP, under .\dist
```

Tests share `Tests/TestHelpers.ps1` (repository paths, `Import-PASTestModule`). Private functions are reached with
`InModuleScope PASeasyInstall { ... }` or `Mock -ModuleName PASeasyInstall`. `Tests/OnTarget/` holds manual checks
that run on a disposable server; the test suite does not run them. There is no GitHub CI (removed 2026-12-09, owner's decision): tests run locally, the Release workflow only builds and publishes.

Lab and end-to-end tests run on the owner's Proxmox lab: read `.claude/skills/paslab-proxmox/SKILL.md` first
(VM layout, reset/start/verify with `scripts/paslab.sh`, rebuild). Addresses and the lab password stay outside
the repository (private lab file, gitignored `.env`).

UI development without servers: `.\Start-PASeasyInstall.ps1 -Backend Mock`. The window can walk itself:
`powershell -STA -File PASeasyInstall\Desktop\App.ps1 -Backend Mock -SelfTest <scenario.json>` presses its own buttons
through UI Automation, checks what it shows and saves every screen as a PNG (see `Desktop/SelfTest.ps1`); it needs no
desktop session.

## Documentation

The site is `site-src/` (Zensical, `zensical.toml`, strict build); the command pages under `site-src/commands/`
follow the comment-based help of `PASeasyInstall/Public/*.ps1`. Check links and command names with
`python3 Tools/Check-DocLinks.py .`. The screenshots in `site-src/assets/window/` are real screens of the window,
saved by a `-SelfTest` walk (`snapshots` and `hideBadge` in the scenario): a walk with the Live backend against
lab servers for the normal path, the Mock backend for screens a good run does not show (a failed step, the
Advanced view, the accounts dialog). Use documentation addresses (192.0.2.x) or lab addresses in pictures, never
customer data. `Docs/DESIGN.md` explains the code, `Docs/VALIDATION.md` records what was tested in a lab.
