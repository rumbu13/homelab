#!/bin/bash
# nvr-one-user.sh - one NVR login ("homelab") for everything, instead of svc-media / svc-emby / svc-backup / svc-frigate.
#   SAFE: the old users are NOT removed and keep working. Running mounts are not touched (no container restarts);
#   pve01's fstab switches to the new login at its next reboot. Proxmox backup storages switch now.
#   After ~2 weeks: bash maintenance/nvr-logins.sh -> when no session uses svc-* any more, remove them.
#   Access given to "homelab" = what the old users had: media rw (group media), backup rw, cameras rw.
#   One password, stored in ONE file on pve01: /root/.smb/homelab.cred (plus inside the Proxmox storages and HA).
# Run as root on pve01:  bash nvr/nvr-one-user.sh
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
NVR=192.168.1.202
T=6
step() { echo; echo "[$1/$T] $2"; }
ok()   { echo "      ✓ $1"; }
warn() { echo "      ! $1"; }
die()  { echo "      ✗ $1"; exit 1; }
[ "$(id -u)" = 0 ] && [ "$(hostname)" = pve01 ] || die "run as root on pve01"
[ -r /root/.nvr-ssh-pass ] || die "/root/.nvr-ssh-pass missing"
N() { sshpass -f /root/.nvr-ssh-pass ssh -o StrictHostKeyChecking=accept-new root@$NVR "$@"; }

step 1 "Password (reused if this script ran before)"
if [ -f /root/.smb/homelab.cred ]; then PW=$(sed -n 's/^password=//p' /root/.smb/homelab.cred); ok "existing /root/.smb/homelab.cred"
else PW=$(head -c 300 /dev/urandom | tr -dc A-Za-z0-9 | head -c 32)
  printf 'username=homelab\npassword=%s\ndomain=WORKGROUP\n' "$PW" > /root/.smb/homelab.cred; chmod 600 /root/.smb/homelab.cred; ok "new, saved in /root/.smb/homelab.cred"; fi

step 2 "NVR: user 'homelab' + access to media, backup, cameras (persistent across firmware updates)"
N bash -s <<EOF | sed 's/^/      /'
set -e
H=/data/samba-hack
cp -a \$H/smb.conf \$H/smb.conf.bak-\$(date +%F-%H%M)
# unix account (no shell), member of group media like svc-media
id homelab >/dev/null 2>&1 || useradd -M -s /usr/sbin/nologin -u 1010 homelab
usermod -aG media homelab
# keep the account after firmware updates: copy reapply.sh's own line for svc-frigate, if it has one
if grep -q "svc-frigate" \$H/reapply.sh && ! grep -q "homelab" \$H/reapply.sh; then
  L=\$(grep -m1 -E "useradd.*svc-frigate" \$H/reapply.sh || true)
  if [ -n "\$L" ]; then echo "\$L" | sed 's/svc-frigate/homelab/g; s/-u [0-9]\+/-u 1010/' >> \$H/reapply.sh
    echo "usermod -aG media homelab 2>/dev/null || true" >> \$H/reapply.sh; echo "reapply.sh: homelab added"
  else echo "NOTE: reapply.sh has no useradd line to copy - add homelab there by hand"; fi
fi
# shares: homelab gets the same access the old users had (owners/groups/masks unchanged)
if ! grep -q "homelab" \$H/smb.conf; then
  sed -i -E '/^\[media\]/,/^\[/   { s/^([[:space:]]*valid users[[:space:]]*=.*)$/\1 homelab/; s/^([[:space:]]*write list[[:space:]]*=.*)$/\1 homelab/ }' \$H/smb.conf
  sed -i -E '/^\[backup\]/,/^\[/  { s/^([[:space:]]*valid users[[:space:]]*=.*)$/\1 homelab/ }' \$H/smb.conf
  sed -i -E '/^\[cameras\]/,/^\[/ { s/^([[:space:]]*valid users[[:space:]]*=.*)$/\1 homelab/; s/^([[:space:]]*write list[[:space:]]*=.*)$/\1 homelab/ }' \$H/smb.conf
fi
grep -E "valid users|write list" \$H/smb.conf
grep -q "homelab" \$H/smb.conf || { echo "smb.conf edit failed"; exit 1; }
LIVE=\$(smbd -b | awk '/CONFIGFILE/{print \$2}')
cp \$H/smb.conf "\$LIVE"; testparm -s >/dev/null 2>&1 && echo "smb.conf valid"
printf '%s\n%s\n' '$PW' '$PW' | smbpasswd -s -a homelab >/dev/null
P=\$(smbd -b | awk '/PRIVATE_DIR/{print \$2}'); cp -a \$P/passdb.tdb \$H/passdb.tdb
smbcontrol all reload-config
echo "user homelab ready"
EOF

step 3 "Testing 'homelab' on each share (list + write a test file + delete it)"
fail=0
for s in media backup cameras; do
  if smbclient -A /root/.smb/homelab.cred //$NVR/$s -m SMB3 -c 'ls' >/dev/null 2>&1 && \
     smbclient -A /root/.smb/homelab.cred //$NVR/$s -m SMB3 -c 'put /etc/hostname .homelab-test; del .homelab-test' >/dev/null 2>&1
  then ok "$s: read + write"; else warn "$s: FAILED"; fail=1; fi
done
[ $fail = 0 ] || die "stopping - nothing on pve01/pve02 was switched. Old users still work."

step 4 "pve01 fstab -> homelab (takes effect at next reboot; running mounts untouched)"
cp /etc/fstab /etc/fstab.before-homelab
sed -i -E '/192\.168\.1\.202\/(media|backup|cameras)[[:space:]]/ s#credentials=[^,[:space:]]+#credentials=/root/.smb/homelab.cred#' /etc/fstab
sed -i -E 's#^(//192\.168\.1\.202/media[[:space:]]+/mnt/nvr/media-ro[[:space:]])#\# unused, removed by nvr-one-user: \1#' /etc/fstab
systemctl daemon-reload
grep -E "192\.168\.1\.202" /etc/fstab | sed -E 's/^/      /'

step 5 "Proxmox backup storage on both hosts -> homelab"
for H in pve01 pve02; do
  C="pvesm set nvr-backup --username homelab --password '$PW' && umount -l /mnt/pve/nvr-backup 2>/dev/null; pvesm status --storage nvr-backup | tail -1"
  if [ $H = pve01 ]; then r=$(bash -c "$C" 2>&1); else r=$(ssh -n pve02 "export PATH=/usr/sbin:/sbin:\$PATH; $C; rm -f /root/.nvrcred" 2>&1); fi
  echo "$r" | grep -q active && ok "$H: $(echo "$r" | tail -1 | awk '{print $1, $3}')" || warn "$H: $r"
done

step 6 "Summary"
cat <<EOF

  One NVR login now: user "homelab", password in /root/.smb/homelab.cred (pve01).
    Proxmox backups (both hosts): switched now.
    pve01 mounts (media, cameras, backup): switch at the next reboot of pve01.
    /mnt/nvr/media-ro (unused): removed from fstab.
  Still to do by hand:
    Home Assistant: Settings > System > Storage > the NVR entry: username homelab + this password:
      sed -n 's/^password=//p' /root/.smb/homelab.cred
  In ~2 weeks:  bash maintenance/nvr-logins.sh  -> if no session shows svc-*, they can be removed.
  Undo pve01 fstab:  cp /etc/fstab.before-homelab /etc/fstab
EOF
