#!/bin/bash
# nvidia-update.sh - put a new NVIDIA driver on pve01, by hand.
#   The old driver can't be unloaded once loaded (that hung pve01), and a modprobe block was bypassed at boot
#   (2027-01-02). So the kernel itself is told not to load it for one boot (module_blacklist= on the kernel line),
#   the new driver is installed while nothing has the card, and the next boot loads it.
#
#   1.  bash maintenance/nvidia-update.sh           downloads + checks it, sets the one-boot block     -> reboot
#   2.  bash maintenance/nvidia-update.sh install   removes the block, installs the new driver          -> reboot
#   3.  bash maintenance/nvidia-update.sh finish    same driver in the GPU containers, restarts them
#   The GPU containers (Ollama, ComfyUI, Forge...) don't start between 1 and 3.
#   Changed your mind after 1?   bash maintenance/nvidia-update.sh cancel   (then reboot)
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
DRIVERS=/srv/shared/drivers
NVIDIA=https://download.nvidia.com/XFree86/Linux-x86_64
BLOCKED="module_blacklist=nvidia,nvidia_drm,nvidia_modeset,nvidia_uvm"
OLD_BLOCK=/etc/modprobe.d/nvidia-update-block.conf   # the earlier way, removed if still there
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

  [ -f $OLD_BLOCK ] && { rm -f $OLD_BLOCK; update-initramfs -u >/dev/null 2>&1; }
  grep -q "$BLOCKED" /etc/default/grub || sed -i "s/^GRUB_CMDLINE_LINUX_DEFAULT=\"\(.*\)\"/GRUB_CMDLINE_LINUX_DEFAULT=\"\1 $BLOCKED\"/" /etc/default/grub
  update-grub >/dev/null 2>&1
  grep -q "$BLOCKED" /boot/grub/grub.cfg || die "the block didn't get into the boot menu - nothing else was changed"
  echo "$latest" > $WAITING
  ok "the kernel won't load the NVIDIA driver at the next boot"
  echo
  echo "Now:  reboot   (the GPU containers won't start this time - that's expected)"
  echo "Then: bash $0 install"
  ;;

install)
  [ -f $WAITING ] || die "step 1 didn't run (nothing waiting)"
  latest=$(cat $WAITING)
  grep -q "^nvidia " /proc/modules && die "the NVIDIA driver is loaded - reboot after step 1 first"
  grep -q "module_blacklist=nvidia" /proc/cmdline || die "this boot wasn't started with the block - reboot after step 1 first"
  echo "Step 2: installing $latest"
  # The block must not be there at the next boot, which should load the new driver
  sed -i "s/ $BLOCKED//" /etc/default/grub
  update-grub >/dev/null 2>&1
  # The kernel refuses to load it in this boot, so the installer only builds and installs it
  sh "$(installer_of "$latest")" --silent --dkms --kernel-module-type=open --no-x-check --no-questions --skip-module-load \
    || die "the installer failed (/var/log/nvidia-installer.log). The block is removed: the next boot loads what is installed."
  echo "finish" > $WAITING
  ok "$latest installed; it loads at the next boot"
  echo
  echo "Now:  reboot"
  echo "Then: bash $0 finish"
  ;;

finish)
  [ "$(cat $WAITING 2>/dev/null)" = finish ] || die "step 2 didn't run"
  now=$(driver_now); [ -n "$now" ] || die "no NVIDIA driver is loaded - look at: dmesg | grep -i nvrm"
  ok "pve01 runs $now"
  # The containers that use the card didn't start at boot: start them, give them the same driver, restart them
  for ct in $(pct list | awk 'NR>1 {print $1}'); do
    uses_gpu "$ct" && pct config "$ct" | grep -q '^onboot: 1' && pct start "$ct" 2>/dev/null
  done
  sleep 20
  /usr/local/sbin/nvidia-sync
  for ct in $(pct list | awk 'NR>1 && $2=="running" {print $1}'); do uses_gpu "$ct" && pct reboot "$ct"; done
  rm -f $WAITING
  ok "GPU containers updated and started"
  ls -l /dev/dri/by-path/ | grep render
  ;;

cancel)
  rm -f $OLD_BLOCK $WAITING
  sed -i "s/ $BLOCKED//" /etc/default/grub
  update-grub >/dev/null 2>&1; update-initramfs -u >/dev/null 2>&1
  ok "cancelled - after the next reboot the old driver loads as always"
  ;;
*) echo "usage: $0 [install|finish|cancel]"; exit 1 ;;
esac
