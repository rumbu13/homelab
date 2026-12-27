#!/bin/bash
# /usr/bin/update for a container whose service is a normal Debian package (Mosquitto, Postfix, Samba...).
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get -y upgrade
echo "✓ Packages up to date"
