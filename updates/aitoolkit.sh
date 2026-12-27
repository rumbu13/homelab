#!/bin/bash
# /usr/bin/update for AI Toolkit (CT 176): newest code + Python requirements.
# PyTorch is not upgraded. The web UI rebuilds itself on start (npm run build_and_start).
set -e
cd /opt/ai-toolkit

echo "AI Toolkit before: $(git log -1 --format='%h %cs')"
git pull --autostash
venv/bin/pip install -q -r requirements.txt
echo "AI Toolkit now:    $(git log -1 --format='%h %cs')"

systemctl restart ai-toolkit
echo "✓ AI Toolkit restarting - the UI rebuild takes 3-5 minutes"
