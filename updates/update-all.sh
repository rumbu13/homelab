#!/bin/bash
# update-all - update the containers on pve01 and pve02 from one checklist.
#   For every container you tick: backup -> its own "update" command -> ✓ / ✗.
#   No backup, no update: if the backup fails, that container is skipped.
#   One failure doesn't stop the others. Summary at the end, also sent to ntfy.
#   Full log: /var/log/update-all/<date>.log
#
# The two Proxmox hosts are in the list too (unticked): their packages are upgraded, but they are never
# rebooted - you are told when a new kernel waits for a reboot. Hosts can't be backed up with vzdump.
# Not included: Home Assistant (own Updates panel) and the apps that update themselves (arr apps, Bazarr).
# Before the checklist, it lists every container that has NO update command, so nothing is forgotten.
#
# Run as root on pve01:  update-all     (after: ln -sf ~/homelab/updates/update-all.sh /usr/local/sbin/update-all)
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH

HOSTS="pve01 pve02"
declare -A BACKUP_STORAGE=([pve01]=backup [pve02]=local)   # fast local disks
OFF_BY_DEFAULT="175 172 173 176"                           # Frigate + AI tools: tick them when you choose
NTFY=http://192.168.10.162/home-alerts

# Run a command on a host: directly on pve01, over ssh on pve02.
on() {
  local host=$1; shift
  if [ "$host" = "$(hostname)" ]; then bash -c "$*"; else ssh -n "$host" "$*"; fi
}

[ "$(id -u)" = 0 ] && [ "$(hostname)" = pve01 ] || { echo "✗ run as root on pve01"; exit 1; }
mkdir -p /var/log/update-all
LOG=/var/log/update-all/$(date +%F_%H%M).log

# 1. Find every running container that has an update command (and doesn't just update itself)
echo "Looking for containers with an update command..."
ITEMS=()
MISSING=""
for host in $HOSTS; do
  for ct in $(on $host "pct list | awk 'NR>1 {print \$1}'"); do
    name=$(on $host "pct config $ct | awk '/^hostname:/ {print \$2}'")
    if ! on $host "pct status $ct" | grep -q running; then
      MISSING+="  CT $ct $name ($host): stopped, not checked"$'\n'; continue
    fi
    if ! on $host "pct exec $ct -- test -x /usr/bin/update" 2>/dev/null; then
      MISSING+="  CT $ct $name ($host): no update command"$'\n'; continue
    fi
    on $host "pct exec $ct -- grep -q 'updates itself' /usr/bin/update" 2>/dev/null && continue
    state=ON
    [[ " $OFF_BY_DEFAULT " == *" $ct "* ]] && state=OFF
    ITEMS+=("$host:$ct" "$name" "$state")
  done
done
for host in $HOSTS; do
  ITEMS+=("$host:host" "$host itself (packages, no reboot)" OFF)
done

if [ -n "$MISSING" ]; then
  echo
  echo "Not covered by update-all:"
  echo -n "$MISSING"
  echo
  read -r -p "Press Enter for the checklist..." _
else
  echo "✓ Every container on both hosts is covered."
  sleep 2
fi
[ ${#ITEMS[@]} -gt 0 ] || { echo "✗ no containers with an update command found"; exit 1; }

# 2. Checklist
CHOSEN=$(whiptail --title "update-all" --checklist \
  "Tick the containers to update (space = tick, Enter = start).\nEach one is backed up first." \
  25 70 16 "${ITEMS[@]}" 3>&1 1>&2 2>&3) || { echo "Cancelled, nothing done."; exit 0; }
CHOSEN=$(echo $CHOSEN | tr -d '"')
[ -n "$CHOSEN" ] || { echo "Nothing ticked, nothing done."; exit 0; }

# 3. Backup + update, one container at a time
SUMMARY=""
FAILED=0
for item in $CHOSEN; do
  host=${item%%:*}; ct=${item#*:}

  # A host: upgrade its packages, never reboot, say if a new kernel is waiting
  if [ "$ct" = host ]; then
    echo
    echo "=== $host (host packages, no backup possible) ===" | tee -a $LOG
    if on $host "export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold dist-upgrade" 2>&1 | tee -a $LOG | sed 's/^/    /'; [ ${PIPESTATUS[0]} -eq 0 ]; then
      running=$(on $host "uname -r")
      newest=$(on $host "ls /boot/vmlinuz-* | sed 's#/boot/vmlinuz-##' | sort -V | tail -1")
      if [ "$running" != "$newest" ]; then
        echo "  ✓ updated - reboot $host when convenient (new kernel $newest)" | tee -a $LOG
        SUMMARY+="✓ $host packages (reboot needed for kernel $newest)"$'\n'
      else
        echo "  ✓ updated" | tee -a $LOG
        SUMMARY+="✓ $host packages"$'\n'
      fi
    else
      echo "  ✗ package upgrade failed (details in $LOG)" | tee -a $LOG
      SUMMARY+="✗ $host packages: upgrade failed"$'\n'; FAILED=1
    fi
    continue
  fi

  name=$(on $host "pct config $ct | awk '/^hostname:/ {print \$2}'")
  storage=${BACKUP_STORAGE[$host]}
  echo
  echo "=== CT $ct $name ($host) ===" | tee -a $LOG

  echo "  backup to '$storage'..." | tee -a $LOG
  if ! on $host "vzdump $ct --storage $storage --mode snapshot --compress zstd --notes-template 'before update-all'" >>$LOG 2>&1; then
    echo "  ✗ backup failed - update skipped (details in $LOG)" | tee -a $LOG
    SUMMARY+="✗ $name: backup failed, not updated"$'\n'; FAILED=1
    continue
  fi
  echo "  ✓ backup done" | tee -a $LOG

  echo "  updating..." | tee -a $LOG
  if on $host "pct exec $ct -- update" 2>&1 | tee -a $LOG | sed 's/^/    /'; [ ${PIPESTATUS[0]} -eq 0 ]; then
    echo "  ✓ updated" | tee -a $LOG
    SUMMARY+="✓ $name"$'\n'
  else
    disk=$(on $host "pct config $ct | awk -F'[ :]+' '/^rootfs:/ {print \$2}'")
    newest=$(on $host "pvesm list $storage --vmid $ct | awk 'NR>1 {print \$1}' | sort | tail -1")
    prefix=""; [ $host = pve01 ] || prefix="ssh $host "
    echo "  ✗ update failed - to go back to the backup just made:" | tee -a $LOG
    echo "    ${prefix}pct stop $ct; ${prefix}pct restore $ct $newest --force --storage $disk; ${prefix}pct start $ct" | tee -a $LOG
    SUMMARY+="✗ $name: update failed (backup is on $host:$storage)"$'\n'; FAILED=1
  fi
done

# 4. Summary, here and on ntfy
echo
echo "=== Summary ==="
echo -n "$SUMMARY"
echo "Full log: $LOG"

TOKEN=$(ssh -n pve02 "sed -n 's/^TOK=//p' /usr/local/bin/nut-ntfy" 2>/dev/null)
if [ -n "$TOKEN" ]; then
  [ $FAILED = 1 ] && priority=high || priority=default
  curl -s -m 5 -H "Authorization: Bearer $TOKEN" -H "Title: update-all" -H "Priority: $priority" \
    -d "$SUMMARY" $NTFY >/dev/null
fi
