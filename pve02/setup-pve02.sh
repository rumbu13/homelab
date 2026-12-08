#!/bin/bash
# setup-pve02.sh - base setup for a fresh Proxmox VE 9 host (pve02), same baseline as pve01:
#   no-subscription repos, subscription popup removed (survives updates), full upgrade,
#   VLAN-aware vmbr0, admin user "rumbu" with sudo + your SSH keys, Europe/Bucharest time.
# Password login over SSH stays ON until you have tested key login (last step, by hand).
#
# From pve01 (copies your keys and the script, then runs it):
#   sudo cat /home/rumbu/.ssh/authorized_keys | ssh root@192.168.1.144 'cat > /tmp/rumbu.keys'
#   scp setup-pve02.sh root@192.168.1.144:/tmp/ && ssh root@192.168.1.144 bash /tmp/setup-pve02.sh
set -eu
[ -s /tmp/rumbu.keys ] || { echo "/tmp/rumbu.keys missing - copy the SSH keys first"; exit 1; }
. /etc/os-release
echo "== $(hostname -f) - Debian $VERSION_CODENAME, $(pveversion)"

# 1. Repositories: enterprise off, no-subscription on (deb822 format, Proxmox 9)
for f in /etc/apt/sources.list.d/pve-enterprise.sources /etc/apt/sources.list.d/ceph.sources; do
  [ -f "$f" ] && { grep -q '^Enabled: no' "$f" || echo "Enabled: no" >> "$f"; }
done
cat > /etc/apt/sources.list.d/proxmox.sources <<EOF
Types: deb
URIs: http://download.proxmox.com/debian/pve
Suites: $VERSION_CODENAME
Components: pve-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
EOF

# 2. Subscription popup, re-applied after every package update
cat > /usr/local/sbin/pve-no-nag <<'EOF'
#!/bin/sh
f=/usr/share/javascript/proxmox-widget-toolkit/proxmoxlib.js
[ -s "$f" ] || exit 0
grep -q NoMoreNagging "$f" && exit 0
sed -i.orig -E 's/(function\(orig_cmd\) \{)/\1\n\torig_cmd(); \/\/ NoMoreNagging\n\treturn;/' "$f"
systemctl restart pveproxy.service
EOF
chmod 755 /usr/local/sbin/pve-no-nag
echo 'DPkg::Post-Invoke { "/usr/local/sbin/pve-no-nag"; };' > /etc/apt/apt.conf.d/no-nag-script

# 3. Updates + basic tools
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get -y -qq full-upgrade
apt-get -y -qq install sudo curl htop ncdu ethtool smartmontools >/dev/null
/usr/local/sbin/pve-no-nag
timedatectl set-timezone Europe/Bucharest

# 4. VLAN-aware bridge (containers can then be put on VLAN 10 with tag=10)
if ! grep -q 'bridge-vlan-aware yes' /etc/network/interfaces; then
  cp /etc/network/interfaces /etc/network/interfaces.bak
  sed -i '/^iface vmbr0 inet/,/^$/ s/^\(\s*bridge-fd .*\)$/\1\n\tbridge-vlan-aware yes\n\tbridge-vids 2-4094/' /etc/network/interfaces
  grep -q 'bridge-vlan-aware yes' /etc/network/interfaces || { echo "could not edit vmbr0 - left unchanged"; cp /etc/network/interfaces.bak /etc/network/interfaces; }
  ifreload -a && echo "vmbr0 is VLAN-aware"
fi

# 5. Admin user rumbu: sudo, your SSH keys, Proxmox web login as rumbu@pam with full rights
id rumbu >/dev/null 2>&1 || useradd -m -s /bin/bash -G sudo rumbu
install -d -m 700 -o rumbu -g rumbu /home/rumbu/.ssh
install -m 600 -o rumbu -g rumbu /tmp/rumbu.keys /home/rumbu/.ssh/authorized_keys
pveum user add rumbu@pam 2>/dev/null || true
pveum acl modify / --users rumbu@pam --roles Administrator
rm -f /tmp/rumbu.keys

echo
echo "== done. Now, from your PC:"
echo "   1. ssh -t root@192.168.1.144 passwd rumbu   (password for sudo and the web UI as rumbu@pam)"
echo "   2. ssh rumbu@192.168.1.144 sudo -v           (must log in with your key, no password; sudo asks the new one)"
echo "   3. when 1 and 2 work, turn off SSH password login (as rumbu, with sudo):"
echo "      sudo sh -c 'printf \"PasswordAuthentication no\nPermitRootLogin prohibit-password\n\" > /etc/ssh/sshd_config.d/10-keys-only.conf && systemctl reload ssh'"
