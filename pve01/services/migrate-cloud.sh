#!/bin/bash
# migrate-cloud.sh - move /tank/home into OpenCloud, make Samba a read-only view, add tank/cloud to snapshots + backups.
#   Personal spaces are folders named by user ID; the mapping comes from their xattr (display name), checked below.
#   /tank/home is NOT changed - delete it yourself once everything looks right.
# Run on pve01:  sudo bash /tmp/migrate-cloud.sh
set -u
U=/tank/cloud/data/storage/users
step() { echo; echo "[$1/6] $2"; }; ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1 - stopping"; exit 1; }
[ "$(hostname)" = pve01 ] || die "run on pve01"
command -v getfattr >/dev/null || DEBIAN_FRONTEND=noninteractive apt-get -y -qq install attr >/dev/null

step 1 "Finding each person's space by display name"
declare -A SP
for d in $U/users/*/; do
  n=$(getfattr --only-values -n user.oc.space.name "$d" 2>/dev/null)
  case "$n" in Răzvan*|Razvan*) SP[rumbu]=${d%/};; Nicoleta*|Nico*) SP[nico]=${d%/};; Rare*) SP[rares]=${d%/};; esac
done
for d in $U/projects/*/; do [ "$(getfattr --only-values -n user.oc.space.name "$d" 2>/dev/null)" = Family ] && SP[family]=${d%/}; done
for k in rumbu nico rares family; do [ -n "${SP[$k]:-}" ] && ok "$k -> $(basename ${SP[$k]})" || die "no space found for $k"; done

step 2 "Stopping OpenCloud (files are copied while it is stopped; it picks them up on start)"
pct exec 150 -- bash -c 'cd /opt/opencloud && docker compose stop' >/dev/null && ok "stopped"

step 3 "Copying /tank/home -> cloud (local, minutes; /tank/home stays as it is)"
for k in rumbu nico rares family; do
  [ -d /tank/home/$k ] && [ -n "$(ls -A /tank/home/$k 2>/dev/null)" ] || { echo "      - $k: nothing to copy"; continue; }
  echo "      → $k"; rsync -a --info=progress2 /tank/home/$k/ ${SP[$k]}/
  chown -R 101000:101000 ${SP[$k]}
done
ok "copied, owner = OpenCloud user"

step 4 "Starting OpenCloud (first start scans the new files - a few minutes)"
pct exec 150 -- bash -c 'cd /opt/opencloud && docker compose start' >/dev/null && ok "started"

step 5 "Samba read-only view (CT 190): whole tank/cloud mounted read-only + name links"
free_mp() { for i in $(seq 0 255); do grep -q "^mp$i:" /etc/pve/lxc/190.conf || { echo $i; return; }; done; }
grep -q "^mp[0-9]*: /tank/cloud," /etc/pve/lxc/190.conf || { pct set 190 --mp$(free_mp) /tank/cloud,mp=/srv/tank/cloud,ro=1; pct reboot 190; sleep 12; }
pct exec 190 -- mkdir -p /srv/cloud
for k in rumbu nico rares family; do pct exec 190 -- ln -sfn "/srv/tank/cloud/data/storage/users/${SP[$k]#$U/}" /srv/cloud/$k; done
pct pull 190 /etc/samba/smb.conf /tmp/smb-cloud.conf; cp /tmp/smb-cloud.conf /root/smb.conf.before-cloud
python3 - <<'PY'
import re
p='/tmp/smb-cloud.conf'; s=open(p).read()
def fix(share, path):
    global s
    m=re.search(r'(?ms)^\[%s\]\n(.*?)(?=^\[|\Z)'%share, s)
    if not m: return
    b=m.group(0)
    b=re.sub(r'(?m)^\s*path\s*=.*$', '  path = '+path, b)
    b=re.sub(r'(?m)^\s*(read only|writeable|writable|write list|read list|shadow:mountpoint)\s*=.*\n', '', b)
    b=b.rstrip('\n')+'\n  read only = yes\n'
    if 'shadow_copy2' in b: b+='  shadow:mountpoint = /srv/tank/cloud\n'
    s=s[:m.start()]+b+'\n'+s[m.end():].lstrip('\n')
fix('family', '/srv/cloud/family')
fix('homes', '/srv/cloud/%S')
open(p,'w').write(s)
PY
pct push 190 /tmp/smb-cloud.conf /etc/samba/smb.conf && rm -f /tmp/smb-cloud.conf
if pct exec 190 -- testparm -s >/dev/null 2>&1; then pct exec 190 -- systemctl reload smbd; ok "\\\\files\\family + personal folders: read-only views of the cloud"
else pct push 190 /root/smb.conf.before-cloud /etc/samba/smb.conf; echo "      ✗ smb.conf invalid - original restored"; fi
pct exec 190 -- ls /srv/cloud/family/ >/dev/null 2>&1 && ok "CT 190 can read the cloud data" || echo "      ! CT 190 cannot read /srv/cloud/family - tell Claude"

step 6 "Snapshots + backups for tank/cloud"
grep -q "^\[tank/cloud\]" /etc/sanoid/sanoid.conf 2>/dev/null || { sed -i '1a [tank/cloud]\n\tuse_template = documents' /etc/sanoid/sanoid.conf; ok "sanoid: tank/cloud hourly 24 / daily 30 / monthly 6"; }
for f in /usr/local/sbin/restic-nightly /usr/local/sbin/restic-offsite; do
  [ -f $f ] && ! grep -q "/tank/cloud/data/storage/users" $f && sed -i "s#/tank/home #/tank/home /tank/cloud/data/storage/users #" $f && ok "$(basename $f): + tank/cloud"
done
echo
echo "== Done. Check https://cloud.rumbu.ro for each person, and \\\\files\\family (read-only)."
echo "   When happy: remove /tank/home from sanoid + restic and delete it (Claude has the lines)."
