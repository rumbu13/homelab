#!/bin/bash
# setup-pve-ntfy.sh - Proxmox notifications (backups, disks, updates, ...) -> ntfy topic home-alerts, on pve01 AND pve02.
#   Email can't leave the house (port 25 blocked), so today those notifications go nowhere.
#   Uses ntfy's internal address (works even when NPM is down) and an access token for user 'kuma'
#   (already allowed to write to home-alerts). No prompts.
# Run as root on pve01:  bash maintenance/setup-pve-ntfy.sh
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
T=4
step() { echo; echo "[$1/$T] $2"; }
ok()   { echo "      ✓ $1"; }
die()  { echo "      ✗ $1"; exit 1; }
URL="http://192.168.10.162/home-alerts"
b64() { printf '%s' "$1" | base64 -w0; }

step 1 "ntfy access token (CT 162 on pve02)"
ssh -n -o BatchMode=yes pve02 true 2>/dev/null || die "ssh pve02 not passwordless yet - run simplify-access.sh first"
TOK=$(ssh -n pve02 "pct exec 162 -- docker exec ntfy ntfy token add kuma 2>&1" | grep -oE "tk_[A-Za-z0-9]+" | head -1)
[ -n "$TOK" ] || die "could not create a token for ntfy user kuma"
ok "token created for user kuma"

# the same commands for both hosts
CMDS=$(cat <<EOF
pvesh delete /cluster/notifications/matchers/ntfy-all >/dev/null 2>&1
pvesh delete /cluster/notifications/endpoints/webhook/ntfy >/dev/null 2>&1
pvesh create /cluster/notifications/endpoints/webhook --name ntfy --method post --url '$URL' \
  --header 'name=Authorization,value=$(b64 'Bearer {{ secrets.token }}')' \
  --header 'name=Title,value=$(b64 '{{ title }}')' \
  --header 'name=Tags,value=$(b64 'proxmox,{{ severity }}')' \
  --body '$(b64 '{{ message }}')' \
  --secret 'name=token,value=$(b64 "$TOK")' --comment 'ntfy home-alerts'
pvesh create /cluster/notifications/matchers --name ntfy-all --target ntfy --comment 'everything to ntfy'
pvesh create /cluster/notifications/targets/ntfy/test
EOF
)

step 2 "pve01: webhook target + 'send everything' rule"
bash -c "$CMDS" && ok "pve01 configured, test notification sent" || die "pve01 failed"

step 3 "pve02: same"
ssh pve02 "export PATH=/usr/sbin:/sbin:\$PATH; $CMDS" && ok "pve02 configured, test notification sent" || die "pve02 failed"

step 4 "Summary"
cat <<EOF

  Two test notifications should be on your phone now (topic home-alerts), one from each host.
  Proxmox GUI: Datacenter > Notifications shows target 'ntfy' and matcher 'ntfy-all'.
  The old mail target stays (harmless); to silence its retries: postsuper -d ALL on both hosts.
EOF
