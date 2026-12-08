#!/bin/bash
# Usage: snap-stop.sh <vmid> ...   Clean guest shutdown, then a disk-only snapshot clean_os_ready. VM stays stopped.
set -uo pipefail
for id in "$@"; do
  (
    if [ "$(qm status "$id" | awk '{print $2}')" = running ]; then
      qm shutdown "$id" --timeout 300 || { echo "$id shutdown FAILED"; exit 1; }
    fi
    qm snapshot "$id" clean_os_ready --description "Clean OS, lab password set, access verified $(date -I). PASeasyInstall lab baseline." >/dev/null \
      && echo "$id $(qm config "$id" | awk '/^name:/{print $2}') stopped + snapshot clean_os_ready" || echo "$id snapshot FAILED"
  ) &
done
wait
