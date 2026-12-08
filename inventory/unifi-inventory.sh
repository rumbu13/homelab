#!/usr/bin/env bash
# unifi-inventory.sh — READ-ONLY dump of UniFi Network config from a UniFi OS console
# (UDM / UDM Pro / UDM SE / UCG / UDR / Cloud Key Gen2+). Changes nothing.
# Needs: curl, jq   (apt install jq)
# Usage: UNIFI_HOST=192.168.1.1 UNIFI_USER=readonly bash unifi-inventory.sh
# Use a LOCAL account (no cloud SSO / 2FA). A "View Only" local admin is enough.

set -u
HOST="${UNIFI_HOST:-192.168.1.1}"
USER="${UNIFI_USER:-}"
SITE="${UNIFI_SITE:-default}"
OUT="unifi-inventory-$(date +%Y%m%d-%H%M).txt"

command -v jq >/dev/null || { echo "Install jq first: apt install jq"; exit 1; }
[ -n "$USER" ] || read -rp "UniFi local username: " USER
read -rsp "Password: " PASS; echo

JAR=$(mktemp); HDR=$(mktemp); trap 'rm -f "$JAR" "$HDR"' EXIT
B="https://$HOST"
N="/proxy/network/api/s/$SITE"
V2="/proxy/network/v2/api/site/$SITE"

code=$(curl -sk -c "$JAR" -D "$HDR" -H 'Content-Type: application/json' \
  -d "$(jq -nc --arg u "$USER" --arg p "$PASS" '{username:$u,password:$p,rememberMe:false}')" \
  -o /dev/null -w '%{http_code}' "$B/api/auth/login")
unset PASS
[ "$code" = "200" ] || { echo "Login failed (HTTP $code). Local account? 2FA off? Old controller on :8443?"; exit 1; }
CSRF=$(grep -i '^x-csrf-token:' "$HDR" | awk '{print $2}' | tr -d '\r')

# Mask secrets: every x_* field (UniFi's convention for secrets) and anything password/psk/secret/token-like
REDACT='walk(if type=="object" then with_entries(if (.key|test("^x_|pass|secret|psk|token";"i")) then .value="<REDACTED>" else . end) else . end)'

get() {  # title  path  [jq filter]
  printf '\n\n########## %s ##########\n' "$1"; echo ">> $1" >&2
  curl -sk -b "$JAR" -H "X-CSRF-Token: $CSRF" "$B$2" | jq "$REDACT | ${3:-.}" 2>&1 || echo "(not available on this version)"
}

main() {
  get "SYSTEM"            "$N/stat/sysinfo" '.data[] | {name,hostname,version,build,timezone}'
  get "HEALTH"            "$N/stat/health"  '.data[] | {subsystem,status,num_user,num_ap,num_sw,num_gw,isp_name}'

  get "DEVICES"           "$N/stat/device" '.data[] | {name,model,type,version,upgradable,ip,mac,state,uptime,
                             uplink:((.uplink // {}) | {uplink_device_name,uplink_remote_port,type,speed}),
                             ports:[.port_table[]? | {idx:.port_idx,name,up,speed,poe:.poe_enable,
                                    native:.native_networkconf_id,profile:.portconf_id}],
                             port_overrides}'

  get "NETWORKS (incl. WAN, VPN)" "$N/rest/networkconf" '.data'
  get "WIFI"              "$N/rest/wlanconf" '.data[] | {name,enabled,security,wpa_mode,wpa3_support,wpa3_transition,
                             networkconf_id,is_guest,l2_isolation,hide_ssid,wlan_bands,mac_filter_enabled,_id}'
  get "PORT PROFILES"     "$N/rest/portconf" '.data[] | {name,forward,native_networkconf_id,tagged_networkconf_ids,
                             excluded_networkconf_ids,poe_mode,_id}'

  get "PORT FORWARDS"     "$N/rest/portforward" '.data[] | {name,enabled,proto,src,dst_port,fwd,fwd_port,pfwd_interface}'
  get "FIREWALL ZONES (Network 9+)"    "$V2/firewall/zone"
  get "FIREWALL POLICIES (Network 9+)" "$V2/firewall-policies"
  get "FIREWALL RULES (legacy)"        "$N/rest/firewallrule" '.data'
  get "FIREWALL GROUPS"   "$N/rest/firewallgroup" '.data[] | {name,group_type,group_members}'
  get "TRAFFIC RULES"     "$V2/trafficrules"
  get "STATIC ROUTES"     "$N/rest/routing" '.data'
  get "STATIC DNS"        "$V2/static-dns"

  get "FIXED IPs / NAMED CLIENTS" "$N/rest/user" '.data[] | select(.use_fixedip==true or .name!=null)
                             | {name,mac,fixed_ip,network_id,use_fixedip}'
  get "ACTIVE CLIENTS"    "$N/stat/sta" '.data[] | {name:(.name // .hostname),ip,mac,oui,network,vlan,
                             wired:.is_wired,essid,sw_port}'

  get "SETTINGS"          "$N/get/setting" '.data'
  echo; date
}

main > "$OUT"
curl -sk -b "$JAR" -H "X-CSRF-Token: $CSRF" -X POST "$B/api/auth/logout" -o /dev/null
echo "Done: $OUT  ($(wc -l < "$OUT") lines). Skim before sharing (public IP, client names)."
