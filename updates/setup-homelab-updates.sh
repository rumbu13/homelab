#!/bin/bash
# setup-homelab-updates.sh - puts the homelab's updates into Home Assistant (Settings -> Updates).
#   - an MQTT login "updates" on the broker (CT 164 on pve02), with a random password nobody has to know
#   - /etc/homelab-updates.conf (root only) with that login and the ntfy token
#   - commands: homelab-updates, update-all
#   - service homelab-updates-listen (Install taps from HA) + daily check at 07:30 (ntfy if anything is new)
# Safe to run again: it keeps the existing password and only refreshes the rest.
#
# Run as root on pve01:  bash updates/setup-homelab-updates.sh
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
HERE=$(dirname "$(readlink -f "$0")")
CONF=/etc/homelab-updates.conf
MQTT_HOST=192.168.10.164
T=7
step() { echo; echo "[$1/$T] $2"; }
ok()   { echo "      ✓ $1"; }
die()  { echo "      ✗ $1"; exit 1; }

step 1 "Checking"
[ "$(id -u)" = 0 ] && [ "$(hostname)" = pve01 ] || die "run as root on pve01"
ssh -n -o BatchMode=yes pve02 true 2>/dev/null || die "no ssh to pve02"
ssh -n pve02 "pct status 164" | grep -q running || die "the MQTT container (CT 164 on pve02) is not running"
ok "pve02 and the MQTT broker are reachable"

step 2 "MQTT tools on pve01"
command -v mosquitto_pub >/dev/null || apt-get -y -qq install mosquitto-clients >/dev/null || die "could not install mosquitto-clients"
ok "mosquitto_pub / mosquitto_sub present"

step 3 "MQTT login 'updates' on the broker"
if [ -f $CONF ]; then
  MQTT_PASS=$(sed -n 's/^MQTT_PASS=//p' $CONF)
  ok "keeping the existing password"
else
  MQTT_PASS=$(head -c 200 /dev/urandom | tr -dc A-Za-z0-9 | head -c 24)
fi
ssh -n pve02 "pct exec 164 -- mosquitto_passwd -b /etc/mosquitto/passwd updates $MQTT_PASS" || die "could not set the MQTT login"
ssh -n pve02 "pct exec 164 -- bash -c 'grep -q \"^user updates\" /etc/mosquitto/acl || printf \"\n# homelab-updates (pve01): HA update entities\n# every user (so HA, whatever its own rules) may read them and send Install\npattern read homeassistant/update/#\npattern read homelab/updates/#\npattern write homelab/updates/+/install\nuser updates\ntopic readwrite homelab/updates/#\ntopic readwrite homeassistant/update/#\n\" >> /etc/mosquitto/acl; systemctl reload mosquitto'"
sleep 1
mosquitto_pub -h $MQTT_HOST -u updates -P "$MQTT_PASS" -t homelab/updates/test -m ok 2>/dev/null || die "the broker refuses the login - check: ssh pve02 pct exec 164 -- journalctl -u mosquitto -n 20"
ok "login works (only for homelab/updates/... and homeassistant/update/...)"

step 4 "Settings file $CONF (root only)"
NTFY_TOKEN=$(ssh -n pve02 "sed -n 's/^TOK=//p' /usr/local/bin/nut-ntfy")
[ -n "$NTFY_TOKEN" ] || echo "      ! no ntfy token found on pve02 - results only in HA, no phone messages"
umask 077
cat > $CONF <<EOF
MQTT_HOST=$MQTT_HOST
MQTT_USER=updates
MQTT_PASS=$MQTT_PASS
NTFY_TOKEN=$NTFY_TOKEN
EOF
umask 022
ok "written"

step 5 "Commands"
chmod 755 $HERE/homelab-updates.sh $HERE/update-all.sh
ln -sf $HERE/homelab-updates.sh /usr/local/sbin/homelab-updates
ln -sf $HERE/update-all.sh /usr/local/sbin/update-all
ok "homelab-updates, update-all (they run from $HERE, so a git pull updates them)"

step 6 "Service for Install taps + daily check at 07:30"
cat > /etc/systemd/system/homelab-updates-listen.service <<EOF
[Unit]
Description=homelab-updates: install updates requested from Home Assistant
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=/bin/bash /usr/local/sbin/homelab-updates listen
Restart=always
RestartSec=30

[Install]
WantedBy=multi-user.target
EOF
cat > /etc/systemd/system/homelab-updates-check.service <<EOF
[Unit]
Description=homelab-updates: check for updates, report to Home Assistant and ntfy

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
systemctl enable --now homelab-updates-listen.service homelab-updates-check.timer >/dev/null 2>&1
systemctl is-active -q homelab-updates-listen.service || die "listen service did not start - journalctl -u homelab-updates-listen -n 20"
ok "listening for Install taps; daily check at 07:30"

step 7 "First check (a few minutes - Docker images are downloaded, nothing is restarted)"
homelab-updates check | sed 's/^/      /'

echo
echo "Done. In Home Assistant: Settings -> Updates (also Settings -> Devices -> MQTT -> 'Homelab updates')."
echo "Tap an item -> Install: backup, update, then a ntfy message with the result."
echo "At a computer: update-all"
