#!/bin/bash
# homelab-updates - looks for the homelab's updates and installs them. Runs on pve01; uses the same checks and
# backup + update as update-all. Serenity Control shows what it finds, and starts it (Services -> Updates).
#
#   homelab-updates check            check everything
#   homelab-updates check --notify   same, plus one ntfy message if anything has an update (daily timer)
#   homelab-updates install <item>   backup + update one item, then report to ntfy
#
# What it found is in /var/lib/homelab-updates, one file for each item, and the logs in /var/log/update-all.
# read.sh of Serenity Control reads both.
# Settings (ntfy token) are in /etc/homelab-updates.conf, written by setup-homelab-updates.sh.
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
source "$(dirname "$(readlink -f "$0")")/lib.sh"
source /etc/homelab-updates.conf     # NTFY_TOKEN

STATE=/var/lib/homelab-updates
mkdir -p $STATE /var/log/update-all

notify() {    # notify <title> <message> [priority]
  curl -s -m 5 -H "Authorization: Bearer $NTFY_TOKEN" -H "Title: $1" -H "Priority: ${3:-default}" \
    -d "$2" http://192.168.10.162/home-alerts >/dev/null
}

check_one() {   # check_one <item> <name>   -> keeps the result, prints "<name> <installed> → <latest>" if there's an update
  local result installed latest note
  result=$(check_item $1)
  installed=$(field "$result" installed); latest=$(field "$result" latest); note=$(field "$result" note)
  [ -n "$installed" ] && [ -n "$latest" ] || { installed="check failed"; latest="check failed"; }
  echo "$1|$2|$installed|$latest|$note" > $STATE/$1
  [ "$latest" = "check failed" ] && echo "$2: check failed" >&2   # on the screen, not on the phone
  [ "$installed" != "$latest" ] && echo "$2 $installed → $latest"
  true
}

cmd_check() {
  local item name line available="" seen=""
  refresh_update_commands >&2      # on the screen, not on the phone
  while read -r item name; do
    line=$(check_one $item "$name")
    [ -n "$line" ] && available+="$line"$'\n'
    seen+=" $item"
  done < <(list_items)

  # Items that no longer exist: forget them.
  for file in $STATE/*; do
    [ -f "$file" ] || continue
    item=$(basename "$file")
    [[ " $seen " == *" $item "* ]] && continue
    rm -f "$file"
  done

  echo -n "${available:-Everything is up to date.$'\n'}"
  if [ "${1:-}" = "--notify" ] && [ -n "$available" ]; then
    notify "Updates available ($(echo -n "$available" | grep -c .))" "$available
Install in Serenity Control (http://192.168.10.166:5080/services/updates) or run update-all on pve01."
  fi
}

cmd_install() {
  local item=$1 name installed latest note log
  [ -f $STATE/$item ] || { echo "unknown item $item"; return 1; }
  IFS='|' read -r _ name installed latest note < $STATE/$item
  log=/var/log/update-all/$(date +%F_%H%M)-$item.log

  # One update at a time, whether it came from Serenity Control or from update-all.
  exec 9>/run/homelab-updates.lock
  flock 9

  run_item $item > $log 2>&1
  case $? in
    0) notify "✓ $name updated" "$installed → $latest" ;;
    1) notify "✗ $name not updated" "The backup failed, so nothing was changed. Log: $log" high ;;
    *) notify "✗ $name update failed" "$(tail -3 $log)
Full log: $log" high ;;
  esac
  check_one $item "$name" >/dev/null
}

case "${1:-}" in
  check)   cmd_check "${2:-}" ;;
  install) cmd_install "${2:?item}" ;;
  *) echo "usage: homelab-updates check [--notify] | install <item>"; exit 1 ;;
esac
