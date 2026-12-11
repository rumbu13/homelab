#!/bin/bash
# nvr-watchdog.sh - put the NVR's Samba back by itself after a UniFi OS update wipes it.
#   Every 10 min on pve01: is the NVR up (ping) but SMB (port 445) down, two checks in a row?
#   -> ssh to the NVR, run /data/samba-hack/reapply.sh, remount /mnt/nvr/* on pve01, then reboot every container
#      that binds /mnt/nvr/* (running containers keep the old, dead mount until they restart).
#   NVR offline/rebooting (no ping) = nothing is done. Everything is logged: journalctl -u nvr-watchdog
#
#   Login: the NVR's SSH password (UniFi OS console setting), kept root-only in /root/.nvr-ssh-pass.
#   Why not a key: UniFi OS updates replace /root on the NVR, so a key would vanish exactly when it is needed;
#   the console SSH password survives updates. Trade-off: root on pve01 can log in to the NVR.
#
#   sudo bash nvr-watchdog.sh install   (on pve01: asks the NVR SSH password once, tests it, enables the timer)
#   sudo bash nvr-watchdog.sh check     (one check now - what the timer runs)
#   sudo bash nvr-watchdog.sh force     (run reapply.sh on the NVR now, whatever the state)
set -u
NVR=192.168.1.202; PASSF=/root/.nvr-ssh-pass; STATE=/run/nvr-watchdog.fails
MOUNTS="/mnt/nvr/media /mnt/nvr/backup /mnt/nvr/cameras"
log() { echo "$(date '+%F %T') $*"; }
nvr() { sshpass -f $PASSF ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o PubkeyAuthentication=no root@$NVR "$@"; }

remount() {
  for m in $MOUNTS; do grep -q " $m " /etc/fstab || continue
    umount -l $m 2>/dev/null; mount $m 2>/dev/null; ls $m >/dev/null 2>&1
    mountpoint -q $m && log "  ✓ $m" || log "  ✗ $m still not mounted"; done
  pvesm status 2>/dev/null | grep -q "^nvr-backup .*active" || { pvesm set nvr-backup --disable 1; pvesm set nvr-backup --disable 0; } 2>/dev/null
  # running containers keep the OLD (dead) NVR mount: reboot every CT that binds /mnt/nvr/* so it sees the new one
  for c in /etc/pve/lxc/*.conf; do
    grep -q "/mnt/nvr/" "$c" || continue; id=$(basename "$c" .conf)
    pct status $id 2>/dev/null | grep -q running || continue
    pct reboot $id >/dev/null 2>&1 && log "  ✓ CT $id rebooted (fresh NVR mounts)" || log "  ✗ CT $id reboot failed"
  done
}

reapply() {
  log "running reapply.sh on the NVR"
  if nvr 'bash /data/samba-hack/reapply.sh' 2>&1 | sed 's/^/  nvr: /'; then
    sleep 5
    if nc -z -w 5 $NVR 445; then log "✓ SMB is back"; rm -f $STATE; remount; return 0; fi
  fi
  log "✗ reapply did not bring SMB back - check by hand: ssh root@$NVR 'bash /data/samba-hack/reapply.sh'"; return 1
}

case "${1:-}" in
install)
  [ "$(hostname)" = pve01 ] || { echo "run on pve01"; exit 1; }
  echo "[1/4] Tools"; DEBIAN_FRONTEND=noninteractive apt-get -y -qq install sshpass netcat-openbsd >/dev/null && echo "      ✓ sshpass, nc"
  echo "[2/4] NVR SSH password (UniFi OS > Console settings > SSH)"
  read -r -s -p "      password: " P; echo; umask 077; printf '%s' "$P" > $PASSF; unset P
  nvr 'test -x /data/samba-hack/reapply.sh || test -f /data/samba-hack/reapply.sh' && echo "      ✓ login works, reapply.sh found" \
    || { echo "      ✗ login failed or /data/samba-hack/reapply.sh missing - nothing enabled"; rm -f $PASSF; exit 1; }
  echo "[3/4] Timer (every 10 min)"
  install -m 755 "$0" /usr/local/sbin/nvr-watchdog
  cat > /etc/systemd/system/nvr-watchdog.service <<'EOF'
[Unit]
Description=Restore the NVR Samba hack if a UniFi OS update removed it
After=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nvr-watchdog check
EOF
  cat > /etc/systemd/system/nvr-watchdog.timer <<'EOF'
[Unit]
Description=Check the NVR Samba every 10 minutes
[Timer]
OnBootSec=5min
OnUnitActiveSec=10min
[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload && systemctl enable --now nvr-watchdog.timer >/dev/null 2>&1 && echo "      ✓ enabled"
  echo "[4/4] First check"; /usr/local/sbin/nvr-watchdog check
  echo; echo "== Done. Log: journalctl -u nvr-watchdog   ·  force a repair: sudo nvr-watchdog force" ;;
check)
  exec 9>/run/nvr-watchdog.lock; flock -n 9 || exit 0
  if nc -z -w 5 $NVR 445; then rm -f $STATE; exit 0; fi
  ping -c 2 -W 2 $NVR >/dev/null 2>&1 || { log "NVR not reachable (offline or rebooting) - waiting"; exit 0; }
  n=$(( $(cat $STATE 2>/dev/null || echo 0) + 1 )); echo $n > $STATE
  log "NVR up but SMB down (check $n)"
  [ $n -ge 2 ] && reapply ;;
force) reapply ;;
*) sed -n '2,15p' "$0" ;;
esac
