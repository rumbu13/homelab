#!/bin/bash
# nvidia-update.sh host | cts   - same driver version on host (DKMS, open modules) and GPU containers 170/172.
set -u
V=620.85.02; RUN=/root/nvidia/NVIDIA-Linux-x86_64-$V.run; GPU_CTS="170 172 140 173 174 176"   # every container with the NVIDIA user-space driver
ok() { echo "      ✓ $1"; }
case "${1:-}" in
host)
  echo "[1/4] Download $V (keeps the old installer for rollback)"
  mkdir -p /root/nvidia; [ -f $RUN ] || curl -fL --progress-bar -o $RUN https://us.download.nvidia.com/XFree86/Linux-x86_64/$V/NVIDIA-Linux-x86_64-$V.run
  chmod +x $RUN; ok "$(ls -lh $RUN | awk '{print $5}') downloaded"
  echo "[2/4] Stopping GPU containers and anything holding the GPU"
  for id in $GPU_CTS; do pct shutdown $id --timeout 60 >/dev/null 2>&1 || pct stop $id; done
  fuser -v /dev/nvidia* 2>&1 | grep -v "^$" | sed 's/^/      still open: /'
  systemctl stop nvidia-persistenced 2>/dev/null; ok "stopped $GPU_CTS"
  echo "[3/4] Installing $V on the host (DKMS, open kernel modules, ~3-5 min - output below)"
  $RUN --silent --dkms --kernel-module-type=open || { echo "      ✗ installer failed - see /var/log/nvidia-installer.log"; exit 1; }
  for k in $(ls /lib/modules); do dpkg -l "proxmox-headers-$k" 2>/dev/null | grep -q ^ii && dkms autoinstall -k $k >/dev/null 2>&1; done
  dkms status | grep nvidia | sed 's/^/      /'
  echo "[4/4] Reboot needed (new driver + kernel -32):   reboot"
  echo "      After the reboot run:   bash $0 cts" ;;
cts)
  echo "[1/3] Host"; nvidia-smi --query-gpu=name,driver_version --format=csv,noheader | sed 's/^/      /'
  for id in $GPU_CTS; do
    echo "[2/3] CT $id: user-space $V (no kernel module, ~1-2 min)"
    pct start $id 2>/dev/null; sleep 5
    pct push $id $RUN /tmp/nv.run && pct exec $id -- sh -c "sh /tmp/nv.run --silent --no-kernel-module && rm /tmp/nv.run" && ok "installed"
    pct reboot $id; sleep 8
    echo "      in CT $id: $(pct exec $id -- nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>&1 | head -1)"
  done
  echo "[3/3] Done if all three show $V. Test: one ComfyUI image + one Ollama prompt." ;;
*) echo "usage: $0 host   (then reboot)   then: $0 cts" ;;
esac
