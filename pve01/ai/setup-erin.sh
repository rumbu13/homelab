#!/bin/bash
# setup-erin.sh - Erin (TikTok-style vertical video feed) in CT 191, VLAN 10, read-only view of a video folder.
# Run as root on pve01:  sudo bash /tmp/setup-erin.sh [host-folder]
set -eu
ID=191
IP=192.168.10.191
SRC=${1:-/hdd16tb/private/media/stable/output/dance}   # folder to show; subfolders become playlists

pct status $ID >/dev/null 2>&1 && { echo "CT $ID already exists - stopping here"; exit 1; }
mkdir -p "$SRC"

TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)
pct create $ID local:vztmpl/$TPL --hostname erin --ostype debian --unprivileged 1 \
  --features nesting=1,keyctl=1 --cores 1 --memory 512 --swap 256 --rootfs local-zfs:4 \
  --mp0 "$SRC",mp=/srv/videos,ro=1 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 --start 1
sleep 10

PASS=$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-20)
pct exec $ID -- bash -c "
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get -y -qq full-upgrade && apt-get -y -qq install docker.io docker-compose
mkdir -p /opt/erin && cd /opt/erin
cat > .env <<EOF
PUBLIC_URL=http://erin.rumbu.ro
AUTH_ENABLED=true
AUTH_SECRET=$PASS
APP_TITLE=Erin
AUTOPLAY_ENABLED=true
IGNORE_HIDDEN_PATHS=true
SCROLL_DIRECTION=vertical
EOF
chmod 600 .env
cat > docker-compose.yml <<EOF
services:
  erin:
    image: mosswill/erin:latest
    container_name: erin
    restart: unless-stopped
    env_file: .env
    ports:
      - '80:80'
    volumes:
      - /srv/videos:/srv/videos:ro
EOF
docker compose up -d 2>/dev/null || docker-compose up -d
"
sleep 10
curl -s -o /dev/null -m 10 -w "Erin: HTTP %{http_code} at http://$IP (Host: erin.rumbu.ro)\n" -H "Host: erin.rumbu.ro" http://$IP/
echo "Showing: $SRC"
echo "Erin password (store it in Vaultwarden): $PASS"
