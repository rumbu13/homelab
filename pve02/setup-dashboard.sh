#!/bin/bash
# setup-dashboard.sh - wall dashboard on pve02:
#   CT 163 "homepage" (VLAN 10, 192.168.10.163:3000) = Homepage with every service and its up/down status
#   pve02's own screen = Chromium in kiosk mode (cage), autostarts on boot, adapts to any resolution,
#   restarts itself if it crashes, and waits quietly while no monitor is connected.
# Run as root on pve02:  sudo bash /tmp/setup-dashboard.sh
set -eu
ID=163; IP=192.168.10.163
URL="http://$IP:3000"

########## 1. Homepage container ##########
if ! pct status $ID >/dev/null 2>&1; then
  pveam update >/dev/null
  TPL=$(pveam available --section system | awk '/debian-13-standard_.*_amd64/{print $2}' | sort -V | tail -1)
  [ -f /var/lib/vz/template/cache/$TPL ] || pveam download local $TPL
  pct create $ID local:vztmpl/$TPL --hostname homepage --ostype debian --unprivileged 1 \
    --features nesting=1,keyctl=1 --cores 1 --memory 512 --swap 256 --rootfs local-lvm:4 \
    --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
    --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 --start 1
  sleep 10
fi
pct exec $ID -- bash -c '
set -e
export DEBIAN_FRONTEND=noninteractive
command -v docker >/dev/null || { apt-get update -qq && apt-get -y -qq full-upgrade && apt-get -y -qq install docker.io docker-compose curl >/dev/null; }
mkdir -p /opt/homepage/config && cd /opt/homepage
cat > docker-compose.yml <<EOF
services:
  homepage:
    image: ghcr.io/gethomepage/homepage:latest
    container_name: homepage
    restart: unless-stopped
    ports: ["3000:3000"]
    volumes: ["./config:/app/config"]
    environment:
      - HOMEPAGE_ALLOWED_HOSTS=192.168.10.163:3000,dash.rumbu.ro,homepage.home.rumbu.ro:3000
      - TZ=Europe/Bucharest
EOF
cat > config/settings.yaml <<EOF
title: Rumbu home
theme: dark
color: slate
headerStyle: clean
hideVersion: true
layout:
  Media: {style: row, columns: 4}
  Downloads: {style: row, columns: 4}
  Home & AI: {style: row, columns: 4}
  Infrastructure: {style: row, columns: 4}
EOF
cat > config/services.yaml <<EOF
- Media:
    - Emby: {href: https://emby.rumbu.ro, siteMonitor: http://192.168.10.110:8096, icon: emby.png}
    - Files: {href: https://files.rumbu.ro, siteMonitor: http://192.168.10.190:8080, icon: filebrowser.png}
    - MeTube: {href: https://metube.rumbu.ro, siteMonitor: http://192.168.10.127:8081, icon: metube.png}
    - NVR (SMB): {siteMonitor: http://192.168.1.202, icon: unifi-protect.png, description: media, backup, cameras}
- Downloads:
    - Radarr: {href: https://radarr.rumbu.ro, siteMonitor: http://192.168.10.124:7878, icon: radarr.png}
    - Sonarr: {href: https://sonarr.rumbu.ro, siteMonitor: http://192.168.10.125:8989, icon: sonarr.png}
    - Lidarr: {href: https://lidarr.rumbu.ro, siteMonitor: http://192.168.10.123:8686, icon: lidarr.png}
    - Prowlarr: {href: https://prowlarr.rumbu.ro, siteMonitor: http://192.168.10.120:9696, icon: prowlarr.png}
    - Bazarr: {href: https://bazarr.rumbu.ro, siteMonitor: http://192.168.10.122:6767, icon: bazarr.png}
    - qBittorrent: {href: https://qbit.rumbu.ro, siteMonitor: http://192.168.10.108:8090, icon: qbittorrent.png}
- Home & AI:
    - Home Assistant: {href: http://192.168.1.113:8123, siteMonitor: http://192.168.1.113:8123, icon: home-assistant.png}
    - Vaultwarden: {href: https://vault.rumbu.ro, siteMonitor: http://192.168.10.135:8000, icon: vaultwarden.png}
    - ComfyUI: {href: https://comfy.rumbu.ro, siteMonitor: http://192.168.10.172:8188, icon: comfyui.png}
    - Open WebUI: {href: https://ai.rumbu.ro, siteMonitor: http://192.168.10.171:8080, icon: open-webui.png}
- Infrastructure:
    - pve01: {href: https://192.168.1.197:8006, siteMonitor: https://192.168.1.197:8006, icon: proxmox.png}
    - pve02: {href: https://192.168.1.144:8006, siteMonitor: https://192.168.1.144:8006, icon: proxmox.png}
    - UniFi: {href: https://unifi.rumbu.ro, siteMonitor: https://192.168.1.1, icon: unifi.png}
    - NPM: {href: http://192.168.10.119:81, siteMonitor: http://192.168.10.119:81, icon: nginx-proxy-manager.png}
EOF
cat > config/widgets.yaml <<EOF
- datetime: {text_size: xl, format: {dateStyle: full, timeStyle: short, hour12: false}}
- openmeteo: {label: Otopeni, latitude: 44.55, longitude: 26.07, timezone: Europe/Bucharest, units: metric}
EOF
touch config/bookmarks.yaml config/docker.yaml config/kubernetes.yaml
docker compose up -d 2>/dev/null || docker-compose up -d'

########## 2. Kiosk on pve02's own screen ##########
export DEBIAN_FRONTEND=noninteractive
apt-get -y -qq install cage chromium fonts-dejavu fonts-noto-color-emoji >/dev/null
id kiosk >/dev/null 2>&1 || useradd -m -s /bin/bash -G video,render,input kiosk
# autologin on the console (tty1) only
mkdir -p /etc/systemd/system/getty@tty1.service.d
cat > /etc/systemd/system/getty@tty1.service.d/autologin.conf <<'EOF'
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin kiosk --noclear %I $TERM
EOF
cat > /home/kiosk/.bash_profile <<EOF
# start the dashboard on the console; retry every 10 s (no monitor yet, crash, page down)
if [ "\$(tty)" = /dev/tty1 ]; then
  while true; do
    cage -s -- chromium --kiosk --noerrdialogs --disable-infobars --disable-session-crashed-bubble \\
      --check-for-update-interval=31536000 --password-store=basic --ozone-platform=wayland "$URL" 2>/dev/null
    sleep 10
  done
fi
EOF
chown kiosk:kiosk /home/kiosk/.bash_profile
systemctl daemon-reload
systemctl restart getty@tty1

sleep 20
curl -s -o /dev/null -w "Homepage: HTTP %{http_code} at $URL\n" $URL || true
echo "== Done. Connect a monitor (HDMI/DisplayPort): the dashboard appears within ~10 s, at the monitor's own resolution."
