#!/bin/bash
# setup-watchdog.sh - auto-reboot pve01 when it freezes, instead of waiting for someone to hold the power button.
#   Uses the Intel chipset hardware watchdog (iTCO_wdt) through Proxmox's own watchdog-mux:
#   watchdog-mux feeds it every second; if the kernel freezes, nobody feeds it and the board resets itself (~10-60 s).
#   Also: reboot 10 s after a kernel panic (default is to hang forever).
# Run as root on pve01:  bash maintenance/setup-watchdog.sh   (needs one reboot to take effect)
set -u
T=5
step() { echo; echo "[$1/$T] $2"; }
ok()   { echo "      ✓ $1"; }
warn() { echo "      ! $1"; }
die()  { echo "      ✗ $1"; exit 1; }

step 1 "Checking"
[ "$(id -u)" = 0 ] || die "run as root"
command -v pveversion >/dev/null || die "not a Proxmox host"
ok "$(hostname), $(pveversion | cut -d/ -f2)"

step 2 "Testing the chipset watchdog (iTCO_wdt)"
export PATH=/usr/sbin:/sbin:$PATH          # 'su' without '-' leaves /usr/sbin out of PATH
modprobe i2c_i801 2>/dev/null; modprobe iTCO_wdt 2>/dev/null; sleep 1
if grep -qi itco /sys/class/watchdog/*/identity 2>/dev/null; then
  ok "iTCO_wdt available: $(grep -il itco /sys/class/watchdog/*/identity | head -1 | cut -d/ -f5) ($(cat $(grep -il itco /sys/class/watchdog/*/identity | head -1)))"
else
  journalctl -k -b --no-pager | grep -iE "itco|no_reboot" | tail -3 | sed 's/^/      /'
  die "no usable chipset watchdog (often 'NO_REBOOT' = disabled by BIOS) - nothing changed"
fi

step 3 "Telling Proxmox's watchdog-mux to use it (/etc/default/pve-ha-manager)"
F=/etc/default/pve-ha-manager
touch $F; cp $F $F.before-watchdog
[ -n "$(tail -c1 $F)" ] && echo >> $F      # the stock file has no final newline
if grep -q "^WATCHDOG_MODULE=" $F; then sed -i "s/^WATCHDOG_MODULE=.*/WATCHDOG_MODULE=iTCO_wdt/" $F
else echo "WATCHDOG_MODULE=iTCO_wdt" >> $F; fi
ok "WATCHDOG_MODULE=iTCO_wdt (backup: $F.before-watchdog)"

step 4 "Reboot automatically 10 s after a kernel panic"
echo "kernel.panic = 10" > /etc/sysctl.d/90-panic-reboot.conf
sysctl -q -p /etc/sysctl.d/90-panic-reboot.conf && ok "kernel.panic = 10"

step 5 "Summary"
cat <<EOF

  Done. Takes effect after the next reboot of $(hostname).
  After rebooting, check:   wdctl          -> should show iTCO_wdt with a timeout
                            systemctl status watchdog-mux   -> active (running)
  Undo:  cp $F.before-watchdog $F; rm /etc/sysctl.d/90-panic-reboot.conf; reboot
EOF
