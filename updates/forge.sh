#!/bin/bash
# /usr/bin/update for Forge Neo (CT 173): newest code; Forge installs any new requirements itself on the next start.
# Your settings in webui-user.sh are kept (--autostash). Models and outputs are on the mounted disks.
set -e
cd /opt/forge

# update --check: fetch only, compare, change nothing
if [ "${1:-}" = "--check" ]; then
  git fetch -q
  # There are no versions, so the day of the last commit says how old it is: 2026-12-28 (0f955ad)
  echo "installed=$(git log -1 --format='%cs (%h)')"
  echo "latest=$(git log -1 --format='%cs (%h)' @{u})"
  count=$(git rev-list --count HEAD..@{u})
  case $count in 0) ;; 1) echo "note=1 new commit" ;; *) echo "note=$count new commits" ;; esac
  exit 0
fi

echo "Forge before: $(git log -1 --format='%h %cs')"
git pull --autostash
echo "Forge now:    $(git log -1 --format='%h %cs')"

systemctl restart forge
echo "✓ Forge restarting - the first start after an update can take a few minutes"
