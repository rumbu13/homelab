#!/bin/bash
# setup-pbs.sh - Proxmox Backup Server on pve02 (installed on the host, the supported way),
# datastore "store1" on the 480 GB SSD, retention + garbage collection + weekly verify,
# and a backup-only API token for pve01. Prints the one command to run on pve01 at the end.
# Run as root on pve02:  sudo bash /tmp/setup-pbs.sh        (WIPE=yes if the SSD has old data)
# Interim without the SSD:  sudo DISK=nvme bash /tmp/setup-pbs.sh   (120 GB thin volume on the NVMe)
set -eu
. /etc/os-release

if [ "${DISK:-}" != nvme ]; then
# 1. Find the SSD: the one disk that does not hold the system
if [ -z "${DISK:-}" ]; then
  # candidates = whole disks with nothing mounted anywhere on them (the system disk has / and swap)
  CAND=$(for d in $(lsblk -dno NAME,TYPE | awk '$2=="disk"{print $1}' | grep -vE '^(zram|loop|sr)'); do
           lsblk -no MOUNTPOINTS /dev/$d | grep -q . || echo $d; done)
  [ "$(echo "$CAND" | grep -c .)" = 1 ] || { echo "expected exactly one unused disk, found: $CAND (run with DISK=sdX)"; lsblk; exit 1; }
  DISK=$CAND
fi
ROOTDISK=$(lsblk -no PKNAME "$(findmnt -no SOURCE /boot/efi)" | head -1)
lsblk -no MOUNTPOINTS /dev/$DISK | grep -q . && { echo "/dev/$DISK has mounted filesystems (system disk?) - stopping"; exit 1; }
echo "== system disk: $ROOTDISK    backup disk: $DISK"
lsblk -o NAME,SIZE,MODEL,FSTYPE,MOUNTPOINTS /dev/$DISK
if [ -n "$(lsblk -no FSTYPE /dev/$DISK | tr -d '[:space:]')" ] || [ "$(lsblk -n /dev/$DISK | wc -l)" -gt 1 ]; then
  [ "${WIPE:-}" = yes ] || { echo "/dev/$DISK has partitions/data. If nothing is needed: sudo WIPE=yes bash $0"; exit 1; }
  wipefs -a /dev/$DISK; sgdisk --zap-all /dev/$DISK >/dev/null
fi

fi

# 2. Install PBS from the no-subscription repository
cat > /etc/apt/sources.list.d/pbs.sources <<EOF
Types: deb
URIs: http://download.proxmox.com/debian/pbs
Suites: $VERSION_CODENAME
Components: pbs-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
EOF
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get -y -qq install proxmox-backup-server >/dev/null
[ -f /etc/apt/sources.list.d/pbs-enterprise.sources ] && { grep -q '^Enabled: no' /etc/apt/sources.list.d/pbs-enterprise.sources || echo "Enabled: no" >> /etc/apt/sources.list.d/pbs-enterprise.sources; }
/usr/local/sbin/pve-no-nag 2>/dev/null || true

# 3. Datastore on the SSD (PBS formats, mounts at /mnt/datastore/store1 and registers it)
if ! proxmox-backup-manager datastore list | grep -q store1; then
  if [ "${DISK:-}" = nvme ]; then
    # interim: a 120 GB thin volume in the NVMe's local-lvm pool, until a new SSD is fitted
    lvs pve/pbs >/dev/null 2>&1 || lvcreate -q -V 120G -T pve/data -n pbs
    blkid /dev/pve/pbs >/dev/null 2>&1 || mkfs.ext4 -q -L pbs /dev/pve/pbs
    mkdir -p /mnt/datastore/store1
    grep -q '/dev/pve/pbs' /etc/fstab || echo '/dev/pve/pbs /mnt/datastore/store1 ext4 defaults,noatime 0 2' >> /etc/fstab
    systemctl daemon-reload; mountpoint -q /mnt/datastore/store1 || mount /mnt/datastore/store1
    chown backup:backup /mnt/datastore/store1
    proxmox-backup-manager datastore create store1 /mnt/datastore/store1
  else
    proxmox-backup-manager disk fs create store1 --disk $DISK --filesystem ext4 --add-datastore true
  fi
fi
sleep 3
proxmox-backup-manager datastore update store1 --gc-schedule 'sat 05:00'
proxmox-backup-manager prune-job list 2>/dev/null | grep -q keep-store1 || \
  proxmox-backup-manager prune-job create keep-store1 --store store1 --schedule 'daily 06:00' \
    --keep-daily 7 --keep-weekly 4 --keep-monthly 6
proxmox-backup-manager verify-job list 2>/dev/null | grep -q verify-store1 || \
  proxmox-backup-manager verify-job create verify-store1 --store store1 --schedule 'sun 06:30' \
    --ignore-verified true --outdated-after 30

# 4. Backup-only user + token for pve01 (cannot delete backups; pruning is done here by the server)
proxmox-backup-manager user list | grep -q 'pve01@pbs' || proxmox-backup-manager user create pve01@pbs
proxmox-backup-manager user list-tokens pve01@pbs 2>/dev/null | grep -q '\bnightly\b' && \
  proxmox-backup-manager user delete-token pve01@pbs nightly
TOKEN=$(proxmox-backup-manager user generate-token pve01@pbs nightly --output-format json | sed -n 's/.*"value":"\([^"]*\)".*/\1/p')
proxmox-backup-manager acl update /datastore/store1 DatastoreBackup --auth-id 'pve01@pbs!nightly'
FP=$(proxmox-backup-manager cert info | awk '/Fingerprint/{print $NF}')

echo
proxmox-backup-manager datastore list
echo
echo "== PBS web UI: https://192.168.1.144:8007 (login root@pam)"
echo "== Now run THIS on pve01 as root (contains a secret - don't paste it anywhere else):"
echo
echo "pvesm add pbs pbs --server 192.168.1.144 --datastore store1 --username 'pve01@pbs!nightly' --password '$TOKEN' --fingerprint $FP --content backup && \\"
echo "pvesh create /cluster/backup --id nightly-pbs --schedule '03:30' --storage pbs --all 1 --mode snapshot --enabled 1 --notes-template '{{guestname}}' --comment 'nightly to PBS on pve02' && \\"
echo "pvesm status --storage pbs"
