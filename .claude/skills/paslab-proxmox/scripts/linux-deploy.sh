#!/bin/bash
# Usage: linux-deploy.sh "<vmid>:<name>:<ip>:<memMB>:<cores>:<diskGB>:<image file in local:iso>:<role>" ...
# stdin line 1: lab password, line 2: SSH public key for labadmin. Runs on the node that will host the VMs.
set -uo pipefail
IFS= read -r pw
IFS= read -r pubkey
hash=$(printf '%s' "$pw" | openssl passwd -6 -stdin)
unset pw
gw=$(ip -4 route show default | awk '{print $3}')
mkdir -p /var/lib/vz/snippets
for spec in "$@"; do
  IFS=: read -r id name ip mem cores disk image role <<< "$spec"
  if qm status "$id" >/dev/null 2>&1; then echo "$id exists, skipped"; continue; fi
  snip=/var/lib/vz/snippets/paslab-$id-user.yaml
  umask 077
  cat > "$snip" <<EOF
#cloud-config
hostname: $name
fqdn: $name
manage_etc_hosts: true
disable_root: false
ssh_pwauth: true
chpasswd:
  expire: false
  users:
    - {name: root, password: '$hash', type: hash}
users:
  - name: labadmin
    gecos: Lab administrator
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    lock_passwd: false
    hashed_passwd: '$hash'
    ssh_authorized_keys:
      - $pubkey
write_files:
  - path: /etc/ssh/sshd_config.d/01-install.conf
    permissions: '0644'
    content: |
      PermitRootLogin yes
      PasswordAuthentication yes
package_update: true
packages: [qemu-guest-agent, jq, unzip]
runcmd:
  - [systemctl, enable, --now, qemu-guest-agent]
  - [sh, -c, 'systemctl restart ssh 2>/dev/null || systemctl restart sshd']
EOF
  umask 022
  qm create "$id" --name "$name" --memory "$mem" --cores "$cores" --cpu host --ostype l26 --agent 1 \
    --scsihw virtio-scsi-single --scsi0 "local-lvm:0,import-from=/var/lib/vz/template/iso/$image,iothread=1,discard=on" \
    --ide2 local-lvm:cloudinit --boot order=scsi0 --serial0 socket --vga serial0 \
    --net0 virtio,bridge=vmbr0,firewall=1 --ipconfig0 "ip=$ip/24,gw=$gw" --nameserver "$gw" \
    --cicustom "user=local:snippets/paslab-$id-user.yaml" --tags paslab \
    --description "PASeasyInstall lab: $role ($ip)" >/dev/null || { echo "$id create FAILED"; continue; }
  qm resize "$id" scsi0 "${disk}G" >/dev/null
  qm start "$id" && echo "$id $name started"
done
