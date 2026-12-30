#!/bin/bash
# install.sh - put an /usr/bin/update command into every container built from this repo.
#   It only writes the update commands; it does not run any update.
#   An existing /usr/bin/update is kept as /usr/bin/update.bak.
#   Containers on pve02 are reached with "ssh pve02".
#   Those that have the same one already are left alone.
#
# Run as root on pve01:  bash updates/install.sh
#   --changed   say only what was replaced. homelab-updates and update-all do this before they check, so after a
#               git pull there is nothing to run by hand.
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
cd "$(dirname "$0")"
only_changed=no; [ "${1:-}" = --changed ] && only_changed=yes
say() { [ $only_changed = yes ] || echo "$1"; }

# host  CT   kind         folder (Docker only)   service
SERVICES="
pve01 108  qbittorrent  -                      qBittorrent
pve01 110  emby         -                      Emby
pve01 127  docker       /opt/metube-docker     MeTube
pve01 135  docker       /opt/vaultwarden-docker Vaultwarden
pve01 126  docker       /opt/seerr             Seerr
pve01 128  docker       /opt/cwa               Books (CWA)
pve01 129  docker       /opt/private           Private
pve01 140  docker       /opt/immich            Immich
pve01 141  docker       /opt/urbackup          UrBackup
pve01 145  docker       /opt/bagetter          NuGet
pve01 150  docker       /opt/opencloud         OpenCloud
pve01 170  ollama       -                      Ollama
pve01 171  docker       /opt/openwebui         Open WebUI
pve01 174  docker       /opt/voice             Voice (Whisper/Piper)
pve01 175  docker       /opt/frigate           Frigate
pve01 190  apt          -                      Samba + FileBrowser
pve01 172  comfyui      -                      ComfyUI
pve01 173  forge        -                      Forge Neo
pve01 176  aitoolkit    -                      AI Toolkit
pve02 119  docker       /opt/npm               NPM + CrowdSec
pve02 142  docker       /opt/metrics           Grafana + VictoriaMetrics
pve02 161  docker       /opt/kuma              Uptime Kuma
pve02 162  docker       /opt/ntfy              ntfy
pve02 163  docker       /opt/homepage          Dashboard
pve02 164  apt          -                      MQTT (Mosquitto)
pve02 165  apt          -                      Mail relay (Postfix)
"

# Run a command on the right host: here for pve01, over ssh for pve02.
# Without input, so that it never swallows the list that the loop reads.
on() {
  local host=$1; shift
  if [ "$host" = "$(hostname)" ]; then "$@" </dev/null; else ssh -n "$host" "$*"; fi
}

[ "$(id -u)" = 0 ] && [ "$(hostname)" = pve01 ] || { echo "✗ run as root on pve01"; exit 1; }

echo "$SERVICES" | while read -r host ct kind dir name; do
  [ -z "$host" ] && continue

  if ! on $host pct status $ct >/dev/null 2>&1; then
    say "  - CT $ct $name: not found on $host, skipped"; continue
  fi
  if ! on $host pct status $ct | grep -q running; then
    say "  - CT $ct $name: not running, skipped"; continue
  fi
  if [ "$kind" = docker ] && ! on $host pct exec $ct -- test -d $dir; then
    say "  ✗ CT $ct $name: folder $dir not found, skipped"; continue
  fi

  # The update command for this container: the kind's file, with the folder filled in for Docker.
  sed "s#__DIR__#$dir#g" $kind.sh > /tmp/update-$ct

  if [ "$(sha256sum < /tmp/update-$ct | cut -d' ' -f1)" = "$(on $host pct exec $ct -- sha256sum /usr/bin/update 2>/dev/null | cut -d' ' -f1)" ]; then
    rm -f /tmp/update-$ct
    say "  = CT $ct $name: has it already"; continue
  fi

  # Keep an existing update command as update.bak (cp -n never overwrites an older .bak).
  on $host pct exec $ct -- cp -n /usr/bin/update /usr/bin/update.bak 2>/dev/null
  if [ "$host" = "$(hostname)" ]; then
    pct push $ct /tmp/update-$ct /usr/bin/update --perms 755 && result="✓" || result="✗"
  else
    ssh $host "pct exec $ct -- bash -c 'cat > /usr/bin/update && chmod 755 /usr/bin/update'" < /tmp/update-$ct && result="✓" || result="✗"
  fi
  rm -f /tmp/update-$ct
  echo "  $result CT $ct $name ($kind): new update command"
done

[ $only_changed = no ] || exit 0
echo
echo "Done. Nothing was updated yet. Update one service with:  pct exec <CT> -- update"
echo "(for CTs on pve02:  ssh pve02 pct exec <CT> -- update)"
