#!/bin/bash
# setup-npm.sh - fresh Nginx Proxy Manager in CT 119, VLAN 10, official Docker image.
# Run as root on pve01:  sudo bash /tmp/setup-npm.sh
set -eu
ID=119
IP=192.168.10.119

pct status $ID >/dev/null 2>&1 && { echo "CT $ID already exists - stopping here"; exit 1; }

# 1. Debian 13 template (downloaded once)
pveam update >/dev/null
TPL=$(pveam available --section system | awk '/debian-13-standard_.*_amd64/{print $2}' | sort -V | tail -1)
[ -f /var/lib/vz/template/cache/$TPL ] || pveam download local $TPL
echo "template: $TPL"

# 2. Container in VLAN 10
pct create $ID local:vztmpl/$TPL --hostname npm --ostype debian --unprivileged 1 \
  --features nesting=1,keyctl=1 --cores 2 --memory 1024 --swap 512 --rootfs local-zfs:8 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 --start 1
sleep 10

# 3. Docker from Debian's own packages, then NPM from its official image
pct exec $ID -- bash -c '
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get -y -qq full-upgrade
apt-get -y -qq install docker.io docker-compose curl ca-certificates
mkdir -p /opt/npm && cd /opt/npm
cat > docker-compose.yml <<EOF
services:
  npm:
    image: jc21/nginx-proxy-manager:latest
    container_name: npm
    restart: unless-stopped
    ports:
      - "80:80"
      - "443:443"
      - "81:81"
    volumes:
      - ./data:/data
      - ./letsencrypt:/etc/letsencrypt
EOF
docker compose up -d 2>/dev/null || docker-compose up -d
'

# 4. Wait for the admin API
for i in $(seq 1 30); do
  curl -s -m 3 http://$IP:81/api/ | grep -q '"status":"OK"' && break; sleep 5
done
curl -s -m 5 http://$IP:81/api/ && echo
echo "NPM admin: http://$IP:81"
