#!/bin/bash
# setup-nut.sh - UPS (CyberPower OR1500, USB on pve02) -> clean shutdown of pve01 and pve02 on a long power cut.
#   pve02 = NUT server (reads the UPS), pve01 = client (configured over ssh from here, no copying).
#   Low battery is declared early: charge < 40 % or runtime < 3 min. Then pve01 shuts down first,
#   pve02 last, and the UPS cuts its outlets so everything boots again when power returns
#   (needs "AC BACK: Always On" / "After power loss: Power On" in both BIOSes).
#   Alerts to ntfy (home-alerts): on battery, power back, low battery, shutdown, UPS unreachable.
#   Home Assistant: Settings > Devices > Add > Network UPS Tools, host 192.168.1.144 (no login needed).
# Run as root on pve02:  bash pve02/setup-nut.sh      (safe to re-run)
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
T=6
step() { echo; echo "[$1/$T] $2"; }
ok()   { echo "      ✓ $1"; }
warn() { echo "      ! $1"; }
die()  { echo "      ✗ $1"; exit 1; }
PVE02=192.168.1.144

step 1 "Checking"
[ "$(id -u)" = 0 ] && [ "$(hostname)" = pve02 ] || die "run as root on pve02"
lsusb | grep -q "0764:" || die "CyberPower UPS not visible on USB (lsusb)"
ok "UPS on USB: $(lsusb | grep 0764: | cut -d' ' -f7-)"
ssh -n -o BatchMode=yes pve01 true 2>/dev/null && ok "ssh pve01 works" || warn "ssh pve01 not passwordless - pve01 part will be skipped"

step 2 "Installing NUT on pve02"
apt-get -y -qq install nut </dev/null >/dev/null && ok "nut installed"
PW=$(sed -n 's/^\s*password\s*=\s*//p' /etc/nut/upsd.users 2>/dev/null | head -1)
[ -n "$PW" ] || PW=$(head -c 300 /dev/urandom | tr -dc A-Za-z0-9 | head -c 24)

step 3 "Configuring pve02 as NUT server"
for f in nut.conf ups.conf upsd.conf upsd.users upsmon.conf; do [ -f /etc/nut/$f ] && cp -n /etc/nut/$f /etc/nut/$f.orig; done
echo "MODE=netserver" > /etc/nut/nut.conf
cat > /etc/nut/ups.conf <<'EOF'
[ups]
  driver = usbhid-ups
  port = auto
  vendorid = 0764
  desc = "CyberPower OR1500 (tech room)"
  ignorelb
  override.battery.charge.low = 40
  override.battery.runtime.low = 180
EOF
echo "LISTEN 0.0.0.0 3493" > /etc/nut/upsd.conf
printf '[upsmon]\n  password = %s\n  upsmon primary\n' "$PW" > /etc/nut/upsd.users
cat > /etc/nut/upsmon.conf <<EOF
MONITOR ups@localhost 1 upsmon $PW primary
MINSUPPLIES 1
SHUTDOWNCMD "/sbin/shutdown -h +0"
POWERDOWNFLAG /etc/killpower
HOSTSYNC 30
FINALDELAY 5
NOTIFYCMD /usr/local/bin/nut-ntfy
NOTIFYFLAG ONBATT SYSLOG+EXEC
NOTIFYFLAG ONLINE SYSLOG+EXEC
NOTIFYFLAG LOWBATT SYSLOG+EXEC
NOTIFYFLAG FSD SYSLOG+EXEC
NOTIFYFLAG SHUTDOWN SYSLOG+EXEC
NOTIFYFLAG COMMBAD SYSLOG+EXEC
NOTIFYFLAG COMMOK SYSLOG+EXEC
NOTIFYFLAG REPLBATT SYSLOG+EXEC
EOF
chown root:nut /etc/nut/*.conf /etc/nut/upsd.users; chmod 640 /etc/nut/*.conf /etc/nut/upsd.users
ok "server config written (low battery = charge < 40 % or runtime < 180 s)"

# ntfy alerts (token for the existing ntfy user 'kuma', which may write to home-alerts)
TOK=$(sed -n 's/^TOK=//p' /usr/local/bin/nut-ntfy 2>/dev/null)
[ -n "$TOK" ] || TOK=$(pct exec 162 -- docker exec ntfy ntfy token add kuma </dev/null 2>&1 | grep -oE "tk_[A-Za-z0-9]+" | head -1)
cat > /usr/local/bin/nut-ntfy <<EOF
#!/bin/sh
TOK=$TOK
case "\$NOTIFYTYPE" in ONBATT|LOWBATT|FSD|SHUTDOWN|COMMBAD|REPLBATT) P=high;; *) P=default;; esac
curl -s -m 5 -H "Authorization: Bearer \$TOK" -H "Title: UPS: \$NOTIFYTYPE" -H "Priority: \$P" -H "Tags: zap" \
  -d "\$1" http://192.168.10.162/home-alerts >/dev/null 2>&1
EOF
chmod 755 /usr/local/bin/nut-ntfy
[ -n "$TOK" ] && ok "ntfy alerts on" || warn "no ntfy token - alerts only in syslog"

step 4 "Starting and reading the UPS"
# USB access for the nut user (the UPS was plugged in before NUT was installed)
echo 'SUBSYSTEM=="usb", ATTR{idVendor}=="0764", MODE="0664", GROUP="nut"' > /etc/udev/rules.d/90-nut-ups.rules
udevadm control --reload-rules; udevadm trigger --subsystem-match=usb --action=add; sleep 2
upsdrvctl stop >/dev/null 2>&1
systemctl restart nut-driver-enumerator.service 2>/dev/null; sleep 2
systemctl restart nut-driver@ups nut-server nut-monitor; sleep 5
upsc ups@localhost >/dev/null 2>&1 || die "can't read the UPS - check: journalctl -u nut-server -u 'nut-driver@*' -n 30"
ok "status $(upsc ups@localhost ups.status 2>/dev/null) · charge $(upsc ups@localhost battery.charge 2>/dev/null)% · runtime $(upsc ups@localhost battery.runtime 2>/dev/null)s · load $(upsc ups@localhost ups.load 2>/dev/null)%"

step 5 "pve01 as NUT client (over ssh)"
if ssh -n -o BatchMode=yes pve01 true 2>/dev/null; then
  ssh -n pve01 "export PATH=/usr/sbin:/sbin:\$PATH
    apt-get -y -qq install nut-client >/dev/null
    echo MODE=netclient > /etc/nut/nut.conf
    printf 'MONITOR ups@$PVE02 1 upsmon $PW secondary\nMINSUPPLIES 1\nSHUTDOWNCMD \"/sbin/shutdown -h +0\"\nFINALDELAY 0\n' > /etc/nut/upsmon.conf
    chown root:nut /etc/nut/nut.conf /etc/nut/upsmon.conf; chmod 640 /etc/nut/nut.conf /etc/nut/upsmon.conf
    systemctl enable -q nut-monitor; systemctl restart nut-monitor; sleep 3
    echo \"pve01 sees: \$(upsc ups@$PVE02 ups.status 2>/dev/null)\"" | sed 's/^/      /'
  ok "pve01 shuts down first when the battery runs low"
else warn "skipped (no ssh to pve01)"; fi

step 6 "Summary"
cat <<EOF

  UPS:  $(upsc ups@localhost device.model 2>/dev/null) — $(upsc ups@localhost ups.status 2>/dev/null) (OL = on line power, OB = on battery)
  On a long cut: ntfy "UPS: ONBATT" -> at 40 % / 3 min left: pve01 shuts down, then pve02, then the UPS cuts power.
  When power returns, the UPS turns outlets back on -> set in BIOS:  pve01 "AC BACK: Always On",
  pve02 (M720q) "After Power Loss: Power On". Otherwise they stay off.
  Home Assistant: Settings > Devices & services > Add > Network UPS Tools > host 192.168.1.144, port 3493.
  Safe test: unplug the UPS from the wall for ~20 s -> phone gets "UPS: ONBATT", then "UPS: ONLINE".
EOF
