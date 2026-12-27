#!/bin/bash
# unifi-wifi-show.sh - READ ONLY: shows the WiFi networks and the guest portal settings of the UDM.
#   Changes nothing. Never prints WiFi passwords. Uses the UniFi login saved by add-site.sh.
# Run as root on pve01:  bash maintenance/unifi-wifi-show.sh
set -u
UDM=https://192.168.1.1; CF=/root/.homelab-admin
command -v jq >/dev/null || apt-get -y -qq install jq >/dev/null
. $CF 2>/dev/null; [ -n "${UNIFI_USER:-}" ] || { echo "no UniFi login in $CF"; exit 1; }

CJ=$(mktemp); trap 'rm -f $CJ' EXIT
curl -sk -c $CJ -o /dev/null -H 'Content-Type: application/json' \
  -d "$(jq -nc --arg u "$UNIFI_USER" --arg p "$UNIFI_PASS" '{username:$u,password:$p}')" $UDM/api/auth/login
API=$UDM/proxy/network/api/s/default

echo "== Network version"
curl -sk -b $CJ $UDM/proxy/network/api/s/default/stat/sysinfo | jq -r '.data[0].version // "?"'

echo; echo "== WiFi networks (passwords left out)"
curl -sk -b $CJ $API/rest/wlanconf | jq -r '.data[] | {name, enabled, security, wpa_mode, is_guest,
  networkconf_id, l2_isolation, hotspot: (.hotspot2conf_enabled // null), guest_portal: (.guest_portal // null)}'

echo; echo "== Networks marked guest / hotspot"
curl -sk -b $CJ $API/rest/networkconf | jq -r '.data[] | select(.purpose=="guest" or (.name|test("guest";"i")))
  | {name, purpose, vlan, ip_subnet}'

echo; echo "== Guest portal / hotspot settings"
curl -sk -b $CJ $API/get/setting | jq -r '.data[] | select(.key=="guest_access")
  | {portal_enabled, auth, expire, expire_unit, voucher_enabled, password_enabled, redirect_enabled, restricted_subnet}'
