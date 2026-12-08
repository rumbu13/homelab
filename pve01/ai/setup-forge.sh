#!/bin/bash
# setup-forge.sh - Stable Diffusion WebUI Forge - Neo in CT 173 "forge" on pve01 (192.168.10.173:7860), RTX 5070 Ti.
#   Models:  the shared AI models disk (same one as \\files\models and ComfyUI), mounted at /mnt/aimodels
#            Forge reads it with --forge-ref-comfy-home (ComfyUI folder layout: checkpoints, loras, vae, ...)
#   Outputs: /tank/private/stable/forge  (visible in \\files\ai\forge)
#   Runs as a systemd service "forge" inside the CT. Internal only: forge.rumbu.ro through NPM with the Local LAN list.
#
# Run on pve01 (first start installs PyTorch etc. - 10-20 min):
#   sudo systemd-run --unit=forge-setup bash /tmp/setup-forge.sh ; sudo journalctl -u forge-setup -f
set -u
ID=173; IP=192.168.10.173; PORT=7860
NV=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1)
RUN=/root/nvidia/NVIDIA-Linux-x86_64-$NV.run
OUT=/tank/private/stable/forge
T=8
step() { echo; echo "[$1/$T] $2"; }; ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1 - stopping"; exit 1; }

step 1 "Checking"
[ "$(hostname)" = pve01 ] || die "run on pve01"
pct status $ID >/dev/null 2>&1 && die "CT $ID already exists - tell Claude which ID to use instead"
[ -n "$NV" ] || die "nvidia-smi does not work on the host"
GPULINES=$(grep -E 'nvidia|^dev[0-9]+:|^lxc\.cgroup2\.devices\.allow' /etc/pve/lxc/172.conf)
[ -n "$GPULINES" ] || die "no GPU lines in CT 172 config to copy"
AI=$(grep -h "mp=/srv/aimodels" /etc/pve/lxc/190.conf | sed -E 's/^mp[0-9]+: ([^,]+),.*/\1/')
[ -d "$AI" ] || die "AI models disk not found (CT 190 has no /srv/aimodels mount)"
ok "driver $NV; models disk $AI"
echo "      top of the models disk: $(ls "$AI" | head -20 | xargs)"

step 2 "Output folder $OUT"
mkdir -p $OUT && chown 100000:100000 $OUT && ok "ready (\\\\files\\ai\\forge)"

step 3 "Creating CT $ID 'forge' (Debian 13, 8 cores, 24 GB RAM, 48 GB NVMe, VLAN 10, $IP) - ~30 s"
TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)
pct create $ID local:vztmpl/$TPL --hostname forge --ostype debian --unprivileged 1 \
  --features nesting=1 --cores 8 --memory 24576 --swap 4096 --rootfs local-zfs:48 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 --tags ai \
  --mp0 "$AI,mp=/mnt/aimodels" --mp1 "$OUT,mp=/mnt/outputs" >/dev/null || die "pct create failed"
echo "$GPULINES" >> /etc/pve/lxc/$ID.conf
pct start $ID
echo -n "      waiting for the network"; for i in $(seq 1 30); do pct exec $ID -- ping -c1 -W1 deb.debian.org >/dev/null 2>&1 && break; echo -n "."; sleep 2; done; echo
ok "CT $ID running"

step 4 "NVIDIA user-space driver $NV in the CT (no kernel module) - ~2 min"
mkdir -p /root/nvidia
[ -f $RUN ] || curl -fsSL -o $RUN https://us.download.nvidia.com/XFree86/Linux-x86_64/$NV/NVIDIA-Linux-x86_64-$NV.run || die "driver download failed"
pct push $ID $RUN /tmp/nv.run
pct exec $ID -- sh -c "sh /tmp/nv.run --silent --no-kernel-module >/tmp/nv-install.log 2>&1; rm -f /tmp/nv.run"
GV=$(pct exec $ID -- nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null)
[ -n "$GV" ] && ok "GPU visible: $GV" || die "nvidia-smi fails in the CT"

step 5 "System packages + uv - apt, ~2 min"
pct exec $ID -- bash -c 'export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq && apt-get -y -qq full-upgrade >/dev/null
  apt-get -y -qq install git ffmpeg curl build-essential libtcmalloc-minimal4 libgl1 libglib2.0-0 >/dev/null
  curl -fsSL https://github.com/astral-sh/uv/releases/latest/download/uv-x86_64-unknown-linux-gnu.tar.gz | tar xz --strip-components=1 -C /usr/local/bin
  echo "      ✓ git $(git --version | cut -d" " -f3), uv $(uv --version | cut -d" " -f2)"' || die "packages failed"

step 6 "Forge Neo (git clone, Python 3.13 venv, model + output paths)"
cat > /tmp/forge-files.sh <<'EOF'
set -e
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin   # pct exec leaves out /usr/local
cd /opt
[ -d forge ] || git clone -q https://github.com/Haoming02/sd-webui-forge-classic forge --branch neo
cd forge
[ -d venv ] || uv venv venv --python 3.13 --seed -q
# models: Forge expects a ComfyUI home that contains models/; point it at the shared disk
if [ -d /mnt/aimodels/models/checkpoints ] || [ -d /mnt/aimodels/models/diffusion_models ]; then REF=/mnt/aimodels
else mkdir -p /opt/comfy-ref; ln -sfn /mnt/aimodels /opt/comfy-ref/models; REF=/opt/comfy-ref; fi
# outputs to the shared ai folder
[ -L outputs ] || { rm -rf outputs; ln -s /mnt/outputs outputs; }
sed -i "s|^#\?export COMMANDLINE_ARGS=.*|export COMMANDLINE_ARGS=\"--listen --port 7860 --uv --forge-ref-comfy-home $REF\"|" webui-user.sh
grep -q '^export COMMANDLINE_ARGS' webui-user.sh || echo "export COMMANDLINE_ARGS=\"--listen --port 7860 --uv --forge-ref-comfy-home $REF\"" >> webui-user.sh
echo "      ✓ /opt/forge (neo), models from $REF/models, outputs -> /mnt/outputs"
echo "      $(grep '^export COMMANDLINE_ARGS' webui-user.sh)"
cat > /etc/systemd/system/forge.service <<'UNIT'
[Unit]
Description=Stable Diffusion WebUI Forge - Neo
After=network-online.target
[Service]
WorkingDirectory=/opt/forge
Environment=LD_PRELOAD=libtcmalloc_minimal.so.4
ExecStart=/opt/forge/webui.sh -f
Restart=on-failure
RestartSec=20
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload && systemctl enable --now forge >/dev/null 2>&1
echo "      ✓ service forge started (first start installs PyTorch + requirements)"
EOF
pct push $ID /tmp/forge-files.sh /tmp/forge-files.sh
pct exec $ID -- bash /tmp/forge-files.sh || die "Forge setup failed"
pct exec $ID -- rm -f /tmp/forge-files.sh

step 7 "First start: installing PyTorch (cu130) and requirements - 10-20 min, progress every minute"
for i in $(seq 1 40); do
  pct exec $ID -- curl -fs -m 3 -o /dev/null http://127.0.0.1:$PORT/ 2>/dev/null && R=1 && break
  echo "      $(date +%H:%M)  $(pct exec $ID -- journalctl -u forge -n 1 --no-pager -o cat 2>/dev/null | cut -c1-110)"
  sleep 60
done
[ -n "${R:-}" ] && ok "Forge answers on :$PORT" || echo "      ! not up after 40 min - check: pct exec $ID -- journalctl -u forge -n 50"

step 8 "Summary"
echo "      Forge Neo : http://$IP:$PORT   (https://forge.rumbu.ro inside the house)"
echo "      Models    : shared AI disk ($AI) - same files ComfyUI uses"
echo "      Outputs   : $OUT   (\\\\files\\ai\\forge)"
echo "      Logs      : pct exec $ID -- journalctl -u forge -f"
echo "      Update    : pct exec $ID -- bash -c 'cd /opt/forge && git pull && systemctl restart forge'"
