#!/bin/bash
# pve02-remove-pbs.sh - undo the PBS attempt on pve02: package, repo, and the interim 120 GB volume.
# Run as root on pve02:  sudo bash /tmp/pve02-remove-pbs.sh
set -eu
[ "$(hostname)" = pve02 ] || { echo "not pve02 - stopping"; exit 1; }
export DEBIAN_FRONTEND=noninteractive
systemctl stop proxmox-backup-proxy proxmox-backup 2>/dev/null || true
mountpoint -q /mnt/datastore/store1 && umount /mnt/datastore/store1
sed -i '\#/dev/pve/pbs #d' /etc/fstab
lvs pve/pbs >/dev/null 2>&1 && lvremove -y pve/pbs
apt-get -y -qq purge proxmox-backup-server >/dev/null 2>&1 || true
apt-get -y -qq autoremove --purge >/dev/null
rm -f /etc/apt/sources.list.d/pbs.sources /etc/apt/sources.list.d/pbs-enterprise.sources
rm -rf /etc/proxmox-backup /mnt/datastore
systemctl daemon-reload
echo "== PBS removed"; lvs pve; dpkg -l | grep -c proxmox-backup-server | sed 's/^/pbs packages left: /'
