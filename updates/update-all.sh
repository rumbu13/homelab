#!/bin/bash
# update-all - see what has updates on pve01 and pve02, tick what to apply, apply it.
#   1. Checks everything (containers and both hosts) - changes nothing.
#   2. Checklist of only what has an update, with the versions. Risky ones (Frigate, AI tools, hosts) unticked.
#   3. For every ticked item: backup -> its update -> ✓ / ✗. No backup, no update. One failure doesn't stop the rest.
#   4. Summary on screen and on ntfy. Full log in /var/log/update-all/.
#   update-all --check   only step 1, nothing else.
#
# The same checks and updates are available on the phone in Serenity Control (Services -> Updates),
# through the homelab-updates service.
#
# Run as root on pve01:  update-all
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
source "$(dirname "$(readlink -f "$0")")/lib.sh"

[ "$(id -u)" = 0 ] && [ "$(hostname)" = pve01 ] || { echo "✗ run as root on pve01"; exit 1; }
mkdir -p /var/log/update-all
LOG=/var/log/update-all/$(date +%F_%H%M).log

# 0. The newest update commands in the containers, then: anything not covered?
refresh_update_commands
missing=$(list_missing)
if [ -n "$missing" ]; then
  echo "Not covered by update-all:"
  echo "$missing" | sed 's/^/  /'
  echo
fi

# 1. Check everything
echo "Checking for updates (a few minutes; Docker images are downloaded but nothing is restarted)..."
ITEMS=()
declare -A NAME
while read -r item name; do
  NAME[$item]=$name
  printf "  %-14s " "$name"
  result=$(check_item $item)
  installed=$(field "$result" installed); latest=$(field "$result" latest); note=$(field "$result" note)
  if [ -z "$latest" ]; then
    echo "? check failed"
  elif [ "$installed" = "$latest" ]; then
    echo "up to date${note:+ ($note)}"
  else
    echo "$installed → $latest${note:+ ($note)}"
    state=ON
    [[ " $RISKY " == *" $item "* ]] && state=OFF
    ITEMS+=("$item" "$name  $installed → $latest" "$state")
  fi
done < <(list_items)

if [ ${#ITEMS[@]} -eq 0 ]; then echo; echo "✓ Everything is up to date."; exit 0; fi
if [ "${1:-}" = "--check" ]; then exit 0; fi

# 2. Checklist
CHOSEN=$(whiptail --title "update-all" --checklist \
  "Updates available. Space = tick, Enter = start. Each container is backed up first." \
  22 78 14 "${ITEMS[@]}" 3>&1 1>&2 2>&3) || { echo "Cancelled, nothing done."; exit 0; }
CHOSEN=$(echo $CHOSEN | tr -d '"')
[ -n "$CHOSEN" ] || { echo "Nothing ticked, nothing done."; exit 0; }

# 3. Backup + update, one item at a time (and never at the same time as an Install from Serenity Control)
exec 9>/run/homelab-updates.lock
flock -n 9 || { echo "An update started from Serenity Control is running - waiting for it..."; flock 9; }
SUMMARY=""
FAILED=0
for item in $CHOSEN; do
  name=${NAME[$item]}
  echo
  echo "=== $name ($item) ===" | tee -a $LOG
  run_item $item 2>&1 | tee -a $LOG | sed 's/^/    /'
  case ${PIPESTATUS[0]} in
    0) SUMMARY+="✓ $name"$'\n' ;;
    1) SUMMARY+="✗ $name: backup failed, not updated"$'\n'; FAILED=1 ;;
    *) SUMMARY+="✗ $name: update failed (backup kept, restore command in the log)"$'\n'; FAILED=1 ;;
  esac
done

# 4. Summary, here and on ntfy
echo
echo "=== Summary ==="
echo -n "$SUMMARY"
echo "Full log: $LOG"

# Refresh what Serenity Control shows (in the background)
command -v homelab-updates >/dev/null && { flock -u 9; homelab-updates check >/dev/null 2>&1 & }

TOKEN=$(ssh -n pve02 "sed -n 's/^TOK=//p' /usr/local/bin/nut-ntfy" 2>/dev/null)
if [ -n "$TOKEN" ]; then
  [ $FAILED = 1 ] && priority=high || priority=default
  curl -s -m 5 -H "Authorization: Bearer $TOKEN" -H "Title: update-all" -H "Priority: $priority" \
    -d "$SUMMARY" http://192.168.10.162/home-alerts >/dev/null
fi
