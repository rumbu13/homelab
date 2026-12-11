#!/bin/bash
# setup-mqtt.sh - dedicated Mosquitto broker for homelab traffic: CT 164 "mqtt" on pve02, 192.168.10.164:1883.
#   anonymous OFF, password file + per-user topic ACLs, persistence on.
#   Users now: "admin" (you, everything). Agent/bridge users are added later with mqtt-user (installed below).
#   HA keeps its own Mosquitto add-on for the house; a bridge for update topics comes with the update agents.
# Run as root on pve02:  sudo bash /tmp/setup-mqtt.sh
set -eu
ID=164; IP=192.168.10.164
step() { echo; echo "[$1/6] $2"; }
ok()   { echo "      ✓ $1"; }

step 1 "Checking"
[ "$(hostname)" = pve02 ] || { echo "      ✗ run this on pve02"; exit 1; }
pct status $ID >/dev/null 2>&1 && { echo "      ✗ CT $ID already exists - stopping, nothing changed"; exit 1; }
read -r -s -p "      Password for MQTT user 'admin' (you): " APW; echo
[ ${#APW} -ge 10 ] || { echo "      ✗ use at least 10 characters"; exit 1; }
ok "inputs fine"

step 2 "Debian 13 template (download only if missing, ~1 min)"
pveam update >/dev/null
TPL=$(pveam available --section system | awk '/debian-13-standard_.*_amd64/{print $2}' | sort -V | tail -1)
if [ -f /var/lib/vz/template/cache/$TPL ]; then ok "template already here: $TPL"; else pveam download local $TPL; ok "downloaded $TPL"; fi

step 3 "Creating CT $ID 'mqtt' (VLAN 10, $IP, 1 core, 256 MB) - ~20 s"
pct create $ID local:vztmpl/$TPL --hostname mqtt --ostype debian --unprivileged 1 \
  --cores 1 --memory 256 --swap 128 --rootfs local-lvm:2 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 --start 1 --tags infra
echo -n "      waiting for the network in the container"
for i in $(seq 1 30); do pct exec $ID -- ping -c1 -W1 deb.debian.org >/dev/null 2>&1 && break; echo -n "."; sleep 2; done; echo
ok "container running"

step 4 "Installing Mosquitto (apt, ~1-2 min - progress below)"
pct exec $ID -- bash -c 'export DEBIAN_FRONTEND=noninteractive; apt-get update && apt-get -y full-upgrade && apt-get -y install mosquitto mosquitto-clients'
ok "installed: $(pct exec $ID -- mosquitto -h 2>/dev/null | head -1)"

step 5 "Configuring: no anonymous access, users, ACLs"
pct exec $ID -- bash -c 'cat > /etc/mosquitto/conf.d/homelab.conf <<EOF
listener 1883 0.0.0.0
allow_anonymous false
password_file /etc/mosquitto/passwd
acl_file /etc/mosquitto/acl
log_dest syslog
log_type error
log_type warning
log_type notice
connection_messages true
EOF
cat > /etc/mosquitto/acl <<EOF
# admin: everything
user admin
topic readwrite #

# update agents (added later): own topics only
# user agent-pve01
# topic write homelab/updates/pve01/#
# topic write homeassistant/update/pve01_#
# topic read  homelab/updates/pve01/+/cmd

# bridge to the HA broker (added later)
# user bridge
# topic readwrite homelab/updates/#
# topic readwrite homeassistant/update/#
EOF
touch /etc/mosquitto/passwd'
printf '%s\n%s\n' "$APW" "$APW" | pct exec $ID -- mosquitto_passwd /etc/mosquitto/passwd admin >/dev/null 2>&1 \
  || pct exec $ID -- mosquitto_passwd -b /etc/mosquitto/passwd admin "$APW"
unset APW
pct exec $ID -- bash -c 'chown mosquitto:mosquitto /etc/mosquitto/passwd /etc/mosquitto/acl; chmod 600 /etc/mosquitto/passwd; chmod 640 /etc/mosquitto/acl'
# helper for later: mqtt-user <name>  (asks for a password, adds/updates the user, reloads)
pct exec $ID -- bash -c 'cat > /usr/local/sbin/mqtt-user <<"EOF"
#!/bin/sh
[ -n "$1" ] || { echo "usage: mqtt-user <name>"; exit 1; }
mosquitto_passwd /etc/mosquitto/passwd "$1" && systemctl reload mosquitto && echo "user $1 set; add its rules to /etc/mosquitto/acl, then: systemctl reload mosquitto"
EOF
chmod 755 /usr/local/sbin/mqtt-user'
pct exec $ID -- systemctl restart mosquitto
ok "configured"

step 6 "Testing"
sleep 2
pct exec $ID -- systemctl is-active mosquitto >/dev/null && ok "mosquitto is running" || { echo "      ✗ not running:"; pct exec $ID -- journalctl -u mosquitto -n 15 --no-pager; exit 1; }
if pct exec $ID -- mosquitto_pub -h 127.0.0.1 -t test -m x 2>&1 | grep -qiE "not authori|refused"; then ok "anonymous publish refused"; else echo "      ! anonymous publish was NOT refused - tell Claude"; fi
echo
echo "== Done. Broker: $IP:1883  (mqtt.home.rumbu.ro once the DNS record exists)"
echo "   Test from anywhere on the LAN:  mosquitto_sub -h $IP -u admin -P '<password>' -t '#' -v"
echo "   Add a user later:  pct exec $ID -- mqtt-user <name>   then edit /etc/mosquitto/acl"
