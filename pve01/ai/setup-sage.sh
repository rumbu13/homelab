#!/bin/bash
# setup-sage.sh - build SageAttention 2.2 for the RTX 5070 Ti (sm_120) inside CT 172 (ComfyUI),
# against its PyTorch cu130. Run as root on pve01:  sudo bash /tmp/setup-sage.sh
set -eu
ID=172

# 0. Safety net: ZFS snapshot of the container's own disk (pct snapshot refuses because of the bind mounts)
VOL=$(pct config $ID | awk -F'[ ,]' '/^rootfs:/{print $2}')
DS=$(zfs list -H -o name "$(pvesm path $VOL)")
if zfs list -t snapshot "$DS@pre-sageattention" >/dev/null 2>&1; then
  echo "snapshot $DS@pre-sageattention already exists - keeping it"
else
  zfs snapshot "$DS@pre-sageattention" && echo "snapshot created: $DS@pre-sageattention"
fi
echo "to undo: pct stop $ID && zfs rollback $DS@pre-sageattention && pct start $ID"

pct exec $ID -- bash -c '
set -e
export DEBIAN_FRONTEND=noninteractive
VENV=/opt/ComfyUI/venv

# 1. CUDA 13.x toolkit (compiler only needed for this build; driver stays the host one).
#    Uses whichever 13.x the NVIDIA repo offers (debian13 repo first, then debian12).
CUDA_HOME=$(ls -d /usr/local/cuda-13.* 2>/dev/null | sort -V | tail -1)
if [ -z "$CUDA_HOME" ]; then
  apt-get -y -qq install wget gnupg ca-certificates
  PKG=""
  for d in debian13 debian12; do
    rm -f /etc/apt/sources.list.d/cuda*.list /etc/apt/sources.list.d/cuda*.sources
    dpkg --purge cuda-keyring >/dev/null 2>&1 || true
    wget -q -O /tmp/cuda-keyring.deb https://developer.download.nvidia.com/compute/cuda/repos/$d/x86_64/cuda-keyring_1.1-1_all.deb || continue
    dpkg -i /tmp/cuda-keyring.deb >/dev/null && apt-get update -qq 2>/dev/null || true
    PKG=$(apt-cache pkgnames cuda-toolkit-13- | grep -E "^cuda-toolkit-13-[0-9]+$" | sort -V | tail -1)
    [ -n "$PKG" ] && { echo "NVIDIA repo: $d, toolkit package: $PKG"; break; }
  done
  [ -n "$PKG" ] || { echo "No CUDA 13 toolkit found in the NVIDIA repos"; exit 1; }
  apt-get -y -qq install "$PKG"
  CUDA_HOME=$(ls -d /usr/local/cuda-13.* | sort -V | tail -1)
fi
export CUDA_HOME PATH=$CUDA_HOME/bin:$PATH
echo "CUDA_HOME=$CUDA_HOME"; nvcc --version | tail -1

# 2. Build SageAttention 2.2 for sm_120 only (faster build, exact match for this GPU)
$VENV/bin/pip uninstall -y -q sageattention 2>/dev/null || true
$VENV/bin/pip install -q setuptools wheel ninja packaging
rm -rf /opt/SageAttention && git clone -q https://github.com/thu-ml/SageAttention.git /opt/SageAttention
cd /opt/SageAttention
# Recent PyTorch headers (2.12+) require C++20; SageAttention 2.2 still builds with C++17
sed -i "s/-std=c++17/-std=c++20/g; s/std=c++17/std=c++20/g" setup.py
echo "C++ standard in setup.py: $(grep -o "std=c++[0-9]*" setup.py | sort -u | tr "\n" " ")"
export TORCH_CUDA_ARCH_LIST="12.0" MAX_JOBS=6 EXT_PARALLEL=2 NVCC_APPEND_FLAGS="--threads 4"
echo "building... (10-30 minutes)"
$VENV/bin/pip install . --no-build-isolation 2>&1 | tail -15
cd /   # verify the installed package, not the source folder

# 3. Keep NumPy 2 and verify the kernels the workflow uses
$VENV/bin/pip install -q "numpy>=2"
$VENV/bin/python - <<EOF
import importlib.metadata as m, torch, sageattention as s
print("sageattention", m.version("sageattention"), "| torch", torch.__version__)
for f in ["sageattn", "sageattn_qk_int8_pv_fp16_triton", "sageattn_qk_int8_pv_fp16_cuda", "sageattn_qk_int8_pv_fp8_cuda"]:
    print(f"  {f}: {hasattr(s, f)}")
q = torch.randn(1, 8, 512, 64, dtype=torch.float16, device="cuda")
out = s.sageattn(q, q, q, tensor_layout="HND", is_causal=False)
print("GPU test:", tuple(out.shape), "OK")
EOF
'
pct exec $ID -- systemctl restart comfyui
echo "Done. ComfyUI restarted."
