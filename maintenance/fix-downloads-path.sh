#!/bin/bash
# fix-downloads-path.sh - give tank/downloads its own path (/mnt/downloads) in every container, outside /mnt/media.
#   Why: /mnt/media is the NVR (CIFS). Downloads were mounted INSIDE it (/mnt/media/downloads). When the host
#   remounts the NVR (after a UniFi OS update), the new CIFS mount propagates into running containers on top of
#   /mnt/media and hides the downloads mount - qBittorrent and Sonarr then see different folders.
#   After this: /mnt/downloads = tank/downloads everywhere; a NVR remount can no longer cover it.
#   No files are moved: they stay in /tank/downloads. qBittorrent's settings are switched while it is stopped;
#   existing torrents are re-pointed afterwards in its UI (Set location + Force recheck - see the summary).
# Run on pve01:  sudo bash fix-downloads-path.sh
set -u
OLD=/mnt/media/downloads; NEW=/mnt/downloads
step() { echo; echo "[$1/5] $2"; }; ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1 - stopping"; exit 1; }
[ "$(hostname)" = pve01 ] || die "run on pve01"

step 1 "Containers that mount tank/downloads at $OLD"
CTS=$(grep -l "^mp[0-9]*: /tank/downloads,mp=$OLD" /etc/pve/lxc/*.conf | xargs -n1 basename | cut -d. -f1 | xargs)
[ -n "$CTS" ] || die "no container mounts /tank/downloads at $OLD (already fixed?)"
for id in $CTS; do echo "      - CT $id $(pct config $id | awk '/^hostname/{print $2}')"; done
mkdir -p /root/lxc-before-downloads && cp /etc/pve/lxc/*.conf /root/lxc-before-downloads/ && ok "configs saved in /root/lxc-before-downloads"

step 2 "qBittorrent (CT 108): stop it, switch default/temp/category paths to $NEW"
if echo " $CTS " | grep -q " 108 "; then
  pct exec 108 -- bash -c '
    U=$(systemctl list-units --type=service --all --no-legend | grep -io "[a-z0-9@._-]*qbittorrent[a-z0-9@._-]*\.service" | head -1)
    [ -n "$U" ] && systemctl stop "$U" && echo "      ✓ stopped $U"
    for f in $(find / -xdev \( -name qBittorrent.conf -o -name categories.json \) -path "*qBittorrent*" 2>/dev/null); do
      cp "$f" "$f.before-downloads"; sed -i "s#/mnt/media/downloads#/mnt/downloads#g" "$f"; echo "      ✓ $f"; done'
else echo "      - CT 108 not in the list, skipped"; fi

step 3 "Moving the mount: $OLD -> $NEW (shutdown, change, start)"
for id in $CTS; do
  run=0; pct status $id | grep -q running && run=1
  [ $run = 1 ] && pct shutdown $id --timeout 60 >/dev/null 2>&1 || pct stop $id >/dev/null 2>&1
  sed -i "s#^\(mp[0-9]*: /tank/downloads\),mp=$OLD#\1,mp=$NEW#" /etc/pve/lxc/$id.conf
  [ $run = 1 ] && pct start $id
  echo "      ✓ CT $id: $(grep '/tank/downloads' /etc/pve/lxc/$id.conf | sed 's/^mp[0-9]*: //')"
done

step 4 "Checking what each container sees at $NEW"
sleep 15
for id in $CTS; do
  src=$(pct exec $id -- df --output=source $NEW 2>/dev/null | tail -1)
  n=$(pct exec $id -- sh -c "ls -A $NEW 2>/dev/null | wc -l")
  [ "$src" = tank/downloads ] && ok "CT $id: $NEW = tank/downloads ($n items)" || echo "      ✗ CT $id: $NEW is '$src'"
done
echo "      other settings still pointing at $OLD (fix by hand if listed):"
for id in $CTS; do [ $id = 108 ] && continue
  pct exec $id -- sh -c "grep -rls '/mnt/media/downloads' /opt /etc /var/lib 2>/dev/null | grep -v '\.db' | head -3" | sed "s#^#        CT $id: #"
done

step 5 "Summary"
cat <<EOF
      Files did not move: they are in /tank/downloads, now seen as $NEW in every container.
      In qBittorrent (https://qbit.rumbu.ro) - existing torrents still remember $OLD:
        1. select all torrents (Ctrl+A) > right-click > Set location > $NEW > OK
           (the old path no longer shows the files, so nothing is copied - only the path is updated)
        2. select all again > right-click > Force recheck   -> they go back to 100 % / Seeding
      Sonarr / Radarr / Lidarr: nothing to change - they take the path from qBittorrent and see $NEW too.
      Waiting imports: Sonarr/Radarr > Activity > Queue (they retry by themselves within minutes).
      Undo: copy /root/lxc-before-downloads/*.conf back to /etc/pve/lxc/ and the *.before-downloads files in CT 108.
EOF
