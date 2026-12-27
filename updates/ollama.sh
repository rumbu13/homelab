#!/bin/bash
# /usr/bin/update for Ollama (CT 170): its official install script. Models and settings are kept
# (models live in /mnt/aimodels/ollama, settings in the systemd override, neither is touched).
#   update --check   only compares versions, prints installed= / latest=
set -e

if [ "${1:-}" = "--check" ]; then
  latest=$(curl -fsSL https://api.github.com/repos/ollama/ollama/releases/latest | grep '"tag_name"' | cut -d'"' -f4)
  echo "installed=$(ollama -v 2>/dev/null | awk '{print $NF}')"
  echo "latest=${latest#v}"
  exit 0
fi

echo "Ollama installed now: $(ollama -v 2>/dev/null | awk '{print $NF}')"
curl -fsSL https://ollama.com/install.sh | sh
systemctl restart ollama
echo "✓ Ollama is now $(ollama -v 2>/dev/null | awk '{print $NF}')"
