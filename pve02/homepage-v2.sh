#!/bin/bash
# homepage-v2.sh - rebuild the Homepage dashboard (CT 163 on pve02): every current service, UniFi-style look,
#   two tabs ("Home" for the family + kiosk, "Admin" for you), live widgets where a key/login is available.
#   Review fixes: HA moved to 192.168.1.77 / ha.rumbu.ro; adds Immich, OpenCloud, Frigate, Seerr, ntfy, Forge,
#   AI Toolkit, UrBackup, MQTT; groups match docs/SERVICES.md.
#   Keys already stored by dash-widgets.sh (PVE01/PVE02 tokens, Radarr, Sonarr, Emby) are reused. New ones are asked
#   once (Enter = skip, the tile then shows without numbers) and kept root-only in /opt/homepage/.env inside CT 163.
# Run on pve02:  sudo bash /tmp/homepage-v2.sh          (backups of the old config: *.bak-v1)
set -u
ID=163; C=/opt/homepage/config; ENV=/opt/homepage/.env
step() { echo; echo "[$1/5] $2"; }; ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1 - stopping"; exit 1; }
[ "$(hostname)" = pve02 ] || die "run on pve02"
pct status $ID 2>/dev/null | grep -q running || die "CT $ID not running"

step 1 "Keys for live widgets (Enter = skip)"
T=$(mktemp); chmod 600 $T; trap 'rm -f $T' EXIT
pct exec $ID -- sh -c "touch $ENV; cat $ENV" > $T
HAS() { grep -q "^HOMEPAGE_VAR_$1=." $T; }
ask() { # ask KEY "prompt" [secret]
  HAS $1 && { ok "$1 already stored"; return; }
  if [ "${3:-}" = s ]; then read -r -s -p "      $2: " v; echo; else read -r -p "      $2: " v; fi
  [ -n "$v" ] && { echo "HOMEPAGE_VAR_$1=$v" >> $T; ok "$1 stored"; } || echo "      - $1 skipped"
}
ask IMMICH      "Immich API key (Immich > Account settings > API keys > New, permission: all)" s
ask SEERR       "Seerr API key (Seerr > Settings > General > API key)" s
ask EMBY        "Emby API key (Emby > Settings > API keys)" s
ask QBIT_USER   "qBittorrent user"
HAS QBIT_USER && ask QBIT_PASS "qBittorrent password" s
ask UNIFI_USER  "UniFi local read-only user (UniFi OS > Admins > add, role: View only)"
HAS UNIFI_USER && ask UNIFI_PASS "UniFi password" s
ask FRIGATE_USER "Frigate user for the widget (e.g. homeassistant)"
HAS FRIGATE_USER && ask FRIGATE_PASS "Frigate password" s
ask URB_USER    "UrBackup web user (e.g. admin)"
HAS URB_USER && ask URB_PASS "UrBackup password" s
pct push $ID $T $ENV --perms 600

step 2 "Settings: tabs, layout, look"
W() { HAS "$1" && echo "$2"; }   # widget only when its key exists
pct exec $ID -- sh -c "for f in settings services widgets; do [ -f $C/\$f.yaml.bak-v1 ] || cp $C/\$f.yaml $C/\$f.yaml.bak-v1; done; [ -f $C/custom.css.bak-v1 ] || cp $C/custom.css $C/custom.css.bak-v1 2>/dev/null; true"
S=$(mktemp)
cat > $S <<'EOF'
title: Stefanescu Home
theme: dark
color: slate
headerStyle: clean
statusStyle: dot
hideVersion: true
useEqualHeights: true
cardBlur: none
disableCollapse: true
language: en
layout:
  Home:            {tab: Home, style: row, columns: 4, icon: mdi-home-outline}
  Files & Photos:  {tab: Home, style: row, columns: 4, icon: mdi-folder-multiple-image}
  Media:           {tab: Home, style: row, columns: 4, icon: mdi-play-box-multiple-outline}
  Infrastructure:  {tab: Admin, style: row, columns: 4, icon: mdi-server-network}
  Backup:          {tab: Admin, style: row, columns: 4, icon: mdi-backup-restore}
  Downloads:       {tab: Admin, style: row, columns: 4, icon: mdi-download-outline}
  AI:              {tab: Admin, style: row, columns: 4, icon: mdi-creation-outline}
EOF
pct push $ID $S $C/settings.yaml; ok "tabs: Home (family, kiosk) · Admin"

step 3 "Services (groups as in docs/SERVICES.md)"
PVE() { HAS "$(echo $1 | tr a-z A-Z)_SECRET" && echo ", widget: {type: proxmox, url: \"https://$2:8006\", username: \"homepage@pve!dash\", password: \"{{HOMEPAGE_VAR_$(echo $1 | tr a-z A-Z)_SECRET}}\", node: $1}"; }
ARR() { HAS $1 && echo ", widget: {type: $2, url: \"$3\", key: \"{{HOMEPAGE_VAR_$1}}\"}"; }
cat > $S <<EOF
- Home:
    - Home Assistant: {href: "https://ha.rumbu.ro", siteMonitor: "http://192.168.1.77", icon: home-assistant.png, description: "House, Digițica"}
    - Frigate: {href: "https://frigate.rumbu.ro", siteMonitor: "http://192.168.10.175:8971", icon: frigate.png, description: "Doorbell, detection"$(W FRIGATE_PASS ', widget: {type: frigate, url: "http://192.168.10.175:8971", username: "{{HOMEPAGE_VAR_FRIGATE_USER}}", password: "{{HOMEPAGE_VAR_FRIGATE_PASS}}", enableRecentEvents: true}')}
    - Vaultwarden: {href: "https://vault.rumbu.ro", siteMonitor: "http://192.168.10.135:8000", icon: vaultwarden.png, description: "Passwords"}
- Files & Photos:
    - OpenCloud: {href: "https://cloud.rumbu.ro", siteMonitor: "http://192.168.10.150:9200", icon: mdi-cloud-sync-outline, description: "Family files"}
    - Immich: {href: "https://photos.rumbu.ro", siteMonitor: "http://192.168.10.140:2283", icon: immich.png, description: "Photos"$(W IMMICH ', widget: {type: immich, url: "http://192.168.10.140:2283", key: "{{HOMEPAGE_VAR_IMMICH}}", version: 2}')}
    - Files: {href: "https://files.rumbu.ro", siteMonitor: "http://192.168.10.190:8080", icon: filebrowser.png, description: "Shares (read-only)"}
- Media:
    - Emby: {href: "https://emby.rumbu.ro", siteMonitor: "http://192.168.10.110:8096", icon: emby.png, description: "Movies and series"$(W EMBY ', widget: {type: emby, url: "http://192.168.10.110:8096", key: "{{HOMEPAGE_VAR_EMBY}}", enableBlocks: true, enableNowPlaying: true}')}
    - Requests: {href: "https://requests.rumbu.ro", siteMonitor: "http://192.168.10.126:5055", icon: jellyseerr.png, description: "Request a movie"$(ARR SEERR jellyseerr "http://192.168.10.126:5055")}
    - MeTube: {href: "https://metube.rumbu.ro", siteMonitor: "http://192.168.10.127:8081", icon: metube.png, description: "YouTube downloads"}
- Infrastructure:
    - pve01: {href: "https://192.168.1.197:8006", siteMonitor: "https://192.168.1.197:8006", icon: proxmox.png, description: "Main server"$(PVE pve01 192.168.1.197)}
    - pve02: {href: "https://192.168.1.144:8006", siteMonitor: "https://192.168.1.144:8006", icon: proxmox.png, description: "Watcher"$(PVE pve02 192.168.1.144)}
    - UniFi: {href: "https://192.168.1.1", siteMonitor: "https://192.168.1.1", icon: unifi.png, description: "Network, VPN"$(W UNIFI_PASS ', widget: {type: unifi, url: "https://192.168.1.1", username: "{{HOMEPAGE_VAR_UNIFI_USER}}", password: "{{HOMEPAGE_VAR_UNIFI_PASS}}"}')}
    - NVR: {href: "https://nvr.rumbu.ro", ping: 192.168.1.202, icon: unifi-protect.png, description: "media · backup · cameras"}
    - Uptime Kuma: {href: "https://kuma.rumbu.ro", icon: uptime-kuma.png, description: "Monitoring", widget: {type: uptimekuma, url: "http://192.168.10.161:3001", slug: home}}
    - Proxy (NPM): {href: "http://192.168.10.119:81", siteMonitor: "http://192.168.10.119:81", icon: nginx-proxy-manager.png, description: "+ CrowdSec"}
    - ntfy: {href: "https://ntfy.rumbu.ro", siteMonitor: "https://ntfy.rumbu.ro/v1/health", icon: ntfy.png, description: "Notifications"}
    - MQTT: {ping: 192.168.10.164, icon: mosquitto.png, description: "192.168.10.164:1883"}
- Backup:
    - Backrest: {href: "https://backups.rumbu.ro", siteMonitor: "http://192.168.1.197:9898", icon: backrest.png, description: "restic: NVR + Digi"}
    - UrBackup: {href: "https://urbackup.rumbu.ro", siteMonitor: "http://192.168.10.141:55414", icon: urbackup.png, description: "PCs"$(W URB_PASS ', widget: {type: urbackup, url: "http://192.168.10.141:55414", username: "{{HOMEPAGE_VAR_URB_USER}}", password: "{{HOMEPAGE_VAR_URB_PASS}}", maxDays: 3}')}
- Downloads:
    - Radarr: {href: "https://radarr.rumbu.ro", siteMonitor: "http://192.168.10.124:7878", icon: radarr.png$(ARR RADARR radarr "http://192.168.10.124:7878")}
    - Sonarr: {href: "https://sonarr.rumbu.ro", siteMonitor: "http://192.168.10.125:8989", icon: sonarr.png$(ARR SONARR sonarr "http://192.168.10.125:8989")}
    - Lidarr: {href: "https://lidarr.rumbu.ro", siteMonitor: "http://192.168.10.123:8686", icon: lidarr.png}
    - Prowlarr: {href: "https://prowlarr.rumbu.ro", siteMonitor: "http://192.168.10.120:9696", icon: prowlarr.png}
    - Bazarr: {href: "https://bazarr.rumbu.ro", siteMonitor: "http://192.168.10.122:6767", icon: bazarr.png}
    - qBittorrent: {href: "https://qbit.rumbu.ro", siteMonitor: "http://192.168.10.108:8090", icon: qbittorrent.png$(W QBIT_PASS ', widget: {type: qbittorrent, url: "http://192.168.10.108:8090", username: "{{HOMEPAGE_VAR_QBIT_USER}}", password: "{{HOMEPAGE_VAR_QBIT_PASS}}"}')}
- AI:
    - ComfyUI: {href: "https://comfy.rumbu.ro", siteMonitor: "http://192.168.10.172:8188", icon: comfyui.png}
    - Forge: {href: "https://forge.rumbu.ro", siteMonitor: "http://192.168.10.173:7860", icon: stable-diffusion.png, description: "Forge Neo"}
    - AI Toolkit: {href: "https://aitk.rumbu.ro", siteMonitor: "http://192.168.10.176:8675", icon: mdi-school-outline, description: "LoRA training"}
    - Open WebUI: {href: "https://ai.rumbu.ro", siteMonitor: "http://192.168.10.171:8080", icon: open-webui.png}
EOF
pct push $ID $S $C/services.yaml
cat > $S <<EOF
- datetime: {text_size: xl, locale: en-GB, format: {weekday: long, day: numeric, month: long, hour: 2-digit, minute: 2-digit, hour12: false}}
- openmeteo: {label: Otopeni, latitude: 44.55, longitude: 26.07, timezone: Europe/Bucharest, units: metric, cache: 15}
$(W UNIFI_PASS '- unifi_console: {url: "https://192.168.1.1", username: "{{HOMEPAGE_VAR_UNIFI_USER}}", password: "{{HOMEPAGE_VAR_UNIFI_PASS}}"}')
EOF
pct push $ID $S $C/widgets.yaml
ok "$(pct exec $ID -- grep -c '^    - ' $C/services.yaml) tiles; live widgets: $(pct exec $ID -- grep -o 'type: [a-z_]*' $C/services.yaml | sort -u | cut -d' ' -f2 | xargs)"

step 4 "UniFi-style look (custom.css)"
cat > $S <<'EOF'
/* UniFi-style skin for Homepage - homepage-v2.sh */
@import url("https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600&display=swap");
:root { --u-bg:#0f1012; --u-panel:#16181b; --u-card:#1d1f23; --u-hover:#24272c; --u-line:#2a2d32;
        --u-text:#e8e9eb; --u-muted:#8a8f98; --u-blue:#006fff; --u-green:#1fc077; --u-red:#f04b4b; }
html, body, #__next, #page_wrapper { background: var(--u-bg) !important; background-image: none !important; }
body, button, input { font-family: "Inter", -apple-system, "Segoe UI", sans-serif !important; color: var(--u-text);
  -webkit-font-smoothing: antialiased; letter-spacing: 0; }
#page_container, main { max-width: 1440px; margin: 0 auto; }

/* header: date + weather + network in one thin bar */
#information-widgets { background: var(--u-panel); border: 1px solid var(--u-line); border-radius: 10px;
  padding: 10px 16px !important; margin: 12px 0 18px !important; }
.information-widget, #information-widgets * { color: var(--u-muted) !important; font-size: 13px !important; }
#information-widgets .text-xl, #information-widgets .text-2xl { color: var(--u-text) !important; font-weight: 600 !important; }

/* tabs: UniFi segmented control */
#myTab, ul[role="tablist"] { gap: 4px !important; background: var(--u-panel); border: 1px solid var(--u-line);
  border-radius: 10px; padding: 4px !important; width: fit-content; margin: 0 auto 18px !important; }
#myTab button, ul[role="tablist"] button { border-radius: 7px !important; padding: 6px 18px !important; font-weight: 500 !important;
  color: var(--u-muted) !important; background: transparent !important; border: 0 !important; }
#myTab button[aria-selected="true"], ul[role="tablist"] button[aria-selected="true"] { background: var(--u-blue) !important; color: #fff !important; }

/* section titles: small uppercase labels */
.service-group-name, .services-group h2, .bookmark-group-name { font-size: 11px !important; font-weight: 600 !important;
  text-transform: uppercase; letter-spacing: .07em; color: var(--u-muted) !important; }
.services-group { margin-bottom: 18px !important; }

/* cards: flat, thin border, 10 px radius */
.service-card, li.service > div { background: var(--u-card) !important; border: 1px solid var(--u-line) !important;
  border-radius: 10px !important; box-shadow: none !important; backdrop-filter: none !important;
  transition: background .12s ease, border-color .12s ease, transform .12s ease; }
.service-card:hover, li.service > div:hover { background: var(--u-hover) !important; border-color: #3b3f46 !important; }
.service-name, .service-title { font-size: 13.5px !important; font-weight: 600 !important; color: var(--u-text) !important; }
.service-description { font-size: 12px !important; color: var(--u-muted) !important; }
.service-icon img, .service-icon svg { width: 30px !important; height: 30px !important; }

/* live numbers: UniFi "stat" blocks */
.service-block { background: var(--u-panel) !important; border: 1px solid var(--u-line); border-radius: 8px !important; }
.service-block div:first-child { color: var(--u-text) !important; font-weight: 600 !important; }
.service-block div:last-child { color: var(--u-muted) !important; font-size: 10.5px !important; text-transform: uppercase; letter-spacing: .05em; }

/* status dots: UniFi green / red */
.status-dot, [class*="bg-emerald"], [class*="bg-green"] { background-color: var(--u-green) !important; }
[class*="bg-rose"], [class*="bg-red"] { background-color: var(--u-red) !important; }

a:focus-visible, button:focus-visible { outline: 2px solid var(--u-blue) !important; outline-offset: 2px; }

/* phones: one column, bigger touch targets */
@media (max-width: 640px) {
  main { padding: 10px !important; }
  .services-group { flex-basis: 100% !important; max-width: 100% !important; }
  .service-card, li.service > div { min-height: 56px; }
  .service-name, .service-title { font-size: 15px !important; }
  #myTab, ul[role="tablist"] { width: 100%; }
}
/* kitchen kiosk / wall screen */
@media (min-width: 1900px) { body { font-size: 15px; } .service-name, .service-title { font-size: 15.5px !important; } }
EOF
pct push $ID $S $C/custom.css; rm -f $S
ok "custom.css written"

step 5 "Restarting Homepage"
pct exec $ID -- sh -c "cd /opt/homepage && { grep -q env_file docker-compose.yml || sed -i 's#^    container_name: homepage#    container_name: homepage\n    env_file: .env#' docker-compose.yml; }
  grep -q 'HOMEPAGE_ALLOWED_HOSTS=.*dash.rumbu.ro' docker-compose.yml || true
  { docker compose up -d --force-recreate 2>/dev/null || docker-compose up -d --force-recreate; } >/dev/null 2>&1"
sleep 8
pct exec $ID -- sh -c 'docker logs --since 20s homepage 2>&1 | grep -iE "error|yaml" | head -5' | sed 's/^/      /'
ok "done - open https://dash.rumbu.ro (Ctrl+F5). Undo: copy the *.bak-v1 files back in $C"
