#!/bin/bash
# setup-private.sh - a separate, private media stack in CT 129 on pve01, sharing nothing with the main one:
#   Whisparr (v3) + its own Prowlarr + its own qBittorrent + Stash (viewer), all in Docker.
#   Files: on the NVR, in a "private" folder of the media share (/mnt/nvr/media/private on pve01).
#          Not in any Emby library. Stash's database stays in the container (databases don't belong on SMB).
#   Torrent port 6667 (TCP+UDP) is forwarded from the internet on the UDM.
#   Names (LAN only, through NPM): whisparr / stash / wprowlarr / wqbit .rumbu.ro
#   Every app gets a login - set the SAME username/password in each on first open (steps printed at the end).
#   Not on the Dashboard or in Kuma; shows up as "Private" in the update list.
#
# Run as root on pve01:  bash pve01/services/setup-private.sh
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
ID=129
IP=192.168.10.129
DATA=/mnt/nvr/media/private
TORRENT_PORT=6667
T=6
step() { echo; echo "[$1/$T] $2"; }
ok()   { echo "      ✓ $1"; }
die()  { echo "      ✗ $1"; exit 1; }

step 1 "Checking"
[ "$(id -u)" = 0 ] && [ "$(hostname)" = pve01 ] || die "run as root on pve01"
pct status $ID >/dev/null 2>&1 && die "CT $ID already exists - stopping here"
ping -c1 -W1 $IP >/dev/null 2>&1 && die "$IP already answers on the network - stopping here"
TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)
[ -n "$TPL" ] || die "no Debian 13 template"
ok "CT $ID and $IP are free, template $TPL"

step 2 "Storage on the NVR: $DATA (downloads + library on one share, so imports are instant moves)"
ls /mnt/nvr/media >/dev/null 2>&1; mountpoint -q /mnt/nvr/media || die "/mnt/nvr/media is not mounted"
mkdir -p $DATA/torrents/incomplete $DATA/torrents/complete $DATA/library $DATA/stash-generated || die "can't write to the NVR media share"
ok "$DATA ready (owner: $(stat -c %u:%g $DATA) - the same as the other media apps)"

step 3 "Creating CT $ID (private, $IP, 4 cores, 4 GB RAM, 16 GB disk)"
pct create $ID local:vztmpl/$TPL --hostname private --ostype debian --unprivileged 1 \
  --features nesting=1,keyctl=1 --cores 4 --memory 4096 --swap 1024 --rootfs local-zfs:16 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 \
  --mp0 $DATA,mp=/data >/dev/null || die "pct create failed"
pct start $ID; sleep 10
ok "created and started"

step 4 "Docker + the four apps (images ~2 GB, a few minutes)"
pct exec $ID -- bash -c 'apt-get update -qq && apt-get -y -qq install curl >/dev/null && curl -fsSL https://get.docker.com | sh >/tmp/docker-install.log 2>&1' \
  || { pct exec $ID -- tail -15 /tmp/docker-install.log; die "Docker install failed"; }
pct exec $ID -- mkdir -p /opt/private
pct exec $ID -- bash -c "cat > /opt/private/compose.yml" <<'EOF'
# Private stack. All apps see the same /data, so Whisparr can move finished downloads instantly.
x-common: &common
  restart: unless-stopped
  environment: &env
    PUID: "1000"
    PGID: "1000"
    UMASK: "002"
    TZ: Europe/Bucharest

services:
  whisparr:
    <<: *common
    image: ghcr.io/hotio/whisparr:v3
    container_name: whisparr
    volumes:
      - ./whisparr:/config
      - /data:/data
    ports:
      - "6969:6969"

  prowlarr:
    <<: *common
    image: lscr.io/linuxserver/prowlarr:latest
    container_name: prowlarr
    volumes:
      - ./prowlarr:/config
    ports:
      - "9696:9696"

  qbittorrent:
    <<: *common
    image: lscr.io/linuxserver/qbittorrent:latest
    container_name: qbittorrent
    environment:
      <<: *env
      WEBUI_PORT: "8080"
      TORRENTING_PORT: "6667"
    volumes:
      - ./qbittorrent:/config
      - /data:/data
    ports:
      - "8080:8080"
      - "6667:6667"
      - "6667:6667/udp"

  flaresolverr:                     # gets indexers past Cloudflare's "checking your browser" page (Prowlarr uses it)
    <<: *common
    image: ghcr.io/flaresolverr/flaresolverr:latest
    container_name: flaresolverr
    ports:
      - "8191:8191"

  stash:
    <<: *common
    image: stashapp/stash:latest
    container_name: stash
    environment:
      <<: *env
      STASH_STASH: /data/library/
      STASH_GENERATED: /data/stash-generated/
      STASH_METADATA: /root/.stash/metadata/
      STASH_CACHE: /root/.stash/cache/
    volumes:
      - ./stash:/root/.stash
      - /data:/data
    ports:
      - "9999:9999"
EOF
pct exec $ID -- bash -c "cd /opt/private && docker compose up -d" >/dev/null 2>&1 || die "docker compose up failed - pct exec $ID -- bash -c 'cd /opt/private && docker compose up'"
for port in 6969 9696 8080 9999; do
  for i in $(seq 1 30); do curl -s -o /dev/null -m 3 http://$IP:$port/ && break; sleep 4; done
  curl -s -o /dev/null -m 3 http://$IP:$port/ && ok "answering on :$port" || echo "      ! nothing on :$port yet - check: pct exec $ID -- docker ps"
done

step 5 "Update command, names, port forward"
REPO=$(dirname "$(readlink -f "$0")")/../..
sed "s#__DIR__#/opt/private#g" $REPO/updates/docker.sh > /tmp/update-$ID
pct push $ID /tmp/update-$ID /usr/bin/update --perms 755; rm -f /tmp/update-$ID
ok "update command in place (shows as 'Private' in HA and update-all)"
for site in "whisparr 6969" "stash 9999" "wprowlarr 9696" "wqbit 8080"; do
  name=${site%% *}; port=${site#* }
  echo "      $name.rumbu.ro -> $IP:$port"
  bash $REPO/maintenance/add-site.sh $name $IP $port 2>&1 | sed 's/^/        /' \
    || echo "      ! failed - run later: bash maintenance/add-site.sh $name $IP $port"
done

echo "      port forward on the UDM:"
bash $REPO/maintenance/add-portforward.sh private-torrent $IP $TORRENT_PORT 2>&1 | sed 's/^/        /'

step 6 "Your part: one login, set once per app (use the SAME username + password everywhere)"
QPW=$(pct exec $ID -- docker logs qbittorrent 2>&1 | grep -o 'temporary password is provided for this session: .*' | awk '{print $NF}' | tail -1)
cat <<EOF

  1. qBittorrent   https://wqbit.rumbu.ro      user admin, temporary password: ${QPW:-see 'pct exec $ID -- docker logs qbittorrent'}
                   Tools > Options > WebUI: set your username + password.
                   Downloads: default save path /data/torrents/complete, incomplete /data/torrents/incomplete
  2. Prowlarr      https://wprowlarr.rumbu.ro  asks for a login on first open -> set yours.
                   Add your indexers. Settings > Apps > + Whisparr: http://$IP:6969 (API key from Whisparr)
  3. Whisparr      https://whisparr.rumbu.ro   asks for a login on first open -> set yours.
                   Settings > Download Clients > + qBittorrent: host $IP, port 8080, your login
                   Settings > Media Management > Root folder: /data/library
  4. Stash         https://stash.rumbu.ro      setup wizard: library /data/library (paths are already set)
                   Settings > Security: set your username + password.

  Files: NVR media share, folder "private" (torrents/, library/, stash-generated/).
  qBittorrent listens on $TORRENT_PORT, forwarded from the internet.
EOF
