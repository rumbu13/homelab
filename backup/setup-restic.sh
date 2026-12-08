#!/bin/bash
# setup-restic.sh - nightly, versioned, encrypted backup of the irreplaceable data on hdd16tb to the NVR.
#   What:  /hdd16tb/private and /hdd16tb/public, WITHOUT media and downloads (replaceable, already on the NVR)
#   Where: NVR share "backup" (user svc-backup), restic repository in backup/restic
#   When:  01:30 nightly; keeps 14 daily, 8 weekly, 12 monthly; checks 5% of the data every Sunday
#   Alert: optional Kuma push token in /root/.kuma-push as  restic=<token>
# Run as root on pve01:  sudo bash /tmp/setup-restic.sh
set -eu
NVR=192.168.1.202
MNT=/mnt/nvr/backup
REPO=$MNT/restic
PASSF=/root/.restic-pass
[ -f /root/.smb/svc-backup.cred ] || { echo "/root/.smb/svc-backup.cred missing - run nvr-reset-svc.sh first"; exit 1; }
apt-get -y -qq install restic cifs-utils >/dev/null
restic self-update >/dev/null 2>&1 || true

# 1. Mount the NVR backup share (root only; at boot, without blocking it if the NVR is down)
mkdir -p $MNT
grep -q " $MNT " /etc/fstab || echo "//$NVR/backup $MNT cifs credentials=/root/.smb/svc-backup.cred,vers=3.1.1,uid=0,gid=0,file_mode=0600,dir_mode=0700,_netdev,nofail,x-systemd.automount,x-systemd.mount-timeout=30 0 0" >> /etc/fstab
systemctl daemon-reload
mountpoint -q $MNT || mount $MNT
mountpoint -q $MNT || { echo "NVR backup share not mounted - stopping"; exit 1; }

# 2. Repository password: generated once, root-only. WITHOUT IT THE BACKUP CANNOT BE RESTORED.
if [ ! -s $PASSF ]; then
  head -c 300 /dev/urandom | tr -dc A-Za-z0-9 | head -c 40 > $PASSF; chmod 600 $PASSF
  NEWPASS=1
fi
export RESTIC_REPOSITORY=$REPO RESTIC_PASSWORD_FILE=$PASSF
restic cat config >/dev/null 2>&1 || restic init

# 3. What gets backed up
cat > /etc/restic-excludes <<'EOF'
/hdd16tb/public/media
/hdd16tb/public/sync
/hdd16tb/private/sync
/hdd16tb/private/media/stable/models
*.part
*.tmp
.Trash-*
EOF
echo "== will back up (sizes before exclusions are bigger):"
du -sh --exclude=/hdd16tb/public/media /hdd16tb/private /hdd16tb/public 2>/dev/null || true

# 4. Nightly job
cat > /usr/local/sbin/restic-nightly <<'EOF'
#!/bin/bash
# restic-nightly - back up the family data to the NVR, prune old versions, report to Kuma.
set -u
export RESTIC_REPOSITORY=/mnt/nvr/backup/restic RESTIC_PASSWORD_FILE=/root/.restic-pass
TOKEN=$(sed -n 's/^restic=//p' /root/.kuma-push 2>/dev/null)
push() { [ -n "$TOKEN" ] && curl -fsS -m 10 "https://kuma.rumbu.ro/api/push/$TOKEN?status=$1&msg=$(echo "$2" | sed 's/ /%20/g')" >/dev/null || true; }
mountpoint -q /mnt/nvr/backup || ls /mnt/nvr/backup >/dev/null 2>&1   # wake the automount
mountpoint -q /mnt/nvr/backup || { push down "NVR backup share not mounted"; exit 1; }
restic backup /hdd16tb/private /hdd16tb/public --exclude-file=/etc/restic-excludes \
  --tag nightly --no-scan --quiet || { push down "restic backup failed"; exit 1; }
restic forget --tag nightly --keep-daily 14 --keep-weekly 8 --keep-monthly 12 --prune --quiet \
  || { push down "restic prune failed"; exit 1; }
if [ "$(date +%u)" = 7 ]; then restic check --read-data-subset=5% --quiet || { push down "restic check found errors"; exit 1; }; fi
push up "restic OK $(restic snapshots --latest 1 --compact | tail -3 | head -1 | awk '{print $2,$3}')"
EOF
chmod 755 /usr/local/sbin/restic-nightly
cat > /etc/systemd/system/restic-nightly.service <<'EOF'
[Unit]
Description=Nightly restic backup of family data to the NVR
After=network-online.target
[Service]
Type=oneshot
Nice=10
IOSchedulingClass=idle
ExecStart=/usr/local/sbin/restic-nightly
EOF
cat > /etc/systemd/system/restic-nightly.timer <<'EOF'
[Unit]
Description=Nightly restic backup at 01:30
[Timer]
OnCalendar=*-*-* 01:30
Persistent=true
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload && systemctl enable --now restic-nightly.timer >/dev/null

echo
echo "== Ready. First (full) run now in the background - it can take many hours:"
echo "   sudo systemctl start --no-block restic-nightly ; journalctl -u restic-nightly -f"
if [ "${NEWPASS:-}" = 1 ]; then
  echo
  echo "== SAVE THIS REPOSITORY PASSWORD IN VAULTWARDEN NOW (item: restic NVR backup)."
  echo "   Without it nothing in the backup can ever be restored:"
  echo "   $(cat $PASSF)"
fi
