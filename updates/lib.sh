#!/bin/bash
# lib.sh - shared by update-all and homelab-updates (for Serenity Control). Not run on its own.
#
# An "item" is something that can be updated, named <host>-<CT> (pve01-140) or <host>-host (pve01-host), or
# pve01-nvidia: the graphics driver of the host and of its containers together (nvidia.sh).
# Every item can be checked (installed / latest) and updated (backup first, then its update command).

# Started by systemd there is no HOME, and some programs in the containers don't start without it (Ollama).
export HOME=/root

HOSTS="pve01 pve02"
declare -A BACKUP_STORAGE=([pve01]=backup [pve02]=local)   # fast local disks
RISKY="pve01-175 pve01-172 pve01-173 pve01-176 pve01-host pve02-host pve01-nvidia"   # Frigate, AI tools, hosts, driver: you decide

# Names shown in Serenity Control and in update-all (anything not listed shows its container hostname).
declare -A FRIENDLY=(
  [pve01-108]="qBittorrent"   [pve01-110]="Emby"          [pve01-126]="Seerr"
  [pve01-127]="MeTube"        [pve01-128]="Books (CWA)"   [pve01-129]="Private"   [pve01-135]="Vaultwarden"
  [pve01-140]="Immich"        [pve01-141]="UrBackup"      [pve01-145]="NuGet"
  [pve01-150]="OpenCloud"     [pve01-170]="Ollama"        [pve01-171]="Open WebUI"
  [pve01-172]="ComfyUI"       [pve01-173]="Forge"         [pve01-174]="Voice (Whisper/Piper)"
  [pve01-175]="Frigate"       [pve01-176]="AI Toolkit"    [pve01-190]="Samba + FileBrowser"
  [pve02-119]="NPM + CrowdSec" [pve02-142]="Grafana"      [pve02-161]="Uptime Kuma"
  [pve02-162]="ntfy"          [pve02-163]="Dashboard"     [pve02-164]="MQTT"
  [pve02-165]="Mail relay"    [pve01-host]="pve01 (host)" [pve02-host]="pve02 (host)"
)

source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/nvidia.sh"

# Run a command on a host: directly on pve01, over ssh on pve02.
# Input is cut off (</dev/null, ssh -n) so a command never swallows the list a loop is reading.
on() {
  local host=$1; shift
  if [ "$host" = "$(hostname)" ]; then bash -c "$*" </dev/null; else ssh -n "$host" "$*"; fi
}

# After a git pull: the containers get the update commands that are new here. Not while something is being updated,
# because that may be running the old one. Then the next check does it.
refresh_update_commands() {
  (
    flock -n 9 || exit 0
    bash "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/install.sh" --changed 9>&- </dev/null
  ) 9>/run/homelab-updates.lock
}

# Print one line "<item> <name>" for everything that can be updated, plus a line per host.
# Containers that are stopped, have no update command, or update themselves are left out.
list_items() {
  local host ct name
  for host in $HOSTS; do
    for ct in $(on $host "pct list | awk 'NR>1 && \$2==\"running\" {print \$1}'"); do
      on $host "pct exec $ct -- test -x /usr/bin/update" 2>/dev/null || continue
      on $host "pct exec $ct -- grep -q 'updates itself' /usr/bin/update" 2>/dev/null && continue
      name=${FRIENDLY[$host-$ct]:-$(on $host "pct config $ct | awk '/^hostname:/ {print \$2}'")}
      echo "$host-$ct $name"
    done
    echo "$host-host ${FRIENDLY[$host-host]}"
  done
  command -v nvidia-smi >/dev/null && echo "pve01-nvidia NVIDIA driver"
  true
}

# Print the containers that update-all can't cover (stopped, or no update command).
list_missing() {
  local host ct name
  for host in $HOSTS; do
    for ct in $(on $host "pct list | awk 'NR>1 {print \$1}'"); do
      name=$(on $host "pct config $ct | awk '/^hostname:/ {print \$2}'")
      if ! on $host "pct status $ct" | grep -q running; then
        echo "CT $ct $name ($host): stopped, not checked"
      elif ! on $host "pct exec $ct -- test -x /usr/bin/update" 2>/dev/null; then
        echo "CT $ct $name ($host): no update command"
      fi
    done
  done
}

# Check one item. Prints the lines installed=..., latest=... and maybe note=...
check_item() {
  local item=$1 host=${1%%-*} ct=${1#*-} result warning=""
  if [ "$ct" = nvidia ]; then
    check_nvidia
  elif [ "$ct" = host ]; then
    result=$(on $host "apt-get update -qq >/dev/null 2>&1
      names=\$(apt list --upgradable 2>/dev/null | grep upgradable | cut -d/ -f1)
      count=\$(echo \"\$names\" | grep -c .)
      echo installed=current
      case \$count in 0) echo latest=current ;; 1) echo \"latest=1 package\" ;; *) echo \"latest=\$count packages\" ;; esac
      note=\$(echo \$names | sed 's/ /, /g')
      newest=\$(ls /boot/vmlinuz-* | sed 's#/boot/vmlinuz-##' | sort -V | tail -1)
      [ \"\$(uname -r)\" != \"\$newest\" ] && note=\"\${note:+\$note. }New kernel \$newest installed, waiting for a reboot\"
      [ -n \"\$note\" ] && echo \"note=\$note\"
      true")
    [ $host = pve01 ] && warning=$(check_driver_of_new_kernel)
    echo "$result" | grep -v "^note="
    warning+="${warning:+. }$(field "$result" note)"
    [ -z "$warning" ] || echo "note=${warning%. }"
  else
    on $host "pct exec $ct -- update --check" 2>/dev/null
  fi
}

# Update one item: backup first (containers), then its update command. Output goes to stdout.
# Returns 0 on success, 1 if the backup failed (nothing was updated), 2 if the update failed.
run_item() {
  local item=$1 host=${1%%-*} ct=${1#*-}
  if [ "$ct" = nvidia ]; then
    update_nvidia 2>&1
    return
  fi

  if [ "$ct" = host ]; then
    echo "Upgrading the packages of $host (no backup possible, never rebooted)..."
    on $host "export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold dist-upgrade" 2>&1 \
      || return 2
    return 0
  fi

  local storage=${BACKUP_STORAGE[$host]}
  echo "Backup of CT $ct to '$storage'..."
  # --notification-mode legacy-sendmail with no mail address = Proxmox sends no ntfy/mail for this backup.
  # (We report the result ourselves; the nightly backup jobs keep their notifications.)
  on $host "vzdump $ct --storage $storage --mode snapshot --compress zstd --notes-template 'before update' --notification-mode legacy-sendmail" >/dev/null 2>&1 \
    || { echo "✗ Backup failed - not updating."; return 1; }
  echo "✓ Backup done"

  # No keyboard (</dev/null in "on") and a time limit: an update that waits for a question fails instead of hanging.
  echo "Updating..."
  on $host "timeout 45m pct exec $ct -- update" 2>&1 || {
    local disk newest prefix=""
    disk=$(on $host "pct config $ct | awk -F'[ :]+' '/^rootfs:/ {print \$2}'")
    newest=$(on $host "pvesm list $storage --vmid $ct | awk 'NR>1 {print \$1}' | sort | tail -1")
    [ $host = pve01 ] || prefix="ssh $host "
    echo "✗ Update failed. To go back to the backup just made:"
    echo "  ${prefix}pct stop $ct; ${prefix}pct restore $ct $newest --force --storage $disk; ${prefix}pct start $ct"
    return 2
  }
  return 0
}

# Read one field (installed, latest, note) from check_item's output.
field() { echo "$1" | sed -n "s/^$2=//p" | head -1; }
