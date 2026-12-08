#!/bin/bash
# vw-docker.sh - move Vaultwarden (CT 135) from the old native build to the official Docker image, same data/IP/port.
set -eu
ID=135; D=/opt/vaultwarden
step() { echo; echo "[$1/6] $2"; }
ok()   { echo "      ✓ $1"; }

step 1 "Checking"
[ "$(hostname)" = pve01 ] || { echo "      ✗ run on pve01"; exit 1; }
pct exec $ID -- test -f $D/data/db.sqlite3 && ok "data found in $D/data" || { echo "      ✗ no database - stopping"; exit 1; }
OLD=$(pct exec $ID -- $D/bin/vaultwarden --version 2>/dev/null | head -1 | awk '{print $2}'); ok "current version: $OLD"

step 2 "Full backup of CT $ID to the Toshiba (vzdump, ~1 min)"
vzdump $ID --storage backup --mode snapshot --compress zstd --notes-template "before docker switch (vw $OLD)" 2>&1 | grep -E "INFO: (Finished|archive file size)|ERROR" | sed 's/^/      /'
ok "backup done"

step 3 "Enabling Docker support on the CT (nesting, keyctl) - restarts the CT, ~20 s"
if pct config $ID | grep -q "nesting=1"; then ok "already enabled"; else
  pct set $ID --features nesting=1,keyctl=1; pct reboot $ID
  echo -n "      waiting for the CT"; for i in $(seq 1 30); do pct exec $ID -- true 2>/dev/null && break; echo -n "."; sleep 2; done; echo
  ok "enabled, CT back up"; fi

step 4 "Stopping the native service (kept on disk as fallback) + data copy"
pct exec $ID -- bash -c "systemctl disable --now vaultwarden >/dev/null 2>&1; sleep 2
  tar -C $D -czf $D/data-backup-$OLD.tgz data && ls -lh $D/data-backup-$OLD.tgz | awk '{print \"      ✓ data copy: \" \$5 \" -> $D/data-backup-$OLD.tgz\"}'"
ok "native service stopped and disabled"

step 5 "Installing Docker + starting vaultwarden/server:latest (apt + image pull, ~2-3 min)"
pct exec $ID -- bash -c "export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq && apt-get -y -qq install docker.io docker-compose >/dev/null && echo '      ✓ docker installed'
  mkdir -p /opt/vaultwarden-docker && cd /opt/vaultwarden-docker
  cat > docker-compose.yml <<'YML'
services:
  vaultwarden:
    image: vaultwarden/server:latest
    container_name: vaultwarden
    restart: unless-stopped
    env_file: /opt/vaultwarden/.env          # keeps ADMIN_TOKEN etc. from the old setup
    environment:                             # these override the old paths
      - DATA_FOLDER=/data
      - WEB_VAULT_FOLDER=/web-vault
      - ROCKET_ADDRESS=0.0.0.0
      - ROCKET_PORT=80
      - TZ=Europe/Bucharest
    volumes:
      - /opt/vaultwarden/data:/data
    ports:
      - '8000:80'
YML
  echo '      pulling the image (progress below)...'
  docker compose pull 2>/dev/null || docker-compose pull
  docker compose up -d 2>/dev/null || docker-compose up -d"
ok "container started"

step 6 "Testing"
echo -n "      waiting for Vaultwarden (DB upgrade on first start)"
for i in $(seq 1 40); do pct exec $ID -- curl -fs -m 3 http://127.0.0.1:8000/alive >/dev/null 2>&1 && R=1 && break; echo -n "."; sleep 3; done; echo
if [ -n "${R:-}" ]; then
  ok "responding on :8000"
  ok "version now: $(pct exec $ID -- docker exec vaultwarden /vaultwarden --version 2>/dev/null)"
else
  echo "      ✗ not responding - last log lines:"; pct exec $ID -- docker logs --tail 25 vaultwarden; exit 1
fi
echo
echo "== Done. Test now: open your vault URL, log in, open an item; check the browser extension/phone app syncs."
echo "   Rollback (only if broken):"
echo "     pct exec $ID -- bash -c 'cd /opt/vaultwarden-docker && docker-compose down; cd $D && rm -rf data && tar xzf data-backup-$OLD.tgz && systemctl enable --now vaultwarden'"
