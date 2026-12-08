#!/bin/bash
# setup-backup-toshiba.sh - Toshiba 2 TB (internal) as the local backup disk for pve01.
#   ZFS pool "backup" (checksums catch silent corruption), Proxmox storage "backup",
#   nightly vzdump of every container at 02:30, kept 7 daily / 4 weekly / 3 monthly,
#   plus a nightly copy of the host configuration (/etc, crontabs, scripts).
# Run as root on pve01:  sudo bash /tmp/setup-backup-toshiba.sh
# It refuses to touch a disk that still has partitions or data unless you run it with WIPE=yes.
set -eu
DISK=/dev/disk/by-id/ata-TOSHIBA_HDWL120_12DFP3V3T
[ -b "$DISK" ] || { echo "Toshiba not found at $DISK - stopping"; exit 1; }
zpool list backup >/dev/null 2>&1 && { echo "pool 'backup' already exists - stopping"; exit 1; }

echo "== current state of the Toshiba"
lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS "$DISK"
if [ -n "$(lsblk -no FSTYPE "$DISK" | tr -d '[:space:]')" ] || [ "$(lsblk -n "$DISK" | wc -l)" -gt 1 ]; then
  if [ "${WIPE:-}" != "yes" ]; then
    echo; echo "The disk has partitions or a filesystem (see above)."
    echo "If nothing on it is needed, run again with:  sudo WIPE=yes bash /tmp/setup-backup-toshiba.sh"
    exit 1
  fi
  echo "WIPE=yes: erasing the Toshiba"
  zpool labelclear -f "$DISK"-part1 2>/dev/null || true
  wipefs -a "$DISK"; sgdisk --zap-all "$DISK" >/dev/null
fi

# 1. Pool: single disk, 4K sectors, compression on (vzdump files are already zstd, configs are not)
zpool create -f -o ashift=12 -O compression=lz4 -O atime=off -O xattr=sa -m /backup backup "$DISK"
zfs create backup/vzdump
zfs create backup/host

# 2. Proxmox storage for backups, with retention
pvesm add dir backup --path /backup/vzdump --content backup --is_mountpoint yes \
  --prune-backups keep-daily=7,keep-weekly=4,keep-monthly=3

# 3. Nightly backup job: all guests, 02:30, snapshot mode (falls back to suspend where needed)
pvesh create /cluster/backup --id nightly --schedule "02:30" --storage backup --all 1 \
  --mode snapshot --compress zstd --enabled 1 --notes-template '{{guestname}}' \
  --comment "nightly to Toshiba"

# 4. Nightly host config copy (what a reinstall needs besides the containers)
cat > /usr/local/sbin/backup-host-config <<'EOF'
#!/bin/bash
# Copy pve01's own configuration to the backup disk, keep 30 days.
set -eu
mountpoint -q /backup || { echo "backup disk not mounted"; exit 1; }
D=/backup/host/$(date +%F)
mkdir -p "$D"
tar -czf "$D/etc.tgz" /etc 2>/dev/null
tar -czf "$D/local.tgz" /usr/local/sbin /var/spool/cron /root/.ssh 2>/dev/null || true
cp /etc/pve/lxc/*.conf "$D/" 2>/dev/null || true
zpool status > "$D/zpool-status.txt"; pct list > "$D/pct-list.txt"
find /backup/host -mindepth 1 -maxdepth 1 -type d -mtime +30 -exec rm -rf {} +
EOF
chmod 755 /usr/local/sbin/backup-host-config
cat > /etc/systemd/system/backup-host-config.service <<'EOF'
[Unit]
Description=Copy host configuration to the backup disk
RequiresMountsFor=/backup
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/backup-host-config
EOF
cat > /etc/systemd/system/backup-host-config.timer <<'EOF'
[Unit]
Description=Nightly host configuration copy
[Timer]
OnCalendar=*-*-* 02:15
Persistent=true
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload && systemctl enable --now backup-host-config.timer >/dev/null
/usr/local/sbin/backup-host-config

# 5. Monthly scrub of the backup pool (reads everything, reports corruption)
grep -q "zpool scrub backup" /etc/cron.d/zfsutils-linux 2>/dev/null || \
  echo "0 4 15 * * root /usr/sbin/zpool scrub backup" > /etc/cron.d/backup-scrub

echo
zpool list backup; pvesm status --storage backup
pvesh get /cluster/backup --output-format text | grep -E "nightly|02:30" || true
echo "== Done. First run tonight at 02:30. To test now:  vzdump 135 --storage backup --mode snapshot --compress zstd"
