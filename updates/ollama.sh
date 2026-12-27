#!/bin/bash
# /usr/bin/update for Ollama (CT 170): its official install script. Models and settings are kept
# (models live in /mnt/aimodels/ollama, settings in the systemd override, neither is touched).
#   update --check   only compares versions, prints installed= / latest=
set -e

# The installed version. Right after a restart the server isn't answering yet and "ollama -v" only prints a
# warning with the client version, so take the last version number from whatever it prints.
installed_version() { ollama -v 2>&1 | grep -o '[0-9][0-9.]*[0-9]' | tail -1; }

if [ "${1:-}" = "--check" ]; then
  latest=$(curl -fsSL https://api.github.com/repos/ollama/ollama/releases/latest | grep '"tag_name"' | cut -d'"' -f4)
  echo "installed=$(installed_version)"
  echo "latest=${latest#v}"
  exit 0
fi

echo "Ollama installed now: $(installed_version)"
curl -fsSL https://ollama.com/install.sh | sh
systemctl restart ollama
echo "✓ Ollama is now $(installed_version)"
