#!/bin/bash
# /usr/bin/update for qBittorrent (CT 108): latest static qbittorrent-nox build + latest VueTorrent web UI.
set -e

installed=$(/usr/local/bin/qbittorrent-nox --version | awk '{print $2}')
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
