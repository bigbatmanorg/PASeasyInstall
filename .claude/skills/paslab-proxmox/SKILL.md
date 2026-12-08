---
name: paslab-proxmox
description: Run the PASeasyInstall test lab on the owner's Proxmox cluster - list, reset to clean snapshots, start/stop, verify WinRM/SSH access with the lab password, rebuild the 11 lab VMs from templates, or tear them down. Use before any lab or end-to-end test of PASeasyInstall, or when asked to "connect to Proxmox" or "prepare the lab".
---

# PASeasyInstall lab on Proxmox

Development tool only. Nothing here ships in the module or the portable ZIP.

## Where the facts live (never in this repository)

| Fact | Where |
| --- | --- |
| Proxmox node SSH targets, subnets, the live VM table | `~/.config/agents/LOCAL_ENVIRONMENT.private.md`, section "PASeasyInstall lab" |
| Lab password (every lab account) | `labPassword=` in the repository's `.env` (gitignored) |
| SSH key to the nodes and to `labadmin` | `~/.ssh/id_ed25519` |
| Each VM's IP address | the VM's Proxmox description, `PASeasyInstall lab: <role> (<ip>)` |

Read the private file first. Never copy addresses, host names or the password into committed files, logs,
reports or chat. Pass the password only through stdin or the askpass helper, never as a command argument.

## Safety

- Touch only VMs tagged `paslab`. Before a destroy or rollback, list them and check name and tag.
- Destroying VMs, deleting templates or snapshots: confirm the exact list with the user first.
- Templates 9000/9001 are the bases of the Windows linked clones: never delete them while the lab exists.
- The shared DEV VMs (private file) are not lab VMs; never stop them without asking.

## The lab

Node A = the node with more free RAM, node B = the other one, which also runs the shared DEV VMs (16 GB). Which
real node is A or B is in the private file.
IPs: `<node subnet>.<octet>` (subnets in the private file); gateway and DNS are `.1`. The subnets route to each
other. Windows: workgroup, `.\Administrator`, WinRM HTTPS 5986 (self-signed cert for the computer name), RDP on.
Linux: `root` with password SSH allowed (`/etc/ssh/sshd_config.d/01-install.conf`), `labadmin` with password +
key and passwordless sudo; `jq`, `unzip`, `qemu-guest-agent` installed. Every VM has snapshot `clean_os_ready`
(taken stopped, after access was verified); the lab is left stopped.

| ID | Name | Node | Octet | RAM GB | Base | Role |
| --- | --- | --- | --- | --- | --- | --- |
| 601 | labvault01 | A | 51 | 4 | template 9000 | Vault (never domain-joined) |
| 602 | labpvwa01 | A | 52 | 6 | template 9000 | PVWA (+ CPM in S01/S02) |
| 603 | labpsm01 | A | 53 | 4 | template 9000 | PSM |
| 604 | labpta01 | A | 54 | 8, 4 CPU, 80 GB | Rocky 9 GenericCloud | PTA |
| 605 | labpsmp01 | A | 55 | 3, 40 GB | Ubuntu 24.04 cloud image | PSM for SSH |
| 606 | labgw01 | A | 56 | 3, 40 GB | Ubuntu 24.04 cloud image | HTML5 Gateway |
| 611 | labdeploy01 | B | 51 | 4 | template 9001 | controller: RDP in, run PASeasyInstall here |
| 612 | labdrvault01 | B | 52 | 4 | template 9001 | DR Vault (never domain-joined) |
| 613 | labcpm01 | B | 53 | 4 | template 9001 | CPM on its own server |
| 614 | labpvwa02 | B | 54 | 4 | template 9001 | second PVWA + CPM (S05) |
| 615 | labdc01 | B | 55 | 4 | template 9001 | new AD forest (S04) |

VMs per scenario (`LabValidation/scenarios.json`), controller 611 always included:

| Scenario | VMs |
| --- | --- |
| S01 | 601 602 603 611 |
| S02 | 601 602 603 611 612 |
| S03 | 601 602 603 604 605 606 611 (CPM on 602, or 613) |
| S04 | 601 602 603 611 615 |
| S05 | 601 602 603 611 613 614 |
| S06 | 601 602 605 611 |
| S07 | 601 602 603 604 605 611 612 |
| S08 | 601 602 605 611 |

RAM: all six node-A VMs (28 GB) fill node A. Node B fits about three lab VMs while the DEV VMs run; for
S05 or S07 ask the user whether to stop a DEV VM.

## Daily use: `scripts/paslab.sh`

Run from Git Bash on the Windows workstation. Set the entry node first (any node works; from the private file):

```bash
export PASLAB_PVE=root@<node>            # e.g. the node-A SSH target
S=.claude/skills/paslab-proxmox/scripts
$S/paslab.sh list                        # id, node, status, ip, snapshot, name
$S/paslab.sh reset 601 602 603 611       # stop + roll back to clean_os_ready (ends stopped)
$S/paslab.sh start 601 602 603 611       # start; waits for each start task
$S/paslab.sh verify 601 602 603 611      # WinRM (Windows) / root+labadmin password SSH (Linux)
$S/paslab.sh shutdown all                # clean guest shutdown
$S/paslab.sh push                        # copy the node scripts below to /root/paslab on every node
```

`all` means every VM tagged `paslab`. Before a test run: `reset`, `start`, `verify`. `verify` waits up to
10 minutes per VM for Windows to finish booting. After a rollback, Linux VMs keep the workstation key for
`labadmin`, and `root` again accepts only the password (PASeasyInstall adds its own key on first sign-in).

## Rebuilding the lab from scratch

Only when the user asks (the VMs must not exist; the scripts skip an existing ID). Run `paslab.sh push` first.
Each script runs on the node that will host the VMs and reads the lab password from stdin. Keep spec fields free
of spaces and parentheses: ssh joins the arguments into one remote command line.

```bash
pw() { grep '^labPassword=' .env | cut -d= -f2- | tr -d '\r'; }
# Windows: <template> then "<id>:<name>:<ip>:<memMB>:<role>" ...  (parallel; ~3 min)
pw | ssh <nodeA> /root/paslab/win-deploy.sh 9000 601:labvault01:<A>.51:4096:Vault 602:labpvwa01:<A>.52:6144:PVWA+CPM 603:labpsm01:<A>.53:4096:PSM
pw | ssh <nodeB> /root/paslab/win-deploy.sh 9001 611:labdeploy01:<B>.51:4096:controller 612:labdrvault01:<B>.52:4096:DR-Vault 613:labcpm01:<B>.53:4096:CPM
#   then 614:labpvwa02:<B>.54:4096:PVWA2+CPM2 615:labdc01:<B>.55:4096:Domain-controller once node B has RAM
# Linux: stdin = password line, then the public key; "<id>:<name>:<ip>:<memMB>:<cores>:<diskGB>:<image>:<role>"
{ pw; cat ~/.ssh/id_ed25519.pub; } | ssh <nodeA> /root/paslab/linux-deploy.sh \
  604:labpta01:<A>.54:8192:4:80:rocky-9-genericcloud-<date>.qcow2:PTA \
  605:labpsmp01:<A>.55:3072:2:40:noble-server-cloudimg-amd64.img:PSM-for-SSH \
  606:labgw01:<A>.56:3072:2:40:noble-server-cloudimg-amd64.img:HTML5-Gateway
$S/paslab.sh verify all
ssh <node> /root/paslab/snap-stop.sh <ids on that node>    # shutdown + snapshot clean_os_ready
```

Images live in `/var/lib/vz/template/iso/` on the node. Ubuntu 24.04 is there. If the Rocky 9 image is missing,
ask before downloading `Rocky-9-GenericCloud-Base.latest.x86_64.qcow2` (about 650 MB) from
`https://dl.rockylinux.org/pub/rocky/9/images/x86_64/`; check it against that folder's `CHECKSUM` file.

What the scripts do:

- `win-deploy.sh` linked-clones the template, sets RAM/2 cores/tag/description (role and IP), starts the VMs,
  then runs `win-setup.sh` for each in parallel.
- `win-setup.sh` waits until `SystemSetupInProgress` is 0 (the sysprepped templates finish OOBE in about
  40 s), then runs `win-setup.ps1` through the guest agent as SYSTEM, password on stdin
  (`qm guest exec --pass-stdin`): Administrator password, fixed IP + gateway DNS, new WinRM HTTPS listener and
  certificate for the new name, RDP, rename, restart.
- `linux-deploy.sh` imports the cloud image, resizes the disk, writes cloud-init user data to
  `/var/lib/vz/snippets/paslab-<id>-user.yaml` (mode 600; holds the password hash, never the password), and
  uses Proxmox `ipconfig0` for the fixed address.
- `snap-stop.sh` shuts the VMs down cleanly and takes a disk-only `clean_os_ready` snapshot.

## Tear down

List with `paslab.sh list`, confirm the list with the user, then on the entry node for each VM:
`pvesh delete /nodes/<node>/qemu/<id> --purge 1 --destroy-unreferenced-disks 1`. Update the private file.

## Lessons already paid for

- The workstation has no `python`; parse Proxmox JSON on the node with `python3` (paslab.sh does).
- `pvesh create /nodes/<node>/qemu/<id>/status/start|shutdown|stop` and `.../snapshot/<name>/rollback`, run on any
  node, wait for the task, so one SSH entry point is enough.
- Guest-exec PowerShell writes progress as CLIXML on stderr; `$ProgressPreference = 'SilentlyContinue'` hides it.
- Cloud-init: set root's password with `chpasswd.users` (type hash), not a `users:` entry for root; do not
  list `groups` (sudo on Ubuntu, wheel on Rocky; a missing group breaks user creation).
- Ubuntu's `60-cloudimg-settings.conf` disables password login; sshd takes the first value, so `01-install.conf`
  wins. The same works on Rocky.
- Password SSH checks from Git Bash: `SSH_ASKPASS=<askpass.sh> SSH_ASKPASS_REQUIRE=force` (no `setsid` needed or
  available), with `-o PubkeyAuthentication=no` so the key cannot hide a broken password.
- WinRM by hand: user `.\Administrator` with the dot, `-UseSSL -SessionOption (New-PSSessionOption -SkipCACheck -SkipCNCheck)`.
- After building, update the "PASeasyInstall lab" section of the private file.
