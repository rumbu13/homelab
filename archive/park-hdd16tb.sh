#!/bin/bash
# park-hdd16tb.sh - copy everything that must survive the hdd16tb rebuild to the NVR, and verify it.
#   park    -> /mnt/nvr/backup/park/       comes back into the new layout after the rebuild
#              public (without media, but WITH media/downloads), private
#   archive -> /mnt/nvr/backup/archive/hdd16tb-leftovers/   does not come back; decide later
#              rescue, backup, data, public/sync, private/sync, private/immich
#   Nothing on hdd16tb is changed or deleted by this script.
#
#   sudo bash park-hdd16tb.sh report    sizes only, changes nothing (run this first)
#   sudo bash park-hdd16tb.sh run       copy (long - start it inside tmux)
#   sudo bash park-hdd16tb.sh verify    compare source and copy, report differences
set -u
SRC=/hdd16tb
NVR=/mnt/nvr/backup
PARK=$NVR/park
ARCH=$NVR/archive/hdd16tb-leftovers
LOG=/var/log/park-hdd16tb.log
LEFT="rescue backup data public/sync private/sync private/immich"
step() { echo; echo "[$1] $2"; }
ok()   { echo "      ✓ $1"; }

need_nvr() {
  ls $NVR >/dev/null 2>&1
  mountpoint -q $NVR || { echo "      ✗ NVR backup share not mounted at $NVR - stopping"; exit 1; }
  ok "NVR backup share mounted ($(df -h --output=avail $NVR | tail -1 | tr -d ' ') free)"
}
# rsync for SMB targets: content + times, no owners/permissions/links; resumable; logged
RS=(rsync -rt --partial --no-perms --no-owner --no-group --info=progress2,stats2 --log-file=$LOG)

case "${1:-report}" in
report)
  step 1/3 "Checking the NVR"
  need_nvr
  step 2/3 "Sizes to PARK (comes back) - counting, takes a few minutes"
  for d in public private; do
    echo "      $d: $(du -sh --exclude=$SRC/public/media --exclude=$SRC/public/sync --exclude=$SRC/private/sync --exclude=$SRC/private/immich $SRC/$d 2>/dev/null | cut -f1)"
  done
  echo "      public/media/downloads: $(du -sh $SRC/public/media/downloads 2>/dev/null | cut -f1)"
  step 3/3 "Sizes to ARCHIVE (does not come back)"
  for d in $LEFT; do [ -e $SRC/$d ] && echo "      $d: $(du -sh $SRC/$d 2>/dev/null | cut -f1)"; done
  echo; echo "== Nothing changed. If the numbers look right:  tmux new -s park  then  bash $0 run"
  ;;
run)
  [ -n "${TMUX:-}" ] || echo "      ! not inside tmux - a dropped SSH connection would stop the copy (tmux new -s park)"
  step 1/4 "Checking the NVR"
  need_nvr
  mkdir -p $PARK $ARCH
  step 2/4 "Pausing what writes to hdd16tb during the copy (restic timer)"
  systemctl stop restic-nightly.timer 2>/dev/null && ok "restic timer paused (restart it after the rebuild)"
  step 3/4 "PARK: public (without media, with downloads) and private - the long part, progress below"
  echo "      started $(date +%H:%M) - roughly 1 TB per 4-5 hours at the speed measured earlier"
  "${RS[@]}" --exclude=/public/media/ --exclude=/public/sync/ --exclude=/private/sync/ --exclude=/private/immich/ \
     $SRC/public $SRC/private $PARK/ && ok "public + private parked"
  "${RS[@]}" $SRC/public/media/downloads/ $PARK/downloads/ && ok "downloads parked"
  step 4/4 "ARCHIVE: leftovers"
  for d in $LEFT; do
    [ -e $SRC/$d ] || continue
    echo "      → $d"
    mkdir -p "$ARCH/$(dirname $d)"
    "${RS[@]}" "$SRC/$d" "$ARCH/$(dirname $d)/" && ok "$d archived"
  done
  echo; echo "== Copy finished $(date +%H:%M). Now run:  bash $0 verify"
  ;;
verify)
  step 1/2 "Comparing source and copies (names + sizes) - a few minutes, no data is changed"
  need_nvr
  D1=$(rsync -rn --size-only --out-format='%n' --exclude=/public/media/ --exclude=/public/sync/ --exclude=/private/sync/ --exclude=/private/immich/ $SRC/public $SRC/private $PARK/ | grep -v '/$' | wc -l)
  D2=$(rsync -rn --size-only --out-format='%n' $SRC/public/media/downloads/ $PARK/downloads/ | grep -v '/$' | wc -l)
  D3=0; for d in $LEFT; do [ -e $SRC/$d ] && D3=$((D3 + $(rsync -rn --size-only --out-format='%n' "$SRC/$d" "$ARCH/$(dirname $d)/" | grep -v '/$' | wc -l))); done
  step 2/2 "Result"
  echo "      files missing or different:  park=$D1  downloads=$D2  archive=$D3"
  if [ $((D1+D2+D3)) -eq 0 ]; then ok "everything is on the NVR - safe to continue with the rebuild"
  else echo "      ✗ differences found - run 'bash $0 run' again (it only copies what is missing), then verify again"; fi
  ;;
*) sed -n '2,13p' "$0" ;;
esac
