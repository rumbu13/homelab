#!/bin/bash
# /usr/bin/update for a container whose service is a normal Debian package (Mosquitto, Postfix, Samba...).
#   update --check   only counts the waiting package updates, prints installed= / latest=
set -e
export DEBIAN_FRONTEND=noninteractive

if [ "${1:-}" = "--check" ]; then
  apt-get update -qq
  count=$(apt list --upgradable 2>/dev/null | grep -c upgradable || true)
  echo "installed=current"
  if [ "$count" -gt 0 ]; then echo "latest=$count packages"; else echo "latest=current"; fi
  exit 0
fi
apt-get update -qq
apt-get -y upgrade
echo "✓ Packages up to date"
