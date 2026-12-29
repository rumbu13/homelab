#!/bin/bash
# /usr/bin/update for Ollama (CT 170): its official install script. Models and settings are kept
# (models live in /mnt/aimodels/ollama, settings in the systemd override, neither is touched).
#   update --check   only compares versions, prints installed= / latest=
set -e

# The installed version, from "ollama version is 0.40.26". Right after a restart the server isn't answering yet, and it
# is "client version is ..." instead. Nothing when it prints something else, such as an error.
installed_version() { ollama -v 2>&1 | sed -n 's/.*version is \([0-9][0-9.]*[0-9][^ ]*\).*/\1/p' | tail -1; }

if [ "${1:-}" = "--check" ]; then
  latest=$(curl -fsSL https://api.github.com/repos/ollama/ollama/releases/latest | grep -o '"tag_name": *"[^"]*"' | cut -d'"' -f4)
  installed=$(installed_version)
  [ -n "$installed" ] && [ -n "$latest" ] || exit 1
  echo "installed=$installed"
  echo "latest=${latest#v}"
  exit 0
fi

echo "Ollama installed now: $(installed_version)"
curl -fsSL https://ollama.com/install.sh | sh
systemctl restart ollama
echo "✓ Ollama is now $(installed_version)"
