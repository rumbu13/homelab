#!/bin/bash
# add-portforward.sh - open one port from the internet to one LAN address on the UDM (TCP + UDP).
#   Uses the same UniFi login as add-site.sh (/root/.homelab-admin). Does nothing if the rule already exists.
# Usage (root on pve01):  bash maintenance/add-portforward.sh <name> <ip> <port>
#   e.g.  bash maintenance/add-portforward.sh private-torrent 192.168.10.129 6667
set -u
NAME=${1:-}; IP=${2:-}; PORT=${3:-}
[ -n "$NAME" ] && [ -n "$IP" ] && [ -n "$PORT" ] || { echo "usage: $0 <name> <ip> <port>"; exit 1; }
UDM=https://192.168.1.1; CF=/root/.homelab-admin
ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1"; exit 1; }
command -v jq >/dev/null || apt-get -y -qq install jq >/dev/null
[ -f $CF ] && . $CF
[ -n "${UNIFI_USER:-}" ] || die "no UniFi login in $CF - run maintenance/add-site.sh once first"

CJ=$(mktemp); trap 'rm -f $CJ' EXIT
CSRF=$(curl -sk -c $CJ -D - -o /dev/null -H 'Content-Type: application/json' \
       -d "$(jq -nc --arg u "$UNIFI_USER" --arg p "$UNIFI_PASS" '{username:$u,password:$p}')" $UDM/api/auth/login \
       | awk -F': ' 'tolower($1)=="x-csrf-token"{print $2}' | tr -d '\r')
[ -n "$CSRF" ] || die "UniFi login failed"
API=$UDM/proxy/network/api/s/default/rest/portforward

if curl -sk -b $CJ $API | jq -e --arg p "$PORT" '.data | map(select(.dst_port==$p)) | length > 0' >/dev/null; then
  ok "a port forward for $PORT already exists - left as it is"
  exit 0
fi

R=$(curl -sk -b $CJ -H "x-csrf-token: $CSRF" -H 'Content-Type: application/json' $API \
     -d "$(jq -nc --arg n "$NAME" --arg ip "$IP" --arg p "$PORT" '{
          name:$n, enabled:true, src:"any", dst_port:$p, fwd:$ip, fwd_port:$p,
          proto:"tcp_udp", log:false, pfwd_interface:"wan"}')")
echo "$R" | jq -e '.meta.rc=="ok"' >/dev/null && ok "port $PORT (TCP+UDP) from the internet -> $IP:$PORT" \
  || { echo "$R" | head -c 300; echo; die "UniFi refused - add it by hand: Settings > Routing > Port Forwarding"; }
