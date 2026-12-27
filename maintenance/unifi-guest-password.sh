#!/bin/bash
# unifi-guest-password.sh - make the guest WiFi a plain password network: WPA2 + password, no portal, no vouchers.
#   Touches only the WiFi network(s) marked "guest". Your main WiFi is not changed.
#   Shows what it found and asks before changing anything. You type the new password (it's not stored).
#   The previous guest WiFi settings are saved root-only in /root/unifi-guest-backup-<date>.json.
# Run as root on pve01:  bash maintenance/unifi-guest-password.sh
set -u
UDM=https://192.168.1.1; CF=/root/.homelab-admin
ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1"; exit 1; }
command -v jq >/dev/null || apt-get -y -qq install jq >/dev/null
. $CF 2>/dev/null; [ -n "${UNIFI_USER:-}" ] || die "no UniFi login in $CF"

CJ=$(mktemp); trap 'rm -f $CJ' EXIT
CSRF=$(curl -sk -c $CJ -D - -o /dev/null -H 'Content-Type: application/json' \
       -d "$(jq -nc --arg u "$UNIFI_USER" --arg p "$UNIFI_PASS" '{username:$u,password:$p}')" $UDM/api/auth/login \
       | awk -F': ' 'tolower($1)=="x-csrf-token"{print $2}' | tr -d '\r')
[ -n "$CSRF" ] || die "UniFi login failed"
API=$UDM/proxy/network/api/s/default
H=(-b $CJ -H "x-csrf-token: $CSRF" -H 'Content-Type: application/json')

echo "[1/4] Finding the guest WiFi"
WLANS=$(curl -sk "${H[@]}" $API/rest/wlanconf)
GUEST=$(echo "$WLANS" | jq -c '[.data[] | select(.is_guest==true)]')
COUNT=$(echo "$GUEST" | jq length)
[ "$COUNT" -gt 0 ] || die "no WiFi network is marked as guest - nothing changed"
echo "$GUEST" | jq -r '.[] | "      \(.name): security \(.security), enabled \(.enabled)"'
PORTAL=$(curl -sk "${H[@]}" $API/get/setting | jq -c '.data[] | select(.key=="guest_access")')
echo "      guest portal: $(echo "$PORTAL" | jq -r '.portal_enabled'), vouchers: $(echo "$PORTAL" | jq -r '.voucher_enabled // false')"

echo
echo "  Will change: the WiFi above -> WPA2 + your new password, device isolation on;"
echo "               guest portal (and so vouchers) -> off. Main WiFi untouched."
read -r -p "  Go ahead? (yes/no) " A; [ "$A" = yes ] || die "stopped, nothing changed"
read -r -s -p "  New guest WiFi password (8+ characters): " P1; echo
read -r -s -p "  Same again: " P2; echo
[ "$P1" = "$P2" ] || die "the two passwords differ - nothing changed"
[ ${#P1} -ge 8 ] || die "at least 8 characters - nothing changed"

echo "[2/4] Saving the current settings"
B=/root/unifi-guest-backup-$(date +%F_%H%M).json
umask 077; echo "{\"wlans\": $GUEST, \"guest_access\": $PORTAL}" > $B; umask 022
ok "saved in $B"

echo "[3/4] Guest WiFi -> WPA2 + password"
for id in $(echo "$GUEST" | jq -r '.[]._id'); do
  BODY=$(echo "$GUEST" | jq -c --arg id "$id" --arg p "$P1" '.[] | select(._id==$id)
          | .security="wpapsk" | .wpa_mode="wpa2" | .wpa_enc="ccmp" | .x_passphrase=$p | .l2_isolation=true')
  R=$(curl -sk -X PUT "${H[@]}" $API/rest/wlanconf/$id -d "$BODY")
  echo "$R" | jq -e '.meta.rc=="ok"' >/dev/null && ok "$(echo "$BODY" | jq -r .name) now asks for the password" \
    || { echo "$R" | head -c 300; echo; die "UniFi refused - the old settings are unchanged"; }
done
unset P1 P2

echo "[4/4] Guest portal -> off"
R=$(curl -sk -X PUT "${H[@]}" $API/set/setting/guest_access -d '{"portal_enabled":false}')
if echo "$R" | jq -e '.meta.rc=="ok"' >/dev/null; then
  ok "portal and vouchers off"
else
  echo "      ! UniFi didn't accept turning the portal off here (newer versions keep it elsewhere)."
  echo "        Do it by hand: UniFi > Settings > Hotspot (or Guest Hotspot) > Landing Page / Portal: off"
fi

echo
echo "Done. Guests: join the guest WiFi with the password - no page, no code."
echo "QR code: UniFi app > the guest WiFi > share / QR. Print it for the fridge."
echo "Devices already on the guest WiFi will need the new password once."
