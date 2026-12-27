#!/bin/bash
# /usr/bin/update for Ollama (CT 170): its official install script. Models and settings are kept
# (models live in /mnt/aimodels/ollama, settings in the systemd override, neither is touched).
set -e
echo "Ollama installed now: $(ollama -v 2>/dev/null | awk '{print $NF}')"
curl -fsSL https://ollama.com/install.sh | sh
systemctl restart ollama
echo "✓ Ollama is now $(ollama -v 2>/dev/null | awk '{print $NF}')"
