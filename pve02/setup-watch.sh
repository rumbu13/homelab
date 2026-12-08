#!/bin/bash
# setup-watch.sh - monitoring on pve02 (VLAN 10):
#   CT 161 kuma  192.168.10.161:3001  Uptime Kuma 2 - checks every service, alerts through ntfy
#   CT 162 ntfy  192.168.10.162:80    ntfy - push notifications to your phone; login required, no anonymous access
# Run as root on pve02:  sudo bash /tmp/setup-watch.sh
set -eu
pveam update >/dev/null
TPL=$(pveam available --section system | awk '/debian-13-standard_.*_amd64/{print $2}' | sort -V | tail -1)
[ -f /var/lib/vz/template/cache/$TPL ] || pveam download local $TPL

mkct() {  # mkct <id> <name> <mem MB> <disk GB>
  pct status $1 >/dev/null 2>&1 && return
  pct create $1 local:vztmpl/$TPL --hostname $2 --ostype debian --unprivileged 1 \
    --features nesting=1,keyctl=1 --cores 1 --memory $3 --swap 256 --rootfs local-lvm:$4 \
    --net0 name=eth0,bridge=vmbr0,tag=10,ip=192.168.10.$1/24,gw=192.168.10.1 \
    --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 --start 1
  sleep 10
  pct exec $1 -- bash -c 'export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get -y -qq full-upgrade && apt-get -y -qq install docker.io docker-compose curl >/dev/null'
}

########## Uptime Kuma ##########
mkct 161 kuma 768 8
pct exec 161 -- bash -c 'mkdir -p /opt/kuma && cd /opt/kuma && cat > docker-compose.yml <<EOF
services:
  kuma:
    image: louislam/uptime-kuma:2
    container_name: kuma
    restart: unless-stopped
    ports: ["3001:3001"]
    volumes: ["./data:/app/data"]
    environment: [TZ=Europe/Bucharest]
EOF
docker compose up -d 2>/dev/null || docker-compose up -d'

########## ntfy ##########
mkct 162 ntfy 256 4
read -r -s -p "Password for your ntfy login 'rumbu' (phone app): " NPW; echo
pct exec 162 -- env NPW="$NPW" bash -c 'mkdir -p /opt/ntfy/etc /opt/ntfy/cache && cd /opt/ntfy && cat > etc/server.yml <<EOF
base-url: "https://ntfy.rumbu.ro"
behind-proxy: true
cache-file: "/var/cache/ntfy/cache.db"
cache-duration: "72h"
auth-file: "/var/cache/ntfy/user.db"
auth-default-access: "deny-all"
upstream-base-url: "https://ntfy.sh"
EOF
cat > docker-compose.yml <<EOF
services:
  ntfy:
    image: binwiederhier/ntfy:latest
    container_name: ntfy
    command: serve
    restart: unless-stopped
    ports: ["80:80"]
    volumes: ["./etc:/etc/ntfy", "./cache:/var/cache/ntfy"]
    environment: [TZ=Europe/Bucharest]
EOF
docker compose up -d 2>/dev/null || docker-compose up -d
sleep 5
# users: rumbu (admin, for the phone app) and kuma (may only publish to the alerts topic)
docker exec ntfy ntfy user list 2>/dev/null | grep -q "user rumbu" || printf "%s\n%s\n" "$NPW" "$NPW" | docker exec -i ntfy ntfy user add --role=admin rumbu >/dev/null
if ! docker exec ntfy ntfy user list 2>/dev/null | grep -q "user kuma"; then
  P=$(head -c 300 /dev/urandom | tr -dc A-Za-z0-9 | head -c 24)
  printf "%s\n%s\n" "$P" "$P" | docker exec -i ntfy ntfy user add kuma >/dev/null
  docker exec ntfy ntfy access kuma home-alerts write-only >/dev/null
  echo "== ntfy user for Uptime Kuma:  kuma / $P   (enter it once in Kuma, then forget it)"
fi'

sleep 5
curl -s -o /dev/null -w "Uptime Kuma: HTTP %{http_code}  http://192.168.10.161:3001\n" http://192.168.10.161:3001 || true
curl -s -o /dev/null -w "ntfy:        HTTP %{http_code}  http://192.168.10.162\n" http://192.168.10.162 || true
