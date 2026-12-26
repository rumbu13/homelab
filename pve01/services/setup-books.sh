#!/bin/bash
# setup-books.sh - book server: Calibre-Web Automated (CWA) in CT 128 on pve01, library on tank. LAN only.
#   Web:   http://192.168.10.128:8083          (first login admin / admin123 -> change it)
#   OPDS:  http://192.168.10.128:8083/opds     (KOReader on the Kindle: browse + download books)
#   Sync:  http://192.168.10.128:8083/kosync   (KOReader plugin for reading-progress sync)
#   Add books: drop files into /tank/books/ingest on pve01 (imported automatically, then removed from there)
# Run as root on pve01:  bash pve01/services/setup-books.sh
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
ID=128
IP=192.168.10.128
T=5
step() { echo; echo "[$1/$T] $2"; }
ok()   { echo "      ✓ $1"; }
die()  { echo "      ✗ $1"; exit 1; }

step 1 "Checking"
[ "$(id -u)" = 0 ] && [ "$(hostname)" = pve01 ] || die "run as root on pve01"
pct status $ID >/dev/null 2>&1 && die "CT $ID already exists - stopping here"
TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)
[ -n "$TPL" ] || die "no Debian 13 template"
ok "template $TPL"

step 2 "Library on tank (/tank/books: library + ingest)"
zfs list tank/books >/dev/null 2>&1 || zfs create tank/books
mkdir -p /tank/books/library /tank/books/ingest
chown -R 101000:101000 /tank/books      # = uid/gid 1000 inside the container (CWA's PUID/PGID)
ok "/tank/books ready"

step 3 "Creating CT $ID (books, $IP, 2 cores, 2 GB RAM, 16 GB disk)"
pct create $ID local:vztmpl/$TPL --hostname books --ostype debian --unprivileged 1 \
  --features nesting=1,keyctl=1 --cores 2 --memory 2048 --swap 512 --rootfs local-zfs:16 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --tags media --onboot 1 \
  --mp0 /tank/books,mp=/books >/dev/null || die "pct create failed"
pct start $ID; sleep 10
ok "created and started"

step 4 "Docker + Calibre-Web Automated (image ~1.5 GB, a few minutes)"
pct exec $ID -- bash -c '
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get -y -qq full-upgrade >/dev/null && apt-get -y -qq install docker.io docker-compose curl >/dev/null
mkdir -p /opt/cwa/config && chown 1000:1000 /opt/cwa/config
cat > /opt/cwa/docker-compose.yml <<EOF
services:
  cwa:
    image: crocodilestick/calibre-web-automated:latest
    container_name: cwa
    restart: unless-stopped
    environment:
      - PUID=1000
      - PGID=1000
      - TZ=Europe/Bucharest
      - NETWORK_SHARE_MODE=false
    volumes:
      - /opt/cwa/config:/config
      - /books/library:/calibre-library
      - /books/ingest:/cwa-book-ingest
    ports:
      - "8083:8083"
EOF
cd /opt/cwa && (docker compose up -d 2>/dev/null || docker-compose up -d)
' || die "install failed inside the CT"
for i in $(seq 1 60); do curl -sf -o /dev/null -m 3 http://$IP:8083/ && up=1 && break; sleep 5; done
[ -n "${up:-}" ] || { pct exec $ID -- docker logs --tail 20 cwa; die "CWA did not answer on :8083"; }
ok "CWA answers on http://$IP:8083"

step 5 "Summary"
cat <<EOF

  Book server is up (CT $ID).
    Open:   http://$IP:8083   -> login admin / admin123 -> Admin > change the password right away
            (CWA may ask for the library location the first time: /calibre-library)
    Add books: copy EPUB/PDF/MOBI files into /tank/books/ingest on pve01
               (e.g. scp book.epub pve01:/tank/books/ingest/) - imported automatically, then removed from ingest.
    Kindle (KOReader):
      - OPDS: Search > OPDS catalog > +  -> http://$IP:8083/opds  (same login)
      - Progress sync: open http://$IP:8083/kosync in a browser and follow the KOReader plugin steps.
    Optional name: add a UniFi DNS record books.home.rumbu.ro -> $IP
EOF
