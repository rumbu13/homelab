#!/bin/bash
# ct-to-trixie.sh <id> [id...] - upgrade Debian 12 containers to Debian 13, one at a time, snapshot first.
set -u
for ID in "$@"; do
  echo; echo "================ CT $ID $(pct config $ID | awk '/^hostname:/{print $2}') ================"
  V=$(pct exec $ID -- cut -d. -f1 /etc/debian_version)
  [ "$V" = 12 ] || { echo "      - Debian $V, skipping"; continue; }
  echo "[1/5] Snapshot to the Toshiba (vzdump, ~1-3 min)"
  vzdump $ID --storage backup --mode snapshot --compress zstd --notes-template "before trixie" --quiet 1 \
    && echo "      ✓ done" || { echo "      ✗ snapshot failed - skipping CT $ID"; continue; }
  echo "[2/5] Switching apt sources bookworm -> trixie"
  pct exec $ID -- bash -c 'sed -i "s/bookworm/trixie/g" /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources 2>/dev/null; grep -rh "^[^#]" /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null | sed "s/^/      /"'
  echo "[3/5] Upgrading (apt, 2-5 min - progress below)"
  pct exec $ID -- bash -c 'export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get -y -o Dpkg::Options::=--force-confold full-upgrade && apt-get -y autoremove --purge' \
    | grep -E "^(Get|Setting up|Removing)" | awk '{c++} c%25==0{print "      ... " c " steps"} END{print "      ✓ " c " steps"}'
  echo "[4/5] Restarting the container"
  pct reboot $ID; sleep 8
  for i in $(seq 1 20); do pct exec $ID -- true 2>/dev/null && break; sleep 2; done
  echo "[5/5] Result"
  echo "      now: Debian $(pct exec $ID -- cat /etc/debian_version)"
  F=$(pct exec $ID -- systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | xargs)
  [ -z "$F" ] && echo "      ✓ no failed services" || echo "      ✗ FAILED services: $F  (tell Claude; rollback: restore the 'before trixie' backup)"
done
