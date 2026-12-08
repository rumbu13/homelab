#!/bin/bash
# setup-qbit.sh - fresh qBittorrent (CT 108, VLAN 10) with the saved config and torrent list.
# Run as root on pve01:  sudo bash /tmp/setup-qbit.sh
set -eu
ID=108
IP=192.168.10.108
CFG=/hdd16tb/rescue/rebuild-2026-12-01/rescue/qbit-config.tgz

pct status $ID >/dev/null 2>&1 && { echo "CT $ID already exists - stopping here"; exit 1; }
[ -f $CFG ] || { echo "Saved config $CFG not found - stopping here"; exit 1; }

# 1. Debian 13 (amd64) container in VLAN 10, media mounted at the same path as before
TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)
[ -n "$TPL" ] || { pveam update >/dev/null; TPL=$(pveam available --section system | awk '/debian-13-standard_.*_amd64/{print $2}' | sort -V | tail -1); pveam download local $TPL; }
echo "template: $TPL"
pct create $ID local:vztmpl/$TPL --hostname qbit --ostype debian --unprivileged 1 \
  --features nesting=1,keyctl=1 --cores 2 --memory 2048 --swap 512 --rootfs local-zfs:8 \
  --mp0 /hdd16tb/public/media,mp=/mnt/media \
  --mp1 /srv/shared,mp=/mnt/shared,ro=1 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 --start 1
sleep 10

# 2. Saved config and torrent list (archive was made inside the old container: native owners)
pct exec $ID -- systemctl is-system-running --wait >/dev/null 2>&1 || true
cat $CFG | pct exec $ID -- tar xzf - -C /

# 3. Current qBittorrent (static build) and VueTorrent, plus a systemd service
pct exec $ID -- bash -c '
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get -y -qq full-upgrade
apt-get -y -qq install curl unzip ca-certificates
URL=$(curl -fsSL https://api.github.com/repos/userdocs/qbittorrent-nox-static/releases/latest | grep -o "https://[^\"]*/x86_64-qbittorrent-nox" | head -1)
curl -fsSL -o /usr/local/bin/qbittorrent-nox "$URL" && chmod 755 /usr/local/bin/qbittorrent-nox
cd /opt && curl -fsSL -o vt.zip https://github.com/VueTorrent/VueTorrent/releases/latest/download/vuetorrent.zip
rm -rf /opt/VueTorrent && unzip -q vt.zip && mv vuetorrent VueTorrent && rm vt.zip
cat > /etc/systemd/system/qbittorrent-nox.service <<EOF
[Unit]
Description=qBittorrent-nox
After=network-online.target
Wants=network-online.target
[Service]
ExecStart=/usr/local/bin/qbittorrent-nox --confirm-legal-notice
Restart=on-failure
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload && systemctl enable --now qbittorrent-nox
'
sleep 10

# 4. Check
pct exec $ID -- /usr/local/bin/qbittorrent-nox --version
pct exec $ID -- grep -E "^(WebUI\\\\Port|WebUI\\\\RootFolder|WebUI\\\\AlternativeUIEnabled|Session\\\\Port|Session\\\\DefaultSavePath)" /root/.config/qBittorrent/qBittorrent.conf
pct exec $ID -- sh -c 'ls /root/.local/share/qBittorrent/BT_backup/*.torrent 2>/dev/null | wc -l' | sed 's/^/torrents restored: /'
PORT=$(pct exec $ID -- grep -oP '^WebUI\\Port=\K[0-9]+' /root/.config/qBittorrent/qBittorrent.conf || echo 8080)
curl -s -o /dev/null -m 10 -w "WebUI on port $PORT: HTTP %{http_code}\n" http://$IP:$PORT/
