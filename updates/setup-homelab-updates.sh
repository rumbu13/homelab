#!/bin/bash
# setup-homelab-updates.sh - looks for the homelab's updates every morning. Serenity Control shows and installs them.
#   - /etc/homelab-updates.conf (root only) with the ntfy token
#   - commands: homelab-updates, update-all
#   - daily check at 07:30 (ntfy if anything is new)
#   - once: takes away what an older version of this script put into Home Assistant (its update entities, the service
#     that waited for Install taps, the MQTT login "updates")
# Safe to run again.
#
# Run as root on pve01:  bash updates/setup-homelab-updates.sh
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
HERE=$(dirname "$(readlink -f "$0")")
CONF=/etc/homelab-updates.conf
STATE=/var/lib/homelab-updates
T=6
step() { echo; echo "[$1/$T] $2"; }
ok()   { echo "      ✓ $1"; }
warn() { echo "      ! $1"; }
die()  { echo "      ✗ $1"; exit 1; }

step 1 "Checking"
[ "$(id -u)" = 0 ] && [ "$(hostname)" = pve01 ] || die "run as root on pve01"
ssh -n -o BatchMode=yes pve02 true 2>/dev/null || die "no ssh to pve02"
ok "pve02 is reachable"

step 2 "Home Assistant: the old update entities"
MQTT_HOST=""; MQTT_USER=""; MQTT_PASS=""
[ -f $CONF ] && . $CONF
if [ -z "$MQTT_PASS" ]; then
  ok "nothing left there"
else
  systemctl disable --now homelab-updates-listen.service >/dev/null 2>&1
  rm -f /etc/systemd/system/homelab-updates-listen.service
  # An empty message, kept by the broker, makes Home Assistant delete the entity and its device.
  clear_topic() { mosquitto_pub -h "$MQTT_HOST" -u "$MQTT_USER" -P "$MQTT_PASS" -r -n -t "$1"; }
  count=0
  for file in $STATE/*; do
    [ -f "$file" ] || continue
    item=$(basename "$file")
    clear_topic "homeassistant/update/homelab_${item//-/_}/config" && clear_topic "homelab/updates/$item/state" \
      || die "the broker doesn't take it - nothing else was changed, try again"
    count=$((count + 1))
  done
  ok "$count entities taken away"
  if ssh -n pve02 "pct exec 164 -- mosquitto_passwd -D /etc/mosquitto/passwd updates && pct exec 164 -- systemctl reload mosquitto"; then
    ok "the MQTT login 'updates' too"
  else
    warn "the MQTT login 'updates' is still there: ssh pve02 pct exec 164 -- mosquitto_passwd -D /etc/mosquitto/passwd updates"
  fi
fi

step 3 "Settings file $CONF (root only)"
NTFY_TOKEN=$(ssh -n pve02 "sed -n 's/^TOK=//p' /usr/local/bin/nut-ntfy")
[ -n "$NTFY_TOKEN" ] || warn "no ntfy token found on pve02 - no phone messages"
umask 077
echo "NTFY_TOKEN=$NTFY_TOKEN" > $CONF
umask 022
ok "written"

step 4 "Commands"
chmod 755 $HERE/homelab-updates.sh $HERE/update-all.sh
ln -sf $HERE/homelab-updates.sh /usr/local/sbin/homelab-updates
ln -sf $HERE/update-all.sh /usr/local/sbin/update-all
ok "homelab-updates, update-all (they run from $HERE, so a git pull updates them)"

step 5 "Daily check at 07:30"
cat > /etc/systemd/system/homelab-updates-check.service <<EOF
[Unit]
Description=homelab-updates: check for updates, report to ntfy

[Service]
Type=oneshot
ExecStart=/bin/bash /usr/local/sbin/homelab-updates check --notify
EOF
cat > /etc/systemd/system/homelab-updates-check.timer <<EOF
[Unit]
Description=homelab-updates: daily check

[Timer]
OnCalendar=*-*-* 07:30
Persistent=true

[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now homelab-updates-check.timer >/dev/null 2>&1
systemctl is-active -q homelab-updates-check.timer || die "the timer did not start - journalctl -u homelab-updates-check.timer -n 20"
ok "set"

step 6 "Check now (a few minutes - Docker images are downloaded, nothing is restarted)"
homelab-updates check | sed 's/^/      /'

echo
echo "Done. In Serenity Control: Services -> Updates. At a computer: update-all"
