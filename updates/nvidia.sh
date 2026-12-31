#!/bin/bash
# nvidia.sh - the NVIDIA driver of pve01 and of every container with the tag "gpu", as one update: pve01-nvidia.
# Both sides must have the same version, otherwise the graphics card doesn't work in the containers.
# Read by lib.sh, not run on its own. The containers get their part from nvidia-sync (pve01/ai/setup-nvidia.sh).

DRIVERS=/srv/shared/drivers      # nvidia-sync takes the installer from here too. The old ones stay, to go back.
NVIDIA=https://download.nvidia.com/XFree86/Linux-x86_64
GPU_IS_BUSY=50                   # in %

driver_of_host() { nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null </dev/null | head -1; }
driver_of_ct()   { pct exec "$1" -- sh -c 'nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1' </dev/null; }
installer_of()   { echo "$DRIVERS/NVIDIA-Linux-x86_64-$1.run"; }

# The running containers that use the NVIDIA card: the tag "gpu", or an NVIDIA device in their settings.
# (Not only the tag: a container that uses the card without it, such as Emby or Frigate for video, keeps the
# driver busy, and then it can't be replaced.)
gpu_containers() {
  local ct
  for ct in $(pct list | awk 'NR>1 && $2=="running" {print $1}'); do
    pct config "$ct" | grep -qE '^tags:.*\bgpu\b|/dev/nvidia|renderD129' && echo "$ct"
  done
}

name_of_ct() { echo "${FRIENDLY[pve01-$1]:-$(pct config "$1" | awk '/^hostname:/ {print $2}')}"; }

# NVIDIA says in latest.txt which one is recommended, but not every server of NVIDIA has the same copy. So the folder
# is read too, for a newer one of the same branch. Another branch is only offered when latest.txt says it.
newest_driver() {   # newest_driver <installed>
  local recommended
  recommended=$(curl -fsS -m 20 $NVIDIA/latest.txt | awk 'NR==1 {print $1}')
  [ -n "$recommended" ] || return 1
  { echo "$1"; echo "$recommended"; curl -fsS -m 20 $NVIDIA/ | grep -oE "\b(${1%%.*}|${recommended%%.*})(\.[0-9]+)+\b"; } | sort -V | tail -1
}

# Prints the lines installed=..., latest=... and note=...
check_nvidia() {
  local installed latest ct version stops="" different=""
  installed=$(driver_of_host)
  [ -n "$installed" ] && latest=$(newest_driver "$installed") || return 1

  for ct in $(gpu_containers); do
    stops+="${stops:+, }$(name_of_ct "$ct")"
    version=$(driver_of_ct "$ct")
    [ "$version" = "$installed" ] || different+="${different:+, }$(name_of_ct "$ct") (${version:-none})"
  done
  echo "installed=$installed"
  echo "latest=$latest"
  if [ -n "$different" ]; then
    echo "note=Another version in $different. nvidia-sync puts it right."
  elif [ "$installed" != "$latest" ]; then
    echo "note=Stops for about 15 minutes: $stops"
  fi
}

# Whether the newest kernel has the driver too. Prints a warning when not: after a reboot there would be no graphics card.
check_driver_of_new_kernel() {
  local newest
  command -v dkms >/dev/null && dkms status 2>/dev/null | grep -q '^nvidia' || return 0
  newest=$(ls /boot/vmlinuz-* | sed 's#/boot/vmlinuz-##' | sort -V | tail -1)
  dkms status -k "$newest" | grep -q '^nvidia.*installed' || echo "No NVIDIA driver for kernel $newest: don't reboot yet, run  dkms autoinstall -k $newest"
}

# Somebody works on it now: a training, a film
gpu_is_busy() {
  local load
  for _ in 1 2 3 4; do
    load=$(nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits </dev/null | head -1)
    [ "${load:-0}" -ge $GPU_IS_BUSY ] || return 1
    sleep 3
  done
}

unload_driver() {
  local module
  systemctl stop nvidia-persistence.service nvidia-persistenced.service 2>/dev/null
  nvidia-smi -pm 0 >/dev/null 2>&1 </dev/null
  for module in nvidia_uvm nvidia_drm nvidia_modeset nvidia; do
    ! grep -q "^$module " /proc/modules || rmmod $module || return 1
  done
}

# All four modules, as at boot. Without nvidia_drm there is no /dev/dri/renderD129, and a container that
# uses it for video doesn't start.
load_driver() {
  modprobe nvidia && modprobe nvidia_modeset && modprobe nvidia_drm && modprobe nvidia_uvm && nvidia-modprobe -c0 -u </dev/null
  systemctl start nvidia-persistence.service nvidia-persistenced.service 2>/dev/null
}

install_on_host() {   # install_on_host <version>
  sh "$(installer_of "$1")" --silent --dkms --kernel-module-type=open --no-x-check --no-questions </dev/null \
    && load_driver && [ "$(driver_of_host)" = "$1" ]
}

# Returns 0 on success, 2 if it failed. The last lines say how it is now.
update_nvidia() {
  local installed latest file containers ct newest failed="" result=0
  installed=$(driver_of_host)
  latest=$(field "$(check_nvidia)" latest)
  [ -n "$latest" ] && [ "$latest" != "$installed" ] || { echo "✗ There is no newer driver"; return 2; }

  echo "Downloading $latest..."
  mkdir -p $DRIVERS
  [ -f "$(installer_of "$installed")" ] || cp "/root/nvidia/$(basename "$(installer_of "$installed")")" $DRIVERS/ 2>/dev/null \
    || { echo "✗ The installer of $installed isn't in $DRIVERS, so there is no way back. Nothing was changed."; return 2; }
  file=$(installer_of "$latest")
  [ -f "$file" ] || { curl -fsS -o "$file.part" "$NVIDIA/$latest/$(basename "$file")" && mv "$file.part" "$file"; } \
    || { rm -f "$file.part"; echo "✗ It can't be downloaded. Nothing was changed."; return 2; }
  chmod 755 "$file"
  sh "$file" --check >/dev/null </dev/null || { rm -f "$file"; echo "✗ The download is damaged. Nothing was changed."; return 2; }
  apt-get -y -qq install "proxmox-headers-$(uname -r)" >/dev/null 2>&1 </dev/null

  if gpu_is_busy; then
    echo "✗ The graphics card is working now, a training or a film. Nothing was changed, try again later."
    return 2
  fi

  containers=$(gpu_containers)
  for ct in $containers; do
    echo "Stopping $(name_of_ct "$ct")..."
    pct shutdown "$ct" --timeout 90 >/dev/null 2>&1 </dev/null || pct stop "$ct" </dev/null
  done

  if ! unload_driver; then
    echo "Still in use by: $(fuser /dev/nvidia* 2>/dev/null | xargs -r ps -o comm= -p | sort -u | xargs)"
    echo "✗ The old driver can't be unloaded. Nothing was changed."
    load_driver
    result=2
  elif install_on_host "$latest"; then
    echo "✓ pve01 has $latest"
    newest=$(ls /boot/vmlinuz-* | sed 's#/boot/vmlinuz-##' | sort -V | tail -1)
    [ "$newest" = "$(uname -r)" ] || dkms autoinstall -k "$newest" >/dev/null 2>&1 </dev/null
    check_driver_of_new_kernel
  else
    echo "✗ $latest doesn't work on pve01 (/var/log/nvidia-installer.log). Going back to $installed..."
    unload_driver
    install_on_host "$installed" && echo "pve01 has $installed again" || echo "✗ $installed doesn't work either. Look at pve01."
    result=2
  fi

  for ct in $containers; do pct start "$ct" </dev/null; done
  [ $result = 0 ] || { echo "The containers run again."; return $result; }

  sleep 15
  /usr/local/sbin/nvidia-sync </dev/null
  for ct in $containers; do
    # What runs in it was started with the old one
    pct reboot "$ct" </dev/null
  done
  sleep 20
  for ct in $containers; do
    if [ "$(driver_of_ct "$ct")" = "$latest" ]; then echo "✓ $(name_of_ct "$ct")"; else failed+="${failed:+, }$(name_of_ct "$ct")"; fi
  done
  [ -z "$failed" ] || { echo "✗ pve01 has $latest, but not: $failed. Try  nvidia-sync  on pve01."; return 2; }
  echo "✓ $latest everywhere"
}
