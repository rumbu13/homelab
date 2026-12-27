#!/bin/bash
# private-add-metube.sh - a second MeTube, inside the private container (CT 129), separate from the family one.
#   Downloads go to the private library on the NVR (/data/library/downloads), so Stash finds them on its next scan.
#   Name: https://wtube.rumbu.ro (LAN only). MeTube has no login of its own, so NPM asks for one:
#   an access list "Private login" = home network only + your username/password.
#   Covered by the "Private" update like the rest of the container.
#
# Run as root on pve01:  bash pve01/services/private-add-metube.sh
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
ID=129; IP=192.168.10.129; PORT=8081; NAME=wtube
REPO=$(dirname "$(readlink -f "$0")")/../..
NPM=http://192.168.10.119:81; CF=/root/.homelab-admin
T=4
step() { echo; echo "[$1/$T] $2"; }
ok()   { echo "      ✓ $1"; }
die()  { echo "      ✗ $1"; exit 1; }

step 1 "Checking"
[ "$(id -u)" = 0 ] && [ "$(hostname)" = pve01 ] || die "run as root on pve01"
pct status $ID 2>/dev/null | grep -q running || die "the private container (CT $ID) is not running"
pct exec $ID -- docker ps --format '{{.Names}}' | grep -qx metube && die "a metube is already running in CT $ID"
. $CF 2>/dev/null; [ -n "${NPM_USER:-}" ] || die "no NPM login in $CF - run maintenance/add-site.sh once first"
command -v jq >/dev/null || apt-get -y -qq install jq >/dev/null
ok "CT $ID running"

step 2 "MeTube in the private container"
pct exec $ID -- mkdir -p /data/library/downloads
pct exec $ID -- bash -c '
cd /opt/private
[ -f compose.override.yml ] || echo "services:" > compose.override.yml
cat >> compose.override.yml <<EOF
  metube:
    image: ghcr.io/alexta69/metube:latest
    container_name: metube
    restart: unless-stopped
    environment:
      UID: "1000"
      GID: "1000"
      TZ: Europe/Bucharest
      DOWNLOAD_DIR: /data/library/downloads
      STATE_DIR: /state
    volumes:
      - ./metube:/state
      - /data:/data
    ports:
      - "8081:8081"
EOF
docker compose up -d' >/dev/null 2>&1 || die "docker compose up failed - pct exec $ID -- bash -c 'cd /opt/private && docker compose up'"
for i in $(seq 1 30); do curl -s -o /dev/null -m 3 http://$IP:$PORT/ && break; sleep 3; done
curl -s -o /dev/null -m 3 http://$IP:$PORT/ && ok "MeTube answering on $IP:$PORT" || die "MeTube not answering - pct exec $ID -- docker logs metube"

step 3 "Name: $NAME.rumbu.ro"
bash $REPO/maintenance/add-site.sh $NAME $IP $PORT 2>&1 | sed 's/^/      /'

step 4 "Login in front of it (NPM access list 'Private login')"
TOK=$(curl -s -H 'Content-Type: application/json' -d "$(jq -nc --arg u "$NPM_USER" --arg p "$NPM_PASS" '{identity:$u,secret:$p}')" $NPM/api/tokens | jq -r '.token // empty')
[ -n "$TOK" ] || die "NPM login failed"
H=(-H "Authorization: Bearer $TOK" -H 'Content-Type: application/json')

LISTS=$(curl -s "${H[@]}" "$NPM/api/nginx/access-lists?expand=clients")
ACL=$(echo "$LISTS" | jq -r 'map(select(.name=="Private login"))[0].id // empty')
if [ -n "$ACL" ]; then
  ok "access list 'Private login' already exists - reused"
else
  echo "      The same username + password you use in the other private apps:"
  read -r -p "        username: " U; read -r -s -p "        password: " P; echo
  # Same allowed networks as the existing "Local LAN" list, plus the login.
  CLIENTS=$(echo "$LISTS" | jq -c 'map(select(.name|test("local";"i")))[0].clients // [] | map({address, directive})')
  R=$(curl -s "${H[@]}" $NPM/api/nginx/access-lists -d "$(jq -nc --arg u "$U" --arg p "$P" --argjson c "$CLIENTS" '{
        name:"Private login", satisfy_any:false, pass_auth:false,
        items:[{username:$u, password:$p}], clients:$c}')")
  unset P
  ACL=$(echo "$R" | jq -r '.id // empty')
  [ -n "$ACL" ] || { echo "$R" | head -c 300; echo; die "NPM refused the access list"; }
  ok "access list 'Private login' created (home network + your login)"
fi

HOST=$(curl -s "${H[@]}" $NPM/api/nginx/proxy-hosts | jq -c --arg d "$NAME.rumbu.ro" 'map(select(.domain_names|index($d)))[0] // empty')
[ -n "$HOST" ] || die "proxy host $NAME.rumbu.ro not found"
HID=$(echo "$HOST" | jq -r .id)
R=$(curl -s -X PUT "${H[@]}" $NPM/api/nginx/proxy-hosts/$HID -d "$(echo "$HOST" | jq -c --argjson acl $ACL '{
      domain_names, forward_scheme, forward_host, forward_port, certificate_id, ssl_forced, hsts_enabled,
      hsts_subdomains, http2_support, block_exploits, allow_websocket_upgrade, caching_enabled,
      advanced_config, meta, locations, access_list_id:$acl}')")
echo "$R" | jq -e '.id' >/dev/null && ok "https://$NAME.rumbu.ro now asks for your login" || { echo "$R" | head -c 300; echo; die "could not attach the login"; }

echo
echo "Done. Open https://$NAME.rumbu.ro, log in, paste a page link -> the file lands in the private library."
echo "Stash: Tasks > Scan picks the new files up (downloads/ is inside /data/library)."
