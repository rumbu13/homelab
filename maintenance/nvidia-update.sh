#!/bin/bash
# nvidia-update.sh - put a new NVIDIA driver on pve01, by hand, in two steps with one reboot between.
#   The old driver can't be unloaded while it is loaded (live or at boot: both hung pve01 on 2026-12-31).
#   So step 1 stops it from loading at the next boot, and step 2 installs the new one while nothing has it.
#
#   Step 1:  bash maintenance/nvidia-update.sh            downloads + checks the new driver, blocks the old one, says "reboot"
#            reboot                                       the GPU containers (Ollama, ComfyUI, Forge...) don't start this time
#   Step 2:  bash maintenance/nvidia-update.sh install    installs it, loads it, updates and starts the GPU containers
#
#   Changed your mind after step 1?   bash maintenance/nvidia-update.sh cancel   (then reboot: back to the old driver)
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
DRIVERS=/srv/shared/drivers
NVIDIA=https://download.nvidia.com/XFree86/Linux-x86_64
BLOCK=/etc/modprobe.d/nvidia-update-block.conf
WAITING=/var/lib/nvidia-update-waiting        # the version that step 2 installs
ok()  { echo "  ✓ $1"; }
die() { echo "  ✗ $1"; exit 1; }
installer_of() { echo "$DRIVERS/NVIDIA-Linux-x86_64-$1.run"; }
driver_now()   { nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1; }
uses_gpu()     { pct config "$1" | grep -qE '^tags:.*\bgpu\b|/dev/nvidia|renderD129'; }

[ "$(id -u)" = 0 ] && [ "$(hostname)" = pve01 ] || die "run as root on pve01"

case "${1:-prepare}" in
prepare)
  now=$(driver_now)
  [ -n "$now" ] || die "no NVIDIA driver is loaded now - if step 1 already ran, do step 2: $0 install"
  # The same rule as the update check: the newest driver of the series installed now (620.x) or of NVIDIA's
  # recommended one, whichever is newer
  recommended=$(curl -fsS -m 20 $NVIDIA/latest.txt | awk 'NR==1 {print $1}')
  [ -n "$recommended" ] || die "can't reach download.nvidia.com"
  latest=$({ echo "$now"; echo "$recommended"; curl -fsS -m 20 $NVIDIA/ | grep -oE "\b(${now%%.*}|${recommended%%.*})(\.[0-9]+)+\b"; } | sort -V | tail -1)
  [ "$latest" != "$now" ] || { echo "  $now is already the newest. Nothing to do."; exit 0; }
  echo "Step 1: $now -> $latest"

  mkdir -p $DRIVERS
  [ -f "$(installer_of "$now")" ] || die "the installer of $now isn't in $DRIVERS, so there would be no way back"
  file=$(installer_of "$latest")
  [ -f "$file" ] || curl -fsS -o "$file.part" "$NVIDIA/$latest/$(basename "$file")" && mv -f "$file.part" "$file" 2>/dev/null
  [ -f "$file" ] && chmod 755 "$file" && sh "$file" --check >/dev/null || { rm -f "$file"; die "download failed or damaged"; }
  ok "downloaded and checked $latest"

  kernel=$(ls /boot/vmlinuz-* | sed 's#/boot/vmlinuz-##' | sort -V | tail -1)
  apt-get -y -qq install "proxmox-headers-$(uname -r)" "proxmox-headers-$kernel" >/dev/null 2>&1
  ok "kernel headers present (for $kernel too)"

  printf '# Written by nvidia-update.sh step 1: the NVIDIA driver must not load until step 2 installs the new one.\n' > $BLOCK
  for m in nvidia nvidia_drm nvidia_modeset nvidia_uvm; do echo "install $m /bin/false" >> $BLOCK; done
  update-initramfs -u >/dev/null 2>&1
  echo "$latest" > $WAITING
  ok "the old driver won't load at the next boot"
  echo
  echo "Now:  reboot   (the GPU containers won't start this time - that's expected)"
  echo "Then: bash $0 install"
  ;;

install)
  [ -f $WAITING ] || die "step 1 didn't run (nothing waiting)"
  latest=$(cat $WAITING)
  grep -q "^nvidia " /proc/modules && die "the old driver is loaded - did you reboot after step 1?"
  echo "Step 2: installing $latest"
  rm -f $BLOCK                       # the installer itself needs to load the driver
  update-initramfs -u >/dev/null 2>&1
  sh "$(installer_of "$latest")" --silent --dkms --kernel-module-type=open --no-x-check --no-questions \
    || die "the installer failed (/var/log/nvidia-installer.log). The old driver loads again at the next reboot."
  modprobe nvidia && modprobe nvidia_modeset && modprobe nvidia_drm && modprobe nvidia_uvm && nvidia-modprobe -c0 -u
  systemctl start nvidia-persistence.service nvidia-persistenced.service 2>/dev/null
  [ "$(driver_now)" = "$latest" ] || die "installed, but nvidia-smi doesn't show $latest - look at dmesg"
  rm -f $WAITING
  ok "pve01 has $latest"

  # The containers that use the card didn't start at boot: give them the same driver and start them
  for ct in $(pct list | awk 'NR>1 {print $1}'); do
    uses_gpu "$ct" && pct config "$ct" | grep -q '^onboot: 1' && pct start "$ct" 2>/dev/null
  done
  sleep 20
  /usr/local/sbin/nvidia-sync
  for ct in $(pct list | awk 'NR>1 && $2=="running" {print $1}'); do uses_gpu "$ct" && pct reboot "$ct"; done
  ok "GPU containers updated and started"
  echo
  ls -l /dev/dri/by-path/ | grep render
  ;;

cancel)
  rm -f $BLOCK $WAITING
  update-initramfs -u >/dev/null 2>&1
  ok "cancelled - after the next reboot the old driver loads as always"
  ;;
*) echo "usage: $0 [install|cancel]"; exit 1 ;;
esac
