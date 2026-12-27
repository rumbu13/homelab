#!/bin/bash
# vaultwarden-to-docker.sh - run Vaultwarden (CT 135) from the official Docker image instead of the old tteck build.
#   Same container, same IP, same port (8000), same data and settings -> NPM and vault.rumbu.ro don't change.
#   The old service and binary stay on disk (switched off), and the data is copied before anything starts.
#   Afterwards updating is:  pct exec 135 -- update   (= docker compose pull + up)
#
# Run as root on pve01:  bash pve01/services/vaultwarden-to-docker.sh
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
ID=135
OLD_DIR=/opt/vaultwarden
DIR=/opt/vaultwarden-docker
T=7
step() { echo; echo "[$1/$T] $2"; }
ok()   { echo "      ✓ $1"; }
die()  { echo "      ✗ $1"; exit 1; }

step 1 "Checking"
[ "$(id -u)" = 0 ] && [ "$(hostname)" = pve01 ] || die "run as root on pve01"
pct status $ID | grep -q running || die "CT $ID is not running - start it first"
pct exec $ID -- test -f $OLD_DIR/data/db.sqlite3 || die "no database in $OLD_DIR/data - stopping"
pct exec $ID -- test -f $OLD_DIR/.env || die "no settings file $OLD_DIR/.env - stopping"
if pct exec $ID -- grep -q '^ROCKET_TLS' $OLD_DIR/.env; then
  die "the old setup uses its own TLS (ROCKET_TLS in .env) - tell Claude, this script assumes plain http on :8000"
fi
OLD=$(pct exec $ID -- $OLD_DIR/bin/vaultwarden --version 2>/dev/null | awk '{print $2}')
ok "database and settings found, current version: ${OLD:-unknown}"

step 2 "Backup first (local backup disk)"
vzdump $ID --storage backup --mode snapshot --compress zstd --notes-template "before Vaultwarden -> Docker" >/dev/null 2>&1 \
  || die "backup failed - stopping, nothing changed"
ok "backup done"

step 3 "Allowing Docker in the container (nesting, keyctl) + restart"
if pct config $ID | grep -q "nesting=1"; then
  ok "already allowed"
else
  echo "      features before: $(pct config $ID | grep '^features:' || echo none)"
  pct set $ID --features nesting=1,keyctl=1
  pct reboot $ID; sleep 10
  ok "features set, container restarted"
fi

step 4 "Installing Docker (the old service keeps running meanwhile)"
# If the install fails (often apt still busy right after the restart), wait and try once more, showing the error.
pct exec $ID -- bash -c 'command -v docker >/dev/null || curl -fsSL https://get.docker.com | sh >/tmp/docker-install.log 2>&1' \
  || { echo "      first try failed, retrying in 30 s..."; sleep 30
       pct exec $ID -- bash -c 'curl -fsSL https://get.docker.com | sh >/tmp/docker-install.log 2>&1' \
       || { pct exec $ID -- tail -15 /tmp/docker-install.log; die "Docker install failed (log above)"; }; }
pct exec $ID -- docker compose version >/dev/null 2>&1 || die "Docker install failed"
ok "$(pct exec $ID -- docker --version)"

step 5 "Switching off the old service + copying the data"
pct exec $ID -- systemctl disable --now vaultwarden >/dev/null 2>&1
pct exec $ID -- tar -C $OLD_DIR -czf $OLD_DIR/data-before-docker.tgz data
ok "old service stopped and disabled, data copied to $OLD_DIR/data-before-docker.tgz"

step 6 "Starting Vaultwarden from the official image"
pct exec $ID -- mkdir -p $DIR
pct exec $ID -- bash -c "cat > $DIR/compose.yml" <<EOF
services:
  vaultwarden:
    image: vaultwarden/server:latest
    container_name: vaultwarden
    restart: unless-stopped
    env_file: $OLD_DIR/.env        # the old settings (admin token, signups, SMTP...) as they are
    environment:                   # only the paths and port change, to what the image expects
      - DATA_FOLDER=/data
      - WEB_VAULT_FOLDER=/web-vault
      - ROCKET_ADDRESS=0.0.0.0
      - ROCKET_PORT=80
      - TZ=Europe/Bucharest
    volumes:
      - $OLD_DIR/data:/data
    ports:
      - "8000:80"                  # same port as before
EOF
pct exec $ID -- bash -c "cd $DIR && docker compose up -d" >/dev/null 2>&1 || die "docker compose up failed"

# The update command: same name the community scripts use, old one kept as update.bak
pct exec $ID -- bash -c "[ -f /usr/bin/update.bak ] || cp /usr/bin/update /usr/bin/update.bak 2>/dev/null
cat > /usr/bin/update <<'UPD'
#!/bin/bash
# Update Vaultwarden: pull the newest official image and restart on it.
cd $DIR && docker compose pull && docker compose up -d && docker image prune -f
UPD
chmod +x /usr/bin/update"
ok "container started"

step 7 "Testing"
for i in $(seq 1 40); do
  pct exec $ID -- curl -fs -m 3 -o /dev/null http://127.0.0.1:8000/alive && break
  sleep 3
done
if pct exec $ID -- curl -fs -m 3 -o /dev/null http://127.0.0.1:8000/alive; then
  ok "answering on :8000"
  ok "version now: $(pct exec $ID -- docker exec vaultwarden /vaultwarden --version 2>/dev/null)"
else
  echo "      ✗ not answering - last log lines:"
  pct exec $ID -- docker logs --tail 25 vaultwarden
  echo
  echo "      Back to the old install:"
  echo "      pct exec $ID -- bash -c 'cd $DIR && docker compose down; systemctl enable --now vaultwarden'"
  exit 1
fi

echo
echo "Done. Test now: open https://vault.rumbu.ro, log in, open one item, and check the phone app syncs."
echo "Update from now on:  pct exec $ID -- update"
echo
echo "Back to the old install (only if something is wrong):"
echo "  pct exec $ID -- bash -c 'cd $DIR && docker compose down; systemctl enable --now vaultwarden'"
