#!/bin/bash
# simplify-access.sh - less friction inside the home LAN. No prompts, safe to re-run.
#   Run as root on pve01:  bash maintenance/simplify-access.sh && ssh pve02 bash -s < maintenance/simplify-access.sh
#   1. rumbu: passwordless sudo
#   2. root shells always get the full PATH (no more 'pct/modprobe: command not found' after 'su')
#   3. SSH: root on pve01 <-> root on pve02 trust each other; your laptop/PC key works for rumbu and root;
#      password login still allowed from the LAN (192.168.x.x) as a fallback; short names 'pve01'/'pve02'
#   4. Each host can see the OTHER host's NVR backups (read-only use, separate folder = no collisions),
#      so a container from one host can be restored on the other straight from the GUI.
#   Internet-facing services, Proxmox/UniFi/NVR admin logins are NOT touched.
set -u
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
T=6
step() { echo; echo "[$1/$T] $2"; }
ok()   { echo "      ✓ $1"; }
warn() { echo "      ! $1"; }
die()  { echo "      ✗ $1"; exit 1; }
H=$(hostname)
case $H in pve01) OTHER=pve02; OIP=192.168.1.144; MYSUB=/proxmox; OSUB=/proxmox-pve02 ;;
           pve02) OTHER=pve01; OIP=192.168.1.197; MYSUB=/proxmox-pve02; OSUB=/proxmox ;;
           *) die "run on pve01 or pve02" ;; esac

step 1 "Checking"
[ "$(id -u)" = 0 ] || die "run as root (sudo -i)"
ok "$H (other host: $OTHER $OIP)"

step 2 "Passwordless sudo for rumbu"
id rumbu >/dev/null 2>&1 || die "user rumbu missing"
command -v sudo >/dev/null || apt-get -y -qq install sudo >/dev/null
echo "rumbu ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/90-rumbu && chmod 440 /etc/sudoers.d/90-rumbu
visudo -cq && ok "sudo without password" || { rm -f /etc/sudoers.d/90-rumbu; die "sudoers check failed - removed"; }

step 3 "Full PATH in every root shell"
grep -q "simplify-access PATH" /root/.bashrc 2>/dev/null || \
  echo 'export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH   # simplify-access PATH' >> /root/.bashrc
ok "/root/.bashrc (also covers 'su' without '-')"

step 4 "SSH keys and trust"
mkdir -p /root/.ssh /home/rumbu/.ssh && chmod 700 /root/.ssh /home/rumbu/.ssh
[ -f /root/.ssh/id_ed25519 ] || ssh-keygen -q -t ed25519 -N "" -C "root@$H" -f /root/.ssh/id_ed25519
add_key() { # file key
  grep -qF "$2" "$1" 2>/dev/null || echo "$2" >> "$1"; }
touch /root/.ssh/authorized_keys /home/rumbu/.ssh/authorized_keys
# no prompts: if the other host already lets us in, swap root keys automatically
if ssh -n -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new root@$OIP true 2>/dev/null; then
  add_key /root/.ssh/authorized_keys "$(ssh -n root@$OIP 'test -f /root/.ssh/id_ed25519 || ssh-keygen -q -t ed25519 -N "" -f /root/.ssh/id_ed25519; cat /root/.ssh/id_ed25519.pub')"
  ssh -n root@$OIP "grep -qF '$(cat /root/.ssh/id_ed25519.pub)' /root/.ssh/authorized_keys || echo '$(cat /root/.ssh/id_ed25519.pub)' >> /root/.ssh/authorized_keys"
  ok "root keys swapped with $OTHER"
else
  warn "can't reach root@$OTHER yet - keys not swapped (other steps still done)"
fi
# rumbu gets the same keys root already trusts (your laptop/PC)
for k in $(grep -oE "^(ssh-ed25519|ssh-rsa|ecdsa-[^ ]+) [A-Za-z0-9+/=]+" /root/.ssh/authorized_keys | tr ' ' '#'); do add_key /home/rumbu/.ssh/authorized_keys "${k//#/ }"; done
chown -R rumbu:rumbu /home/rumbu/.ssh; chmod 600 /root/.ssh/authorized_keys /home/rumbu/.ssh/authorized_keys 2>/dev/null
grep -q "simplify-access hosts" /root/.ssh/config 2>/dev/null || cat >> /root/.ssh/config <<EOF
# simplify-access hosts (appended; existing entries such as the GitHub deploy key are kept)
Host pve01
  HostName 192.168.1.197
  User root
Host pve02
  HostName 192.168.1.144
  User root
Host 192.168.* pve0*
  StrictHostKeyChecking accept-new
EOF
chmod 600 /root/.ssh/config
grep -q " $OTHER\b" /etc/hosts || echo "$OIP $OTHER.home.rumbu.ro $OTHER" >> /etc/hosts
cat > /etc/ssh/sshd_config.d/20-lan.conf <<'EOF'
# simplify-access: from the home LAN anyone (root too) may log in with a password; from outside keys only
PermitRootLogin prohibit-password
Match Address 192.168.0.0/16
  PasswordAuthentication yes
  PermitRootLogin yes
Match all
EOF
sshd -t && systemctl reload ssh && ok "sshd: keys everywhere, passwords from LAN only, short names pve01/pve02"

step 5 "Access to $OTHER's NVR backups (storage 'nvr-$OTHER')"
if pvesm status --storage nvr-$OTHER >/dev/null 2>&1; then ok "already there"
elif [ -r /etc/pve/priv/storage/nvr-backup.pw ]; then
  pvesm add cifs nvr-$OTHER --server 192.168.1.202 --share backup --subdir $OSUB --username svc-backup \
    --password "$(cat /etc/pve/priv/storage/nvr-backup.pw)" --smbversion 3.11 --content backup \
    --prune-backups keep-all=1 && ok "nvr-$OTHER -> //192.168.1.202/backup$OSUB (restore from the GUI; nothing is pruned there)"
else warn "no nvr-backup password on this host - skipped"; fi

step 6 "Summary"
echo
ssh -n -o BatchMode=yes -o ConnectTimeout=5 $OTHER true 2>/dev/null && ok "ssh $OTHER works without password" \
  || warn "ssh $OTHER not yet passwordless - run this script on $OTHER and paste this host's key there"
cat <<EOF

  Done on $H.
    sudo -i                    -> root shell, no password
    ssh pve01 / ssh pve02      -> root on the other host, no password (once both sides are done)
    scp file pve02:/tmp/       -> copy between hosts
    Restore a CT from the other host: Datacenter > storage nvr-$OTHER > Backups > Restore
  Undo: rm /etc/sudoers.d/90-rumbu /etc/ssh/sshd_config.d/20-lan.conf; systemctl reload ssh; pvesm remove nvr-$OTHER
EOF
