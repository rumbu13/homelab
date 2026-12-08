#!/bin/bash
# setup-seerr.sh - Seerr (successor of Overseerr + Jellyseerr) request app, CT 126, VLAN 10.
# Users log in with their Emby account and request movies/series; Seerr sends them to Radarr/Sonarr.
# Run as root on pve01:  sudo bash /tmp/setup-seerr.sh
set -eu
ID=126
IP=192.168.10.126
pct status $ID >/dev/null 2>&1 && { echo "CT $ID already exists - stopping here"; exit 1; }
TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)

pct create $ID local:vztmpl/$TPL --hostname seerr --ostype debian --unprivileged 1 \
  --features nesting=1,keyctl=1 --cores 2 --memory 2048 --swap 512 --rootfs local-zfs:8 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --tags arr --onboot 1 --start 1
sleep 10

pct exec $ID -- bash -c '
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get -y -qq full-upgrade && apt-get -y -qq install docker.io docker-compose curl
mkdir -p /opt/seerr/config && chown -R 1000:1000 /opt/seerr/config   # the image runs as user node (1000)
cd /opt/seerr
cat > docker-compose.yml <<EOF
services:
  seerr:
    image: seerr/seerr:latest
    container_name: seerr
    init: true
    restart: unless-stopped
    ports:
      - "5055:5055"
    volumes:
      - ./config:/app/config
    environment:
      - TZ=Europe/Bucharest
      - LOG_LEVEL=info
EOF
docker compose up -d 2>/dev/null || docker-compose up -d
'
echo "waiting for Seerr..."
for i in $(seq 1 30); do curl -s -o /dev/null -m 3 http://$IP:5055/ && ok=1 && break; sleep 4; done
[ -n "${ok:-}" ] || { echo "Seerr did not start:"; pct exec $ID -- docker logs --tail 20 seerr; exit 1; }
echo "== Seerr is up: http://$IP:5055  (setup wizard on first visit)"
