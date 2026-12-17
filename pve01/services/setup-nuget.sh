#!/bin/bash
# setup-nuget.sh - private NuGet feed (BaGetter, maintained fork of BaGet), CT 145, VLAN 10.
#   Feed:   http://nuget.home.rumbu.ro/v3/index.json   (after the proxy step: https://nuget.rumbu.ro/v3/index.json)
#   Read/restore: no login (LAN only).  Push: API key, generated here and printed once.
# Run as root on pve01:  bash setup-nuget.sh
set -u
ID=145
IP=192.168.10.145
T=5
step() { echo; echo "[$1/$T] $2"; }
ok()   { echo "      ✓ $1"; }
die()  { echo "      ✗ $1"; exit 1; }

step 1 "Checking"
[ "$(id -u)" = 0 ] || die "run as root"
pct status $ID >/dev/null 2>&1 && die "CT $ID already exists - stopping here"
TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)
[ -n "$TPL" ] || die "no Debian 13 template (pveam update && pveam download local debian-13-standard_...)"
ok "template $TPL"

step 2 "Creating CT $ID (nuget, $IP, 2 cores, 1 GB RAM, 16 GB disk)"
pct create $ID local:vztmpl/$TPL --hostname nuget --ostype debian --unprivileged 1 \
  --features nesting=1,keyctl=1 --cores 2 --memory 1024 --swap 512 --rootfs local-zfs:16 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --tags dev --onboot 1 --start 1 >/dev/null || die "pct create failed"
sleep 10
ok "created and started"

step 3 "Installing Docker + BaGetter inside the CT (apt + image pull, ~2 min)"
pct exec $ID -- bash -c '
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get -y -qq full-upgrade >/dev/null && apt-get -y -qq install docker.io docker-compose curl openssl >/dev/null
mkdir -p /opt/bagetter/data
cd /opt/bagetter
[ -f .env ] || { umask 077; echo "NUGET_API_KEY=$(openssl rand -hex 24)" > .env; }
cat > docker-compose.yml <<EOF
services:
  bagetter:
    image: bagetter/bagetter:latest
    container_name: bagetter
    user: root
    restart: unless-stopped
    ports:
      - "80:8080"
    volumes:
      - ./data:/data
    environment:
      - ASPNETCORE_URLS=http://+:8080
      - ApiKey=\${NUGET_API_KEY}
      - Storage__Type=FileSystem
      - Storage__Path=/data/packages
      - Database__Type=Sqlite
      - Database__ConnectionString=Data Source=/data/bagetter.db
      - Search__Type=Database
      - PackageDeletionBehavior=HardDelete
EOF
docker compose up -d 2>/dev/null || docker-compose up -d
' || die "install failed inside the CT"
ok "container started"

step 4 "Waiting for the feed"
for i in $(seq 1 30); do curl -sf -o /dev/null -m 3 http://$IP/v3/index.json && up=1 && break; sleep 4; done
[ -n "${up:-}" ] || { pct exec $ID -- docker logs --tail 30 bagetter; die "BaGetter did not answer on http://$IP/v3/index.json"; }
ok "http://$IP/v3/index.json answers"

step 5 "Summary"
KEY=$(pct exec $ID -- sed -n 's/^NUGET_API_KEY=//p' /opt/bagetter/.env)
cat <<EOF

  NuGet feed is up (CT $ID).
    Browse:   http://$IP/
    Feed:     http://$IP/v3/index.json
    API key:  $KEY
              -> put it in Vaultwarden ("NuGet push key"); it stays in /opt/bagetter/.env in CT $ID

  Next (optional, recommended): DNS + HTTPS, LAN only - reuses the forge proxy script:
    cd /root/homelab && bash <(sed 's/forge/nuget/g; s/192.168.10.173/192.168.10.145/; s/7860/80/' maintenance/forge-proxy.sh)

  On your dev machines:
    dotnet nuget add source https://nuget.rumbu.ro/v3/index.json -n homelab
    dotnet nuget push bin/Release/*.nupkg -s homelab -k <API key>

  Notes: re-pushing an existing version is refused (bump the version); delete = hard delete.
         Data: /opt/bagetter/data in CT $ID (in the regular vzdump backups).
EOF
