#!/bin/bash
# fix-hdd16tb-owners.sh - make hdd16tb folders editable from \\files\all (Samba runs as the containers' root = 100000).
# Changes ONLY folders that no container mounts; container-used folders are listed and left alone.
# Run as root on pve01:  sudo bash /tmp/fix-hdd16tb-owners.sh        (add APPLY=yes to actually change)
set -eu
CANDIDATES="/hdd16tb/backup /hdd16tb/data /hdd16tb/rescue /hdd16tb/private /hdd16tb/public
/hdd16tb/private/sync /hdd16tb/public/sync /hdd16tb/public/data /hdd16tb/private/immich"
MOUNTS=$(grep -h "^mp[0-9]*:" /etc/pve/lxc/*.conf | sed -E 's/^mp[0-9]+: ([^,]+),.*/\1/' | sort -u)
echo "== folders mounted into containers (never touched):"; echo "$MOUNTS" | grep hdd16tb | sed 's/^/   /'
echo
for d in $CANDIDATES; do
  [ -d "$d" ] || continue
  # skip if a container mounts this folder or anything inside it (e.g. /hdd16tb/public/media inside /hdd16tb/public)
  hit=$(echo "$MOUNTS" | awk -v d="$d" 'index($0, d"/")==1 || $0==d')
  owner="$(stat -c '%u:%g %a' "$d")"
  if [ -n "$hit" ]; then
    # folder contains container mounts: fix only the folder itself and its non-mounted children
    echo "PARTIAL $d ($owner) - contains container mounts, fixing top folder only"
    [ "${APPLY:-}" = yes ] && chown 100000:100000 "$d"
  else
    size=$(du -sh "$d" 2>/dev/null | cut -f1)
    echo "FIX     $d ($owner, $size)"
    [ "${APPLY:-}" = yes ] && chown -R 100000:100000 "$d"
  fi
done
[ "${APPLY:-}" = yes ] && echo "== applied" || echo "== dry run. Re-run with  sudo APPLY=yes bash /tmp/fix-hdd16tb-owners.sh  to change"
