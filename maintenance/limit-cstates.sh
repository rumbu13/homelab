#!/bin/bash
# limit-cstates.sh - stop pve01's idle hard freezes without a BIOS trip: keep the CPU out of deep idle states.
#   Adds intel_idle.max_cstate=1 to the kernel command line (systemd-boot or GRUB, whichever this host uses).
#   Cost: ~10-20 W more at idle. Undo: run with 'undo'. Takes effect after a reboot (which also activates
#   the hardware watchdog set up by setup-watchdog.sh).
# Run as root on pve01:  bash maintenance/limit-cstates.sh   then reboot
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
OPT="intel_idle.max_cstate=1"
ok()  { echo "  ✓ $1"; }
die() { echo "  ✗ $1"; exit 1; }
[ "$(id -u)" = 0 ] || die "run as root"

if [ -f /etc/kernel/cmdline ] && proxmox-boot-tool status 2>/dev/null | grep -qi "systemd-boot\|uefi"; then
  F=/etc/kernel/cmdline; cp $F $F.before-cstates
  if [ "${1:-}" = undo ]; then sed -i "s/ $OPT//" $F; else grep -q "$OPT" $F || sed -i "1s/\$/ $OPT/" $F; fi
  proxmox-boot-tool refresh >/dev/null && ok "systemd-boot: $(cat $F)"
else
  F=/etc/default/grub; cp $F $F.before-cstates
  if [ "${1:-}" = undo ]; then sed -i "s/ $OPT//" $F
  else grep -q "$OPT" $F || sed -i "s/^GRUB_CMDLINE_LINUX_DEFAULT=\"\(.*\)\"/GRUB_CMDLINE_LINUX_DEFAULT=\"\1 $OPT\"/" $F; fi
  update-grub >/dev/null 2>&1; proxmox-boot-tool refresh >/dev/null 2>&1
  ok "GRUB: $(grep ^GRUB_CMDLINE_LINUX_DEFAULT $F)"
fi
echo
echo "  Now reboot:  reboot"
echo "  After reboot check:  cat /proc/cmdline | grep -o $OPT   and   wdctl | head -3   (should say iTCO_wdt)"
