#!/bin/bash
# remove-homelab-updates.sh - removes the homelab-updates agent from this Proxmox host
# and deletes its update entities / devices from Home Assistant.
#
#   Run as root on EACH host (pve01, pve02):   bash maintenance/remove-homelab-updates.sh
#
#   How the HA cleanup works: for every item the agent ever published, an EMPTY retained
#   message is sent to its discovery topic. HA then deletes the entity, and the device too
#   once it has no entities left. Nothing has to be deleted by hand in HA.
set -u
H=$(hostname)
CONF=/etc/homelab-updates.conf
STATE=/var/lib/homelab-updates
BASE=homelab/updates/$H
DISC=homeassistant/update/$H
T=6
step() { echo; echo "[$1/$T] $2"; }
ok()   { echo "      ✓ $1"; }
warn() { echo "      ! $1"; }
die()  { echo "      ✗ $1"; exit 1; }

step 1 "Checking"
[ "$(id -u)" = 0 ] || die "run as root"
ok "host $H"
if [ -r $CONF ]; then . $CONF; ok "MQTT settings read from $CONF"; else
  die "$CONF not found - the agent is not installed here (or was already removed)"; fi
command -v mosquitto_pub >/dev/null || die "mosquitto_pub missing (apt-get install mosquitto-clients)"

step 2 "Stopping the agent (listen service + daily scan timer)"
systemctl disable --now homelab-updates-listen.service homelab-updates-scan.timer homelab-updates-scan.service >/dev/null 2>&1
pkill -f '/usr/local/sbin/homelab-updates' 2>/dev/null
ok "stopped and disabled"

step 3 "Collecting the topics the agent published"
clear=/tmp/homelab-updates-topics.$$
: > $clear
if [ -f $STATE/items ]; then
  cut -d'|' -f1 $STATE/items | while read -r id; do
    [ -n "$id" ] && printf '%s\n%s\n' "$DISC/$id/config" "$BASE/$id/state"; done >> $clear
fi
echo "homeassistant/button/$H/rescan/config" >> $clear
echo "$BASE/status" >> $clear
# also catch leftovers from older versions, if the broker lets this user read them (ignored if not)
timeout 6 mosquitto_sub -h "$MQTT_HOST" -u "$MQTT_USER" -P "$MQTT_PASS" --retained-only -W 5 -v \
    -t "$DISC/#" -t "homeassistant/button/$H/#" -t "$BASE/#" 2>/dev/null | awk '{print $1}' >> $clear
sort -u -o $clear $clear
ok "$(wc -l < $clear) topics to clear"

step 4 "Removing the entities from Home Assistant (empty retained messages)"
n=0; fail=0
while read -r t; do
  if mosquitto_pub -h "$MQTT_HOST" -u "$MQTT_USER" -P "$MQTT_PASS" -r -n -t "$t" 2>/dev/null; then n=$((n+1)); else fail=$((fail+1)); fi
done < $clear
rm -f $clear
ok "$n topics cleared"
[ $fail -gt 0 ] && warn "$fail failed (broker refused) - delete those leftovers in HA: Settings -> Devices -> MQTT"

step 5 "Deleting the agent files"
rm -f /etc/systemd/system/homelab-updates-listen.service \
      /etc/systemd/system/homelab-updates-scan.service \
      /etc/systemd/system/homelab-updates-scan.timer \
      /usr/local/sbin/homelab-updates $CONF
rm -rf $STATE
systemctl daemon-reload
ok "units, binary, config and state removed (mosquitto-clients and jq kept - other scripts use them)"

step 6 "Summary"
systemctl list-unit-files 'homelab-updates*' --no-legend 2>/dev/null | grep -q . && warn "units still listed" || ok "no homelab-updates units left"
echo
echo "  Done on $H. Run the same script on the other host."
echo "  In HA, the 'homelab' devices for $H should disappear within seconds."
echo "  Optional, on pve02 (CT 164): remove the user  mosquitto_passwd -D /etc/mosquitto/passwd agent-$H"
