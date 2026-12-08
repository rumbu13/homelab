#!/bin/bash
# pve01-backup-nvr.sh - second, off-box backup of every container: nightly vzdump to the NVR "backup" share.
# Proxmox CIFS storage "nvr-backup" (SMB 3.1.1, user svc-backup), folder proxmox/ inside the share,
# kept 7 daily + 4 weekly, job at 03:30 (the Toshiba job runs at 02:30).
# Run as root on pve01:  sudo bash /tmp/pve01-backup-nvr.sh
set -eu
CRED=/root/.smb/svc-backup.cred
[ -f $CRED ] || { echo "$CRED missing - run nvr-reset-svc.sh first"; exit 1; }
PW=$(sed -n 's/^password=//p' $CRED)
if ! pvesm status --storage nvr-backup >/dev/null 2>&1; then
  pvesm add cifs nvr-backup --server 192.168.1.202 --share backup --subdir /proxmox \
    --username svc-backup --password "$PW" --smbversion 3.11 --content backup --create-base-path 1 --create-subdirs 1 \
    --prune-backups keep-daily=7,keep-weekly=4
fi
pvesh get /cluster/backup --output-format json | grep -q '"nightly-nvr"' || \
  pvesh create /cluster/backup --id nightly-nvr --schedule "03:30" --storage nvr-backup --all 1 \
    --mode snapshot --compress zstd --enabled 1 --notes-template '{{guestname}}' --comment "nightly to NVR"
pvesm status --storage nvr-backup
echo "== jobs:"; pvesh get /cluster/backup --output-format json | python3 -c 'import json,sys;[print(" ",j["id"],j["schedule"],j["storage"]) for j in json.load(sys.stdin)]'
echo "== test now:  vzdump 135 --storage nvr-backup --mode snapshot --compress zstd"
