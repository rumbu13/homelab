#!/bin/bash
# setup-urbackup.sh - UrBackup server (full PC backups: files + disk images) in CT 141 "urbackup" on pve01 (192.168.10.141).
#   Storage: dataset tank/urbackup on the ZFS mirror (lz4). Not the NVR: UrBackup's file backups rely on hard links,
#            which an SMB share does not provide - on the NVR every backup would be a full copy.
#   Web UI:  http://192.168.10.141:55414  (https://urbackup.rumbu.ro inside the house) - SET AN ADMIN PASSWORD FIRST
#   Clients: Windows client in "Internet mode" pointing at urbackup.home.rumbu.ro (works across VLANs, no discovery needed)
# Run on pve01:  sudo bash /tmp/setup-urbackup.sh
set -u
ID=141; IP=192.168.10.141; DS=tank/urbackup
step() { echo; echo "[$1/5] $2"; }; ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1 - stopping"; exit 1; }

step 1 "Checking + dataset $DS"
[ "$(hostname)" = pve01 ] || die "run on pve01"
pct status $ID >/dev/null 2>&1 && die "CT $ID already exists"
zfs list $DS >/dev/null 2>&1 || zfs create -o recordsize=1M -o compression=lz4 $DS
chown 100000:100000 /$DS
ok "/$DS ($(zfs get -H -o value available $DS) available)"

step 2 "Creating CT $ID 'urbackup' (Debian 13, 4 cores, 4 GB, 16 GB NVMe, VLAN 10, $IP) - ~30 s"
TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)
pct create $ID local:vztmpl/$TPL --hostname urbackup --ostype debian --unprivileged 1 \
  --features nesting=1,keyctl=1 --cores 4 --memory 4096 --swap 1024 --rootfs local-zfs:16 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 --tags backup \
  --mp0 /$DS,mp=/backups >/dev/null || die "pct create failed"
pct start $ID
echo -n "      waiting for the network"; for i in $(seq 1 30); do pct exec $ID -- ping -c1 -W1 deb.debian.org >/dev/null 2>&1 && break; echo -n "."; sleep 2; done; echo
ok "CT $ID running, backups -> /$DS"

step 3 "Docker (official repo) - apt, ~2 min"
pct exec $ID -- bash -c 'set -e; export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq && apt-get -y -qq full-upgrade >/dev/null && apt-get -y -qq install ca-certificates curl >/dev/null
  install -d -m 755 /etc/apt/keyrings; curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
  echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian trixie stable" > /etc/apt/sources.list.d/docker.list
  apt-get update -qq && apt-get -y -qq install docker-ce docker-ce-cli containerd.io docker-compose-plugin >/dev/null
  echo "      ✓ $(docker --version)"' || die "docker install failed"

step 4 "UrBackup server (official image, host network for ports 55413-55415)"
pct exec $ID -- bash -c 'mkdir -p /opt/urbackup/db && cat > /opt/urbackup/docker-compose.yml <<EOF
services:
  urbackup:
    image: uroni/urbackup-server:latest
    container_name: urbackup
    restart: unless-stopped
    network_mode: host
    environment:
      - PUID=0
      - PGID=0
      - TZ=Europe/Bucharest
    volumes:
      - /opt/urbackup/db:/var/urbackup
      - /backups:/backups
EOF
cd /opt/urbackup && docker compose pull -q && docker compose up -d' >/dev/null 2>&1 || die "compose failed"
echo -n "      waiting for the web UI"; for i in $(seq 1 40); do pct exec $ID -- curl -fs -m 3 -o /dev/null http://127.0.0.1:55414/ && R=1 && break; echo -n "."; sleep 3; done; echo
[ -n "${R:-}" ] && ok "UrBackup answers on :55414" || echo "      ! not up yet - pct exec $ID -- docker logs --tail 30 urbackup"

step 5 "Next (by hand)"
echo "      1. NOW: http://$IP:55414 > Settings > Users > Create user 'admin' + strong password (the UI is open until you do)"
echo "      2. Settings > General: Backup storage path = /backups ; Internet: server name = urbackup.home.rumbu.ro, enable"
echo "      3. DNS (UniFi): urbackup.home.rumbu.ro A $IP ; NPM: urbackup.rumbu.ro -> http://$IP:55414 with Local LAN"
echo "      4. Each PC: install the UrBackup client, Settings > Internet > server urbackup.home.rumbu.ro + its client key"
