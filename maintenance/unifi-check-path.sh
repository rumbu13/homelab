#!/bin/bash
# unifi-check-path.sh - READ ONLY: can <source IP> reach <destination IP> through the UniFi zone firewall?
#   Shows the zone of each network and every policy from the source zone to the destination zone, in order.
#   Changes nothing. Uses the UniFi login saved by add-site.sh.
# Run as root on pve01:  bash maintenance/unifi-check-path.sh 192.168.3.54 192.168.10.166
set -u
SRC=${1:?source IP}; DST=${2:?destination IP}
UDM=https://192.168.1.1; CF=/root/.homelab-admin
command -v jq >/dev/null || apt-get -y -qq install jq >/dev/null
. $CF 2>/dev/null; [ -n "${UNIFI_USER:-}" ] || { echo "no UniFi login in $CF"; exit 1; }

CJ=$(mktemp); trap 'rm -f $CJ' EXIT
curl -sk -c $CJ -o /dev/null -H 'Content-Type: application/json' \
  -d "$(jq -nc --arg u "$UNIFI_USER" --arg p "$UNIFI_PASS" '{username:$u,password:$p}')" $UDM/api/auth/login
V1=$UDM/proxy/network/api/s/default
V2=$UDM/proxy/network/v2/api/site/default

# The network (VLAN) an IP belongs to: compare the first three numbers with each network's subnet (all are /24 here)
NETS=$(curl -sk -b $CJ $V1/rest/networkconf)
net_of() { echo "$NETS" | jq -r --arg p "${1%.*}." '.data[] | select((.ip_subnet // "") | startswith($p)) | "\(._id) \(.name)"' | head -1; }
read -r SNET SNAME <<< "$(net_of $SRC)"; read -r DNET DNAME <<< "$(net_of $DST)"
echo "Source:      $SRC  network '$SNAME'"
echo "Destination: $DST  network '$DNAME'"
[ -n "${SNET:-}" ] && [ -n "${DNET:-}" ] || { echo "a network was not found"; exit 1; }

ZONES=$(curl -sk -b $CJ $V2/firewall/zone)
zone_of() { echo "$ZONES" | jq -r --arg n "$1" '.[] | select(.network_ids | index($n)) | "\(._id) \(.name)"' | head -1; }
read -r SZ SZN <<< "$(zone_of $SNET)"; read -r DZ DZN <<< "$(zone_of $DNET)"
echo "Zones:       '$SZN' -> '$DZN'"
[ "$SZ" = "$DZ" ] && echo "             (same zone)"

echo
echo "Policies from '$SZN' to '$DZN', in the order UniFi checks them (first match wins):"
curl -sk -b $CJ $V2/firewall-policies | jq -r --arg s "$SZ" --arg d "$DZ" '
  map(select(.source.zone_id==$s and .destination.zone_id==$d)) | sort_by(.index) | .[] |
  "  [\(.index)] \(if .enabled then "on " else "off" end) \(.action | ascii_upcase)  \(.name)" +
  "   src: \(.source.matching_target // "ANY") \((.source.ips // []) | join(","))" +
  "   dst: \(.destination.matching_target // "ANY") \((.destination.ips // []) | join(",")) port \(.destination.port // "any")" +
  "\(if .predefined then "   (built-in)" else "" end)"'
