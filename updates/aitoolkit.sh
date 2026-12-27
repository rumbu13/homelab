#!/bin/bash
# /usr/bin/update for AI Toolkit (CT 176): newest code + Python requirements.
# PyTorch is not upgraded. The web UI rebuilds itself on start (npm run build_and_start).
set -e
cd /opt/ai-toolkit

# update --check: fetch only, compare, change nothing
if [ "${1:-}" = "--check" ]; then
  git fetch -q
  echo "installed=$(git rev-parse --short HEAD)"
  echo "latest=$(git rev-parse --short @{u})"
  echo "note=$(git rev-list --count HEAD..@{u}) new commits"
  exit 0
fi

echo "AI Toolkit before: $(git log -1 --format='%h %cs')"
git pull --autostash
venv/bin/pip install -q -r requirements.txt
echo "AI Toolkit now:    $(git log -1 --format='%h %cs')"

systemctl restart ai-toolkit
echo "✓ AI Toolkit restarting - the UI rebuild takes 3-5 minutes"
