#!/bin/bash
# setup-metrics.sh - long-term metrics for the whole home lab: VictoriaMetrics + Grafana in CT 142 "metrics" on pve02.
#   Why pve02: the watcher box - when pve01 has a problem, its graphs are still there.
#   Sources:
#     Home Assistant   -> InfluxDB line protocol -> VictoriaMetrics :8428  (HA "influxdb" integration, YAML block printed)
#     Proxmox pve01/02 -> pve-exporter (API token, read-only): nodes, every container: CPU, RAM, disk, network, status
#     Hosts pve01/02   -> node-exporter: CPU, load, RAM, ZFS ARC, pool space, disks I/O, temperatures
#     Disks            -> smartctl-exporter: SMART health, temperature, power-on hours, reallocated sectors
#     GPU (pve01)      -> nvidia_gpu_exporter: utilisation, VRAM, temperature, power
#     UniFi            -> unpoller: WAN traffic, clients, APs, switch ports (read-only UniFi user)
#   Retention 5 years. Grafana dashboards are imported automatically (Node Exporter Full, Proxmox, NVIDIA, UniFi);
#   SMART data is in Node Exporter Full / Explore (smartctl_*).
#
#   1. on pve01 AND on pve02:  sudo bash setup-metrics.sh hosts    (exporters + read-only token; prints one token line)
#   2. on pve02:               sudo bash setup-metrics.sh server   (asks for the two token lines + the UniFi user)
set -u
ID=142; IP=192.168.10.142
step() { echo; echo "[$1] $2"; }; ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1 - stopping"; exit 1; }
H=$(hostname)

hosts() {
step 1/4 "node-exporter + smartctl-exporter on $H (apt)"
DEBIAN_FRONTEND=noninteractive apt-get -y -qq install prometheus-node-exporter jq >/dev/null && ok "node-exporter :9100"
if DEBIAN_FRONTEND=noninteractive apt-get -y -qq install prometheus-smartctl-exporter >/dev/null 2>&1; then
  systemctl enable --now prometheus-smartctl-exporter >/dev/null 2>&1; ok "smartctl-exporter :9633"
else echo "      - smartctl-exporter package not available - skipped"; fi
systemctl enable --now prometheus-node-exporter >/dev/null 2>&1

step 2/4 "GPU exporter (only if an NVIDIA card is present)"
if command -v nvidia-smi >/dev/null && nvidia-smi -L >/dev/null 2>&1; then
  U=$(curl -fsSL https://api.github.com/repos/utkuozdemir/nvidia_gpu_exporter/releases/latest | jq -r '.assets[].browser_download_url' | grep -m1 'linux_x86_64.tar.gz')
  [ -n "$U" ] && curl -fsSL "$U" | tar xz -C /usr/local/bin nvidia_gpu_exporter && chmod 755 /usr/local/bin/nvidia_gpu_exporter
  cat > /etc/systemd/system/nvidia-gpu-exporter.service <<'EOF'
[Unit]
Description=NVIDIA GPU Prometheus exporter
After=network-online.target
[Service]
ExecStart=/usr/local/bin/nvidia_gpu_exporter --web.listen-address=:9835
Restart=on-failure
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload; systemctl enable --now nvidia-gpu-exporter >/dev/null 2>&1
  systemctl is-active -q nvidia-gpu-exporter && ok "GPU exporter :9835" || echo "      ! GPU exporter did not start"
else echo "      - no NVIDIA GPU on $H - skipped"; fi

step 3/4 "Read-only Proxmox token for the metrics server"
pveum user list --output-format json | grep -q '"metrics@pve"' || pveum user add metrics@pve --comment "metrics (read-only)"
pveum acl modify / --users metrics@pve --roles PVEAuditor
pveum user token remove metrics@pve exporter >/dev/null 2>&1 || true
SEC=$(pveum user token add metrics@pve exporter --privsep 0 --output-format json | jq -r .value)
ok "token metrics@pve!exporter created (PVEAuditor = read-only)"

step 4/4 "Copy this line - setup-metrics.sh server asks for it on pve02"
echo
echo "      $(echo $H | tr a-z A-Z)_TOKEN=$SEC"
echo
}

server() {
[ "$H" = pve02 ] || die "run 'server' on pve02"
pct status $ID >/dev/null 2>&1 && die "CT $ID already exists"
step 1/6 "Inputs"
read -r -p "      PVE01_TOKEN line (paste the whole line): " L1; P1=${L1#PVE01_TOKEN=}
read -r -p "      PVE02_TOKEN line (paste the whole line): " L2; P2=${L2#PVE02_TOKEN=}
[ ${#P1} -gt 20 ] && [ ${#P2} -gt 20 ] || die "token lines look wrong - run 'hosts' on both nodes first"
read -r -p "      UniFi read-only user (Enter = skip UniFi): " UU
[ -n "$UU" ] && { read -r -s -p "      UniFi password: " UP; echo; }
GPW=$(head -c 200 /dev/urandom | tr -dc A-Za-z0-9 | head -c 20)
ok "inputs fine"

step 2/6 "Creating CT $ID 'metrics' on pve02 (Debian 13, 2 cores, 2 GB, 40 GB, VLAN 10, $IP) - ~30 s"
TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)
[ -n "$TPL" ] || { pveam update >/dev/null; TPL=$(pveam available --section system | awk '/debian-13-standard_.*_amd64/{print $2}' | sort -V | tail -1); pveam download local $TPL >/dev/null; }
pct create $ID local:vztmpl/$TPL --hostname metrics --ostype debian --unprivileged 1 \
  --features nesting=1,keyctl=1 --cores 2 --memory 2048 --swap 512 --rootfs local-lvm:40 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 --tags infra >/dev/null || die "pct create failed"
pct start $ID
echo -n "      waiting for the network"; for i in $(seq 1 30); do pct exec $ID -- ping -c1 -W1 deb.debian.org >/dev/null 2>&1 && break; echo -n "."; sleep 2; done; echo
ok "CT $ID running"

step 3/6 "Docker (official repo) - apt, ~2 min"
pct exec $ID -- bash -c 'set -e; export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq && apt-get -y -qq full-upgrade >/dev/null && apt-get -y -qq install ca-certificates curl jq >/dev/null
  install -d -m 755 /etc/apt/keyrings; curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
  echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian trixie stable" > /etc/apt/sources.list.d/docker.list
  apt-get update -qq && apt-get -y -qq install docker-ce docker-ce-cli containerd.io docker-compose-plugin >/dev/null
  echo "      ✓ $(docker --version)"' || die "docker install failed"

step 4/6 "Config: scrape targets, pve-exporter, Grafana data source + dashboards"
T=$(mktemp -d)
cat > $T/scrape.yml <<'EOF'
global:
  scrape_interval: 30s
scrape_configs:
  - job_name: node
    static_configs:
      - targets: ["192.168.1.197:9100"]
        labels: {host: pve01}
      - targets: ["192.168.1.144:9100"]
        labels: {host: pve02}
  - job_name: smartctl
    scrape_interval: 5m
    static_configs:
      - targets: ["192.168.1.197:9633"]
        labels: {host: pve01}
      - targets: ["192.168.1.144:9633"]
        labels: {host: pve02}
  - job_name: gpu
    static_configs:
      - targets: ["192.168.1.197:9835"]
        labels: {host: pve01}
  - job_name: pve
    metrics_path: /pve
    params: {cluster: ["1"], node: ["1"]}
    static_configs:
      - targets: ["192.168.1.197"]
        labels: {host: pve01, __param_module: pve01}
      - targets: ["192.168.1.144"]
        labels: {host: pve02, __param_module: pve02}
    relabel_configs:
      - {source_labels: [__address__], target_label: __param_target}
      - {source_labels: [__param_target], target_label: instance}
      - {target_label: __address__, replacement: "pve-exporter:9221"}
EOF
[ -n "$UU" ] && printf '  - job_name: unifi\n    static_configs:\n      - targets: ["unpoller:9130"]\n' >> $T/scrape.yml
cat > $T/pve.yml <<EOF
pve01:
  user: metrics@pve
  token_name: exporter
  token_value: "$P1"
  verify_ssl: false
pve02:
  user: metrics@pve
  token_name: exporter
  token_value: "$P2"
  verify_ssl: false
EOF
cat > $T/datasource.yml <<'EOF'
apiVersion: 1
datasources:
  - name: VictoriaMetrics
    uid: vm
    type: prometheus
    url: http://victoriametrics:8428
    isDefault: true
    jsonData: {timeInterval: 30s}
EOF
cat > $T/dashboards.yml <<'EOF'
apiVersion: 1
providers:
  - name: homelab
    folder: Homelab
    type: file
    options: {path: /var/lib/grafana/dashboards}
EOF
UNI=""; [ -n "$UU" ] && UNI="
  unpoller:
    image: ghcr.io/unpoller/unpoller:latest
    restart: unless-stopped
    environment:
      - UP_UNIFI_DEFAULT_URL=https://192.168.1.1
      - UP_UNIFI_DEFAULT_USER=$UU
      - UP_UNIFI_DEFAULT_PASS=$UP
      - UP_UNIFI_DEFAULT_VERIFY_SSL=false
      - UP_INFLUXDB_DISABLE=true
      - UP_PROMETHEUS_HTTP_LISTEN=0.0.0.0:9130"
cat > $T/docker-compose.yml <<EOF
services:
  victoriametrics:
    image: victoriametrics/victoria-metrics:latest
    restart: unless-stopped
    command: ["-storageDataPath=/storage", "-retentionPeriod=5y", "-promscrape.config=/etc/vm/scrape.yml", "-influxSkipSingleField", "-search.latencyOffset=0s"]
    ports: ["8428:8428"]
    volumes: ["./vm:/storage", "./scrape.yml:/etc/vm/scrape.yml:ro"]
  pve-exporter:
    image: prompve/prometheus-pve-exporter:latest
    restart: unless-stopped
    volumes: ["./pve.yml:/etc/prometheus/pve.yml:ro"]
  grafana:
    image: grafana/grafana:latest
    restart: unless-stopped
    ports: ["3000:3000"]
    environment:
      - GF_SECURITY_ADMIN_PASSWORD=$GPW
      - GF_USERS_ALLOW_SIGN_UP=false
      - GF_SERVER_ROOT_URL=https://grafana.rumbu.ro
      - GF_ANALYTICS_REPORTING_ENABLED=false
    volumes:
      - ./grafana:/var/lib/grafana
      - ./datasource.yml:/etc/grafana/provisioning/datasources/vm.yml:ro
      - ./dashboards.yml:/etc/grafana/provisioning/dashboards/homelab.yml:ro
      - ./dashboards:/var/lib/grafana/dashboards$UNI
EOF
pct exec $ID -- mkdir -p /opt/metrics/vm /opt/metrics/grafana /opt/metrics/dashboards
for f in scrape.yml pve.yml datasource.yml dashboards.yml docker-compose.yml; do pct push $ID $T/$f /opt/metrics/$f --perms 600; done
pct exec $ID -- chmod 644 /opt/metrics/pve.yml /opt/metrics/scrape.yml /opt/metrics/datasource.yml /opt/metrics/dashboards.yml
rm -rf $T; unset P1 P2 UP
# dashboards from grafana.com: Node Exporter Full, Proxmox (pve-exporter), NVIDIA GPU, UniFi clients/sites
pct exec $ID -- bash -c 'cd /opt/metrics/dashboards
for d in 1860:node-exporter-full 10347:proxmox 14574:nvidia-gpu 11315:unifi-clients 11311:unifi-network-sites; do
  id=${d%%:*}; n=${d#*:}
  curl -fsSL "https://grafana.com/api/dashboards/$id/revisions/latest/download" -o $n.json 2>/dev/null || { echo "      - dashboard $id skipped"; continue; }
  sed -i "s/\${DS_PROMETHEUS}/vm/g; s/\${DS_VICTORIAMETRICS}/vm/g; s/\${DS_PROMETHEUS_DATA}/vm/g; s/\${DS_PROM}/vm/g" $n.json
  echo "      ✓ dashboard $n"
done
chown -R 472:472 /opt/metrics/grafana /opt/metrics/dashboards'
ok "config written (tokens root-only in /opt/metrics/pve.yml)"

step 5/6 "Starting VictoriaMetrics, Grafana, pve-exporter${UU:+, unpoller} (image pull, ~2 min)"
pct exec $ID -- bash -c 'cd /opt/metrics && docker compose pull -q && docker compose up -d' >/dev/null 2>&1 || die "compose failed (pct exec $ID -- bash -c 'cd /opt/metrics; docker compose logs')"
sleep 45
pct exec $ID -- bash -c 'curl -s "http://127.0.0.1:8428/api/v1/targets" | jq -r ".data.activeTargets[] | \"      \" + (if .health==\"up\" then \"✓\" else \"✗\" end) + \" \" + .labels.job + \" \" + (.labels.host // .labels.instance) + (if .health!=\"up\" then \"  (\" + .lastError[0:70] + \")\" else \"\" end)"'
umask 077; printf 'Grafana\nURL: http://%s:3000  (https://grafana.rumbu.ro)\nuser: admin\npassword: %s\n' $IP "$GPW" > /root/grafana-admin.txt

step 6/6 "Home Assistant (by hand): add to configuration.yaml, then restart HA"
cat <<EOF

      influxdb:
        api_version: 1
        host: $IP
        port: 8428
        database: homeassistant
        measurement_attr: domain__device_class
        default_measurement: state
        tags_attributes: [friendly_name]
        include:
          domains: [sensor, binary_sensor, climate, switch, light, weather, input_number]

      Grafana: http://$IP:3000 (user admin, password: sudo cat /root/grafana-admin.txt on pve02) - folder "Homelab"
      HA data in Grafana: Explore > metric e.g. sensor__temperature{entity_id="..."}
      Next: NPM grafana.rumbu.ro -> http://$IP:3000 with Local LAN; Kuma monitor; UniFi DNS metrics.home.rumbu.ro
EOF
}

case "${1:-}" in hosts) hosts ;; server) server ;; *) sed -n '2,18p' "$0" ;; esac
