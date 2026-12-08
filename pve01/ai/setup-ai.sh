#!/bin/bash
# setup-ai.sh - Ollama (CT 170, GPU) and Open WebUI (CT 171), VLAN 10.
# Models: /mnt/pve/nvm2tb/aimodels/ollama (your existing ones). Open WebUI chats/users restored from the old 'stable' archive.
# Run as root on pve01:  sudo bash /tmp/setup-ai.sh
set -eu
ARCH=/hdd16tb/rescue/rebuild-2026-12-01/114-stable-files.tar
TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)
for id in 170 171; do pct status $id >/dev/null 2>&1 && { echo "CT $id already exists - stopping here"; exit 1; }; done
mkdir -p /mnt/pve/nvm2tb/aimodels/ollama
echo "existing Ollama models: $(du -sh /mnt/pve/nvm2tb/aimodels/ollama | cut -f1)"

########## CT 170: Ollama ##########
pct create 170 local:vztmpl/$TPL --hostname ollama --ostype debian --unprivileged 1 \
  --features nesting=1,keyctl=1 --cores 8 --memory 24576 --swap 2048 --rootfs local-zfs:16 \
  --mp0 /mnt/pve/nvm2tb/aimodels,mp=/mnt/aimodels \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=192.168.10.170/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --tags gpu --onboot 1 --start 1
sleep 10
/usr/local/sbin/nvidia-sync                      # GPU devices + matching NVIDIA libraries
pct exec 170 -- bash -c '
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get -y -qq full-upgrade && apt-get -y -qq install curl zstd ca-certificates
curl -fsSL https://ollama.com/install.sh | sh
mkdir -p /etc/systemd/system/ollama.service.d
cat > /etc/systemd/system/ollama.service.d/override.conf <<EOF
[Service]
Environment="OLLAMA_HOST=0.0.0.0:11434"
Environment="OLLAMA_MODELS=/mnt/aimodels/ollama"
Environment="OLLAMA_KEEP_ALIVE=5m"
Environment="OLLAMA_FLASH_ATTENTION=1"
Environment="OLLAMA_KV_CACHE_TYPE=q8_0"
Environment="OLLAMA_CONTEXT_LENGTH=16384"
Environment="OLLAMA_NO_CLOUD=1"
EOF
chown -R ollama:ollama /mnt/aimodels/ollama
systemctl daemon-reload && systemctl restart ollama
sleep 5
ollama --version
echo "== models"; ollama list
'

########## CT 171: Open WebUI ##########
pct create 171 local:vztmpl/$TPL --hostname openwebui --ostype debian --unprivileged 1 \
  --features nesting=1,keyctl=1 --cores 4 --memory 4096 --swap 1024 --rootfs local-zfs:16 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=192.168.10.171/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 --start 1
sleep 10
pct exec 171 -- bash -c 'export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get -y -qq full-upgrade && apt-get -y -qq install docker.io docker-compose curl
mkdir -p /opt/openwebui/data'

# Restore old chats, users and settings if the archive has them
if tar tf $ARCH 'apps/openwebui/data/webui.db' >/dev/null 2>&1; then
  tar -xf $ARCH -O --wildcards 'apps/openwebui/data/*' >/dev/null 2>&1   # sanity read
  tar -C /tmp -xf $ARCH --wildcards 'apps/openwebui/data/*'
  tar -C /tmp/apps/openwebui/data -cf - . | pct exec 171 -- tar -xf - -C /opt/openwebui/data
  rm -rf /tmp/apps
  echo "restored old Open WebUI data (chats, users, settings)"
else
  echo "no old Open WebUI database in the archive - starting fresh"
fi

pct exec 171 -- bash -c '
cd /opt/openwebui
cat > docker-compose.yml <<EOF
services:
  openwebui:
    image: ghcr.io/open-webui/open-webui:main
    container_name: openwebui
    restart: unless-stopped
    ports:
      - "8080:8080"
    volumes:
      - ./data:/app/backend/data
    environment:
      - OLLAMA_BASE_URL=http://192.168.10.170:11434
      - WEBUI_URL=https://ai.rumbu.ro
      - ANONYMIZED_TELEMETRY=false
      - DO_NOT_TRACK=true
      - SCARF_NO_ANALYTICS=true
EOF
docker compose up -d 2>/dev/null || docker-compose up -d'

echo "waiting for Open WebUI (first start migrates the database)..."
for i in $(seq 1 40); do curl -s -m 3 -o /dev/null -w "%{http_code}" http://192.168.10.171:8080/ | grep -qE '200|302' && break; sleep 6; done
curl -s -o /dev/null -m 5 -w "Ollama:     HTTP %{http_code} at http://192.168.10.170:11434\n" http://192.168.10.170:11434/
curl -s -o /dev/null -m 5 -w "Open WebUI: HTTP %{http_code} at http://192.168.10.171:8080\n" http://192.168.10.171:8080/
