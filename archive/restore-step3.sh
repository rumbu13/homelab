#!/bin/bash
# restore-step3.sh - restores Lidarr, Flaresolverr, rclone, Emby (file archives) and MeTube (vzdump)
# into VLAN 10 on pve01. Run as root:  sudo bash /tmp/restore-step3.sh
set -u
D=/hdd16tb/rescue/rebuild-2026-12-01
T=/tmp/oldcfg

# Old configs (from the pre-rebuild backup)
mkdir -p $T
[ -d $T/etc/pve ] || tar xzf $D/host-config.tgz -C $T etc/pve 2>/dev/null

# Owner-ID converter: archives made from the host side carry shifted IDs (100000+X) -> X
cat > /tmp/unshift.py <<'E'
import sys, tarfile
src, dst = sys.argv[1:3]
with tarfile.open(src, 'r:gz') as i, tarfile.open(dst, 'w:gz') as o:
    for m in i:
        for a in ('uid', 'gid'):
            v = getattr(m, a)
            if 100000 <= v < 165536: setattr(m, a, v - 100000)
        m.uname = m.gname = ''
        o.addfile(m, i.extractfile(m) if m.isreg() else None)
E

# Old config -> new: VLAN 10, read-only /srv/shared, drop mounts/devices missing on this host
transform() {
  sed -E -e '/^(unused[0-9]+|lock|parent):/d' \
         -e 's/bridge=vnet0/bridge=vmbr0,tag=10/; s/gw=10\.10\.10\.1/gw=192.168.10.1/; s/ip=10\.10\.10\./ip=192.168.10./' \
         -e 's#^mp9: /shared,mp=/mnt/shared#mp9: /srv/shared,mp=/mnt/shared,ro=1#' "$1" |
  while IFS= read -r l; do
    case "$l" in
      mp[0-9]*:\ /*|dev[0-9]*:\ /*)
        p=${l#*: }; p=${p%%,*}
        [ -e "$p" ] || { echo "   dropped (missing on new host): $l" >&2; continue; } ;;
    esac
    echo "$l"
  done
  grep -q '^nameserver:' "$1" || printf 'nameserver: 192.168.10.1\nsearchdomain: rumbu.ro\n'
}

# File-archive restores
for x in 123:lidarr 128:flaresolverr 107:rclone 110:emby; do
  id=${x%%:*}; name=${x##*:}
  old=$(ls $T/etc/pve/nodes/*/lxc/$id.conf 2>/dev/null | head -1)
  [ -f "$old" ] || { echo "== $id $name: OLD CONFIG MISSING, skipped"; continue; }
  pct status $id >/dev/null 2>&1 && { echo "== $id $name: already exists, skipped"; continue; }
  size=$(grep -oP '^rootfs:.*size=\K[0-9]+' "$old")
  echo "== $id $name (${size}G)"
  python3 /tmp/unshift.py $D/$id-$name-files.tgz /tmp/$id-native.tar.gz
  pct create $id /tmp/$id-native.tar.gz --hostname $name --ostype debian --unprivileged 1 --rootfs local-zfs:$size >/dev/null
  newroot=$(grep '^rootfs:' /etc/pve/lxc/$id.conf)
  transform "$old" > /tmp/$id.conf
  sed -i "s#^rootfs:.*#$newroot#" /tmp/$id.conf
  cp /tmp/$id.conf /etc/pve/lxc/$id.conf
  rm -f /tmp/$id-native.tar.gz
done

# MeTube from its vzdump
if ! pct status 127 >/dev/null 2>&1; then
  echo "== 127 metube (vzdump)"
  pct restore 127 $(ls $D/vzdump-lxc-127-*.tar.zst | head -1) --storage local-zfs >/dev/null
  transform /etc/pve/lxc/127.conf > /tmp/127.conf && cp /tmp/127.conf /etc/pve/lxc/127.conf
fi

# Start; Lidarr's damaged log database is recreated on start
for id in 123 128 107 110 127; do pct start $id 2>/dev/null && echo "started $id"; done
pct exec 123 -- sh -c 'systemctl stop lidarr; rm -f /var/lib/lidarr/logs.db*; systemctl start lidarr'

sleep 30
echo "== Health"
for p in 123:8686:lidarr 128:8191:flaresolverr 127:8081:metube 110:8096:emby; do
  IFS=: read id port app <<< "$p"
  curl -s -o /dev/null -m 10 -w "$app HTTP %{http_code}\n" -H "Host: $app.pan" http://192.168.10.$id:$port/
done
