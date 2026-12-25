#!/bin/bash
# fix-nvr-backup-login.sh - one known password for the NVR user svc-backup, used everywhere.
#   Sets a new password for svc-backup only (other NVR users untouched), saves it in the NVR's persistent
#   copy (survives firmware updates + reapply.sh), and gives it to every place that uses it:
#   /root/.smb/svc-backup.cred, the host mount /mnt/nvr/backup, and the Proxmox storages on both hosts
#   (nvr-backup is re-created if missing; nvr-pve01 / nvr-pve02 get the new password).
# Run as root on pve01:  bash maintenance/fix-nvr-backup-login.sh
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
NVR=192.168.1.202
ok()  { echo "  ✓ $1"; }
die() { echo "  ✗ $1"; exit 1; }
[ "$(id -u)" = 0 ] && [ "$(hostname)" = pve01 ] || die "run as root on pve01"
[ -r /root/.nvr-ssh-pass ] || die "/root/.nvr-ssh-pass missing (NVR console password, from nvr-watchdog)"
command -v sshpass >/dev/null || apt-get -y -qq install sshpass >/dev/null

PW=$(head -c 300 /dev/urandom | tr -dc A-Za-z0-9 | head -c 32)

echo "[1/4] New password for svc-backup on the NVR"
sshpass -f /root/.nvr-ssh-pass ssh -o StrictHostKeyChecking=accept-new root@$NVR \
  "printf '%s\n%s\n' '$PW' '$PW' | smbpasswd -s svc-backup && P=\$(smbd -b | awk '/PRIVATE_DIR/{print \$2}') && cp -a \$P/passdb.tdb /data/samba-hack/passdb.tdb" \
  || die "could not set it on the NVR"
printf 'username=svc-backup\npassword=%s\ndomain=WORKGROUP\n' "$PW" > /root/.smb/svc-backup.cred; chmod 600 /root/.smb/svc-backup.cred
smbclient -A /root/.smb/svc-backup.cred //$NVR/backup -m SMB3 -c 'ls' >/dev/null 2>&1 && ok "login works, saved in the NVR's persistent copy" || die "new password rejected"

echo "[2/4] Host mount /mnt/nvr/backup (pve01)"
if grep -q "/mnt/nvr/backup" /etc/fstab; then umount -l /mnt/nvr/backup 2>/dev/null; mount /mnt/nvr/backup && ok "remounted" || echo "  ! remount failed - check /etc/fstab"; fi

add() { # host subdir otherstorage
  local cmd="pvesm status --storage nvr-backup >/dev/null 2>&1 && pvesm set nvr-backup --username svc-backup --password '$PW' \
    || pvesm add cifs nvr-backup --server $NVR --share backup --subdir $2 --username svc-backup --password '$PW' --smbversion 3.11 --content backup --prune-backups keep-daily=7,keep-weekly=4
    pvesm set $3 --password '$PW' >/dev/null 2>&1; umount -l /mnt/pve/nvr-backup /mnt/pve/$3 2>/dev/null
    pvesm status 2>/dev/null | grep -E '^nvr'"
  if [ "$1" = pve01 ]; then bash -c "$cmd"; else ssh -n pve02 "export PATH=/usr/sbin:/sbin:\$PATH; $cmd"; fi | sed 's/^/    /'
}
echo "[3/4] Proxmox storages on pve01"; add pve01 /proxmox nvr-pve02
echo "[4/4] Proxmox storages on pve02"; add pve02 /proxmox-pve02 nvr-pve01
echo
echo "  All nvr-* lines above should say 'active'. Then: Datacenter > Backup > Run now, on each host."
