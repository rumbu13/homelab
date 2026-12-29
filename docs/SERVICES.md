# Services

Everything running in the home lab: where it lives, how to reach it, and whether it is reachable from outside.
The **Access** columns are the design; `docs/gen-services.sh` checks them against NPM and public DNS
(run it after changes and paste its table into "Live check" below).

**Legend:** **Public** = reachable from the internet (NPM host without access list + ZoneEdit CNAME) ·
**LAN** = NPM host with the *Local LAN* access list (home network + VPN 192.168.100.0/24) ·
**VPN** = no public name; from outside only through WireGuard · **Direct** = IP:port, no proxy

## Infrastructure

| Service | Where | Internal address | Proxy URL | Outside | Login |
|---|---|---|---|---|---|
| UDM Pro (network, VPN, DNS) | router | https://192.168.1.1 | — | VPN | UniFi local admin |
| WireGuard VPN | UDM | 192.168.100.0/24 | — | **endpoint** `home.rumbu.ro:51820` | per-device keys |
| Proxmox pve01 | host | https://pve01.home.rumbu.ro:8006 (192.168.1.197) | — | VPN | root / rumbu |
| Proxmox pve02 | host | https://pve02.home.rumbu.ro:8006 (192.168.1.144) | — | VPN | root / rumbu |
| UNVR (Protect + Samba hack) | NVR | https://192.168.1.202 · `\\192.168.1.202\media`, `backup`, `cameras` | nvr.rumbu.ro | VPN | local admin · svc-* accounts |
| Nginx Proxy Manager | CT 119 **pve02** (moved Dec 21) | http://192.168.10.119:81 (admin) · proxy.rumbu.ro (80/443) | — | **443 open** (serves the Public hosts only) | NPM admin |
| UPS / NUT server | pve02 host (USB) | ups@192.168.1.144:3493 (HA: Network UPS Tools) | — | LAN | none to read; pve01 is a client · alerts to ntfy home-alerts |
| Mail relay (Postfix) | CT 165 pve02 | 192.168.10.165:25 (no login, LAN only) | — | LAN | sends as rumbu@rumbu.ro via Google; app password only in the CT |
| MQTT broker (Mosquitto) | CT 164 pve02 | mqtt.home.rumbu.ro:1883 (192.168.10.164) | — | no | admin, agent-pve01/02, ha, frigate |

## Home

| Service | Where | Internal address | Proxy URL | Outside | Login |
|---|---|---|---|---|---|
| Home Assistant | bare metal | http://ha.home.rumbu.ro (192.168.1.77) | https://ha.rumbu.ro | **Public** | HA users (rumbu admin has TOTP) |
| Digițica voice: Whisper STT / Piper TTS | CT 174 pve01 | 192.168.10.174:10300 / :10200 (Wyoming) | — | no | none (HA only) |
| Ollama (Digițica's brain, qwen3:8b) | CT 170 pve01 | http://192.168.10.170:11434 | — | no | none |
| Frigate (doorbell, object detection) | CT 175 pve01 | http://192.168.10.175:8971 | https://frigate.rumbu.ro | LAN | Frigate users (admin, homeassistant) |
| Dashboard (Homepage) + kiosk | CT 163 pve02 | http://192.168.10.163:3000 | https://dash.rumbu.ro | LAN | none |

## Files, photos, passwords

| Service | Where | Internal address | Proxy URL | Outside | Login |
|---|---|---|---|---|---|
| OpenCloud (sync, OneDrive-like) | CT 150 pve01 | http://192.168.10.150:9200 (works only via its URL) | https://cloud.rumbu.ro | **Public** | OpenCloud users rumbu, nico, rares |
| Samba shares | CT 190 pve01 | `\\files.home.rumbu.ro\` family (ro), photos, rumbu/nico/rares (ro), software, downloads, ai, models, private, sorting | — | no | Samba users rumbu, nico, rares |
| FileBrowser | CT 190 pve01 | http://192.168.10.190:8080 | https://files.rumbu.ro | LAN | rumbu |
| Immich (photos) | CT 140 pve01 | http://192.168.10.140:2283 | https://photos.rumbu.ro | **Public** | Immich users |
| Vaultwarden (Docker since Dec 27) | CT 135 pve01 | http://192.168.10.135:8000 | https://vault.rumbu.ro | check with gen-services.sh | Vaultwarden accounts |

## Media

| Service | Where | Internal address | Proxy URL | Outside | Login |
|---|---|---|---|---|---|
| Emby | CT 110 pve01 | http://192.168.10.110:8096 | https://emby.rumbu.ro | **Public** | Emby users |
| Seerr (requests) | CT 126 pve01 | http://192.168.10.126:5055 | https://requests.rumbu.ro | **Public** | Emby login |
| Radarr / Sonarr / Lidarr | CT 124 / 125 / 123 | :7878 / :8989 / :8686 | radarr / sonarr / lidarr .rumbu.ro | LAN | app login |
| Prowlarr / Bazarr | CT 120 / 122 | :9696 / :6767 | prowlarr / bazarr .rumbu.ro | LAN | app login |
| qBittorrent (VueTorrent) | CT 108 | 192.168.10.108 (web UI) | https://qbit.rumbu.ro | LAN | qBittorrent login |
| MeTube (Docker since Dec 27) | CT 127 | 192.168.10.127:8081 | https://metube.rumbu.ro | LAN | none |
| Books (Calibre-Web Automated) | CT 128 | 192.168.10.128:8083 (OPDS /opds, KOSync /kosync) | https://books.rumbu.ro | LAN | CWA login |

## AI

| Service | Where | Internal address | Proxy URL | Outside | Login |
|---|---|---|---|---|---|
| ComfyUI | CT 172 pve01 | http://192.168.10.172:8188 | https://comfy.rumbu.ro | LAN | none |
| Forge Neo | CT 173 pve01 | http://192.168.10.173:7860 | https://forge.rumbu.ro | LAN | none |
| AI Toolkit (LoRA training) | CT 176 pve01 | http://192.168.10.176:8675 | https://aitk.rumbu.ro | LAN | token (`/etc/ai-toolkit.env` in CT 176) |
| Open WebUI | CT 171 pve01 | 192.168.10.171 | https://ai.rumbu.ro | LAN | Open WebUI users |

## Monitoring and backups

| Service | Where | Internal address | Proxy URL | Outside | Login |
|---|---|---|---|---|---|
| Uptime Kuma | CT 161 pve02 | 192.168.10.161:3001 | https://kuma.rumbu.ro | LAN | Kuma admin |
| ntfy (push notifications) | CT 162 pve02 | 192.168.10.162 | https://ntfy.rumbu.ro | **Public** (deny-all, users only) | rumbu, kuma, seerr |
| Grafana + VictoriaMetrics | CT 142 pve02 | http://192.168.10.142:3000 | https://grafana.rumbu.ro | LAN | Grafana admin (viewing without login inside the house) |
| UrBackup (PC backups) | CT 141 pve01 | http://192.168.10.141:55414 (clients: urbackup.home.rumbu.ro:55415) | https://urbackup.rumbu.ro | LAN | UrBackup admin |
| NuGet feed (BaGetter) | CT 145 pve01 | http://192.168.10.145/v3/index.json | https://nuget.rumbu.ro/v3/index.json | LAN | push: API key (`/opt/bagetter/.env` in CT 145); read: none |
| CrowdSec (in NPM container) | CT 119 pve02 | `cscli` in CT 119 | — | protects the Public hosts | — |
| Backrest (restic UI) | pve01 host | http://192.168.1.197:9898 | https://backups.rumbu.ro | LAN | Backrest admin |

## Updating

**On the phone:** Serenity Control → Services → Updates. Every container and both hosts show "installed → available";
Install = backup → update → ntfy with ✓/✗. A check runs every day at 07:30 and sends one ntfy message if anything is new
(timer `homelab-updates-check` on pve01; "Check now" on the page, or `homelab-updates check`, refreshes by hand).
Each one can be switched there to install by itself at night, never a major version.

**At a computer:** `update-all` on pve01 (both hosts) - the same list with versions. Checklist → for each ticked container:
backup to the local disk (`backup` on pve01, `local` on pve02) → its own `update` → ✓/✗. No backup, no update.
Summary on screen and on ntfy, full log in `/var/log/update-all/`. Before the checklist it lists any
container that has no update command, so nothing is forgotten.

**One container:** `pct exec <CT> -- update` (pve02: `ssh pve02 pct exec <CT> -- update`).
The update commands live in the repo under `updates/`; `bash updates/install.sh` puts them into the containers.

| How it updates | Containers |
|---|---|
| `update-all`, ticked by default | Docker: NPM 119, Seerr 126, Books 128, MeTube 127, Vaultwarden 135, Immich 140 (stays on v4.x), UrBackup 141, Grafana 142, NuGet 145, OpenCloud 150, Kuma 161, ntfy 162, Dashboard 163, Open WebUI 171, Voice 174 · Packages: Samba/FileBrowser 190, MQTT 164, Mail relay 165 · Own: Emby 110, qBittorrent 108, Ollama 170 |
| `update-all`, **unticked** (tick when you choose) | Frigate 175 (`stable` can jump a major version - read the release notes) · ComfyUI 172, Forge 173, AI Toolkit 176 (check a workflow afterwards) · the hosts pve01/pve02 (packages only, never rebooted; told when a new kernel waits) |
| Updates itself | Sonarr 125, Radarr 124, Lidarr 123, Prowlarr 120, Bazarr 122 (Settings → General → Updates) |
| Own Updates screen | Home Assistant |

**Immich to a new major version** (v5…): read the release notes, change `IMMICH_VERSION` in `/opt/immich/.env` in CT 140, then update.
**Going back after a bad update:** `update-all` prints the exact `pct restore` command for the backup it just made.

## Storage map (pve01)

| Dataset / disk | Holds | Snapshots | Backup |
|---|---|---|---|
| `tank/photos` | photo library (raw / edited / videos) | sanoid 24h/30d/12m | restic NVR + Digi |
| `tank/cloud` | OpenCloud spaces (personal + Family) | sanoid 24h/30d/6m | restic NVR + Digi |
| `tank/immich` | Immich thumbnails, phone uploads, DB dumps | sanoid 14d/3m | restic NVR + Digi (library, upload, profile, backups) |
| `tank/urbackup` | PC backups (files + images) | none | none (they are the backup) |
| `tank/software` | installers | sanoid 7d | restic NVR |
| `tank/private`, `tank/downloads` | AI outputs / datasets, downloads | none | none (by choice) |
| AI models disk (SA500) | checkpoints, LoRAs, HF cache, voice models | none | none (re-downloadable) |
| NVR `media` | films, series, music | — | none (re-downloadable) |

## Live check

Run `sudo bash docs/gen-services.sh` on pve01 and paste its output here. It lists every NPM host with
its target, access list and whether the name resolves on the internet.
