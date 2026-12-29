#!/bin/bash
# homelab-updates - shows the homelab's updates in Home Assistant (Settings -> Updates) and installs them
# when you tap Install. Runs on pve01; uses the same checks and backup + update as update-all.
#
#   homelab-updates check            check everything, send the results to HA
#   homelab-updates check --notify   same, plus one ntfy message if anything has an update (daily timer)
#   homelab-updates listen           wait for Install taps from HA (systemd service)
#   homelab-updates install <item>   backup + update one item, then report to HA and ntfy
#
# In HA: one device "Homelab updates", one update entity per item (homelab_pve01_140 ...).
# Items that disappear (container removed) get their entity removed too.
# Settings (MQTT login, ntfy token) are in /etc/homelab-updates.conf, written by setup-homelab-updates.sh.
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
source "$(dirname "$(readlink -f "$0")")/lib.sh"
source /etc/homelab-updates.conf     # MQTT_HOST MQTT_USER MQTT_PASS NTFY_TOKEN

STATE=/var/lib/homelab-updates
mkdir -p $STATE /var/log/update-all

publish() {   # publish <topic> <message>   (retained, so HA keeps it across restarts)
  mosquitto_pub -h "$MQTT_HOST" -u "$MQTT_USER" -P "$MQTT_PASS" -r -t "$1" -m "$2"
}

notify() {    # notify <title> <message> [priority]
  curl -s -m 5 -H "Authorization: Bearer $NTFY_TOKEN" -H "Title: $1" -H "Priority: ${3:-default}" \
    -d "$2" http://192.168.10.162/home-alerts >/dev/null
}

# Keep text safe inside JSON: drop quotes and backslashes.
clean() { echo "$1" | tr -d '"\\'; }

# Tell HA about an item (once is enough, but repeating it is harmless).
# Each item is its own small device named after the service, so HA's Updates list shows "Immich", "Grafana"...
# The entity takes the device's name (name: null). Model says where it runs.
announce() {
  local item=$1 name=$2 id=homelab_${1//-/_} where
  if [ "${item#*-}" = host ]; then where="Proxmox host"; else where="CT ${item#*-} on ${item%%-*}"; fi
  publish "homeassistant/update/$id/config" "{
    \"name\": null,
    \"unique_id\": \"$id\",
    \"object_id\": \"$id\",
    \"state_topic\": \"homelab/updates/$item/state\",
    \"command_topic\": \"homelab/updates/$item/install\",
    \"payload_install\": \"install\",
    \"device\": {\"identifiers\": [\"$id\"], \"name\": \"$name\", \"model\": \"$where\", \"manufacturer\": \"Homelab\"}
  }"
}

# Send an item's state to HA. HA shows "update available" when installed and latest differ.
report() {   # report <item> <name> <installed> <latest> <note> <in_progress true|false>
  publish "homelab/updates/$1/state" "{
    \"installed_version\": \"$(clean "$3")\",
    \"latest_version\": \"$(clean "$4")\",
    \"title\": \"$(clean "$2")\",
    \"release_summary\": \"$(clean "$5")\",
    \"in_progress\": $6
  }"
}

check_one() {   # check_one <item> <name>   -> reports to HA, prints "<name> <installed> → <latest>" if there's an update
  local result installed latest note
  result=$(check_item $1)
  installed=$(field "$result" installed); latest=$(field "$result" latest); note=$(field "$result" note)
  [ -n "$installed" ] && [ -n "$latest" ] || { installed="check failed"; latest="check failed"; }
  echo "$1|$2|$installed|$latest|$note" > $STATE/$1
  report $1 "$2" "$installed" "$latest" "$note" false
  [ "$installed" != "$latest" ] && echo "$2 $installed → $latest"
  true
}

cmd_check() {
  local item name line available="" seen=""
  while read -r item name; do
    announce $item "$name"
    line=$(check_one $item "$name")
    [ -n "$line" ] && available+="$line"$'\n'
    seen+=" $item"
  done < <(list_items)

  # Items that no longer exist: remove their entity from HA (empty retained message) and forget them.
  for file in $STATE/*; do
    [ -f "$file" ] || continue
    item=$(basename "$file")
    [[ " $seen " == *" $item "* ]] && continue
    publish "homeassistant/update/homelab_${item//-/_}/config" ""
    publish "homelab/updates/$item/state" ""
    rm -f "$file"
  done

  echo -n "${available:-Everything is up to date.$'\n'}"
  if [ "${1:-}" = "--notify" ] && [ -n "$available" ]; then
    notify "Updates available ($(echo -n "$available" | grep -c .))" "$available
Install from Home Assistant (Settings → Updates) or run update-all on pve01."
  fi
}

cmd_install() {
  local item=$1 name installed latest note log
  [ -f $STATE/$item ] || { echo "unknown item $item"; return 1; }
  IFS='|' read -r _ name installed latest note < $STATE/$item
  log=/var/log/update-all/$(date +%F_%H%M)-$item.log

  # Show the spinner in HA right away, even if this has to wait for another update to finish first.
  report $item "$name" "$installed" "$latest" "${note:+$note - }waiting for another update to finish" true

  # One update at a time, whether it came from HA or from update-all.
  exec 9>/run/homelab-updates.lock
  flock 9

  report $item "$name" "$installed" "$latest" "$note" true
  run_item $item > $log 2>&1
  case $? in
    0) notify "✓ $name updated" "$installed → $latest" ;;
    1) notify "✗ $name not updated" "The backup failed, so nothing was changed. Log: $log" high ;;
    *) notify "✗ $name update failed" "$(tail -3 $log)
Full log: $log" high ;;
  esac
  check_one $item "$name" >/dev/null
}

cmd_listen() {
  # Each Install tap arrives as: homelab/updates/<item>/install install
  mosquitto_sub -h "$MQTT_HOST" -u "$MQTT_USER" -P "$MQTT_PASS" -v -t 'homelab/updates/+/install' |
  while read -r topic _; do
    item=$(echo "$topic" | cut -d/ -f3)
    echo "Install requested: $item"
    bash "$0" install "$item" &
  done
}

case "${1:-}" in
  check)   cmd_check "${2:-}" ;;
  install) cmd_install "${2:?item}" ;;
  listen)  cmd_listen ;;
  *) echo "usage: homelab-updates check [--notify] | install <item> | listen"; exit 1 ;;
esac
