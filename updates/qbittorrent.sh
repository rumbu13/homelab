#!/bin/bash
# /usr/bin/update for qBittorrent (CT 108): latest static qbittorrent-nox build + latest VueTorrent web UI.
set -e

#   update --check   only compares versions, prints installed= / latest=
installed=$(/usr/local/bin/qbittorrent-nox --version | awk '{print $2}' | tr -d v)

if [ "${1:-}" = "--check" ]; then
  # release names look like "release-5.1.2_v2.0.11": the qBittorrent version is between "release-" and "_"
  tag=$(curl -fsSL https://api.github.com/repos/userdocs/qbittorrent-nox-static/releases/latest | grep -o '"tag_name": *"[^"]*"' | cut -d'"' -f4)
  latest=${tag#release-}
  latest=${latest%%_*}
  echo "installed=$installed"
  echo "latest=$latest"
  exit 0
fi

url=$(curl -fsSL https://api.github.com/repos/userdocs/qbittorrent-nox-static/releases/latest | grep -o 'https://[^"]*/x86_64-qbittorrent-nox' | head -1)
if [ -z "$url" ]; then
  echo "✗ Could not find the latest qBittorrent build on GitHub - nothing changed"
  exit 1
fi

echo "Downloading qBittorrent (installed now: $installed) ..."
curl -fsSL -o /tmp/qbittorrent-nox "$url"
chmod 755 /tmp/qbittorrent-nox

echo "Downloading VueTorrent ..."
curl -fsSL -o /tmp/vt.zip https://github.com/VueTorrent/VueTorrent/releases/latest/download/vuetorrent.zip
rm -rf /tmp/vuetorrent && unzip -q /tmp/vt.zip -d /tmp

systemctl stop qbittorrent-nox
mv /tmp/qbittorrent-nox /usr/local/bin/qbittorrent-nox
rm -rf /opt/VueTorrent && mv /tmp/vuetorrent /opt/VueTorrent
rm -f /tmp/vt.zip
systemctl start qbittorrent-nox
echo "✓ qBittorrent is now $(/usr/local/bin/qbittorrent-nox --version | awk '{print $2}')"
