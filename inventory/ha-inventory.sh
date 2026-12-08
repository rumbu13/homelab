#!/usr/bin/env bash
# ha-inventory.sh — READ-ONLY inventory of a Home Assistant OS / Supervised install.
# Run inside the "Terminal & SSH" (or "Advanced SSH & Web Terminal") add-on:
#   bash ha-inventory.sh
# Output: /share/ha-inventory-<date>.txt   (no tokens: config entry data is never dumped)

set -u
OUT="/share/ha-inventory-$(date +%Y%m%d-%H%M).txt"
CFG=/config; [ -d /homeassistant ] && CFG=/homeassistant
S="$CFG/.storage"
HAS_JQ=0; command -v jq >/dev/null && HAS_JQ=1

redact() { sed -E 's/((pass(word)?|secret|token|api[_-]?key|psk|client_id)[^:=]*[:=][[:space:]]*).*/\1<REDACTED>/I'; }
section() { printf '\n\n#################### %s ####################\n' "$1"; echo ">> $1" >&2; }
run()     { printf '\n$ %s\n' "$1"; timeout 60 bash -c "$1" 2>&1 | redact; }
j()       { [ $HAS_JQ = 1 ] && run "$1" || echo "(jq not available — skipped)"; }

main() {
  section "SYSTEM"
  run "ha info"
  run "ha host info"
  run "ha os info"
  run "ha core info"
  run "ha supervisor info"
  run "ha resolution info"          # unsupported / unhealthy / open issues
  run "df -h"

  section "HARDWARE & NETWORK"
  run "ha hardware info | grep -Ei 'name|subsystem|by_id|dev_path|model|vendor' | head -150"
  run "ha network info"

  section "ADD-ONS"
  j "ha addons --raw-json | jq -r '.data.addons[] | [.name, .version, (if .update_available then \"UPDATE→\"+.version_latest else \"ok\" end), .state] | @tsv'"

  section "BACKUPS"
  j "ha backups --raw-json | jq -r '.data.backups[] | [.date[0:10], .name, .type, (.size|tostring)+\" MB\", (.location // \"local\")] | @tsv'"
  run "ha mounts info"

  section "INTEGRATIONS (config entries — no credentials)"
  j "jq -r '.data.entries[] | [.domain, .title, (.disabled_by // \"enabled\"), .source] | @tsv' $S/core.config_entries | sort"
  j "jq -r '.data.entries[].domain' $S/core.config_entries | sort | uniq -c | sort -rn"

  section "DEVICES"
  j "jq '.data.devices | length' $S/core.device_registry"
  j "jq -r '.data.devices[] | [(.manufacturer // \"?\"), (.model // \"?\")] | @tsv' $S/core.device_registry | sort | uniq -c | sort -rn"
  j "jq -r '.data.devices[] | select(.disabled_by != null) | (.name_by_user // .name)' $S/core.device_registry"

  section "ENTITIES"
  j "jq '.data.entities | length' $S/core.entity_registry"
  j "jq '[.data.entities[] | select(.disabled_by != null)] | length' $S/core.entity_registry"
  j "jq -r '.data.entities[].entity_id | split(\".\")[0]' $S/core.entity_registry | sort | uniq -c | sort -rn"
  j "jq -r '.data.entities[] | .platform' $S/core.entity_registry | sort | uniq -c | sort -rn"

  section "AUTOMATIONS / SCRIPTS / SCENES"
  run "grep -c '^- id:' $CFG/automations.yaml 2>/dev/null; grep -E '^\s*alias:' $CFG/automations.yaml 2>/dev/null"
  run "grep -E '^[a-z0-9_]+:$' $CFG/scripts.yaml 2>/dev/null"
  run "grep -c '^- id:' $CFG/scenes.yaml 2>/dev/null"
  run "ls $CFG/blueprints/automation/* 2>/dev/null"

  section "CUSTOM COMPONENTS (HACS etc.)"
  run "ls -1 $CFG/custom_components 2>/dev/null"
  run "ls -1 $CFG/www/community 2>/dev/null"

  section "CONFIG FILES"
  run "ls -la $CFG"
  run "cat $CFG/configuration.yaml"
  run "ls -la $CFG/packages 2>/dev/null"
  run "du -sh $CFG $CFG/home-assistant_v2.db 2>/dev/null"

  section "RECENT ERRORS"
  run "ha core logs 2>/dev/null | grep -E 'ERROR|WARNING' | tail -60"

  section "END"; date
}

main > "$OUT"
echo "Done: $OUT ($(wc -l < "$OUT") lines). Skim before sharing."
