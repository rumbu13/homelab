#!/bin/bash
# forge-proxy.sh - forge.rumbu.ro (internal only): UniFi DNS records + NPM proxy host with the Local LAN access list.
set -u
NPM=http://192.168.10.119:81; UDM=https://192.168.1.1
ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1"; exit 1; }
command -v jq >/dev/null || apt-get -y -qq install jq >/dev/null

echo "[1/3] UniFi DNS (local admin account; a Ubiquiti cloud account with 2FA will not work here)"
read -r -p "      UniFi username: " UU; read -r -s -p "      UniFi password: " UP; echo
CJ=$(mktemp); trap 'rm -f $CJ' EXIT
CSRF=$(curl -sk -c $CJ -D - -o /dev/null -H 'Content-Type: application/json' \
       -d "$(jq -nc --arg u "$UU" --arg p "$UP" '{username:$u,password:$p}')" $UDM/api/auth/login | awk -F': ' 'tolower($1)=="x-csrf-token"{print $2}' | tr -d '\r')
unset UP; [ -n "$CSRF" ] || die "UniFi login failed"
LIST=$(curl -sk -b $CJ $UDM/proxy/network/v2/api/site/default/static-dns)
add_dns() { # key type value
  echo "$LIST" | jq -e --arg k "$1" 'map(select(.key==$k)) | length > 0' >/dev/null && { ok "$1 already exists"; return; }
  curl -sk -b $CJ -H "x-csrf-token: $CSRF" -H 'Content-Type: application/json' \
    -d "$(jq -nc --arg k "$1" --arg t "$2" --arg v "$3" '{key:$k,record_type:$t,value:$v,enabled:true}')" \
    $UDM/proxy/network/v2/api/site/default/static-dns | jq -e '._id' >/dev/null && ok "$1 $2 $3" || echo "      ✗ $1 failed"
}
add_dns forge.home.rumbu.ro A 192.168.10.173
add_dns forge.rumbu.ro CNAME proxy.rumbu.ro

echo "[2/3] NPM proxy host"
read -r -p "      NPM e-mail: " NU; read -r -s -p "      NPM password: " NP; echo
TOK=$(curl -s -H 'Content-Type: application/json' -d "$(jq -nc --arg u "$NU" --arg p "$NP" '{identity:$u,secret:$p}')" $NPM/api/tokens | jq -r '.token // empty')
unset NP; [ -n "$TOK" ] || die "NPM login failed"
H=(-H "Authorization: Bearer $TOK" -H 'Content-Type: application/json')
if curl -s "${H[@]}" $NPM/api/nginx/proxy-hosts | jq -e 'map(select(.domain_names|index("forge.rumbu.ro"))) | length > 0' >/dev/null; then
  ok "forge.rumbu.ro already exists in NPM"
else
  ACL=$(curl -s "${H[@]}" $NPM/api/nginx/access-lists | jq -r 'map(select(.name|test("local";"i")))[0].id // empty')
  CERT=$(curl -s "${H[@]}" $NPM/api/nginx/proxy-hosts | jq -r 'map(select(.domain_names|index("ha.rumbu.ro")))[0].certificate_id // empty')
  [ -n "$ACL" ] && [ -n "$CERT" ] || die "could not find the Local LAN access list or the wildcard certificate"
  R=$(curl -s "${H[@]}" $NPM/api/nginx/proxy-hosts -d "$(jq -nc --argjson acl $ACL --argjson cert $CERT '{
      domain_names:["forge.rumbu.ro"], forward_scheme:"http", forward_host:"192.168.10.173", forward_port:7860,
      access_list_id:$acl, certificate_id:$cert, ssl_forced:true, hsts_enabled:true, hsts_subdomains:false,
      http2_support:true, block_exploits:true, allow_websocket_upgrade:true, caching_enabled:false,
      advanced_config:"client_max_body_size 200M;\nproxy_read_timeout 600s;\nproxy_send_timeout 600s;",
      meta:{}, locations:[]}')")
  echo "$R" | jq -e '.id' >/dev/null && ok "forge.rumbu.ro -> 192.168.10.173:7860 (Local LAN only, SSL, websockets)" || { echo "$R" | head -c 300; die "NPM refused"; }
fi

echo "[3/3] Test"
sleep 3
IPR=$(getent hosts forge.rumbu.ro | awk '{print $1}'); echo "      forge.rumbu.ro resolves to: ${IPR:-not yet (DNS cache) - retry in a minute}"
C=$(curl -s -o /dev/null -w '%{http_code}' -m 10 https://forge.rumbu.ro/ 2>/dev/null)
case "$C" in 200) ok "https://forge.rumbu.ro answers (200)";; 502) echo "      - 502: proxy works, Forge not up yet (still installing?)";; *) echo "      - HTTP $C (ok if Forge is still installing)";; esac
echo; echo "== Done. No ZoneEdit record = not reachable from outside."
