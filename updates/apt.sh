#!/bin/bash
# /usr/bin/update for a container whose service is a normal Debian package (Mosquitto, Postfix, Samba...).
#   update --check   only looks for waiting package updates, prints installed= / latest= / note= (their names)
set -e
export DEBIAN_FRONTEND=noninteractive

if [ "${1:-}" = "--check" ]; then
  apt-get update -qq
  names=$(apt list --upgradable 2>/dev/null | grep upgradable | cut -d/ -f1 || true)
  count=$(echo "$names" | grep -c . || true)
  echo "installed=current"
  case $count in 0) echo "latest=current" ;; 1) echo "latest=1 package" ;; *) echo "latest=$count packages" ;; esac
  if [ "$count" -gt 0 ]; then echo "note=$(echo $names | sed 's/ /, /g')"; fi
  exit 0
fi
apt-get update -qq
apt-get -y upgrade
echo "✓ Packages up to date"
