#!/bin/bash
# setup-files.sh - small Samba container (CT 190 'files', VLAN 10) exposing the 16 TB pool to Windows.
# Run as root on pve01:  sudo bash /tmp/setup-files.sh
set -eu
ID=190
IP=192.168.10.190
pct status $ID >/dev/null 2>&1 && { echo "CT $ID already exists - stopping here"; exit 1; }
mountpoint -q /hdd16tb || { echo "/hdd16tb is not mounted - stopping here"; exit 1; }

TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)
pct create $ID local:vztmpl/$TPL --hostname files --ostype debian --unprivileged 1 \
  --features nesting=1 --cores 2 --memory 1024 --swap 512 --rootfs local-zfs:4 \
  --mp0 /hdd16tb,mp=/srv/hdd16tb \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 --start 1
sleep 10

pct exec $ID -- bash -c '
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get -y -qq full-upgrade && apt-get -y -qq install samba
for u in rumbu rares nico; do id $u >/dev/null 2>&1 || useradd -M -s /usr/sbin/nologin $u; done
cat > /etc/samba/smb.conf <<EOF
[global]
  workgroup = WORKGROUP
  server string = files
  netbios name = FILES
  server role = standalone server
  security = user
  map to guest = never
  server min protocol = SMB3
  hosts allow = 192.168.1.0/24 192.168.10.0/24 127.0.0.1
  hosts deny = 0.0.0.0/0
  load printers = no
  printcap name = /dev/null
  disable spoolss = yes
  log file = /var/log/samba/%m.log
  max log size = 1000
  # Files on the pool belong to the containers root user; Samba acts as it,
  # while access is still decided per share by the user lists below.
  force user = root
  force group = root

[media]
  comment = Movies, series, music, books
  path = /srv/hdd16tb/public/media
  valid users = rumbu rares nico
  read list = rares nico
  write list = rumbu

[public]
  comment = Family shared folder
  path = /srv/hdd16tb/public
  valid users = rumbu rares nico
  read only = no

[ai]
  comment = ComfyUI inputs and outputs
  path = /srv/hdd16tb/private/media/stable
  valid users = rumbu
  read only = no

[all]
  comment = Whole pool, read-only
  path = /srv/hdd16tb
  valid users = rumbu
  read only = yes
  browseable = no
EOF
testparm -s >/dev/null && systemctl restart smbd && systemctl enable smbd >/dev/null
echo "Shares:"; testparm -s 2>/dev/null | grep -E "^\[|path|valid users|read only|write list|read list"
'
echo
echo "Next: set a Samba password for each user (they are separate from any other password):"
echo "  pct exec $ID -- smbpasswd -a rumbu"
echo "  pct exec $ID -- smbpasswd -a rares"
echo "  pct exec $ID -- smbpasswd -a nico"
