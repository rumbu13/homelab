#!/bin/bash
# /usr/bin/update for Emby (CT 110): install the latest stable release from GitHub.
#   update --check   only compares versions, prints installed= / latest=
# GitHub sometimes answers in one long line, so only the part with tag_name is taken.
# Betas are marked as pre-releases on GitHub, so "latest" is always a stable version.
set -e

latest=$(curl -s https://api.github.com/repos/MediaBrowser/Emby.Releases/releases/latest | grep -o '"tag_name": *"[^"]*"' | cut -d'"' -f4)
installed=$(dpkg-query -W -f='${Version}' emby-server)

if [ -z "$latest" ]; then
  echo "✗ Could not read the latest version from GitHub - nothing changed"
  exit 1
fi
if [ "${1:-}" = "--check" ]; then
  echo "installed=$installed"
  echo "latest=$latest"
  exit 0
fi
if [ "$latest" = "$installed" ]; then
  echo "✓ Emby $installed is already the latest"
  exit 0
fi

echo "Updating Emby $installed -> $latest"
wget -q -O /tmp/emby.deb "https://github.com/MediaBrowser/Emby.Releases/releases/download/$latest/emby-server-deb_${latest}_amd64.deb"
systemctl stop emby-server
dpkg -i /tmp/emby.deb
rm -f /tmp/emby.deb
systemctl start emby-server
echo "✓ Emby is now $(dpkg-query -W -f='${Version}' emby-server)"
