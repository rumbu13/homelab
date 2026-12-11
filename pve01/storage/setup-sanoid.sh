#!/bin/bash
# setup-sanoid.sh - automatic ZFS snapshots on pve01 (tank) + "Previous Versions" in Windows for the Samba shares.
#   tank/photos  : hourly 24, daily 30, monthly 12   (library: rarely changes, keep long)
#   tank/home    : hourly 24, daily 30, monthly 6    (family + personal folders)
#   tank/immich  : daily 14, monthly 3               (phone uploads)
#   tank/software: daily 7
#   not snapshotted: tank/private, tank/downloads (your choice: losable), the pool root (_old-*, rescue)
#   Snapshots cost only the blocks that change. Restore: right-click a folder in \\files\... > Restore previous versions,
#   or on pve01: ls /tank/<dataset>/.zfs/snapshot/
# Run on pve01:  sudo bash /tmp/setup-sanoid.sh
set -u
step() { echo; echo "[$1/5] $2"; }; ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1 - stopping"; exit 1; }

step 1 "Installing sanoid (apt)"
[ "$(hostname)" = pve01 ] || die "run on pve01"
DEBIAN_FRONTEND=noninteractive apt-get -y -qq install sanoid >/dev/null || die "apt failed"
ok "$(sanoid --version 2>/dev/null | head -1)"

step 2 "Policy (/etc/sanoid/sanoid.conf)"
mkdir -p /etc/sanoid
[ -f /etc/sanoid/sanoid.conf ] && cp /etc/sanoid/sanoid.conf /etc/sanoid/sanoid.conf.before
cat > /etc/sanoid/sanoid.conf <<'EOF'
# sanoid policy for pve01 - written by setup-sanoid.sh
[tank/photos]
	use_template = library
[tank/home]
	use_template = documents
[tank/immich]
	use_template = uploads
[tank/software]
	use_template = weekly

[template_library]
	hourly = 24
	daily = 30
	monthly = 12
	yearly = 0
	autosnap = yes
	autoprune = yes
[template_documents]
	hourly = 24
	daily = 30
	monthly = 6
	yearly = 0
	autosnap = yes
	autoprune = yes
[template_uploads]
	hourly = 0
	daily = 14
	monthly = 3
	yearly = 0
	autosnap = yes
	autoprune = yes
[template_weekly]
	hourly = 0
	daily = 7
	monthly = 0
	yearly = 0
	autosnap = yes
	autoprune = yes
EOF
for d in photos home immich software; do zfs list tank/$d >/dev/null 2>&1 && ok "tank/$d" || echo "      ! tank/$d does not exist - its section is ignored"; done

step 3 "Timer + first snapshots"
systemctl enable --now sanoid.timer >/dev/null 2>&1
sanoid --take-snapshots --verbose 2>&1 | grep -iE "taking|creat" | sed 's/^/      /' | head -10
ok "timer: $(systemctl show sanoid.timer -p NextElapseUSecRealtime --value 2>/dev/null | cut -c1-40) (every 15 min it checks; snapshots per policy)"
zfs list -t snapshot -o name,used -r tank | grep autosnap | sed 's/^/      /' | head -8

step 4 "Windows 'Previous Versions' on \\\\files\\photos, family and your personal folder (CT 190)"
pct exec 190 -- test -f /etc/samba/smb.conf || die "CT 190 not running"
pct exec 190 -- cp /etc/samba/smb.conf /etc/samba/smb.conf.before-sanoid
pct pull 190 /etc/samba/smb.conf /tmp/smb-sanoid.conf
python3 - <<'PY'
import re
p='/tmp/smb-sanoid.conf'; s=open(p).read()
add={'photos':'/srv/tank/photos','family':'/srv/tank/home','homes':'/srv/tank/home'}
for share,mp in add.items():
    block=re.search(r'(?ms)^\[%s\]\n(.*?)(?=^\[|\Z)'%share, s)
    if not block or 'shadow_copy2' in block.group(0): continue
    extra=('  vfs objects = shadow_copy2\n  shadow:snapdir = .zfs/snapshot\n  shadow:mountpoint = %s\n'
           '  shadow:format = autosnap_%%Y-%%m-%%d_%%H:%%M:%%S_daily\n  shadow:sort = desc\n  shadow:localtime = yes\n') % mp
    head=s[:block.end()]
    if not head.endswith('\n'): head+='\n'
    s=head+extra+s[block.end():]          # still inside the share: before the next [section]
open(p,'w').write(s)
PY
pct push 190 /tmp/smb-sanoid.conf /etc/samba/smb.conf && rm -f /tmp/smb-sanoid.conf
if pct exec 190 -- testparm -s >/dev/null 2>&1; then pct exec 190 -- systemctl reload smbd && ok "Previous Versions enabled (daily snapshots shown)"
else pct exec 190 -- cp /etc/samba/smb.conf.before-sanoid /etc/samba/smb.conf; echo "      ✗ smb.conf invalid - restored the original, snapshots still work on pve01"; fi
pct exec 190 -- ls /srv/tank/photos/.zfs/snapshot >/dev/null 2>&1 && ok "snapshots visible inside CT 190" || echo "      ! CT 190 cannot see .zfs/snapshot - Previous Versions will stay empty; restore on pve01 instead"

step 5 "Summary"
echo "      Policy : /etc/sanoid/sanoid.conf   (change numbers, then: sanoid --cron)"
echo "      List   : zfs list -t snapshot -r tank | grep autosnap"
echo "      Restore: Windows > right-click folder > Properties > Previous Versions  (after the first daily snapshot)"
echo "               or: cp -a /tank/photos/.zfs/snapshot/<snapshot>/<path> /tank/photos/<path>"
