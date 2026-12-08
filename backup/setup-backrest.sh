#!/bin/bash
# setup-backrest.sh - Backrest (web UI for restic) on pve01, as root, port 9898, reachable on the LAN.
# Used to browse and restore from the existing restic repository on the NVR; the nightly job stays in systemd.
# Run as root on pve01:  sudo bash /tmp/setup-backrest.sh
set -eu
command -v restic >/dev/null || { echo "restic missing - run setup-restic.sh first"; exit 1; }
D=$(mktemp -d)
curl -fsSL -o $D/install.sh https://raw.githubusercontent.com/garethgeorge/backrest/main/install.sh
echo "== installer downloaded ($(wc -l < $D/install.sh) lines) - running with --root --allow-remote-access"
cd $D && bash ./install.sh --root --allow-remote-access
rm -rf $D
# use the system restic (same version as the nightly job)
UNIT=$(systemctl list-unit-files | awk '/^backrest.*\.service/{print $1}' | head -1)
[ -n "$UNIT" ] && { mkdir -p /etc/systemd/system/$UNIT.d
  printf '[Service]\nEnvironment=BACKREST_RESTIC_COMMAND=%s\n' "$(command -v restic)" > /etc/systemd/system/$UNIT.d/restic.conf
  systemctl daemon-reload; systemctl restart $UNIT; }
sleep 3
ss -ltnp | grep 9898 || { echo "Backrest is not listening on 9898:"; journalctl -u "${UNIT:-backrest}" -n 20 --no-pager; exit 1; }
echo "== Backrest is up: http://192.168.1.197:9898  (create the login on first visit)"
