#!/bin/bash
# setup-crowdsec.sh - CrowdSec for the public services: agent + firewall bouncer inside the NPM container (CT 119).
#   The agent reads NPM's access logs (every proxy host), detects scans / brute force / exploit attempts and bans the
#   source IP; it also receives the community blocklist. The bouncer drops banned IPs with nftables before they reach
#   NPM (input + forward hooks, so Docker-published ports 80/443 are covered). LAN + VPN addresses are never banned.
# Run on pve01:  sudo bash /tmp/setup-crowdsec.sh
set -u
ID=119
step() { echo; echo "[$1/7] $2"; }; ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1 - stopping"; exit 1; }
P='export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin'
X() { pct exec $ID -- bash -c "$P; $1"; }

step 1 "Checking the NPM container"
[ "$(hostname)" = pve01 ] || die "run on pve01"
pct status $ID 2>/dev/null | grep -q running || die "CT $ID not running"
LOGS=$(X 'ls -d /opt/*/data/logs /opt/*/logs /data/logs 2>/dev/null | head -1')
[ -n "$LOGS" ] || die "NPM log folder not found in CT $ID"
ok "NPM logs: $LOGS ($(X "ls $LOGS | grep -c access") access logs)"
X 'nft list tables >/dev/null 2>&1' && ok "nftables works in the container" || die "nftables not usable in CT $ID (tell Claude)"

step 2 "Installing CrowdSec + nftables bouncer (official repo, ~1 min)"
X 'export DEBIAN_FRONTEND=noninteractive; apt-get update -qq; apt-get -y -qq install curl gnupg >/dev/null
   curl -fsSL https://install.crowdsec.net | sh >/dev/null 2>&1
   apt-get -y -qq install crowdsec crowdsec-firewall-bouncer-nftables >/dev/null' || die "install failed"
ok "$(X 'cscli version 2>&1 | grep -m1 -i version')"

step 3 "Detection rules: NPM log parser, HTTP attacks, CVE probes, private-IP whitelist"
X 'cscli collections install crowdsecurity/nginx-proxy-manager crowdsecurity/base-http-scenarios crowdsecurity/http-cve -q
   cscli parsers install crowdsecurity/whitelists -q' >/dev/null 2>&1
ok "$(X 'cscli collections list -o raw | grep -cE "nginx-proxy-manager|http-cve|base-http"') collections active"

step 4 "Reading NPM's logs"
X "cat > /etc/crowdsec/acquis.d/npm.yaml <<EOF
filenames:
  - $LOGS/proxy-host-*_access.log
  - $LOGS/default-host_access.log
  - $LOGS/fallback_access.log
labels:
  type: npmproxy
EOF"
ok "acquisition: $LOGS/*_access.log"

step 5 "Never ban the house: LAN, VLAN 10, VPN"
X 'cat > /etc/crowdsec/parsers/s02-enrich/home-whitelist.yaml <<EOF
name: home/whitelist
description: "home networks are never banned"
whitelist:
  reason: "home LAN / VLAN 10 / WireGuard"
  cidr:
    - 192.168.1.0/24
    - 192.168.10.0/24
    - 192.168.100.0/24
EOF'
ok "192.168.1.0/24, 192.168.10.0/24, 192.168.100.0/24 whitelisted"

step 6 "Bouncer: drop banned IPs before NPM (input + forward for Docker ports)"
B=/etc/crowdsec/bouncers/crowdsec-firewall-bouncer.yaml
X "sed -i 's/^mode:.*/mode: nftables/' $B
   grep -q '^nftables_hooks:' $B || printf 'nftables_hooks:\n  - input\n  - forward\n' >> $B
   systemctl restart crowdsec && sleep 3 && systemctl restart crowdsec-firewall-bouncer"
sleep 3
X 'systemctl is-active -q crowdsec && systemctl is-active -q crowdsec-firewall-bouncer' && ok "crowdsec + bouncer running" \
  || { X 'journalctl -u crowdsec -u crowdsec-firewall-bouncer -n 15 --no-pager'; die "a service did not start"; }

step 7 "Test: ban a fake IP, check nftables, remove it"
X 'cscli decisions add --ip 203.0.113.55 --duration 2m --reason "setup test" >/dev/null; sleep 12
   nft list ruleset 2>/dev/null | grep -q 203.0.113.55 && echo "      ✓ test ban reached nftables" || echo "      ! test ban not in nftables yet - check: nft list ruleset | grep crowdsec"
   cscli decisions delete --ip 203.0.113.55 >/dev/null'
echo
echo "== Done. Useful commands (pct exec $ID -- ...):"
echo "   cscli metrics                 what it reads and parses (lines from the npmproxy logs should appear)"
echo "   cscli decisions list          IPs banned right now (and the community blocklist with -a)"
echo "   cscli alerts list             what was detected"
echo "   cscli decisions delete --ip X unban someone"
echo "   Optional: free console at app.crowdsec.net -> cscli console enroll <key>"
