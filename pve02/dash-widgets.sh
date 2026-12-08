#!/bin/bash
# dash-widgets.sh - live numbers on the wall dashboard (Homepage, CT 163 on pve02) + bigger text on the kiosk.
#   collect (on pve01, as root): read-only Proxmox token + Radarr/Sonarr API keys -> KEY=VALUE lines
#   apply   (on pve02, as root): stores them in Homepage's .env, makes pve02's own token, rewrites
#           services.yaml with the widgets, scales the kiosk 1.4x. KEY=VALUE lines on stdin (optional).
# From your PC (PowerShell):
#   scp dash-widgets.sh root@pve01.home.rumbu.ro:/tmp/
#   ssh root@pve01.home.rumbu.ro "bash /tmp/dash-widgets.sh collect" > keys.txt
#   scp dash-widgets.sh keys.txt rumbu@192.168.1.144:/tmp/ ; del keys.txt
#   ssh -t rumbu@192.168.1.144 "sudo bash /tmp/dash-widgets.sh apply < /tmp/keys.txt; rm -f /tmp/keys.txt"
# Emby later (Settings > API keys in Emby), on pve02:  echo EMBY=<key> | sudo bash /tmp/dash-widgets.sh apply
set -eu
token() {  # read-only (PVEAuditor) token for homepage@pve on this node -> <LABEL>_SECRET=...
  pveum user list --output-format json | grep -q '"homepage@pve"' || pveum user add homepage@pve --comment "Homepage dashboard (read-only)"
  pveum acl modify / --users homepage@pve --roles PVEAuditor
  pveum user token remove homepage@pve dash >/dev/null 2>&1 || true
  echo "$1_SECRET=$(pveum user token add homepage@pve dash --privsep 0 --output-format json | sed -n 's/.*"value":"\([^"]*\)".*/\1/p')"
}
arrkey() {
  K=$(pct exec $1 -- sh -c 'f=$(find / -name config.xml -path "*arr*" -not -path "/proc/*" 2>/dev/null | head -1); grep -o "<ApiKey>[^<]*" "$f" | cut -d">" -f2' 2>/dev/null || true)
  [ -n "$K" ] && echo "$2=$K" || true
}

case "${1:-}" in
collect)
  token PVE01; arrkey 124 RADARR; arrkey 125 SONARR ;;
apply)
  [ "$(hostname)" = pve02 ] || { echo "run apply on pve02"; exit 1; }
  ENV=/opt/homepage/.env
  T=$(mktemp); chmod 600 $T
  pct exec 163 -- sh -c "touch $ENV; cat $ENV" > $T
  { [ -t 0 ] || cat; } | while IFS='=' read -r k v; do
    [ -n "${k:-}" ] && [ -n "${v:-}" ] || continue
    sed -i "/^HOMEPAGE_VAR_$k=/d" $T; echo "HOMEPAGE_VAR_$k=$v" >> $T; echo "stored $k"
  done
  grep -q '^HOMEPAGE_VAR_PVE02_SECRET=' $T || { echo "HOMEPAGE_VAR_$(token PVE02)" >> $T; echo "stored PVE02_SECRET"; }
  pct push 163 $T $ENV --perms 600
  HAS() { grep -q "^HOMEPAGE_VAR_$1=." $T; }

  pve() {  # pve <name> <ip>
    w=""; HAS "$(echo $1 | tr a-z A-Z)_SECRET" && w=", widget: {type: proxmox, url: \"https://$2:8006\", username: \"homepage@pve!dash\", password: \"{{HOMEPAGE_VAR_$(echo $1 | tr a-z A-Z)_SECRET}}\", node: $1}"
    echo "    - $1: {href: \"https://$2:8006\", siteMonitor: \"https://$2:8006\", icon: proxmox.png$w}"
  }
  arr() {  # arr <Name> <icon> <ip> <port> <KEY> <type>
    w=""; HAS $5 && w=", widget: {type: $6, url: \"http://$3:$4\", key: \"{{HOMEPAGE_VAR_$5}}\"}"
    echo "    - $1: {href: \"https://$(echo $6).rumbu.ro\", siteMonitor: \"http://$3:$4\", icon: $2$w}"
  }
  EW=""; HAS EMBY && EW=', widget: {type: emby, url: "http://192.168.10.110:8096", key: "{{HOMEPAGE_VAR_EMBY}}", enableBlocks: true, enableNowPlaying: true}'
  S=$(mktemp)
  cat > $S <<EOF
- Media:
    - Emby: {href: "https://emby.rumbu.ro", siteMonitor: "http://192.168.10.110:8096", icon: emby.png$EW}
    - Files: {href: "https://files.rumbu.ro", siteMonitor: "http://192.168.10.190:8080", icon: filebrowser.png}
    - MeTube: {href: "https://metube.rumbu.ro", siteMonitor: "http://192.168.10.127:8081", icon: metube.png}
    - NVR: {href: "https://nvr.rumbu.ro", ping: 192.168.1.202, icon: unifi-protect.png, description: "media · backup · cameras"}
- Downloads:
$(arr Radarr radarr.png 192.168.10.124 7878 RADARR radarr)
$(arr Sonarr sonarr.png 192.168.10.125 8989 SONARR sonarr)
    - Lidarr: {href: "https://lidarr.rumbu.ro", siteMonitor: "http://192.168.10.123:8686", icon: lidarr.png}
    - Prowlarr: {href: "https://prowlarr.rumbu.ro", siteMonitor: "http://192.168.10.120:9696", icon: prowlarr.png}
    - Bazarr: {href: "https://bazarr.rumbu.ro", siteMonitor: "http://192.168.10.122:6767", icon: bazarr.png}
    - qBittorrent: {href: "https://qbit.rumbu.ro", siteMonitor: "http://192.168.10.108:8090", icon: qbittorrent.png}
- Home & AI:
    - Home Assistant: {href: "http://192.168.1.113:8123", siteMonitor: "http://192.168.1.113:8123", icon: home-assistant.png}
    - Vaultwarden: {href: "https://vault.rumbu.ro", siteMonitor: "http://192.168.10.135:8000", icon: vaultwarden.png}
    - ComfyUI: {href: "https://comfy.rumbu.ro", siteMonitor: "http://192.168.10.172:8188", icon: comfyui.png}
    - Open WebUI: {href: "https://ai.rumbu.ro", siteMonitor: "http://192.168.10.171:8080", icon: open-webui.png}
- Infrastructure:
$(pve pve01 192.168.1.197)
$(pve pve02 192.168.1.144)
    - Uptime Kuma: {href: "https://kuma.rumbu.ro", icon: uptime-kuma.png, widget: {type: uptimekuma, url: "http://192.168.10.161:3001", slug: home}}
    - UniFi: {href: "https://unifi.rumbu.ro", siteMonitor: "https://192.168.1.1", icon: unifi.png}
    - NPM: {href: "http://192.168.10.119:81", siteMonitor: "http://192.168.10.119:81", icon: nginx-proxy-manager.png}
    - Backups: {href: "https://backups.rumbu.ro", siteMonitor: "http://192.168.1.197:9898", icon: backrest.png}
EOF
  pct exec 163 -- cp /opt/homepage/config/services.yaml /opt/homepage/config/services.yaml.bak
  pct push 163 $S /opt/homepage/config/services.yaml
  rm -f $T $S
  pct exec 163 -- sh -c "cd /opt/homepage && { grep -q env_file docker-compose.yml || sed -i 's#^    container_name: homepage#    container_name: homepage\n    env_file: .env#' docker-compose.yml; } && { docker compose up -d --force-recreate 2>/dev/null || docker-compose up -d --force-recreate; } >/dev/null 2>&1"
  echo "== widgets: $(pct exec 163 -- grep -o 'type: [a-z]*' /opt/homepage/config/services.yaml | sort -u | cut -d' ' -f2 | tr '\n' ' ')"

  grep -q 'force-device-scale-factor' /home/kiosk/.bash_profile || {
    sed -i 's#chromium --kiosk#chromium --kiosk --force-device-scale-factor=1.4#' /home/kiosk/.bash_profile
    systemctl restart getty@tty1; echo "kiosk scaled 1.4x"; }
  ;;
*) sed -n '2,13p' "$0"; exit 1 ;;
esac
