#!/bin/bash
# add-site.sh - give an internal service a name, in one command:
#   UniFi DNS:  <name>.home.rumbu.ro  A      <ip>
#               <name>.rumbu.ro       CNAME  proxy.rumbu.ro
#   NPM:        https://<name>.rumbu.ro -> http://<ip>:<port>  (Local LAN access list, wildcard cert, websockets)
#   Not reachable from outside (no public DNS record is created).
# Logins: asked once, then kept root-only in /root/.homelab-admin so next time it asks nothing.
# Usage (root on pve01):  bash maintenance/add-site.sh books 192.168.10.128 8083
set -u
NAME=${1:-}; IP=${2:-}; PORT=${3:-}
[ -n "$NAME" ] && [ -n "$IP" ] && [ -n "$PORT" ] || { echo "usage: $0 <name> <ip> <port>"; exit 1; }
NPM=http://192.168.10.119:81; UDM=https://192.168.1.1; CF=/root/.homelab-admin
ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1"; exit 1; }
command -v jq >/dev/null || apt-get -y -qq install jq >/dev/null

[ -f $CF ] && . $CF
if [ -z "${UNIFI_USER:-}" ] || [ -z "${NPM_USER:-}" ]; then
  echo "First run: logins are saved root-only in $CF (local UniFi admin, not the Ubiquiti cloud account)."
  read -r -p "  UniFi username: " UNIFI_USER; read -r -s -p "  UniFi password: " UNIFI_PASS; echo
  read -r -p "  NPM e-mail: " NPM_USER;       read -r -s -p "  NPM password: " NPM_PASS; echo
  umask 077; printf 'UNIFI_USER=%q\nUNIFI_PASS=%q\nNPM_USER=%q\nNPM_PASS=%q\n' "$UNIFI_USER" "$UNIFI_PASS" "$NPM_USER" "$NPM_PASS" > $CF
fi

echo "[1/3] UniFi DNS"
CJ=$(mktemp); trap 'rm -f $CJ' EXIT
CSRF=$(curl -sk -c $CJ -D - -o /dev/null -H 'Content-Type: application/json' \
       -d "$(jq -nc --arg u "$UNIFI_USER" --arg p "$UNIFI_PASS" '{username:$u,password:$p}')" $UDM/api/auth/login \
       | awk -F': ' 'tolower($1)=="x-csrf-token"{print $2}' | tr -d '\r')
[ -n "$CSRF" ] || die "UniFi login failed (wrong login? delete $CF and run again)"
LIST=$(curl -sk -b $CJ $UDM/proxy/network/v2/api/site/default/static-dns)
add_dns() { # key type value
  echo "$LIST" | jq -e --arg k "$1" 'map(select(.key==$k)) | length > 0' >/dev/null && { ok "$1 already exists"; return; }
  curl -sk -b $CJ -H "x-csrf-token: $CSRF" -H 'Content-Type: application/json' \
    -d "$(jq -nc --arg k "$1" --arg t "$2" --arg v "$3" '{key:$k,record_type:$t,value:$v,enabled:true}')" \
    $UDM/proxy/network/v2/api/site/default/static-dns | jq -e '._id' >/dev/null && ok "$1 $2 $3" || echo "      ✗ $1 failed"
}
add_dns $NAME.home.rumbu.ro A $IP
add_dns $NAME.rumbu.ro CNAME proxy.rumbu.ro

echo "[2/3] NPM proxy host"
TOK=$(curl -s -H 'Content-Type: application/json' -d "$(jq -nc --arg u "$NPM_USER" --arg p "$NPM_PASS" '{identity:$u,secret:$p}')" $NPM/api/tokens | jq -r '.token // empty')
[ -n "$TOK" ] || die "NPM login failed (wrong login? delete $CF and run again)"
H=(-H "Authorization: Bearer $TOK" -H 'Content-Type: application/json')
if curl -s "${H[@]}" $NPM/api/nginx/proxy-hosts | jq -e --arg d "$NAME.rumbu.ro" 'map(select(.domain_names|index($d))) | length > 0' >/dev/null; then
  ok "$NAME.rumbu.ro already exists in NPM"
else
  ACL=$(curl -s "${H[@]}" $NPM/api/nginx/access-lists | jq -r 'map(select(.name|test("local";"i")))[0].id // empty')
  CERT=$(curl -s "${H[@]}" $NPM/api/nginx/proxy-hosts | jq -r 'map(select(.domain_names|index("ha.rumbu.ro")))[0].certificate_id // empty')
  [ -n "$ACL" ] && [ -n "$CERT" ] || die "could not find the Local LAN access list or the wildcard certificate"
  R=$(curl -s "${H[@]}" $NPM/api/nginx/proxy-hosts -d "$(jq -nc --arg d "$NAME.rumbu.ro" --arg ip "$IP" --argjson port $PORT --argjson acl $ACL --argjson cert $CERT '{
      domain_names:[$d], forward_scheme:"http", forward_host:$ip, forward_port:$port,
      access_list_id:$acl, certificate_id:$cert, ssl_forced:true, hsts_enabled:true, hsts_subdomains:false,
      http2_support:true, block_exploits:true, allow_websocket_upgrade:true, caching_enabled:false,
      advanced_config:"client_max_body_size 500M;\nproxy_read_timeout 600s;\nproxy_send_timeout 600s;",
      meta:{}, locations:[]}')")
  echo "$R" | jq -e '.id' >/dev/null && ok "https://$NAME.rumbu.ro -> $IP:$PORT (LAN only)" || { echo "$R" | head -c 300; die "NPM refused"; }
fi

echo "[3/3] Test"
sleep 3
C=$(curl -s -o /dev/null -w '%{http_code}' -m 10 --resolve $NAME.rumbu.ro:443:192.168.10.119 https://$NAME.rumbu.ro/ 2>/dev/null)
case "$C" in 200|301|302) ok "https://$NAME.rumbu.ro answers ($C)";; 502) echo "      - 502: proxy ok, service not answering";; *) echo "      - HTTP $C";; esac
echo "      (your PC may need a minute before the new name resolves)"
