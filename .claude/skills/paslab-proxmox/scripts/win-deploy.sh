#!/bin/bash
# Usage: win-deploy.sh <template> "<vmid>:<name>:<ip>:<memMB>:<role>" ...   (lab password on stdin)
# Runs on the node holding the template. Clones, starts and configures each VM in parallel.
set -uo pipefail
tpl=$1; shift
IFS= read -r pw
gw=$(ip -4 route show default | awk '{print $3}')
for spec in "$@"; do
  IFS=: read -r id name ip mem role <<< "$spec"
  if qm status "$id" >/dev/null 2>&1; then echo "$id exists, skipped"; continue; fi
  qm clone "$tpl" "$id" --name "$name" >/dev/null || { echo "$id clone FAILED"; continue; }
  qm set "$id" --memory "$mem" --cores 2 --protection 0 --tags paslab --description "PASeasyInstall lab: $role ($ip)" >/dev/null
  qm start "$id"
done
pids=()
for spec in "$@"; do
  IFS=: read -r id name ip mem role <<< "$spec"
  ( printf '%s\n' "$pw" | /root/paslab/win-setup.sh "$id" "$name" "$ip" "$gw" > "/root/paslab/setup-$id.log" 2>&1; echo "$id $name exit=$? $(head -1 /root/paslab/setup-$id.log)" ) &
  pids+=($!)
done
wait "${pids[@]}"
