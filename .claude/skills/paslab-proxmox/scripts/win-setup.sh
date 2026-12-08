#!/bin/bash
# Usage: win-setup.sh <vmid> <name> <ip> <gw>   (lab password on stdin, one line)
# Runs on the Proxmox node hosting the VM. Waits for Windows setup, then applies win-setup.ps1 via the guest agent.
set -euo pipefail
id=$1; name=$2; ip=$3; gw=$4
IFS= read -r pw
deadline=$((SECONDS + 900))
until out=$(qm guest exec "$id" --timeout 60 -- powershell -NoProfile -Command '(Get-ItemProperty HKLM:\SYSTEM\Setup).SystemSetupInProgress' 2>/dev/null) && echo "$out" | grep -q '"out-data" : "0'; do
  if [ $SECONDS -gt $deadline ]; then echo "$id: Windows setup did not finish in 15 min" >&2; exit 1; fi
  sleep 10
done
enc=$(sed -e "s/__NAME__/$name/" -e "s/__IP__/$ip/" -e "s/__GW__/$gw/" /root/paslab/win-setup.ps1 | iconv -f utf-8 -t utf-16le | base64 -w0)
res=$(printf '%s\n' "$pw" | qm guest exec "$id" --timeout 300 --pass-stdin 1 -- powershell -NoProfile -NonInteractive -EncodedCommand "$enc")
echo "$res" | python3 -c 'import json,sys; r=json.load(sys.stdin); print(r.get("out-data","").strip()); e=r.get("err-data",""); print(e[-1500:]) if e else None; sys.exit(r.get("exitcode",1))'
