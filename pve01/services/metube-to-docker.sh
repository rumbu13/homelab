#!/bin/bash
# metube-to-docker.sh - run MeTube (CT 127) from the official Docker image instead of the old tteck install.
#   Same container, same IP, same port (8081), same download folders -> NPM and metube.rumbu.ro don't change.
#   The old systemd service is only switched off, not deleted.
#   Afterwards updating is:  pct exec 127 -- update   (= docker compose pull + up)
#
# Undo (back to the old install):
#   pct exec 127 -- bash -c 'cd /opt/metube-docker && docker compose down; systemctl enable --now metube'
#
# Run as root on pve01:  bash pve01/services/metube-to-docker.sh
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
ID=127
DIR=/opt/metube-docker
T=7
step() { echo; echo "[$1/$T] $2"; }
ok()   { echo "      ✓ $1"; }
die()  { echo "      ✗ $1"; exit 1; }

step 1 "Checking"
[ "$(id -u)" = 0 ] && [ "$(hostname)" = pve01 ] || die "run as root on pve01"
pct status $ID | grep -q running || die "CT $ID is not running - start it first"
pct exec $ID -- systemctl cat metube >/dev/null 2>&1 || die "no metube service in CT $ID - nothing to migrate"
ok "CT $ID running, old metube service found"

step 2 "Reading the old service's settings (they are reused as they are)"
# Settings set directly in the unit (Environment=...) and in any EnvironmentFile it loads.
pct exec $ID -- bash -c '
  systemctl show metube -p Environment --value | tr " " "\n"
  for f in $(systemctl show metube -p EnvironmentFiles --value | cut -d" " -f1); do
    [ -f "$f" ] && grep -v "^#" "$f"
  done' | grep "=" > /tmp/metube.env
[ -s /tmp/metube.env ] || echo "DOWNLOAD_DIR=/downloads" > /tmp/metube.env
sed 's/^/      /' /tmp/metube.env
ok "settings read"

step 3 "Backup first (local backup disk)"
vzdump $ID --storage backup --mode snapshot --compress zstd --notes-template "before MeTube -> Docker" >/dev/null 2>&1 \
  || die "backup failed - stopping, nothing changed"
ok "backup done"

step 4 "Allowing Docker in the container (nesting, keyctl) + restart"
echo "      features before: $(pct config $ID | grep '^features:' || echo none)"
pct set $ID --features nesting=1,keyctl=1
pct reboot $ID; sleep 10
ok "features set, container restarted"

step 5 "Switching off the old service (kept, not deleted)"
pct exec $ID -- systemctl disable --now metube >/dev/null 2>&1
ok "old metube service stopped and disabled"

step 6 "Installing Docker"
# If the install fails (often apt still busy right after the restart), wait and try once more, showing the error.
pct exec $ID -- bash -c 'command -v docker >/dev/null || curl -fsSL https://get.docker.com | sh >/tmp/docker-install.log 2>&1' \
  || { echo "      first try failed, retrying in 30 s..."; sleep 30
       pct exec $ID -- bash -c 'curl -fsSL https://get.docker.com | sh >/tmp/docker-install.log 2>&1' \
       || { pct exec $ID -- tail -15 /tmp/docker-install.log; die "Docker install failed (log above)"; }; }
pct exec $ID -- docker compose version >/dev/null 2>&1 || die "Docker install failed"
ok "$(pct exec $ID -- docker --version)"

step 7 "Starting MeTube from the official image"
# Every folder mentioned in the settings is mounted at the same path, so the settings work unchanged.
VOLUMES=""
for path in $(cut -d= -f2- /tmp/metube.env); do
  case "$path" in /*) pct exec $ID -- mkdir -p "$path"; VOLUMES="$VOLUMES      - $path:$path"$'\n' ;; esac
done
pct exec $ID -- mkdir -p $DIR
pct push $ID /tmp/metube.env $DIR/metube.env
pct exec $ID -- bash -c "cat > $DIR/compose.yml" <<EOF
services:
  metube:
    image: ghcr.io/alexta69/metube:latest
    container_name: metube
    restart: unless-stopped
    network_mode: host          # same port as before (8081, or PORT from the settings)
    env_file: metube.env
    environment:
      - UID=0                   # same owner as the old install (it ran as root)
      - GID=0
    volumes:
$VOLUMES
EOF
pct exec $ID -- bash -c "cd $DIR && docker compose up -d" >/dev/null 2>&1 || die "docker compose up failed"

# The update command: same name the community scripts use, old one kept as update.bak
pct exec $ID -- bash -c "[ -f /usr/bin/update.bak ] || cp /usr/bin/update /usr/bin/update.bak 2>/dev/null
cat > /usr/bin/update <<'UPD'
#!/bin/bash
# Update MeTube: pull the newest official image and restart on it.
cd $DIR && docker compose pull && docker compose up -d && docker image prune -f
UPD
chmod +x /usr/bin/update"

PORT=$(grep '^PORT=' /tmp/metube.env | cut -d= -f2); PORT=${PORT:-8081}
for i in $(seq 1 30); do
  pct exec $ID -- curl -fs -o /dev/null http://localhost:$PORT && break
  sleep 2
done
pct exec $ID -- curl -fs -o /dev/null http://localhost:$PORT || die "MeTube is not answering on port $PORT - see: pct exec $ID -- docker logs metube"
ok "MeTube answering on port $PORT"
rm -f /tmp/metube.env

echo
echo "Done. Check https://metube.rumbu.ro and try one download."
echo "Update from now on:  pct exec $ID -- update"
