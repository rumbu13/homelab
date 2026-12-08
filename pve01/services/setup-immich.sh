#!/bin/bash
# setup-immich.sh - Immich in CT 140 on pve01 (192.168.10.140:2283), machine learning on the RTX 5070 Ti.
#   Library:  /tank/photos mounted READ-ONLY as an external library, NEF + XMP excluded (option A)
#   Data:     tank/immich (thumbnails, phone uploads, DB dumps)  ->  /mnt/immich in the CT
#   DB:       Postgres in the CT root disk (NVMe), covered by the nightly vzdump
#   Unattended: creates the admin account, the library and starts the first scan by itself.
#   Admin login is written to /root/immich-admin.txt (root only) - change the password after first login.
#
# Run on pve01 so it survives a dropped SSH session:
#   sudo systemd-run --unit=immich-setup bash /tmp/setup-immich.sh
#   journalctl -u immich-setup -f          (Ctrl+C stops watching, not the setup)
set -u
ID=140; IP=192.168.10.140; DS=tank/immich
NV=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1)
RUN=/root/nvidia/NVIDIA-Linux-x86_64-$NV.run
ADMIN_EMAIL=rumbu@rumbu.ro
T=9
step() { echo; echo "[$1/$T] $2"; }; ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1 - stopping"; exit 1; }

step 1 "Checking"
[ "$(hostname)" = pve01 ] || die "run on pve01"
pct status $ID >/dev/null 2>&1 && die "CT $ID already exists"
[ -n "$NV" ] || die "nvidia-smi does not work on the host"
GPULINES=$(grep -E 'nvidia|^dev[0-9]+:|^lxc\.cgroup2\.devices\.allow' /etc/pve/lxc/172.conf)
[ -n "$GPULINES" ] || die "no GPU lines found in CT 172 config to copy"
zpool list tank >/dev/null 2>&1 || die "pool tank not found"
ok "host driver $NV, GPU config taken from CT 172 ($(echo "$GPULINES" | wc -l) lines)"

step 2 "Dataset $DS (thumbnails, uploads, DB dumps)"
zfs list $DS >/dev/null 2>&1 || zfs create $DS
chown 100000:100000 /$DS; ok "/$DS ready"

step 3 "Creating CT $ID 'immich' (Debian 13, 6 cores, 8 GB, 40 GB NVMe, VLAN 10, $IP) - ~30 s"
TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)
[ -n "$TPL" ] || { pveam update >/dev/null; TPL=$(pveam available --section system | awk '/debian-13-standard_.*_amd64/{print $2}' | sort -V | tail -1); pveam download local $TPL >/dev/null; }
pct create $ID local:vztmpl/$TPL --hostname immich --ostype debian --unprivileged 1 \
  --features nesting=1,keyctl=1 --cores 6 --memory 8192 --swap 2048 --rootfs local-zfs:40 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 --tags media \
  --mp0 /tank/photos,mp=/mnt/photos,ro=1 --mp1 /$DS,mp=/mnt/immich >/dev/null || die "pct create failed"
echo "$GPULINES" >> /etc/pve/lxc/$ID.conf
pct start $ID
echo -n "      waiting for the network"; for i in $(seq 1 30); do pct exec $ID -- ping -c1 -W1 deb.debian.org >/dev/null 2>&1 && break; echo -n "."; sleep 2; done; echo
ok "CT $ID running, photos mounted read-only"

step 4 "NVIDIA user-space driver $NV in the CT (same version as the host, no kernel module) - ~2 min"
mkdir -p /root/nvidia
[ -f $RUN ] || { echo "      downloading the $NV installer (~400 MB)..."; curl -fsSL -o $RUN https://us.download.nvidia.com/XFree86/Linux-x86_64/$NV/NVIDIA-Linux-x86_64-$NV.run || die "download failed"; }
pct push $ID $RUN /tmp/nv.run
pct exec $ID -- sh -c "sh /tmp/nv.run --silent --no-kernel-module >/tmp/nv-install.log 2>&1; rm -f /tmp/nv.run"
GV=$(pct exec $ID -- nvidia-smi --query-gpu=name,driver_version --format=csv,noheader 2>/dev/null)
[ -n "$GV" ] && ok "GPU visible in CT: $GV" || die "nvidia-smi fails inside the CT (log: /tmp/nv-install.log in CT $ID)"

step 5 "Docker (official repo) + NVIDIA container toolkit - apt, ~3 min"
cat > /tmp/immich-docker.sh <<'EOF'
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get -y -qq full-upgrade >/dev/null && apt-get -y -qq install ca-certificates curl gnupg jq >/dev/null
install -d -m 755 /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian trixie stable" > /etc/apt/sources.list.d/docker.list
curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey | gpg --dearmor --yes -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
curl -fsSL https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
  | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' > /etc/apt/sources.list.d/nvidia-container-toolkit.list
apt-get update -qq && apt-get -y -qq install docker-ce docker-ce-cli containerd.io docker-compose-plugin nvidia-container-toolkit >/dev/null
nvidia-ctk runtime configure --runtime=docker >/dev/null
nvidia-ctk config --set nvidia-container-cli.no-cgroups=true --in-place     # needed inside an unprivileged LXC
systemctl restart docker
echo "      ✓ $(docker --version), $(docker compose version | head -1)"
EOF
pct push $ID /tmp/immich-docker.sh /tmp/immich-docker.sh
pct exec $ID -- bash /tmp/immich-docker.sh || die "docker/toolkit install failed"

step 6 "Immich files (official compose + .env, GPU override) and image pull (~8 GB, 5-15 min)"
cat > /tmp/immich-files.sh <<'EOF'
set -e
mkdir -p /opt/immich && cd /opt/immich
curl -fsSL -o docker-compose.yml https://github.com/immich-app/immich/releases/latest/download/docker-compose.yml
curl -fsSL -o .env https://github.com/immich-app/immich/releases/latest/download/example.env
DBPW=$(head -c 200 /dev/urandom | tr -dc A-Za-z0-9 | head -c 32)
sed -i "s#^UPLOAD_LOCATION=.*#UPLOAD_LOCATION=/mnt/immich#; s#^DB_DATA_LOCATION=.*#DB_DATA_LOCATION=/opt/immich/postgres#; s#^DB_PASSWORD=.*#DB_PASSWORD=$DBPW#; s#^\# *TZ=.*#TZ=Europe/Bucharest#" .env
grep -q '^TZ=' .env || echo "TZ=Europe/Bucharest" >> .env
cat > docker-compose.override.yml <<'YML'
# local additions: GPU for machine learning, photo library read-only
services:
  immich-machine-learning:
    image: ghcr.io/immich-app/immich-machine-learning:${IMMICH_VERSION:-release}-cuda
    deploy:
      resources:
        reservations:
          devices:
            - driver: nvidia
              count: 1
              capabilities: [gpu]
  immich-server:
    volumes:
      - /mnt/photos:/mnt/photos:ro
YML
echo "      ✓ files in /opt/immich (version: $(grep '^IMMICH_VERSION' .env | cut -d= -f2))"
echo "      pulling images (one line per layer finished)..."
docker compose pull 2>&1 | grep -E "Pulled|Error" | sed 's/^/      /'
docker compose up -d 2>&1 | sed 's/^/      /'
EOF
pct push $ID /tmp/immich-files.sh /tmp/immich-files.sh
pct exec $ID -- bash /tmp/immich-files.sh || die "compose failed (cd /opt/immich; docker compose logs)"

step 7 "Waiting for Immich to start (first start migrates the DB, ~1-2 min)"
for i in $(seq 1 60); do pct exec $ID -- curl -fs -m 3 http://127.0.0.1:2283/api/server/ping 2>/dev/null | grep -q pong && R=1 && break; echo -n "."; sleep 5; done; echo
[ -n "${R:-}" ] && ok "Immich answers on :2283" || die "Immich did not start (cd /opt/immich; docker compose logs immich-server)"
GPUML=$(pct exec $ID -- docker exec immich_machine_learning nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null)
[ -n "$GPUML" ] && ok "machine learning container sees the GPU: $GPUML" || echo "      ! ML container does not see the GPU - it will fall back to CPU (slower). Tell Claude."

step 8 "Admin account + external library (NEF/XMP excluded) + first scan"
PW=$(head -c 200 /dev/urandom | tr -dc A-Za-z0-9 | head -c 20)
cat > /tmp/immich-api.sh <<EOF
set -e
A=http://127.0.0.1:2283/api; J='Content-Type: application/json'
curl -fsS -X POST \$A/auth/admin-sign-up -H "\$J" -d '{"email":"$ADMIN_EMAIL","password":"$PW","name":"Razvan"}' >/dev/null
L=\$(curl -fsS -X POST \$A/auth/login -H "\$J" -d '{"email":"$ADMIN_EMAIL","password":"$PW"}')
TOK=\$(echo "\$L" | jq -r .accessToken); UID_=\$(echo "\$L" | jq -r .userId)
LIB=\$(curl -fsS -X POST \$A/libraries -H "\$J" -H "Authorization: Bearer \$TOK" -d "{\"ownerId\":\"\$UID_\",\"name\":\"Photos\",\"importPaths\":[\"/mnt/photos\"],
  \"exclusionPatterns\":[\"**/*.NEF\",\"**/*.nef\",\"**/*.xmp\",\"**/*.XMP\",\"**/@eaDir/**\",\"**/._*\",\"**/.Trash*/**\"]}" | jq -r .id)
curl -fsS -X POST \$A/libraries/\$LIB/scan -H "\$J" -H "Authorization: Bearer \$TOK" -d '{}' >/dev/null
echo "      ✓ library \$LIB created, scan started"
EOF
pct push $ID /tmp/immich-api.sh /tmp/immich-api.sh
if pct exec $ID -- bash /tmp/immich-api.sh; then
  umask 077; printf 'Immich admin\nURL: http://%s:2283\nemail: %s\npassword: %s\n' $IP $ADMIN_EMAIL "$PW" > /root/immich-admin.txt
  ok "admin login saved in /root/immich-admin.txt"
else
  echo "      ! automatic setup via API failed - Immich runs; tonight open http://$IP:2283, create the admin,"
  echo "        then Administration > External libraries > /mnt/photos, exclusions **/*.NEF **/*.nef **/*.xmp, Scan."
fi
pct exec $ID -- rm -f /tmp/immich-api.sh /tmp/immich-files.sh /tmp/immich-docker.sh; rm -f /tmp/immich-api.sh

step 9 "Summary"
echo "      Immich:   http://$IP:2283   (login: sudo cat /root/immich-admin.txt - change the password after login)"
echo "      Progress: Administration > Jobs (thumbnails, metadata, smart search, faces) - many hours for the first run"
echo "      GPU use:  pct exec $ID -- nvidia-smi"
echo "      Later:    NPM host photos.rumbu.ro, Kuma monitor, phone app + family accounts"
