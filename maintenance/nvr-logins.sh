#!/bin/bash
# nvr-logins.sh - READ-ONLY inventory: who logs in to the NVR's Samba shares, and where NVR logins are stored.
#   Changes nothing. Passwords are never printed. Safe to run any time (also later, to see if old users are still used).
# Run as root on pve01:  bash maintenance/nvr-logins.sh
export PATH=/usr/local/sbin:/usr/sbin:/sbin:$PATH
NVR=192.168.1.202
mask() { sed -E 's/(password|pass)=[^, ]*/\1=***/g'; }

echo "=== 1. Live sessions on the NVR (user, client IP, share) ==="
if [ -r /root/.nvr-ssh-pass ] && command -v sshpass >/dev/null; then
  sshpass -f /root/.nvr-ssh-pass ssh -o StrictHostKeyChecking=accept-new root@$NVR \
    'echo "-- users (pid, user, group, machine)"; smbstatus -b 2>/dev/null | sed -n "5,200p"; echo "-- shares in use"; smbstatus -S 2>/dev/null | sed -n "3,200p" | awk "{print \$1, \$3}" | sort -u; echo "-- Samba users defined"; pdbedit -L 2>/dev/null | cut -d: -f1'
else echo "  (no /root/.nvr-ssh-pass - skipped)"; fi

for H in pve01 pve02; do
  if [ $H = pve01 ]; then RUN="bash -c"; else RUN="ssh -n pve02"; fi
  echo; echo "=== 2. $H: host mounts (fstab + live) ==="
  $RUN 'grep -E "cifs|//192.168.1.202" /etc/fstab' | mask | sed 's/^/  /'
  $RUN 'findmnt -rn -t cifs -o TARGET,SOURCE,OPTIONS' | sed -E 's/,?username=([^,]*)/ USER=\1/; s/ [^ ]*$//' | sed 's/^/  live: /'
  echo "=== 2b. $H: Proxmox storages on the NVR ==="
  $RUN "awk '/^cifs:/{s=\$2} s&&/username/{print \"  \" s \" -> user \" \$2} /^\$/{s=\"\"}' /etc/pve/storage.cfg"
  echo "=== 2c. $H: credential files ==="
  $RUN 'for f in /root/.smb/*.cred /etc/*.cred /root/.*cred*; do [ -f "$f" ] && echo "  $f -> $(sed -n "s/^username=//p" "$f")"; done; true'
  echo "=== 2d. $H: containers mounting the NVR themselves (not via the host) ==="
  for ct in $($RUN "pct list 2>/dev/null | awk 'NR>1 && \$2==\"running\"{print \$1}'"); do
    out=$($RUN "pct exec $ct -- sh -c 'findmnt -rn -t cifs -o TARGET,SOURCE 2>/dev/null; grep -hs cifs /etc/fstab' </dev/null" 2>/dev/null | mask)
    [ -n "$out" ] && echo "$out" | sed "s/^/  CT $ct: /"
  done
  echo "=== 2e. $H: containers using the host's NVR mounts (bind) ==="
  $RUN 'grep -lE "mp[0-9]+: /mnt/nvr" /etc/pve/lxc/*.conf 2>/dev/null | while read f; do echo "  CT $(basename $f .conf): $(grep -oE "mp[0-9]+: /mnt/nvr[^,]*" $f | tr "\n" " ")"; done; true'
done
echo
echo "Nothing was changed."
