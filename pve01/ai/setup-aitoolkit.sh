#!/bin/bash
# setup-aitoolkit.sh - Ostris AI Toolkit (LoRA training, web UI) in CT 176 "aitk" on pve01 (192.168.10.176:8675).
#   Base models: Hugging Face cache on the shared AI models disk (HF_HOME=/mnt/aimodels/huggingface) - downloaded once
#   Datasets:    \\files\ai\train\<name>\      (same folder kohya used - existing datasets are reusable)
#   Outputs:     trained LoRAs land in the shared loras folder (stable/loras/ai-toolkit) -> ComfyUI and Forge see them
#   UI login:    token in /root/aitk-token.txt on pve01. Internal only (aitk.rumbu.ro with the Local LAN list).
#
# Run on pve01:  sudo systemd-run --unit=aitk-setup bash /tmp/setup-aitoolkit.sh ; sudo journalctl -u aitk-setup -f
set -u
ID=176; IP=192.168.10.176; PORT=8675
NV=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1)
RUN=/root/nvidia/NVIDIA-Linux-x86_64-$NV.run
STABLE=/tank/private/stable
T=8
step() { echo; echo "[$1/$T] $2"; }; ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1 - stopping"; exit 1; }
P='export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin'   # pct exec leaves out /usr/local

step 1 "Checking"
[ "$(hostname)" = pve01 ] || die "run on pve01"
pct status $ID >/dev/null 2>&1 && die "CT $ID already exists (pct stop $ID; pct destroy $ID - or tell Claude another ID)"
[ -n "$NV" ] || die "nvidia-smi does not work on the host"
GPULINES=$(grep -E 'nvidia|^dev[0-9]+:|^lxc\.cgroup2\.devices\.allow' /etc/pve/lxc/172.conf)
[ -n "$GPULINES" ] || die "no GPU lines in CT 172 config to copy"
AI=$(grep -h "mp=/srv/aimodels" /etc/pve/lxc/190.conf | sed -E 's/^mp[0-9]+: ([^,]+),.*/\1/')
[ -d "$AI" ] || die "AI models disk not found"
[ -d $STABLE ] || die "$STABLE not found"
# where trained LoRAs go: the shared loras folder if there is one
if   [ -d "$AI/stable/models/loras" ]; then LORA=/mnt/aimodels/stable/models/loras/ai-toolkit
elif [ -d "$AI/stable/loras" ];        then LORA=/mnt/aimodels/stable/loras/ai-toolkit
else LORA=/mnt/stable/ai-toolkit/output; fi
HOSTMEM=$(free -g | awk '/^Mem:/{print $2}'); MEM=$(( HOSTMEM >= 96 ? 49152 : 32768 ))
ok "driver $NV; models disk $AI; host RAM ${HOSTMEM} GB -> CT gets $((MEM/1024)) GB"
ok "trained LoRAs will go to $LORA"

step 2 "Creating CT $ID 'aitk' (Debian 13, 8 cores, $((MEM/1024)) GB RAM, 48 GB NVMe, VLAN 10, $IP) - ~30 s"
TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)
mkdir -p $STABLE/train && chown 100000:100000 $STABLE/train
pct create $ID local:vztmpl/$TPL --hostname aitk --ostype debian --unprivileged 1 \
  --features nesting=1 --cores 8 --memory $MEM --swap 8192 --rootfs local-zfs:48 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 --tags ai \
  --mp0 "$AI,mp=/mnt/aimodels" --mp1 "$STABLE,mp=/mnt/stable" >/dev/null || die "pct create failed"
echo "$GPULINES" >> /etc/pve/lxc/$ID.conf
pct start $ID
echo -n "      waiting for the network"; for i in $(seq 1 30); do pct exec $ID -- ping -c1 -W1 deb.debian.org >/dev/null 2>&1 && break; echo -n "."; sleep 2; done; echo
ok "CT $ID running"

step 3 "NVIDIA user-space driver $NV in the CT (no kernel module) - ~2 min"
mkdir -p /root/nvidia
[ -f $RUN ] || curl -fsSL -o $RUN https://us.download.nvidia.com/XFree86/Linux-x86_64/$NV/NVIDIA-Linux-x86_64-$NV.run || die "driver download failed"
pct push $ID $RUN /tmp/nv.run
pct exec $ID -- sh -c "sh /tmp/nv.run --silent --no-kernel-module >/tmp/nv-install.log 2>&1; rm -f /tmp/nv.run"
GV=$(pct exec $ID -- nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null)
[ -n "$GV" ] && ok "GPU visible: $GV" || die "nvidia-smi fails in the CT"

step 4 "System packages + Node.js 22 - apt, ~2 min"
pct exec $ID -- bash -c "$P; export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq && apt-get -y -qq full-upgrade >/dev/null
  apt-get -y -qq install git curl ca-certificates build-essential python3 python3-venv python3-dev libgl1 libglib2.0-0 ffmpeg >/dev/null
  curl -fsSL https://deb.nodesource.com/setup_22.x | bash - >/dev/null 2>&1
  apt-get -y -qq install nodejs >/dev/null
  echo \"      ✓ python \$(python3 --version | cut -d' ' -f2), node \$(node --version)\"" || die "packages failed"

step 5 "AI Toolkit: clone, venv, PyTorch cu130 + requirements (~6 GB, 10-15 min)"
cat > /tmp/aitk-install.sh <<EOF
set -e
$P
cd /opt
[ -d ai-toolkit ] || git clone -q https://github.com/ostris/ai-toolkit.git
cd ai-toolkit
[ -d venv ] || python3 -m venv venv
venv/bin/pip install -q --upgrade pip
echo "      installing PyTorch (cu130)..."
venv/bin/pip install -q --no-cache-dir torch torchvision torchaudio --index-url https://download.pytorch.org/whl/cu130
echo "      installing requirements..."
venv/bin/pip install -q -r requirements.txt
venv/bin/python -c "import torch; print('      ✓ torch', torch.__version__, '- GPU:', torch.cuda.get_device_name(0))"
EOF
pct push $ID /tmp/aitk-install.sh /tmp/aitk-install.sh
pct exec $ID -- bash /tmp/aitk-install.sh || die "AI Toolkit install failed (rerun: pct exec $ID -- bash /tmp/aitk-install.sh)"

step 6 "Shared paths: HF cache on the models disk, datasets in \\\\files\\ai\\train, LoRAs in the shared loras folder"
TOKEN=$(head -c 200 /dev/urandom | tr -dc A-Za-z0-9 | head -c 24)
cat > /tmp/aitk-paths.sh <<EOF
set -e
$P
mkdir -p /mnt/aimodels/huggingface "$LORA"
cd /opt/ai-toolkit
for d in datasets output; do [ -L \$d ] || rm -rf \$d; done
ln -sfn /mnt/stable/train datasets
ln -sfn "$LORA" output
cat > /etc/ai-toolkit.env <<ENV
HF_HOME=/mnt/aimodels/huggingface
AI_TOOLKIT_AUTH=$TOKEN
PATH=/opt/ai-toolkit/venv/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ENV
chmod 600 /etc/ai-toolkit.env
cat > /etc/systemd/system/ai-toolkit.service <<'UNIT'
[Unit]
Description=Ostris AI Toolkit UI (port 8675)
After=network-online.target
[Service]
WorkingDirectory=/opt/ai-toolkit/ui
EnvironmentFile=/etc/ai-toolkit.env
ExecStart=/usr/bin/npm run build_and_start
Restart=on-failure
RestartSec=20
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload && systemctl enable --now ai-toolkit >/dev/null 2>&1
echo "      ✓ datasets -> /mnt/stable/train, output -> $LORA, HF cache -> /mnt/aimodels/huggingface"
EOF
pct push $ID /tmp/aitk-paths.sh /tmp/aitk-paths.sh
pct exec $ID -- bash /tmp/aitk-paths.sh || die "path setup failed"
umask 077; printf 'AI Toolkit\nURL: http://%s:%s  (https://aitk.rumbu.ro)\ntoken: %s\n' $IP $PORT "$TOKEN" > /root/aitk-token.txt
pct exec $ID -- rm -f /tmp/aitk-install.sh /tmp/aitk-paths.sh; rm -f /tmp/aitk-paths.sh

step 7 "First start of the UI (npm install + build, ~3-5 min)"
for i in $(seq 1 30); do
  pct exec $ID -- curl -fs -m 3 -o /dev/null http://127.0.0.1:$PORT/ 2>/dev/null && R=1 && break
  echo "      $(date +%H:%M)  $(pct exec $ID -- journalctl -u ai-toolkit -n 1 --no-pager -o cat 2>/dev/null | cut -c1-100)"; sleep 30
done
[ -n "${R:-}" ] && ok "UI answers on :$PORT" || echo "      ! UI not up yet - pct exec $ID -- journalctl -u ai-toolkit -n 50"

step 8 "Summary"
echo "      AI Toolkit : http://$IP:$PORT   token: sudo cat /root/aitk-token.txt"
echo "      Datasets   : \\\\files\\ai\\train\\<name>\\  (images + same-named .txt captions)"
echo "      LoRAs      : $LORA  (ComfyUI/Forge pick them up)"
echo "      Gated models (FLUX.1-dev etc.): pct exec $ID -- /opt/ai-toolkit/venv/bin/hf auth login"
