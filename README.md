# homelab

Scripts that built and maintain the home lab. Every script is verbose (numbered steps, ✓ per step),
asks for passwords at run time and stores none in the repo. Run them as root on the host named in the header.

## Machines

| Host | Role | Address |
|---|---|---|
| pve01 | main Proxmox (i9-10850K, RTX 5070 Ti, UHD 630), pool `tank` (2×8 TB mirror), AI models disk (SA500) | 192.168.1.197 |
| pve02 | watcher Proxmox (M720q): MQTT, Kuma, ntfy, dashboard | 192.168.1.144 |
| ha | Home Assistant OS, bare metal | 192.168.1.77 |
| nvr | UniFi UNVR, 20 TB RAID5, Samba hack (`media`, `backup`, `cameras`) | 192.168.1.202 |

Containers live on VLAN 10 (192.168.10.0/24); container ID = last octet of its IP.
Names: `app.rumbu.ro` = app through NPM (proxy.rumbu.ro), `host.home.rumbu.ro` = machine.

## Containers

| CT | Name | Host | Script |
|---|---|---|---|
| 108 | qbit | pve01 | pve01/services/setup-qbit.sh |
| 110 | emby | pve01 | (restored) |
| 119 | npm | pve01 | pve01/services/setup-npm.sh |
| 120-125 | prowlarr, bazarr, lidarr, radarr, sonarr | pve01 | (restored) |
| 126 | seerr | pve01 | pve01/services/setup-seerr.sh |
| 127 | metube | pve01 | (restored) |
| 135 | vaultwarden | pve01 | archive/vw-docker.sh (moved to the official image) |
| 140 | immich | pve01 | pve01/services/setup-immich.sh |
| 141 | urbackup (PC backups) | pve01 | backup/setup-urbackup.sh |
| 150 | cloud (OpenCloud sync) | pve01 | pve01/services/setup-opencloud.sh, migrate-cloud.sh |
| 170-172 | ollama, openwebui, comfyui | pve01 | pve01/ai/ |
| 173 | forge (Forge Neo) | pve01 | pve01/ai/setup-forge.sh |
| 174 | voice (Whisper + Piper Sanda) | pve01 | pve01/services/setup-voice.sh |
| 175 | frigate | pve01 | pve01/services/setup-frigate.sh |
| 176 | aitk (AI Toolkit) | pve01 | pve01/ai/setup-aitoolkit.sh |
| 190 | files (Samba + FileBrowser) | pve01 | pve01/services/setup-files.sh, setup-filebrowser.sh |
| 161-164 | kuma, ntfy, dashboard, mqtt | pve02 | pve02/ (dashboard: homepage-v2.sh, kiosk-rotate.sh) |
| 142 | metrics (VictoriaMetrics + Grafana) | pve02 | pve02/setup-metrics.sh, install-dashboards.sh |

## Folders

- `pve01/`, `pve02/` - container setup scripts per host
- `backup/` - restic (NVR + Digi offsite), vzdump targets, Kuma push hook, Backrest
- `updates/homelab-updates` - Home Assistant update entities over MQTT (`setup` on each host)
- `maintenance/` - recurring jobs: Debian 12 -> 13 upgrade, NVIDIA driver update, internal NPM + DNS entry (`forge-proxy.sh`; copy with sed for other apps)
- `nvr/` - NVR Samba accounts; `nvr-watchdog.sh` re-applies the Samba hack after UniFi OS updates (timer on pve01)
- `ha/`, `inventory/` - HA theme, inventory/export scripts
- `docs/SERVICES.md` - every service: where it runs, internal address, proxy URL, outside access; `docs/gen-services.sh` checks it live
- `archive/` - one-off migrations already done (hdd16tb -> tank, PBS removal, media to NVR). Kept for reference, do not rerun.

## Backups (nightly)

| Time | Job | Target |
|---|---|---|
| 01:30 | restic files (photos, cloud, software, immich) | NVR |
| 02:15 | pve01 host config | Toshiba |
| 02:30 | vzdump pve01 | Toshiba |
| 02:45 | HA backup | NVR |
| 03:30 | vzdump pve01 | NVR |
| 04:00 / 04:15 | vzdump pve02 | SSD / NVR |
| 04:30 | restic offsite (photos, cloud, immich + newest HA backup and Vaultwarden container) | Digi Storage |

Restic passwords: `/root/.restic-pass`, `/root/.restic-offsite-pass` on pve01 - also in Vaultwarden AND outside it.

## Conventions

- Scripts never store secrets here; they prompt, and keep them root-only on the host.
- `pct exec` does not include `/usr/local/bin` in PATH - scripts export PATH explicitly.
- Unprivileged containers: host folders shared into them belong to `100000:100000`.
- GPU containers copy the GPU lines of CT 172 and install the host's exact NVIDIA user-space version.
