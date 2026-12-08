#!/bin/bash
# download-wan22.sh - LightX2V distilled Wan 2.2 I2V A14B 4-step models (FP8, ComfyUI format)
# into the AI models folder on the SA500. Run as root on pve01:  sudo bash /tmp/download-wan22.sh
set -eu
REPO=lightx2v/Wan2.2-Distill-Models
DEST=/mnt/pve/nvm2tb/aimodels/stable/diffusion_models
mkdir -p "$DEST"
echo "free space on the SA500: $(df -h --output=avail "$DEST" | tail -1)"

# Pick the files from the repository's current list instead of guessing names:
# I2V, high/low noise, FP8, ComfyUI layout; the 720p April-2026 release if present.
FILES=$(curl -fsSL "https://huggingface.co/api/models/$REPO" | python3 -c '
import json, sys
names = [s["rfilename"] for s in json.load(sys.stdin)["siblings"]]
def pick(noise):
    c = [n for n in names if n.endswith(".safetensors") and "i2v" in n.lower() and noise in n.lower()
         and "fp8" in n.lower() and "comfyui" in n.lower()]
    c.sort(key=lambda n: ("720p" in n.lower(), n))
    return c[-1] if c else ""
print(pick("high_noise")); print(pick("low_noise"))')
HIGH=$(echo "$FILES" | sed -n 1p); LOW=$(echo "$FILES" | sed -n 2p)
[ -n "$HIGH" ] && [ -n "$LOW" ] || { echo "Could not find the FP8 ComfyUI I2V files in $REPO - stopping"; exit 1; }
echo "high: $HIGH"; echo "low:  $LOW"

for f in "$HIGH" "$LOW"; do
  out="$DEST/$(basename "$f")"
  echo "== downloading $(basename "$f") (about 15 GB, resumable)"
  curl -fL -C - -o "$out" "https://huggingface.co/$REPO/resolve/main/$f"
done

# Stable names for the workflow, independent of the upstream version in the file name
ln -sfn "$(basename "$HIGH")" "$DEST/wan22_i2v_high_4step_fp8.safetensors"
ln -sfn "$(basename "$LOW")"  "$DEST/wan22_i2v_low_4step_fp8.safetensors"
ls -lh "$DEST" | grep -E "wan22_i2v|lightx2v"
echo "Done. In ComfyUI, press R (refresh) so the new models appear."
