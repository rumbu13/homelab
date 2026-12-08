#!/bin/bash
# to-tank.sh - rename hdd16tb -> tank, create datasets, move data, re-point containers, Samba, FileBrowser, restic.
set -u
OLD=hdd16tb; NEW=tank; CTS="108 120 122 123 124 125 127 172 190"
step() { echo; echo "[$1/9] $2"; }; ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1 - stopping"; exit 1; }
cd /

step 1 "Checking"
[ "$(hostname)" = pve01 ] || die "run on pve01"
zpool list $OLD >/dev/null 2>&1 || die "pool $OLD not found (already renamed?)"
zpool status $OLD | grep -q mirror-0 || die "pool is not a mirror yet"
zpool status $OLD | grep -qE "resilver in progress|scrub in progress|in progress since" && die "resilver/scrub still running - wait"
pgrep -f "rsync.*/$OLD" >/dev/null && die "an rsync from /$OLD is still running (archive copy) - wait for it"
mkdir -p /root/lxc-before-tank && cp /etc/pve/lxc/*.conf /root/lxc-before-tank/
ok "mirror healthy, nothing copying; container configs saved in /root/lxc-before-tank"

step 2 "Stopping the containers that use the pool"
for id in $CTS; do
  if pct status $id 2>/dev/null | grep -q running; then
    echo -n "      CT $id ... "; pct shutdown $id --timeout 60 >/dev/null 2>&1 || pct stop $id; echo "stopped"; echo $id >> /root/tank-restart-cts
  fi
done
BUSY=$(fuser -m /$OLD 2>/dev/null | xargs)
[ -n "$BUSY" ] && { ps -o pid,user,cmd -p "${BUSY// /,}" | sed 's/^/      /'; die "these still use /$OLD (a shell or tmux window in it? cd ~ there)"; }
ok "nothing uses /$OLD any more"

step 3 "Renaming the pool $OLD -> $NEW (stable disk IDs, new features)"
systemctl is-enabled zfs-import@$OLD >/dev/null 2>&1 && { systemctl disable zfs-import@$OLD >/dev/null 2>&1; IMPSVC=1; }
zpool export $OLD || die "export failed"
zpool import -d /dev/disk/by-id $OLD $NEW || die "IMPORT FAILED - run: zpool import -d /dev/disk/by-id $OLD   and tell Claude"
[ -n "${IMPSVC:-}" ] && systemctl enable zfs-import@$NEW >/dev/null 2>&1
zfs set mountpoint=/$NEW $NEW; zpool set cachefile=/etc/zfs/zpool.cache $NEW
zpool upgrade $NEW >/dev/null 2>&1; zfs set compression=lz4 atime=off xattr=sa $NEW
rmdir /$OLD 2>/dev/null
zpool status $NEW | sed -n "/config:/,/errors:/p" | sed 's/^/      /'
ok "pool is now '$NEW' at /$NEW"

step 4 "Moving the old folders aside (instant)"
[ -d /$NEW/public ]  && mv /$NEW/public  /$NEW/_old-public
[ -d /$NEW/private ] && mv /$NEW/private /$NEW/_old-private
ok "/$NEW/_old-public, /$NEW/_old-private"

step 5 "Creating datasets"
for ds in photos family users private software downloads; do
  zfs list $NEW/$ds >/dev/null 2>&1 || zfs create $NEW/$ds
  chown --reference=/$NEW/_old-public /$NEW/$ds; chmod --reference=/$NEW/_old-public /$NEW/$ds
done
for ds in photos private downloads; do zfs set recordsize=1M $NEW/$ds; done
for u in rumbu nico rares; do mkdir -p /$NEW/users/$u; chown --reference=/$NEW/_old-public /$NEW/users/$u; done
zfs list -r -o name,used,mountpoint $NEW | sed 's/^/      /'

step 6 "Moving data into the datasets (local, a few minutes)"
mvp() { [ -e "$1" ] || return 0; echo "      → $1  ->  $2/"; mkdir -p "$2"
        rsync -a --remove-source-files --info=progress2 "$1" "$2/" && { [ -d "$1" ] && find "$1" -type d -empty -delete; }; }
mvp /$NEW/_old-private/media/stable  /$NEW/private
for f in /$NEW/_old-private/*.py /$NEW/_old-private/*.bat; do mvp "$f" /$NEW/private; done
for d in Docs Projects Sync; do mvp /$NEW/_old-public/data/$d /$NEW/users/rumbu; done
mvp /$NEW/_old-public/Razvan /$NEW/users/rumbu
ok "moved (photos come next with photo-plan)"

step 7 "Re-pointing container mounts"
for id in 108 120 122 123 124 125 127; do sed -i "s#/$OLD/public/media/downloads,#/$NEW/downloads,#" /etc/pve/lxc/$id.conf; done
sed -i "s#/$OLD/private/media/stable,#/$NEW/private/stable,#" /etc/pve/lxc/172.conf
sed -i "/^mp[0-9]*: \/$OLD,/d" /etc/pve/lxc/190.conf
free_mp() { for i in $(seq 0 255); do grep -q "^mp$i:" /etc/pve/lxc/190.conf || { echo $i; return; }; done; }
for p in "" photos family users private software downloads; do
  i=$(free_mp); pct set 190 --mp$i /$NEW${p:+/$p},mp=/srv/$NEW${p:+/$p}
done
grep -l "/$OLD" /etc/pve/lxc/*.conf && echo "      ! files above still mention /$OLD" || ok "no container mentions /$OLD any more"

step 8 "Re-pointing restic (nightly) and offsite"
sed -i "s#/$OLD/private /$OLD/public#/$NEW/photos /$NEW/family /$NEW/users /$NEW/software#" /usr/local/sbin/restic-nightly
sed -i "\#/$OLD#d" /etc/restic-excludes
[ -f /usr/local/sbin/restic-offsite ] && sed -i "s#/$OLD/public/data#/$NEW/photos /$NEW/family /$NEW/users#" /usr/local/sbin/restic-offsite
echo "      nightly now: $(grep -o 'restic backup [^-]*' /usr/local/sbin/restic-nightly)"
ok "restic timer stays paused until photos are in place"

step 9 "Samba + FileBrowser in CT 190, then starting everything"
cat > /tmp/smb.conf <<'SMB'
[global]
  workgroup = WORKGROUP
  server string = files
  netbios name = FILES
  server role = standalone server
  security = user
  map to guest = never
  server min protocol = SMB3
  hosts allow = 192.168.1.0/24 192.168.10.0/24 127.0.0.1
  hosts deny = 0.0.0.0/0
  load printers = no
  printcap name = /dev/null
  disable spoolss = yes
  log file = /var/log/samba/%m.log
  max log size = 1000
  force user = root
  force group = root
[family]
  comment = Shared family documents
  path = /srv/tank/family
  valid users = rumbu nico rares
  read only = no
[photos]
  comment = Photo library
  path = /srv/tank/photos
  valid users = rumbu nico rares
  read list = nico rares
  write list = rumbu
[homes]
  comment = Personal folder
  path = /srv/tank/users/%S
  valid users = %S
  read only = no
  browseable = no
[software]
  comment = Installers
  path = /srv/tank/software
  valid users = rumbu nico rares
  read list = nico rares
  write list = rumbu
[downloads]
  path = /srv/tank/downloads
  valid users = rumbu
  read only = no
[ai]
  comment = ComfyUI inputs and outputs
  path = /srv/tank/private/stable
  valid users = rumbu
  read only = no
[models]
  comment = AI models (SA500)
  path = /srv/aimodels
  valid users = rumbu
  read only = no
[private]
  path = /srv/tank/private
  valid users = rumbu
  read only = no
  browseable = no
[sorting]
  comment = Old layout - sort by hand, then delete
  path = /srv/tank/_old-public
  valid users = rumbu
  read only = no
[all]
  comment = Whole pool, read-only
  path = /srv/tank
  valid users = rumbu
  read only = yes
  browseable = no
SMB
cat > /tmp/fb-sources <<'FBS'
    - path: /srv/tank/photos
      name: photos
    - path: /srv/tank/family
      name: family
    - path: /srv/tank/users/rumbu
      name: rumbu
    - path: /srv/tank/private/stable
      name: ai
    - path: /srv/tank/_old-public
      name: sorting
FBS
pct start 190 2>/dev/null; echo -n "      waiting for CT 190"; for i in $(seq 1 20); do pct exec 190 -- true 2>/dev/null && break; echo -n "."; sleep 2; done; echo
pct exec 190 -- cp /etc/samba/smb.conf /etc/samba/smb.conf.before-tank
pct exec 190 -- cp /etc/filebrowser/config.yaml /etc/filebrowser/config.yaml.before-tank
pct push 190 /tmp/smb.conf /etc/samba/smb.conf
pct pull 190 /etc/filebrowser/config.yaml /tmp/fb.yaml
awk 'NR==FNR{b=b $0 "\n"; next} /^  sources:/{print; printf "%s", b; skip=1; next} skip && /^[^ ]/{skip=0} !skip' /tmp/fb-sources /tmp/fb.yaml > /tmp/fb-new.yaml
pct push 190 /tmp/fb-new.yaml /etc/filebrowser/config.yaml
pct exec 190 -- sh -c 'testparm -s >/dev/null 2>&1 && echo "      ✓ smb.conf valid"; systemctl restart smbd
  for u in filebrowser filebrowser-quantum; do systemctl restart $u 2>/dev/null && echo "      ✓ $u restarted"; done'
for id in $(sort -u /root/tank-restart-cts 2>/dev/null); do [ $id = 190 ] && continue; echo -n "      CT $id ... "; pct start $id && echo started; done
rm -f /root/tank-restart-cts
echo
echo "== Done. Pool: /$NEW   Shares: \\\\files\\family  photos  rumbu  software  downloads  ai  models  sorting"
echo "   Next: photo-plan into /$NEW/photos (Claude has the command)."
echo "   Samba logins for nico/rares, inside CT 190:  useradd -M -s /usr/sbin/nologin nico && smbpasswd -a nico"
