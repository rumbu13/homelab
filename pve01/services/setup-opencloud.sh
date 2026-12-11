#!/bin/bash
# setup-opencloud.sh - OpenCloud (file sync, OneDrive-like) in CT 150 "cloud" on pve01 (192.168.10.150:9200).
#   Data:   new dataset tank/cloud, PosixFS = plain files:  storage/users/users/<username>/  and  storage/users/projects/<space>/
#   Users:  rumbu, nico, rares (same names as Samba) + a project space "Family"
#   Samba:  family + personal folders become READ-ONLY views of the cloud data (sync is the only way to change them)
#   Public: https://cloud.rumbu.ro through NPM (OpenCloud has its own login)
#
#   sudo bash setup-opencloud.sh install   -> CT, OpenCloud, admin account          (then create users + Family in the web UI)
#   sudo bash setup-opencloud.sh migrate   -> copies /tank/home into the cloud, switches Samba to read-only (source is kept)
set -u
ID=150; IP=192.168.10.150; URL=https://cloud.rumbu.ro; DS=tank/cloud
D=/tank/cloud/storage/users        # PosixFS root (as seen on pve01)
step() { echo; echo "[$1] $2"; }; ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1 - stopping"; exit 1; }
[ "$(hostname)" = pve01 ] || die "run on pve01"

install() {
step 1/6 "Checking"
pct status $ID >/dev/null 2>&1 && die "CT $ID already exists"
ok "ok"

step 2/6 "Dataset $DS (owned by the OpenCloud user: uid 1000 in the CT = 101000 on the host)"
zfs list $DS >/dev/null 2>&1 || zfs create -o recordsize=128k $DS
mkdir -p /$DS/config /$DS/data; chown -R 101000:101000 /$DS
ok "/$DS"

step 3/6 "Creating CT $ID 'cloud' (Debian 13, 2 cores, 2 GB, 8 GB NVMe, VLAN 10, $IP) - ~30 s"
TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)
pct create $ID local:vztmpl/$TPL --hostname cloud --ostype debian --unprivileged 1 \
  --features nesting=1,keyctl=1 --cores 2 --memory 2048 --swap 512 --rootfs local-zfs:8 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 --tags files \
  --mp0 /$DS/config,mp=/etc/opencloud --mp1 /$DS/data,mp=/var/lib/opencloud >/dev/null || die "pct create failed"
pct start $ID
echo -n "      waiting for the network"; for i in $(seq 1 30); do pct exec $ID -- ping -c1 -W1 deb.debian.org >/dev/null 2>&1 && break; echo -n "."; sleep 2; done; echo
ok "CT $ID running"

step 4/6 "Docker (official repo) - apt, ~2 min"
pct exec $ID -- bash -c 'set -e; export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq && apt-get -y -qq full-upgrade >/dev/null && apt-get -y -qq install ca-certificates curl >/dev/null
  install -d -m 755 /etc/apt/keyrings; curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
  echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian trixie stable" > /etc/apt/sources.list.d/docker.list
  apt-get update -qq && apt-get -y -qq install docker-ce docker-ce-cli containerd.io docker-compose-plugin >/dev/null
  echo "      ✓ $(docker --version)"' || die "docker install failed"

step 5/6 "OpenCloud (PosixFS, behind NPM) - image pull + first init"
APW=$(head -c 200 /dev/urandom | tr -dc A-Za-z0-9 | head -c 20)
pct exec $ID -- bash -c "mkdir -p /opt/opencloud && cd /opt/opencloud && umask 077 && printf 'IDM_ADMIN_PASSWORD=%s\n' '$APW' > .env"
pct exec $ID -- bash -c 'cat > /opt/opencloud/docker-compose.yml <<EOF
services:
  opencloud:
    image: opencloudeu/opencloud:latest
    container_name: opencloud
    restart: unless-stopped
    entrypoint: ["/bin/sh", "-c", "opencloud init || true; opencloud server"]
    env_file: .env
    environment:
      - OC_URL='"$URL"'
      - OC_INSECURE=true
      - PROXY_TLS=false
      - PROXY_HTTP_ADDR=0.0.0.0:9200
      - STORAGE_USERS_DRIVER=posix
      - STORAGE_USERS_ID_CACHE_STORE=nats-js-kv
      - OC_LOG_LEVEL=warn
      - TZ=Europe/Bucharest
    volumes:
      - /etc/opencloud:/etc/opencloud
      - /var/lib/opencloud:/var/lib/opencloud
    ports:
      - "9200:9200"
EOF
cd /opt/opencloud && docker compose pull -q && docker compose up -d' >/dev/null 2>&1 || die "compose failed"
echo -n "      waiting for OpenCloud"; for i in $(seq 1 60); do pct exec $ID -- curl -fs -m 3 -o /dev/null http://127.0.0.1:9200/ && R=1 && break; echo -n "."; sleep 5; done; echo
[ -n "${R:-}" ] && ok "OpenCloud answers on :9200" || echo "      ! not up yet - pct exec $ID -- docker logs --tail 40 opencloud"
umask 077; printf 'OpenCloud admin\nURL: %s (inside: http://%s:9200)\nuser: admin\npassword: %s\n' $URL $IP "$APW" > /root/opencloud-admin.txt

step 6/6 "Next (by hand, ~5 min)"
echo "      1. NPM: cloud.rumbu.ro -> http://$IP:9200, websockets on, NO access list (public); ZoneEdit CNAME cloud -> home.rumbu.ro"
echo "      2. Log in at $URL as admin (sudo cat /root/opencloud-admin.txt) - change the password"
echo "      3. Admin settings > Users: create  rumbu, nico, rares  (exactly these usernames)"
echo "      4. Spaces > New space 'Family' -> Members: rumbu, nico, rares as 'Can edit'"
echo "      5. Each of the three logs in once (creates their personal folder), then:  sudo bash $0 migrate"
}

migrate() {
step 1/5 "Checking the cloud folders"
command -v getfattr >/dev/null || DEBIAN_FRONTEND=noninteractive apt-get -y -qq install attr >/dev/null
for u in rumbu nico rares; do
  [ -d $D/users/$u ] && { ok "personal folder of $u"; continue; }
  echo "      ✗ no $D/users/$u (has $u logged in once?). Layout found:"; find $D -maxdepth 2 -type d | sed 's/^/        /' | head -20
  die "send this listing to Claude"
done
FAM=""; for p in $D/projects/*/; do [ "$(getfattr --only-values -n user.oc.name "$p" 2>/dev/null)" = Family ] && FAM=${p%/}; done
[ -n "$FAM" ] || FAM=$(ls -d $D/projects/*/ 2>/dev/null | head -1 | sed 's#/$##')
[ -n "$FAM" ] && ok "Family space: $FAM" || die "no project space found - create the 'Family' space first"

step 2/5 "Stopping OpenCloud (files are copied while it is stopped; it picks them up on start)"
pct exec $ID -- bash -c 'cd /opt/opencloud && docker compose stop' >/dev/null && ok "stopped"

step 3/5 "Copying /tank/home -> cloud (local, minutes; /tank/home is NOT changed)"
for u in rumbu nico rares; do
  [ -d /tank/home/$u ] || continue; echo "      → $u"
  rsync -a --info=progress2 /tank/home/$u/ $D/users/$u/
done
[ -d /tank/home/family ] && { echo "      → family"; rsync -a --info=progress2 /tank/home/family/ $FAM/; }
chown -R 101000:101000 $D/users $FAM
ok "copied, owner set to the OpenCloud user"

step 4/5 "Starting OpenCloud (first start scans the new files - can take a few minutes)"
pct exec $ID -- bash -c 'cd /opt/opencloud && docker compose start' >/dev/null && ok "started"

step 5/5 "Samba: family + personal folders become read-only views of the cloud (CT 190)"
free_mp() { for i in $(seq 0 255); do grep -q "^mp$i:" /etc/pve/lxc/190.conf || { echo $i; return; }; done; }
grep -q "/tank/cloud," /etc/pve/lxc/190.conf || { pct set 190 --mp$(free_mp) /tank/cloud,mp=/srv/tank/cloud; pct reboot 190; sleep 10; }
F=/srv/tank/cloud/storage/users/${FAM#$D/}
pct pull 190 /etc/samba/smb.conf /tmp/smb-cloud.conf; cp /tmp/smb-cloud.conf /root/smb.conf.before-cloud
python3 - "$F" <<'PY'
import re,sys
fam=sys.argv[1]; p='/tmp/smb-cloud.conf'; s=open(p).read()
def fix(share, path):
    global s
    m=re.search(r'(?ms)^\[%s\]\n(.*?)(?=^\[|\Z)'%share, s)
    if not m: return
    b=m.group(0)
    b=re.sub(r'(?m)^\s*path\s*=.*$', '  path = '+path, b)
    b=re.sub(r'(?m)^\s*(read only|writeable|writable|write list|read list)\s*=.*\n', '', b)
    b=re.sub(r'(?m)^\s*shadow:mountpoint\s*=.*$', '  shadow:mountpoint = /srv/tank/cloud', b)
    b=b.rstrip('\n')+'\n  read only = yes\n'
    s=s[:m.start()]+b+s[m.end():]
fix('family', fam)
fix('homes', '/srv/tank/cloud/storage/users/users/%S')
open(p,'w').write(s)
PY
pct push 190 /tmp/smb-cloud.conf /etc/samba/smb.conf && rm -f /tmp/smb-cloud.conf
pct exec 190 -- testparm -s >/dev/null 2>&1 && pct exec 190 -- systemctl reload smbd && ok "\\\\files\\family and personal folders now read-only from the cloud" \
  || { pct push 190 /root/smb.conf.before-cloud /etc/samba/smb.conf; echo "      ✗ smb.conf invalid - original restored"; }

echo
echo "== Done. Check the files in $URL for each user. /tank/home still holds the originals - delete it only when happy."
echo "   Backups + snapshots: add tank/cloud to sanoid (template documents) and to restic nightly + offsite (Claude has the lines)."
}

case "${1:-}" in install) install ;; migrate) migrate ;; *) sed -n '2,12p' "$0" ;; esac
