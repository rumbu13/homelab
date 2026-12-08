#!/bin/bash
# media-to-nvr.sh - move the media library from hdd16tb to the NVR's "media" share, in three phases.
#
#   sudo bash media-to-nvr.sh copy     mounts the NVR on pve01 and starts the copy in the background.
#                                      Nothing changes for Emby / arr / qBittorrent; safe to run any time.
#   sudo bash media-to-nvr.sh status   shows copy progress.
#   sudo bash media-to-nvr.sh switch   (after the copy finished) stops the media containers, copies the last
#                                      changes, points their mounts at the NVR, starts them again.
#                                      Container paths stay identical, so no app setting changes.
#                                      Downloads stay on hdd16tb (mounted on top, at the same path).
#   Nothing is deleted on hdd16tb. Removing the old copy is a separate, manual step after you check.
set -eu
NVR=192.168.1.202
SRC=/hdd16tb/public/media
RW=/mnt/nvr/media          # svc-media, read/write: arr stack, qBittorrent
RO=/mnt/nvr/media-ro       # svc-emby, read-only: Emby
EMBY=110
LOG=/var/log/media-to-nvr.log

mounts() {
  apt-get -y -qq install cifs-utils rsync >/dev/null
  mkdir -p $RW $RO
  opts="vers=3.1.1,uid=100000,gid=100000,file_mode=0666,dir_mode=0777,_netdev,nofail,x-systemd.mount-timeout=30"
  grep -q " $RW " /etc/fstab || echo "//$NVR/media $RW cifs credentials=/root/.smb/svc-media.cred,$opts 0 0" >> /etc/fstab
  grep -q " $RO " /etc/fstab || echo "//$NVR/media $RO cifs credentials=/root/.smb/svc-emby.cred,ro,$opts 0 0" >> /etc/fstab
  # containers start only after the NVR mounts were attempted at boot
  mkdir -p /etc/systemd/system/pve-guests.service.d
  cat > /etc/systemd/system/pve-guests.service.d/nvr.conf <<EOF
[Unit]
Wants=mnt-nvr-media.mount mnt-nvr-media\\x2dro.mount
After=mnt-nvr-media.mount mnt-nvr-media\\x2dro.mount
EOF
  systemctl daemon-reload
  mountpoint -q $RW || mount $RW
  mountpoint -q $RO || mount $RO
  mountpoint -q $RW && mountpoint -q $RO || { echo "NVR mounts failed - stopping"; exit 1; }
  echo "mounted: $(df -h --output=size,used,avail $RW | tail -1)"
}

sync_cmd() {   # SMB keeps no Unix owners/permissions/symlinks: copy content and times only
  rsync -rt --partial --exclude=/downloads/ --info=progress2,stats2 --log-file=$LOG "$SRC"/ "$RW"/
}

# container mount lines that point into the media folder: "<ctid> <mpN> <hostpath> <rest>"
media_mps() {
  for c in /etc/pve/lxc/*.conf; do
    id=$(basename $c .conf)
    sed -n 's/^\(mp[0-9]*\): \([^,]*\),\(.*\)$/\1 \2 \3/p' $c | while read mp host rest; do
      case "$host" in "$SRC"|"$SRC"/*) echo "$id $mp $host $rest";; esac
    done
  done
}

case "${1:-}" in
copy)
  [ -f /root/.smb/svc-media.cred ] && [ -f /root/.smb/svc-emby.cred ] || { echo "run nvr-reset-svc.sh first"; exit 1; }
  mounts
  echo "source: $(du -sh --exclude=$SRC/downloads $SRC 2>/dev/null | cut -f1) (downloads excluded, they stay local)"
  echo "containers using the media folder:"; media_mps | sed 's/^/   /'
  systemctl is-active -q media-to-nvr && { echo "copy already running"; exit 0; }
  systemd-run --unit=media-to-nvr --description="media copy to NVR" -p Nice=10 -p IOSchedulingClass=idle \
    bash -c "$(declare -f sync_cmd); SRC=$SRC RW=$RW LOG=$LOG; sync_cmd"
  echo "== copy started in the background (survives SSH logout). Progress:  sudo bash $0 status"
  ;;
status)
  systemctl status media-to-nvr --no-pager -n 0 2>/dev/null | sed -n '1,3p' || true
  echo "NVR share used: $(df -h --output=used $RW 2>/dev/null | tail -1 | tr -d ' ')   (source is about $(zfs list -H -o used hdd16tb 2>/dev/null) for the whole pool)"
  tail -3 $LOG 2>/dev/null
  ;;
switch)
  systemctl is-active -q media-to-nvr && { echo "copy still running - wait for it"; exit 1; }
  mountpoint -q $RW && mountpoint -q $RO || { echo "NVR not mounted - stopping"; exit 1; }
  CTS=$(media_mps | awk '{print $1}' | sort -u)
  echo "== stopping: $CTS"; for id in $CTS; do pct shutdown $id --timeout 60 || pct stop $id; done
  echo "== final pass (only what changed since the copy)"; sync_cmd
  mkdir -p "$RW/downloads"                                       # mount target for the local downloads
  cp -a /etc/pve/lxc /root/lxc-before-nvr-$(date +%F-%H%M)       # config backup
  media_mps | while read id mp host rest; do
    if [ "$host" = "$SRC/downloads" ] || [[ "$host" == "$SRC/downloads/"* ]]; then continue; fi
    new=$([ "$id" = "$EMBY" ] && echo $RO || echo $RW)${host#$SRC}
    pct set $id --$mp "$new,$rest"
    echo "CT $id $mp: $host -> $new"
    # non-Emby containers that mount the whole media folder: put the local downloads back at the same path
    if [ "$id" != "$EMBY" ] && [ "$host" = "$SRC" ] && [ -d "$SRC/downloads" ]; then
      cpath=$(echo "$rest" | sed -n 's/.*mp=\([^,]*\).*/\1/p')
      n=0; while pct config $id | grep -q "^mp$n:"; do n=$((n+1)); done
      pct set $id --mp$n "$SRC/downloads,mp=$cpath/downloads"
      echo "CT $id mp$n: $SRC/downloads -> $cpath/downloads (stays local)"
    fi
  done
  echo "== starting"; for id in $CTS; do pct start $id; done
  echo "== done. Check: Emby plays a film, Radarr/Sonarr show no missing files, a new download imports."
  echo "   Old copy is still in $SRC. Delete it only after a few days of normal use."
  ;;
*) sed -n '2,13p' "$0"; exit 1 ;;
esac
