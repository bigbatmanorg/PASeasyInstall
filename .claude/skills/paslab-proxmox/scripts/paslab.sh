#!/bin/bash
# PASeasyInstall lab driver. Runs in Git Bash on the workstation. See ../SKILL.md.
#   PASLAB_PVE=root@<any cluster node> paslab.sh list|start|shutdown|stop|reset|verify|push [ids...|all]
# Acts only on VMs tagged "paslab". Reads each VM's IP from its description "PASeasyInstall lab: <role> (<ip>)".
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
: "${PASLAB_PVE:?Set PASLAB_PVE=root@<node> (SSH target of any Proxmox node; see the private lab file)}"
cmd=${1:-list}
shift || true
pve() { ssh -o BatchMode=yes -o ConnectTimeout=10 "$PASLAB_PVE" "$@"; }

# One line per lab VM: id node status ostype ip snapshot name
inventory() {
  pve 'pvesh get /cluster/resources --type vm --output-format json | python3 -c "
import json, re, subprocess, sys
for v in sorted(json.load(sys.stdin), key=lambda x: x[\"vmid\"]):
    if \"paslab\" not in (v.get(\"tags\") or \"\").split(\";\") or v.get(\"template\"):
        continue
    base = \"/nodes/%s/qemu/%s\" % (v[\"node\"], v[\"vmid\"])
    cfg = json.loads(subprocess.check_output([\"pvesh\", \"get\", base + \"/config\", \"--output-format\", \"json\"]))
    snaps = json.loads(subprocess.check_output([\"pvesh\", \"get\", base + \"/snapshot\", \"--output-format\", \"json\"]))
    # The cluster list lags about 10 s behind; read the live status of the VM itself.
    status = json.loads(subprocess.check_output([\"pvesh\", \"get\", base + \"/status/current\", \"--output-format\", \"json\"]))[\"status\"]
    m = re.search(r\"\\(([0-9.]+)\\)\", cfg.get(\"description\", \"\"))
    snap = \"clean_os_ready\" if any(s[\"name\"] == \"clean_os_ready\" for s in snaps) else \"NO-SNAPSHOT\"
    print(v[\"vmid\"], v[\"node\"], status, cfg.get(\"ostype\", \"?\"), m.group(1) if m else \"?\", snap, v[\"name\"])
"'
}

# Resolve the arguments ("all" or ids) to inventory lines; refuse ids that are not lab VMs.
select_vms() {
  local inv="$1"; shift
  if [ $# -eq 0 ]; then echo "Give VM ids or 'all'." >&2; return 1; fi
  if [ "$1" = all ]; then printf '%s\n' "$inv"; return 0; fi
  local id line
  for id in "$@"; do
    line=$(printf '%s\n' "$inv" | awk -v id="$id" '$1 == id')
    if [ -z "$line" ]; then echo "VM $id is not a VM tagged paslab; refused." >&2; return 1; fi
    printf '%s\n' "$line"
  done
}

task() {  # task <node> <id> <path suffix> <label>
  if out=$(pve "pvesh create /nodes/$1/qemu/$2/$3" 2>&1); then echo "$2 $4"; else echo "$2 $4 FAILED: $(printf '%s' "$out" | tail -2)"; return 1; fi
}

case "$cmd" in
  list)
    printf '%-5s %-5s %-8s %-6s %-15s %-14s %s\n' ID NODE STATUS OS IP SNAPSHOT NAME
    inventory | while read -r id node st os ip snap name; do
      printf '%-5s %-5s %-8s %-6s %-15s %-14s %s\n' "$id" "$node" "$st" "$os" "$ip" "$snap" "$name"
    done ;;
  start|shutdown|stop|reset)
    inv=$(inventory) || exit 1
    sel=$(select_vms "$inv" "$@") || exit 1
    rc=0
    # The list is read from fd 3: ssh inside the loop would otherwise swallow stdin.
    while read -r -u 3 id node st os ip snap name; do
      case "$cmd" in
        start)    [ "$st" = running ] && echo "$id already running" || task "$node" "$id" status/start "$name started" || rc=1 ;;
        shutdown) [ "$st" = stopped ] && echo "$id already stopped" || task "$node" "$id" "status/shutdown --timeout 300" "$name shut down" || rc=1 ;;
        stop)     [ "$st" = stopped ] && echo "$id already stopped" || task "$node" "$id" status/stop "$name stopped" || rc=1 ;;
        reset)
          if [ "$snap" != clean_os_ready ]; then echo "$id has no clean_os_ready snapshot; skipped"; rc=1; continue; fi
          if [ "$st" != stopped ]; then task "$node" "$id" status/stop "$name stopped" || { rc=1; continue; }; fi
          task "$node" "$id" snapshot/clean_os_ready/rollback "$name rolled back to clean_os_ready (stopped)" || rc=1 ;;
      esac
    done 3<<< "$sel"
    exit $rc ;;
  verify)
    inv=$(inventory) || exit 1
    sel=$(select_vms "$inv" "$@") || exit 1
    rc=0
    win=()
    while read -r -u 3 id node st os ip snap name; do
      if [ "$ip" = "?" ]; then echo "$id $name FAILED  no IP in its description; set 'PASeasyInstall lab: <role> (<ip>)'"; rc=1; continue; fi
      if [ "$st" != running ]; then echo "$ip $name NOT RUNNING"; rc=1; continue; fi
      case "$os" in
        win*) win+=("$ip") ;;
        *)
          o=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=8)
          t=$((SECONDS + 600))
          until ssh "${o[@]}" -o BatchMode=yes "labadmin@$ip" 'cloud-init status --wait >/dev/null 2>&1; true' 2>/dev/null; do
            [ $SECONDS -gt $t ] && break
            sleep 10
          done
          for user in root labadmin; do
            if r=$(SSH_ASKPASS="$here/askpass.sh" SSH_ASKPASS_REQUIRE=force DISPLAY=:0 ssh "${o[@]}" \
                 -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive \
                 -o NumberOfPasswordPrompts=1 "$user@$ip" \
                 'echo "$(hostname) uid=$(id -u) sudo=$(sudo -n true 2>/dev/null && echo yes || echo no) jq=$(command -v jq >/dev/null && echo yes || echo no)"' </dev/null 2>&1); then
              echo "$ip OK  $user by password: $r"
            else
              echo "$ip FAILED  $user by password: $r"; rc=1
            fi
          done ;;
      esac
    done 3<<< "$sel"
    if [ ${#win[@]} -gt 0 ]; then
      powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w "$here/Test-LabWinRM.ps1")" -Address "$(IFS=,; echo "${win[*]}")" || rc=1
    fi
    exit $rc ;;
  push)
    nodes=$(pve "pvesh get /nodes --output-format json | python3 -c 'import json,sys; print(\" \".join(n[\"node\"] for n in json.load(sys.stdin)))'") || exit 1
    for n in $nodes; do
      tar -C "$here" -cf - win-setup.ps1 win-setup.sh win-deploy.sh linux-deploy.sh snap-stop.sh \
        | pve "ssh -o BatchMode=yes $n 'mkdir -p /root/paslab && chmod 700 /root/paslab && tar -C /root/paslab -xf - && sed -i \"s/\r\$//\" /root/paslab/* && chmod 700 /root/paslab/*.sh && echo \"$n: scripts in /root/paslab\"'"
    done ;;
  *)
    echo "Usage: PASLAB_PVE=root@<node> $0 list|start|shutdown|stop|reset|verify|push [ids...|all]" >&2
    exit 2 ;;
esac
