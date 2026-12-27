#!/bin/bash
# /usr/bin/update for ComfyUI (CT 172): newest ComfyUI + newest versions of the installed custom nodes.
# PyTorch is not upgraded (pip install without --upgrade keeps it), so it stays matched to the GPU driver.
# Models and outputs live on the mounted disks and are not touched.
set -e
cd /opt/ComfyUI

# update --check: fetch only, compare, change nothing
if [ "${1:-}" = "--check" ]; then
  git fetch -q
  echo "installed=$(git rev-parse --short HEAD)"
  echo "latest=$(git rev-parse --short @{u})"
  echo "note=$(git rev-list --count HEAD..@{u}) new commits"
  exit 0
fi

echo "ComfyUI before: $(git log -1 --format='%h %cs')"
git pull --autostash
./venv/bin/pip install -q -r requirements.txt
[ -f manager_requirements.txt ] && ./venv/bin/pip install -q -r manager_requirements.txt
echo "ComfyUI now:    $(git log -1 --format='%h %cs')"

echo "Custom nodes:"
for node in custom_nodes/*/; do
  [ -d "$node/.git" ] || continue
  if git -C "$node" pull -q --autostash; then
    echo "  ✓ $(basename "$node")"
  else
    echo "  ✗ $(basename "$node") (left as it was)"
  fi
  [ -f "$node/requirements.txt" ] && ./venv/bin/pip install -q -r "$node/requirements.txt"
done

systemctl restart comfyui
echo "✓ ComfyUI restarted - open a workflow to check the nodes still load"
