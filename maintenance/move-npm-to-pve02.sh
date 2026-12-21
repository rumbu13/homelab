#!/bin/bash
# move-npm-to-pve02.sh - move CT 119 (Nginx Proxy Manager + CrowdSec) from pve01 to pve02, same ID, same IP.
#   Why: NPM is the door from the internet (ha.rumbu.ro, ntfy.rumbu.ro, ...). On pve01 it dies with pve01,
#   so HA and alerts become unreachable from outside. pve02 is the always-on box.
#   Same IP (192.168.10.119) = no change in UniFi port forwards or DNS.
#   Downtime: from part 1 until part 2 finishes (a few minutes). The backup goes through the NVR share.
#
#   Part 1, on pve01:  bash maintenance/move-npm-to-pve02.sh export
#   Part 2, on pve02:  bash maintenance/move-npm-to-pve02.sh import
#   Undo (if needed):  on pve02: pct stop 119; pct set 119 --onboot 0   then on pve01: pct set 119 --onboot 1; pct start 119
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH   
ID=119
STORE=nvr-backup
step() { echo; echo "[$1] $2"; }
ok()   { echo "      ✓ $1"; }
warn() { echo "      ! $1"; }
die()  { echo "      ✗ $1"; exit 1; }
[ "$(id -u)" = 0 ] || die "run as root"

export_part() {
  [ "$(hostname)" = pve01 ] || die "part 1 runs on pve01"
  step "1/4" "Checking CT $ID and the $STORE storage"
  pct status $ID >/dev/null 2>&1 || die "CT $ID not found on pve01 (already moved?)"
  pvesm status --storage $STORE >/dev/null 2>&1 || die "storage $STORE missing on pve01"
  pct config $ID | grep -E "^mp[0-9]" && warn "CT $ID has mount points (listed above) - they are NOT in the backup"
  ok "CT $ID: $(pct config $ID | awk '/^hostname:/{print $2}')"

  step "2/4" "Stopping CT $ID (NPM is DOWN from now until part 2 finishes)"
  pct shutdown $ID --timeout 60 || pct stop $ID
  ok "stopped"

  step "3/4" "Backup to $STORE (~1-2 min)"
  vzdump $ID --storage $STORE --mode stop --compress zstd --notes-template "move-to-pve02" 2>&1 | grep -E "creating|archive|finished|ERROR" | sed 's/^/      /'
  F=$(pvesm list $STORE --vmid $ID | awk 'NR>1{print $1}' | sort | tail -1)
  [ -n "$F" ] || die "no backup found - starting CT $ID again"; ok "$F"

  step "4/4" "Keeping CT $ID off on pve01 (so the IP is not used twice)"
  pct set $ID --onboot 0 && ok "onboot=0, stays stopped"
  echo; echo "  Now on pve02:  bash maintenance/move-npm-to-pve02.sh import"
  echo "  Changed your mind?  pct set $ID --onboot 1; pct start $ID"
}

import_part() {
  [ "$(hostname)" = pve02 ] || die "part 2 runs on pve02"
  step "1/5" "Checking"
  pct status $ID >/dev/null 2>&1 && die "CT $ID already exists on pve02"
  if ! pvesm status --storage $STORE >/dev/null 2>&1; then
    warn "storage $STORE not on pve02 yet - adding it (NVR share 'backup', user svc-backup)"
    read -r -s -p "      svc-backup password (Vaultwarden): " PW; echo
    pvesm add cifs $STORE --server 192.168.1.202 --share backup --subdir /proxmox --username svc-backup \
      --password "$PW" --smbversion 3.11 --content backup || die "could not add $STORE"
    unset PW
  fi
  ok "storage $STORE available"

  step "2/5" "Finding the backup made by part 1"
  F=$(pvesm list $STORE --vmid $ID | awk 'NR>1{print $1}' | sort | tail -1)
  [ -n "$F" ] || die "no backup of CT $ID on $STORE - run part 1 on pve01 first"
  ok "$F"

  step "3/5" "Restoring as CT $ID on local-lvm (~1-2 min)"
  pct restore $ID "$F" --storage local-lvm --unique 0 >/dev/null || die "restore failed"
  for m in $(pct config $ID | grep -oE "^mp[0-9]+"); do pct set $ID --delete $m; warn "removed $m (host path from pve01)"; done
  pct set $ID --onboot 1 --startup order=1
  ok "restored, starts first at boot"

  step "4/5" "Starting and testing"
  pct start $ID; sleep 20
  for u in http://192.168.10.119:81 https://ha.rumbu.ro https://ntfy.rumbu.ro; do
    c=$(curl -sk -o /dev/null -m 10 -w '%{http_code}' $u); echo "      $u -> $c"
  done

  step "5/5" "Summary"
  cat <<EOF

  NPM now runs on pve02, same IP 192.168.10.119 - no UniFi or DNS change needed.
  Check from your phone on mobile data: https://ha.rumbu.ro
  CrowdSec runs inside the same CT, so it moved too:  pct exec $ID -- cscli metrics
  Later, once happy, delete the old copy on pve01:  pct destroy $ID   (on pve01)
EOF
}

case "${1:-}" in
  export) export_part ;;
  import) import_part ;;
  *) echo "usage: $0 export   (on pve01)  |  $0 import   (on pve02)"; exit 1 ;;
esac
