#!/bin/bash
# nvr-reset-svc.sh - set new random passwords for the NVR's Samba service users, from pve01.
# Stores them on pve01 in /root/.smb/<user>.cred (root only) for the mounts; saves the NVR's
# password database back to /data/samba-hack so a firmware update + reapply.sh keeps them.
# Does not touch your own "rumbu" Samba user.  Run as root on pve01:  sudo bash /tmp/nvr-reset-svc.sh
set -eu
NVR=192.168.1.202
USERS="svc-media svc-emby svc-backup svc-frigate"
mkdir -p /root/.smb && chmod 700 /root/.smb
SOCK=/root/.smb/.ssh-nvr; trap 'ssh -S $SOCK -O exit root@$NVR 2>/dev/null || true' EXIT
ssh -fN -M -S $SOCK -o ControlPersist=120 root@$NVR          # asks the NVR SSH password once
R() { ssh -S $SOCK root@$NVR "$@"; }

PRIV=$(R "smbd -b | awk '/PRIVATE_DIR/{print \$2}'")
echo "NVR password database: $PRIV/passdb.tdb"
R "cp -a $PRIV/passdb.tdb /data/samba-hack/passdb.tdb.bak-\$(date +%F-%H%M)"     # safety copy first

for u in $USERS; do
  PW=$(head -c 300 /dev/urandom | tr -dc A-Za-z0-9 | head -c 32)
  printf '%s\n%s\n' "$PW" "$PW" | R "smbpasswd -s $u" >/dev/null
  printf 'username=%s\npassword=%s\ndomain=WORKGROUP\n' "$u" "$PW" > /root/.smb/$u.cred
  chmod 600 /root/.smb/$u.cred
  echo "set  $u"
done

R "cp -a $PRIV/passdb.tdb /data/samba-hack/passdb.tdb && grep -c passdb /data/samba-hack/reapply.sh" \
  | sed 's/^/reapply.sh lines mentioning passdb: /'

apt-get -y -qq install smbclient cifs-utils >/dev/null
echo "== verify"
smbclient -A /root/.smb/svc-media.cred   //$NVR/media   -c 'ls' >/dev/null 2>&1 && echo "svc-media   -> media   OK" || echo "svc-media   -> media   FAILED"
smbclient -A /root/.smb/svc-emby.cred    //$NVR/media   -c 'ls' >/dev/null 2>&1 && echo "svc-emby    -> media   OK" || echo "svc-emby    -> media   FAILED"
smbclient -A /root/.smb/svc-backup.cred  //$NVR/backup  -c 'ls' >/dev/null 2>&1 && echo "svc-backup  -> backup  OK" || echo "svc-backup  -> backup  FAILED"
smbclient -A /root/.smb/svc-frigate.cred //$NVR/cameras -c 'ls' >/dev/null 2>&1 && echo "svc-frigate -> cameras OK" || echo "svc-frigate -> cameras FAILED"
smbclient -N //$NVR/media -c 'ls' >/dev/null 2>&1 && echo "WARNING: anonymous can open media" || echo "anonymous   -> media   denied (good)"
