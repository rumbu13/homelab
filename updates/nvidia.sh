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
    echo "note=By hand, in a maintenance window: maintenance/nvidia-update.sh ($stops stop for it)"
  fi
}

# Whether the newest kernel has the driver too. Prints a warning when not: after a reboot there would be no graphics card.
check_driver_of_new_kernel() {
  local newest
  command -v dkms >/dev/null && dkms status 2>/dev/null | grep -q '^nvidia' || return 0
  newest=$(ls /boot/vmlinuz-* | sed 's#/boot/vmlinuz-##' | sort -V | tail -1)
  dkms status -k "$newest" | grep -q '^nvidia.*installed' || echo "No NVIDIA driver for kernel $newest: don't reboot yet, run  dkms autoinstall -k $newest"
}

# Install does nothing to the driver: on pve01 the old driver can't be unloaded, neither live nor at boot (both hung
# the machine on 2026-12-31). A new driver is put in by hand, in a maintenance window: maintenance/nvidia-update.sh.
# Returns 2, so the update shows as "not done" with this explanation.
update_nvidia() {
  local latest
  latest=$(field "$(check_nvidia)" latest)
  echo "✗ The NVIDIA driver is not updated automatically (it hung pve01 twice)."
  echo "  To put in ${latest:-the new driver}, on pve01 when a short break is OK:  bash ~/homelab/maintenance/nvidia-update.sh"
  return 2
}
