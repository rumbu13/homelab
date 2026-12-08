#!/bin/bash
# setup-offsite.sh - offsite copy of /hdd16tb/public/data to Digi Storage (1 TB), encrypted before upload.
#   rclone remote "digi" (Koofr API, provider digistorage) + restic repository digi:restic-home
#   nightly at 04:30 (after the local backups), keeps 7 daily, 4 weekly, 6 monthly; checks 2% every Sunday
#   Kuma alert: put  offsite=<push token>  into /root/.kuma-push
# Run as root on pve01:  sudo bash /tmp/setup-offsite.sh
set -eu
SRC=/hdd16tb/public/data
PASSF=/root/.restic-offsite-pass
echo "== size of $SRC: $(du -sh $SRC 2>/dev/null | cut -f1)   (Digi Storage plan: 1 TB)"

# 1. rclone + remote (asks for the Digi login e-mail and the app password; nothing ends up in shell history)
command -v rclone >/dev/null || { apt-get -y -qq install rclone >/dev/null; }
apt-get -y -qq install restic >/dev/null
if ! rclone listremotes 2>/dev/null | grep -q '^digi:$'; then
  read -r -p "Digi Storage login (e-mail): " DU
  read -r -s -p "Digi Storage app password (the token): " DP; echo
  rclone config create digi koofr provider digistorage user "$DU" password "$DP" --obscure >/dev/null
  unset DP
fi
rclone about digi: 2>/dev/null || rclone lsd digi: >/dev/null || { echo "cannot reach Digi Storage with these credentials"; exit 1; }

# 2. repository password: separate from the local one. WITHOUT IT THE OFFSITE COPY CANNOT BE RESTORED.
[ -s $PASSF ] || { head -c 300 /dev/urandom | tr -dc A-Za-z0-9 | head -c 40 > $PASSF; chmod 600 $PASSF; NEWPASS=1; }
export RESTIC_REPOSITORY=rclone:digi:restic-home RESTIC_PASSWORD_FILE=$PASSF RESTIC_CACHE_DIR=/var/cache/restic
restic cat config >/dev/null 2>&1 || restic init

# 3. nightly job
cat > /usr/local/sbin/restic-offsite <<'EOF'
#!/bin/bash
# restic-offsite - encrypted offsite backup of /hdd16tb/public/data to Digi Storage, then prune; report to Kuma.
set -u
export RESTIC_REPOSITORY=rclone:digi:restic-home RESTIC_PASSWORD_FILE=/root/.restic-offsite-pass RESTIC_CACHE_DIR=/var/cache/restic
TOKEN=$(sed -n 's/^offsite=//p' /root/.kuma-push 2>/dev/null)
push() { [ -n "$TOKEN" ] && curl -fsS -m 10 "https://kuma.rumbu.ro/api/push/$TOKEN?status=$1&msg=$(echo "$2" | sed 's/ /%20/g')" >/dev/null || true; }
restic backup /hdd16tb/public/data --tag offsite --exclude '*.tmp' --exclude '*.part' --exclude '.Trash-*' --quiet \
  || { push down "offsite backup failed"; exit 1; }
restic forget --tag offsite --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune --quiet || { push down "offsite prune failed"; exit 1; }
[ "$(date +%u)" = 7 ] && { restic check --read-data-subset=2% --quiet || { push down "offsite check found errors"; exit 1; }; }
push up "offsite OK"
EOF
chmod 755 /usr/local/sbin/restic-offsite
cat > /etc/systemd/system/restic-offsite.service <<'EOF'
[Unit]
Description=Offsite restic backup of public/data to Digi Storage
After=network-online.target
[Service]
Type=oneshot
Nice=10
IOSchedulingClass=idle
ExecStart=/usr/local/sbin/restic-offsite
EOF
cat > /etc/systemd/system/restic-offsite.timer <<'EOF'
[Unit]
Description=Offsite backup at 04:30
[Timer]
OnCalendar=*-*-* 04:30
Persistent=true
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload && systemctl enable --now restic-offsite.timer >/dev/null

echo
echo "== Ready. Start the first (full) upload now - it can take a day or more, it resumes if interrupted:"
echo "   systemctl start --no-block restic-offsite ; journalctl -u restic-offsite -f"
if [ "${NEWPASS:-}" = 1 ]; then
  echo
  echo "== SAVE THIS OFFSITE REPOSITORY PASSWORD IN VAULTWARDEN NOW (item: restic Digi offsite):"
  echo "   $(cat $PASSF)"
fi
