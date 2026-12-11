#!/bin/bash
# gen-services.sh - live access table from Nginx Proxy Manager + public DNS, as Markdown (for docs/SERVICES.md).
#   Outside = "Public" only if the NPM host has NO access list AND the name resolves on the internet (1.1.1.1).
# Run on pve01:  sudo bash docs/gen-services.sh > /tmp/live.md   (asks for the NPM login; stores nothing)
set -u
NPM=http://192.168.10.119:81
command -v jq >/dev/null || apt-get -y -qq install jq >/dev/null
command -v dig >/dev/null || apt-get -y -qq install bind9-dnsutils >/dev/null
read -r -p "NPM e-mail: " NU >&2; read -r -s -p "NPM password: " NP >&2; echo >&2
TOK=$(curl -s -H 'Content-Type: application/json' -d "$(jq -nc --arg u "$NU" --arg p "$NP" '{identity:$u,secret:$p}')" $NPM/api/tokens | jq -r '.token // empty')
unset NP; [ -n "$TOK" ] || { echo "NPM login failed" >&2; exit 1; }
H=(-H "Authorization: Bearer $TOK")
ACL=$(curl -s "${H[@]}" $NPM/api/nginx/access-lists | jq -c 'map({(.id|tostring): .name}) | add // {}')
echo "Generated $(date '+%Y-%m-%d %H:%M') from NPM + public DNS"
echo
echo "| Name | Target | Access list | Public DNS | Outside |"
echo "|---|---|---|---|---|"
curl -s "${H[@]}" $NPM/api/nginx/proxy-hosts | jq -r --argjson acl "$ACL" '
  sort_by(.domain_names[0])[] | [ (.domain_names|join(", ")), (.forward_scheme+"://"+.forward_host+":"+(.forward_port|tostring)),
  (if .access_list_id==0 then "-" else ($acl[(.access_list_id|tostring)] // ("#"+(.access_list_id|tostring))) end),
  (if .enabled==1 or .enabled==true then "on" else "off" end) ] | @tsv' |
while IFS=$'\t' read -r name target acl en; do
  first=${name%%,*}
  pub=$(dig +short @1.1.1.1 "$first" A 2>/dev/null | tail -1)
  [ -n "$pub" ] && dns="yes" || dns="no"
  if [ "$en" = off ]; then out="disabled"; elif [ "$acl" = "-" ] && [ "$dns" = yes ]; then out="**Public**"
  elif [ "$dns" = yes ]; then out="LAN (name public, blocked by list)"; else out="LAN / VPN"; fi
  echo "| $name | $target | $acl | $dns | $out |"
done
