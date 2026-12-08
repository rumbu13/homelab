#!/bin/bash
# setup-filebrowser.sh - FileBrowser Quantum web UI inside CT 190 'files', next to Samba.
# Same folders as the Samba shares, served at http://192.168.10.190:8080 (LAN only).
# Run as root on pve01:  sudo bash /tmp/setup-filebrowser.sh
set -eu
ID=190
pct status $ID | grep -q running || { echo "CT $ID is not running - stopping here"; exit 1; }

# Indexing and thumbnails need more than Samba's 1 GB
pct set $ID --memory 3072 --cores 4

pct exec $ID -- bash -c '
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get -y -qq install curl ffmpeg ca-certificates

# Latest release binary for linux amd64
URL=$(curl -fsSL https://api.github.com/repos/gtsteffaniak/filebrowser/releases/latest \
      | grep -oE "https://[^\"]+linux-amd64[^\"]*" | grep -v -E "\.(sha|md5|sig)" | head -1)
[ -n "$URL" ] || { echo "could not find the linux-amd64 release asset"; exit 1; }
echo "downloading $URL"
curl -fsSL -o /usr/local/bin/filebrowser "$URL"
chmod 755 /usr/local/bin/filebrowser

mkdir -p /etc/filebrowser /var/lib/filebrowser
PW=$(head -c 300 /dev/urandom | tr -dc A-Za-z0-9 | head -c 20)
cat > /etc/filebrowser/config.yaml <<EOF
http:
  port: 8080
  listen: 0.0.0.0
server:
  cacheDir: /var/lib/filebrowser/cache
  sources:
    - path: /srv/hdd16tb/public/media
      name: media
    - path: /srv/hdd16tb/public
      name: public
    - path: /srv/hdd16tb/private/media/stable
      name: ai
auth:
  adminUsername: rumbu
  adminPassword: $PW
  methods:
    password:
      enabled: true
      minLength: 10
frontend:
  name: files
EOF
chmod 600 /etc/filebrowser/config.yaml

cat > /etc/systemd/system/filebrowser.service <<EOF
[Unit]
Description=FileBrowser Quantum
After=network-online.target
[Service]
WorkingDirectory=/var/lib/filebrowser
ExecStart=/usr/local/bin/filebrowser -c /etc/filebrowser/config.yaml
Restart=on-failure
Nice=10
IOSchedulingClass=idle
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload && systemctl enable --now filebrowser

for i in $(seq 1 30); do curl -s -o /dev/null -m 3 http://127.0.0.1:8080/ && ok=1 && break; sleep 2; done
[ -n "${ok:-}" ] || { echo "FileBrowser did not start:"; journalctl -u filebrowser -n 15 --no-pager; exit 1; }
# Remove the bootstrap password so a restart never resets it
sed -i "/adminPassword:/d" /etc/filebrowser/config.yaml
systemctl restart filebrowser
sleep 3
systemctl is-active filebrowser
echo
echo "== Open http://192.168.10.190:8080   user: rumbu   password: $PW"
echo "== Change it on first login (Settings > Profile)."
'
