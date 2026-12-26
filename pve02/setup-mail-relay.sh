#!/bin/bash
# setup-mail-relay.sh - one mail relay for the whole homelab, sending as rumbu@rumbu.ro through Google.
#   CT 165 "mail" on pve02 (always-on box), 192.168.10.165, Postfix.
#   Inside the house: any service sends to 192.168.10.165 port 25, NO login (LAN only).
#   Outside: the relay logs in to smtp.gmail.com:587 as rumbu@rumbu.ro with an app password (the only copy).
#   Also points pve01 + pve02's own Postfix at it and delivers their stuck mail queue.
#   Before running: Google account rumbu@rumbu.ro > Security > 2-Step Verification on > App passwords > create "homelab".
# Run as root on pve01:  bash pve02/setup-mail-relay.sh
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
ID=165; IP=192.168.10.165; FROM=rumbu@rumbu.ro
T=6
step() { echo; echo "[$1/$T] $2"; }
ok()   { echo "      ✓ $1"; }
die()  { echo "      ✗ $1"; exit 1; }
P2() { ssh -o BatchMode=yes pve02 "export PATH=/usr/sbin:/sbin:\$PATH; $1"; }

step 1 "Checking"
[ "$(id -u)" = 0 ] && [ "$(hostname)" = pve01 ] || die "run as root on pve01"
P2 true || die "ssh pve02 must work without password"
P2 "pct status $ID" >/dev/null 2>&1 && die "CT $ID already exists on pve02"
read -r -s -p "      App password for $FROM (16 letters, spaces don't matter): " APW; echo
APW=$(echo "$APW" | tr -d ' '); [ ${#APW} -ge 16 ] || die "that doesn't look like an app password"
ok "pve02 reachable"

step 2 "Creating CT $ID (mail, $IP, 1 core, 256 MB) on pve02"
TPL=$(P2 "pveam update >/dev/null 2>&1; ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst\$' | sort -V | tail -1")
[ -n "$TPL" ] || { T13=$(P2 "pveam available --section system | awk '/debian-13-standard/{print \$2}' | sort -V | tail -1"); P2 "pveam download local $T13 >/dev/null" && TPL=$T13; }
[ -n "$TPL" ] || die "no Debian 13 template on pve02"
P2 "pct create $ID local:vztmpl/$TPL --hostname mail --ostype debian --unprivileged 1 --cores 1 --memory 256 --swap 256 \
    --rootfs local-lvm:4 --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 --nameserver 192.168.10.1 \
    --searchdomain home.rumbu.ro --tags infra --onboot 1 --startup order=1 >/dev/null && pct start $ID" || die "pct create failed"
sleep 8; ok "created and started"

step 3 "Postfix relay inside the CT"
P2 "pct exec $ID -- bash -c '
set -e; export DEBIAN_FRONTEND=noninteractive
echo \"postfix postfix/main_mailer_type select Satellite system\" | debconf-set-selections
echo \"postfix postfix/mailname string mail.home.rumbu.ro\" | debconf-set-selections
echo \"postfix postfix/relayhost string [smtp.gmail.com]:587\" | debconf-set-selections
apt-get update -qq && apt-get -y -qq install postfix libsasl2-modules ca-certificates mailutils >/dev/null
postconf -e \"relayhost = [smtp.gmail.com]:587\" \"inet_interfaces = all\" \"inet_protocols = ipv4\" \
  \"mynetworks = 127.0.0.0/8 192.168.0.0/16\" \"smtp_sasl_auth_enable = yes\" \"smtp_sasl_password_maps = hash:/etc/postfix/sasl_passwd\" \
  \"smtp_sasl_security_options = noanonymous\" \"smtp_tls_security_level = encrypt\" \
  \"smtp_tls_CAfile = /etc/ssl/certs/ca-certificates.crt\" \"myhostname = mail.home.rumbu.ro\" \"mydestination =\" \
  \"sender_canonical_maps = static:$FROM\" \"message_size_limit = 52428800\"
'" || die "postfix install failed"
P2 "pct exec $ID -- bash -c 'umask 077; echo \"[smtp.gmail.com]:587 $FROM:$APW\" > /etc/postfix/sasl_passwd; postmap /etc/postfix/sasl_passwd; systemctl restart postfix'"
unset APW
ok "relay -> smtp.gmail.com:587 as $FROM (all mail is sent as $FROM)"

step 4 "Test mail to $FROM"
P2 "pct exec $ID -- bash -c 'echo \"Homelab mail relay works. Sent from CT $ID on pve02.\" | mail -s \"Homelab mail relay test\" $FROM'"
sleep 8
R=$(P2 "pct exec $ID -- journalctl -n 40 --no-pager" | grep -E "status=" | tail -1)
echo "$R" | grep -q "status=sent" && ok "accepted by Google: check the inbox of $FROM" || { echo "      $R"; die "not sent - wrong app password, or app passwords disabled for this Workspace account"; }

step 5 "pve01 + pve02 send through the relay (and deliver their stuck queues)"
for H in pve01 pve02; do
  C="postconf -e 'relayhost = [$IP]:25' && postfix reload >/dev/null 2>&1; postqueue -f; sleep 3; echo \"queue: \$(postqueue -p | tail -1)\""
  if [ $H = pve01 ]; then r=$(bash -c "$C"); else r=$(P2 "$C"); fi
  ok "$H -> relay ($r)"
done

step 6 "Summary"
cat <<EOF

  Mail relay ready: $IP port 25, no login, LAN only. Everything goes out as $FROM.
  Use it in any app:   SMTP server 192.168.10.165, port 25, no encryption, no username/password.
    CWA:  Admin > Edit E-mail Server Settings > host 192.168.10.165, port 25, encryption None, no login,
          From: $FROM   (then add $FROM to Amazon's Approved Personal Document E-mail List)
    Uptime Kuma / HA / others: same.
  Proxmox mail (backup reports etc.) now arrives at $FROM.
EOF
