#!/bin/bash
# nvidia-boot.sh - installs a prepared NVIDIA driver at boot, before any container uses the card.
#   Swapping the driver while pve01 runs crashed the card (2026-12-31), so updates only prepare it, and this does
#   the install during the next reboot. Installed as /usr/local/sbin/nvidia-pending by updates/nvidia.sh.
#
#   nvidia-pending host     before the containers start (nvidia-pending-host.service, Before=pve-guests)
#   nvidia-pending guests   after they started (nvidia-pending-guests.service): same driver in the containers
#
# What waits is in /var/lib/nvidia-pending (the version). The log is /var/log/nvidia-pending.log.
DRIVERS=/srv/shared/drivers
PENDING=/var/lib/nvidia-pending
SYNC=/var/lib/nvidia-pending-sync          # the host was done; the containers still have to follow
LOG=/var/log/nvidia-pending.log
exec >>$LOG 2>&1
echo "== $(date '+%F %T') $1"

installer_of() { echo "$DRIVERS/NVIDIA-Linux-x86_64-$1.run"; }
driver_now()   { nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1; }

unload() {
  systemctl stop nvidia-persistence.service nvidia-persistenced.service 2>/dev/null
  for module in nvidia_uvm nvidia_drm nvidia_modeset nvidia; do
    ! grep -q "^$module " /proc/modules || rmmod $module || return 1
  done
}

load() {
  modprobe nvidia && modprobe nvidia_modeset && modprobe nvidia_drm && modprobe nvidia_uvm && nvidia-modprobe -c0 -u
  systemctl start nvidia-persistence.service nvidia-persistenced.service 2>/dev/null
  true
}

install_version() {   # install_version <version>
  sh "$(installer_of "$1")" --silent --dkms --kernel-module-type=open --no-x-check --no-questions && load && [ "$(driver_now)" = "$1" ]
}

notify() {   # notify <title> <message> [priority]  - same ntfy as the update system
  [ -f /etc/homelab-updates.conf ] && . /etc/homelab-updates.conf
  [ -n "${NTFY_TOKEN:-}" ] && curl -s -m 10 -H "Authorization: Bearer $NTFY_TOKEN" -H "Title: $1" -H "Priority: ${3:-default}" \
    -d "$2" http://192.168.10.162/home-alerts >/dev/null
}

case "$1" in
host)
  [ -f $PENDING ] || exit 0
  new=$(cat $PENDING); old=$(driver_now)
  rm -f $PENDING                       # once only, whatever happens: never a boot loop
  [ "$new" != "$old" ] || { echo "already $new"; exit 0; }
  echo "installing $new (was ${old:-none})"
  if unload && install_version "$new"; then
    echo "OK: $new"; touch $SYNC
  else
    echo "FAILED: $new, going back to $old"
    unload; install_version "$old" && echo "back on $old" || echo "$old doesn't load either"
    notify "✗ NVIDIA driver $new" "Did not work at boot, pve01 is back on ${old:-?}. Log: $LOG" high
  fi
  ;;
guests)
  [ -f $SYNC ] || exit 0
  rm -f $SYNC
  sleep 30
  /usr/local/sbin/nvidia-sync
  # What runs in them was started with the old libraries
  for ct in $(pct list | awk 'NR>1 && $2=="running" {print $1}'); do
    pct config "$ct" | grep -qE '^tags:.*\bgpu\b|/dev/nvidia|renderD129' && pct reboot "$ct"
  done
  notify "✓ NVIDIA driver $(driver_now)" "Installed at boot, containers updated."
  ;;
esac
