#!/bin/bash
# setup-voice.sh - Romanian voice pipeline for Home Assistant ("Digițica"): CT 174 "voice" on pve01 (192.168.10.174).
#   Speech-to-text:  faster-whisper large-v3-turbo, language ro, on the RTX 5070 Ti   (Wyoming, port 10300)
#   Text-to-speech:  Piper, female voice Sanda (eduardem/piper-tts-romanian, CC BY-NC) (Wyoming, port 10200)
#                    installed: ro_RO-sanda-medium (default), ro_RO-sanda-high
#   Models live on the AI-models disk (the one CT 190 shares as \\files\models), under voice/whisper and voice/piper
#   Fallback brain: pulls gemma3:12b into Ollama (CT 170) for HA's Ollama conversation agent
#
# Run on pve01 (survives a dropped SSH session):
#   sudo systemd-run --unit=voice-setup bash /tmp/setup-voice.sh
#   sudo journalctl -u voice-setup -f
set -u
ID=174; IP=192.168.10.174
NV=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1)
RUN=/root/nvidia/NVIDIA-Linux-x86_64-$NV.run
VOICES="sanda/ro_RO-sanda-medium sanda-high/ro_RO-sanda-high"
HF=https://huggingface.co/eduardem/piper-tts-romanian/resolve/main/voices
LLM=gemma3:12b
T=9
step() { echo; echo "[$1/$T] $2"; }; ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1 - stopping"; exit 1; }

step 1 "Checking"
[ "$(hostname)" = pve01 ] || die "run on pve01"
pct status $ID >/dev/null 2>&1 && die "CT $ID already exists (remove it first: pct stop $ID; pct destroy $ID)"
[ -n "$NV" ] || die "nvidia-smi does not work on the host"
GPULINES=$(grep -E 'nvidia|^dev[0-9]+:|^lxc\.cgroup2\.devices\.allow' /etc/pve/lxc/172.conf)
[ -n "$GPULINES" ] || die "no GPU lines in CT 172 config to copy"
AI=$(grep -h "mp=/srv/aimodels" /etc/pve/lxc/190.conf | sed -E 's/^mp[0-9]+: ([^,]+),.*/\1/')
[ -d "$AI" ] || die "AI models disk not found (CT 190 has no /srv/aimodels mount)"
ok "host driver $NV; AI models disk $AI ($(df -h --output=avail "$AI" | tail -1 | xargs) free)"

step 2 "Model folders on the AI models disk + Sanda voices (~180 MB)"
mkdir -p "$AI/voice/whisper" "$AI/voice/piper"
for v in $VOICES; do
  n=$(basename $v)
  if [ -s "$AI/voice/piper/$n.onnx" ]; then ok "$n already there"; continue; fi
  echo "      → $n"
  curl -fL --progress-bar -o "$AI/voice/piper/$n.onnx" $HF/$v.onnx && curl -fsSL -o "$AI/voice/piper/$n.onnx.json" $HF/$v.onnx.json \
    && ok "$n downloaded" || die "download of $n failed"
done
chown -R 100000:100000 "$AI/voice"

step 3 "Creating CT $ID 'voice' (Debian 13, 4 cores, 6 GB, 16 GB NVMe, VLAN 10, $IP) - ~30 s"
TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)
pct create $ID local:vztmpl/$TPL --hostname voice --ostype debian --unprivileged 1 \
  --features nesting=1,keyctl=1 --cores 4 --memory 6144 --swap 1024 --rootfs local-zfs:16 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 --tags ha \
  --mp0 "$AI/voice/whisper,mp=/opt/voice/whisper" --mp1 "$AI/voice/piper,mp=/opt/voice/piper" >/dev/null || die "pct create failed"
echo "$GPULINES" >> /etc/pve/lxc/$ID.conf
pct start $ID
echo -n "      waiting for the network"; for i in $(seq 1 30); do pct exec $ID -- ping -c1 -W1 deb.debian.org >/dev/null 2>&1 && break; echo -n "."; sleep 2; done; echo
ok "CT $ID running, models mounted from the AI disk"

step 4 "NVIDIA user-space driver $NV in the CT (no kernel module) - ~2 min"
mkdir -p /root/nvidia
[ -f $RUN ] || curl -fsSL -o $RUN https://us.download.nvidia.com/XFree86/Linux-x86_64/$NV/NVIDIA-Linux-x86_64-$NV.run || die "driver download failed"
pct push $ID $RUN /tmp/nv.run
pct exec $ID -- sh -c "sh /tmp/nv.run --silent --no-kernel-module >/tmp/nv-install.log 2>&1; rm -f /tmp/nv.run"
GV=$(pct exec $ID -- nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null)
[ -n "$GV" ] && ok "GPU visible: $GV" || die "nvidia-smi fails in the CT (log: /tmp/nv-install.log in CT $ID)"

step 5 "Docker + NVIDIA container toolkit - apt, ~3 min"
cat > /tmp/voice-docker.sh <<'EOF'
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get -y -qq full-upgrade >/dev/null && apt-get -y -qq install ca-certificates curl gnupg >/dev/null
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
echo "      ✓ $(docker --version)"
EOF
pct push $ID /tmp/voice-docker.sh /tmp/voice-docker.sh
pct exec $ID -- bash /tmp/voice-docker.sh || die "docker install failed"

step 6 "Whisper (GPU) + Piper (Sanda) - image pull ~4 GB, 3-10 min"
cat > /tmp/voice-compose.sh <<'EOF'
set -e
cd /opt/voice
cat > docker-compose.yml <<'YML'
# Romanian voice pipeline for Home Assistant. Models: /opt/voice/whisper and /opt/voice/piper (AI models disk)
services:
  whisper:
    image: lscr.io/linuxserver/faster-whisper:gpu
    container_name: whisper
    restart: unless-stopped
    environment:
      - PUID=0
      - PGID=0
      - TZ=Europe/Bucharest
      - WHISPER_MODEL=large-v3-turbo
      - WHISPER_LANG=ro
      - WHISPER_BEAM=5
    volumes:
      - ./whisper:/config
    ports:
      - "10300:10300"
    deploy:
      resources:
        reservations:
          devices:
            - driver: nvidia
              count: 1
              capabilities: [gpu]
  piper:
    image: lscr.io/linuxserver/piper:latest
    container_name: piper
    restart: unless-stopped
    environment:
      - PUID=0
      - PGID=0
      - TZ=Europe/Bucharest
      - PIPER_VOICE=ro_RO-sanda-medium      # or ro_RO-sanda-high; files in ./piper
      - PIPER_LENGTH=1.0                    # >1 slower speech, <1 faster
      - PIPER_NOISE=0.667
      - PIPER_NOISEW=0.333
      - PIPER_SPEAKER=0
      - PIPER_PROCS=1
    volumes:
      - ./piper:/config
    ports:
      - "10200:10200"
YML
echo "      pulling images..."
docker compose pull 2>&1 | grep -E "Pulled|Error" | sed 's/^/      /'
docker compose up -d 2>&1 | sed 's/^/      /'
EOF
pct push $ID /tmp/voice-compose.sh /tmp/voice-compose.sh
pct exec $ID -- bash /tmp/voice-compose.sh || die "compose failed (cd /opt/voice; docker compose logs)"
pct exec $ID -- rm -f /tmp/voice-docker.sh /tmp/voice-compose.sh

step 7 "Waiting for both services (Whisper downloads large-v3-turbo on first start, ~1.6 GB)"
for p in 10200 10300; do
  c=$([ $p = 10300 ] && echo whisper || echo piper)
  echo -n "      $c (port $p) "
  for i in $(seq 1 120); do pct exec $ID -- bash -c "echo > /dev/tcp/127.0.0.1/$p" 2>/dev/null && R=1 && break; echo -n "."; sleep 5; done; echo
  [ -n "${R:-}" ] && ok "$c answers on $p" || echo "      ! $c not answering - pct exec $ID -- docker logs --tail 30 $c"
  unset R
done
pct exec $ID -- docker logs whisper 2>&1 | grep -iE "cuda|error" | tail -3 | sed 's/^/      whisper: /'

step 8 "Ollama fallback model $LLM in CT 170 (~8 GB download, skipped if CT 170 is not running)"
if pct status 170 2>/dev/null | grep -q running; then
  pct exec 170 -- ollama pull $LLM 2>&1 | tail -1 | sed 's/^/      /'; ok "$LLM available in Ollama"
else echo "      - CT 170 not running, skipped (later: pct exec 170 -- ollama pull $LLM)"; fi

step 9 "Summary"
echo "      Speech-to-text  : $IP:10300  (faster-whisper large-v3-turbo, ro, GPU)"
echo "      Text-to-speech  : $IP:10200  (Piper, Sanda medium; Sanda high also installed)"
echo "      Models on disk  : $AI/voice   (shared as \\\\files\\models\\voice)"
echo "      GPU while talking: pct exec $ID -- nvidia-smi"
echo "      Next: the Home Assistant steps (Wyoming x2, Ollama, assistant 'Digițica')."
