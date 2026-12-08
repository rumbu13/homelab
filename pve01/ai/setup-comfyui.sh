#!/bin/bash
# setup-comfyui.sh - fresh ComfyUI in CT 172 (VLAN 10, GPU), with your workflows, settings,
# model paths, small models and outputs restored from the old 'stable' archive.
# Run as root on pve01:  sudo bash /tmp/setup-comfyui.sh
set -eu
ID=172
IP=192.168.10.172
ARCH=/hdd16tb/rescue/rebuild-2026-12-01/114-stable-files.tar
TMP=/tmp/comfy-restore

pct status $ID >/dev/null 2>&1 && { echo "CT $ID already exists - stopping here"; exit 1; }
[ -f $ARCH ] || { echo "Archive $ARCH not found"; exit 1; }
[ -d /mnt/pve/nvm2tb/aimodels ] || { echo "AI models folder /mnt/pve/nvm2tb/aimodels not found"; exit 1; }

# 1. Pull only what we keep out of the archive, and check it before going further
rm -rf $TMP && mkdir -p $TMP
tar -xf $ARCH -C $TMP --wildcards \
  'apps/ComfyUI/user/default/*' 'apps/ComfyUI/extra_model_paths.yaml' \
  'apps/ComfyUI/models/*' 'apps/ComfyUI/output/*' 2>/dev/null || true
WF=$(ls $TMP/apps/ComfyUI/user/default/workflows/*.json 2>/dev/null | wc -l)
echo "restored from archive: $WF workflows, $(du -sh $TMP | cut -f1) in total"
[ "$WF" -gt 0 ] || { echo "No workflows extracted - stopping here"; exit 1; }

# 2. Container: Debian 13, VLAN 10, tagged gpu (nvidia-sync gives it the GPU), AI models mounted
TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)
pct create $ID local:vztmpl/$TPL --hostname comfyui --ostype debian --unprivileged 1 \
  --features nesting=1,keyctl=1 --cores 8 --memory 32768 --swap 4096 --rootfs local-zfs:64 \
  --mp0 /mnt/pve/nvm2tb/aimodels,mp=/mnt/aimodels \
  --mp1 /srv/shared,mp=/mnt/shared,ro=1 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --tags gpu --onboot 1 --start 1
sleep 10

# 3. GPU devices + matching NVIDIA libraries (restarts the container once)
/usr/local/sbin/nvidia-sync
pct exec $ID -- nvidia-smi --query-gpu=name,driver_version --format=csv,noheader

# 4. ComfyUI with a PyTorch build for RTX 50 (Blackwell needs CUDA 12.8+)
pct exec $ID -- bash -c '
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get -y -qq full-upgrade
apt-get -y -qq install git python3 python3-venv python3-dev build-essential ffmpeg libgl1 libglib2.0-0 curl
cd /opt && git clone -q https://github.com/comfyanonymous/ComfyUI.git
cd /opt/ComfyUI && python3 -m venv venv
./venv/bin/pip install -q --upgrade pip
./venv/bin/pip install -q torch torchvision torchaudio --index-url https://download.pytorch.org/whl/cu128
./venv/bin/pip install -q -r requirements.txt
[ -f manager_requirements.txt ] && ./venv/bin/pip install -q -r manager_requirements.txt || true
./venv/bin/python -c "import torch; print(\"torch\", torch.__version__, \"cuda\", torch.cuda.is_available(), torch.cuda.get_device_name(0))"
'

# 5. Your workflows, settings, model paths, small models and outputs
tar -C $TMP/apps/ComfyUI -cf - . | pct exec $ID -- tar -xf - -C /opt/ComfyUI
echo "== extra_model_paths.yaml (check the paths point to /mnt/aimodels)"
pct exec $ID -- cat /opt/ComfyUI/extra_model_paths.yaml 2>/dev/null || echo "(none)"

# 6. Service
MGR=$(pct exec $ID -- sh -c '[ -f /opt/ComfyUI/manager_requirements.txt ] && echo --enable-manager || true')
pct exec $ID -- bash -c "cat > /etc/systemd/system/comfyui.service <<EOF
[Unit]
Description=ComfyUI
After=network-online.target
Wants=network-online.target
[Service]
WorkingDirectory=/opt/ComfyUI
ExecStart=/opt/ComfyUI/venv/bin/python main.py --listen 0.0.0.0 --port 8188 $MGR
Restart=on-failure
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload && systemctl enable --now comfyui"
sleep 20
curl -s -o /dev/null -m 10 -w "ComfyUI HTTP %{http_code} at http://$IP:8188\n" http://$IP:8188/
rm -rf $TMP
