#!/bin/bash
# /usr/bin/update for Forge Neo (CT 173): newest code; Forge installs any new requirements itself on the next start.
# Your settings in webui-user.sh are kept (--autostash). Models and outputs are on the mounted disks.
set -e
cd /opt/forge

# update --check: fetch only, compare, change nothing
if [ "${1:-}" = "--check" ]; then
  git fetch -q
  echo "installed=$(git rev-parse --short HEAD)"
  echo "latest=$(git rev-parse --short @{u})"
  echo "note=$(git rev-list --count HEAD..@{u}) new commits"
  exit 0
fi

echo "Forge before: $(git log -1 --format='%h %cs')"
git pull --autostash
echo "Forge now:    $(git log -1 --format='%h %cs')"

systemctl restart forge
echo "✓ Forge restarting - the first start after an update can take a few minutes"
