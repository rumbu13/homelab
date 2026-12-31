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
  elif [ -f /var/lib/nvidia-pending ] && [ "$(cat /var/lib/nvidia-pending)" = "$latest" ]; then
    echo "note=Ready: installed at the next reboot of pve01"
  elif [ "$installed" != "$latest" ]; then
    echo "note=Install prepares it; it goes in at the next reboot of pve01 ($stops restart then)"
  fi
}

# Whether the newest kernel has the driver too. Prints a warning when not: after a reboot there would be no graphics card.
check_driver_of_new_kernel() {
  local newest
  command -v dkms >/dev/null && dkms status 2>/dev/null | grep -q '^nvidia' || return 0
  newest=$(ls /boot/vmlinuz-* | sed 's#/boot/vmlinuz-##' | sort -V | tail -1)
  dkms status -k "$newest" | grep -q '^nvidia.*installed' || echo "No NVIDIA driver for kernel $newest: don't reboot yet, run  dkms autoinstall -k $newest"
}

# Prepares the newer driver; the install itself happens at the next reboot of pve01 (nvidia-boot.sh), before any
# container uses the card. Swapping it live crashed the card on 2026-12-31.
# Returns 0 when it is prepared, 2 if not. pve01 is never rebooted from here.
update_nvidia() {
  local installed latest file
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
  # Headers for the kernel running now and for the newest one: the reboot may start the newer kernel
  local newest_kernel
  newest_kernel=$(ls /boot/vmlinuz-* | sed 's#/boot/vmlinuz-##' | sort -V | tail -1)
  apt-get -y -qq install "proxmox-headers-$(uname -r)" "proxmox-headers-$newest_kernel" >/dev/null 2>&1 </dev/null

  install_boot_units
  echo "$latest" > /var/lib/nvidia-pending
  echo "✓ $latest is ready. It is installed at the next reboot of pve01, before the containers start."
  echo "  Reboot pve01 when it suits you (the GPU containers are restarted once more after that, automatically)."
}

# The two boot steps of nvidia-boot.sh. Written every time, so a change in the repo arrives with the next prepare.
install_boot_units() {
  install -m 755 "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/nvidia-boot.sh" /usr/local/sbin/nvidia-pending
  cat > /etc/systemd/system/nvidia-pending-host.service <<'UNIT'
[Unit]
Description=Install a prepared NVIDIA driver before the containers start
After=local-fs.target systemd-modules-load.service
Before=pve-guests.service nvidia-persistence.service nvidia-persistenced.service
ConditionPathExists=/var/lib/nvidia-pending
[Service]
Type=oneshot
TimeoutStartSec=20min
ExecStart=/usr/local/sbin/nvidia-pending host
[Install]
WantedBy=multi-user.target
UNIT
  cat > /etc/systemd/system/nvidia-pending-guests.service <<'UNIT'
[Unit]
Description=Bring the containers to the NVIDIA driver installed at boot
After=pve-guests.service network-online.target
ConditionPathExists=/var/lib/nvidia-pending-sync
[Service]
Type=oneshot
TimeoutStartSec=20min
ExecStart=/usr/local/sbin/nvidia-pending guests
[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
  systemctl enable nvidia-pending-host.service nvidia-pending-guests.service >/dev/null 2>&1
}
