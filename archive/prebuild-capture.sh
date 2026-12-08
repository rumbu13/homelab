#!/bin/bash
# prebuild-capture.sh — READ-ONLY capture of the current Proxmox host configuration, before the rebuild.
# Changes nothing. Writes one report to the healthy 16 TB pool (falls back to /root).
# Usage (as root on the Proxmox host): bash prebuild-capture.sh

set -u
OUTDIR=/hdd16tb/rescue; mountpoint -q /hdd16tb 2>/dev/null || OUTDIR=/root
mkdir -p "$OUTDIR"
OUT="$OUTDIR/prebuild-$(hostname -s)-$(date +%Y%m%d-%H%M).txt"

redact() { sed -E 's/((pass(word|wd)?|secret|token|api[_-]?key|psk|community)[^=:]*[=:][[:space:]]*).*/\1<REDACTED>/I'; }
section() { printf '\n\n#################### %s ####################\n' "$1"; echo ">> $1" >&2; }
run()     { printf '\n$ %s\n' "$1"; timeout 600 bash -c "$1" 2>&1 | redact; }
show()    { for f in "$@"; do [ -e "$f" ] && { printf '\n--- %s\n' "$f"; grep -v -E '^\s*(#|$)' "$f" 2>/dev/null | redact; }; done; }

main() {
  section "HOST"
  run "hostname -f; date; uptime; timedatectl | grep -E 'zone|NTP|synchronized'"
  run "pveversion -v | head -8; uname -r"

  section "DISKS"
  run "lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,UUID,MOUNTPOINTS,MODEL,SERIAL -e7"
  run "ls -l /dev/disk/by-id/ | grep -v -E 'part[0-9]|wwn-|nvme-eui|_1 ' | awk '{print \$9, \$10, \$11}'"
  run "blkid | grep -v loop"

  section "ZFS"
  run "zpool list -v"
  run "zpool status"
  run "zfs list -o name,used,avail,refer,mountpoint,compression,recordsize,atime,acltype,xattr"
  run "zfs get -s local -H all | awk '{print \$1, \$2, \$3}'"

  section "LVM"
  run "pvs; vgs; lvs -a"

  section "MOUNTS"
  run "findmnt -l -o TARGET,SOURCE,FSTYPE,OPTIONS | grep -v -E '^/(proc|sys|dev|run)|cgroup|tmpfs|^/var/lib/lxcfs'"
  show /etc/fstab
  run "ls /etc/systemd/system/*.mount /etc/systemd/system/*.automount 2>/dev/null"
  show /etc/systemd/system/*.mount /etc/systemd/system/*.automount

  section "PROXMOX STORAGE"
  show /etc/pve/storage.cfg
  run "pvesm status"
  for s in $(pvesm status 2>/dev/null | awk 'NR>1 && $3=="active"{print $1}'); do run "pvesm list $s | head -60"; done

  section "CONTAINERS AND VMS"
  run "pct list"
  run "qm list"
  for id in $(pct list 2>/dev/null | awk 'NR>1{print $1}'); do
    section "CT $id"
    show /etc/pve/lxc/$id.conf
  done
  for id in $(qm list 2>/dev/null | awk 'NR>1{print $1}'); do
    section "VM $id"
    show /etc/pve/qemu-server/$id.conf
  done
  show /etc/subuid /etc/subgid

  section "DATA PATHS: OWNERSHIP AND SIZE"
  paths=$( (grep -h -oP '^mp[0-9]+: \K/[^,]+' /etc/pve/lxc/*.conf 2>/dev/null; grep -h -oP 'lxc\.mount\.entry: \K/\S+' /etc/pve/lxc/*.conf 2>/dev/null; echo /hdd16tb; echo /shared) | sort -u)
  for p in $paths; do
    [ -e "$p" ] || { printf '\n%s  (MISSING)\n' "$p"; continue; }
    run "stat -c '%U(%u):%G(%g) %a %n' '$p'; find '$p' -mindepth 1 -maxdepth 2 -type d -printf '%u(%U):%g(%G) %m %p\n' 2>/dev/null | head -60"
  done
  run "du -xh -d2 /hdd16tb 2>/dev/null | sort -h | tail -40"

  section "SHARES"
  show /etc/samba/smb.conf
  run "testparm -s 2>/dev/null"
  run "pdbedit -L 2>/dev/null"
  run "getent passwd | awk -F: '\$3>=1000 && \$3<65000 {print \$1, \$3, \$4, \$6, \$7}'"
  run "getent group | awk -F: '\$3>=1000 && \$3<65000 {print \$1, \$3, \$4}'"
  show /etc/exports
  run "systemctl is-active smbd nmbd nfs-server 2>/dev/null"

  section "NETWORK"
  show /etc/network/interfaces /etc/network/interfaces.d/*
  run "ls /etc/pve/sdn/ 2>/dev/null"
  show /etc/pve/sdn/*.cfg
  run "ip -br link; ip -br addr"
  run "ip route; ip -6 route | head -10"
  run "bridge vlan show 2>/dev/null | head -40"
  show /etc/resolv.conf /etc/hosts

  section "GPU"
  run "nvidia-smi --query-gpu=name,driver_version,memory.total --format=csv 2>/dev/null || echo 'no nvidia-smi'"
  run "ls -l /dev/nvidia* /dev/dri 2>/dev/null"
  run "dpkg -l | grep -i -E 'nvidia|cuda' | awk '{print \$2, \$3}'"
  run "grep -l -E 'nvidia|/dev/dri' /etc/pve/lxc/*.conf 2>/dev/null"

  section "KERNEL AND BOOT"
  show /etc/kernel/cmdline /etc/default/grub /etc/modules /etc/modprobe.d/*.conf /etc/sysctl.conf /etc/sysctl.d/*.conf
  run "proxmox-boot-tool status 2>/dev/null; proxmox-boot-tool kernel list 2>/dev/null"

  section "SERVICES AND SCHEDULES"
  run "systemctl list-unit-files --state=enabled --no-pager --no-legend | awk '{print \$1}'"
  run "systemctl --failed --no-pager --no-legend"
  run "find /etc/systemd/system -maxdepth 1 -type f -name '*.service' -o -maxdepth 1 -type f -name '*.timer'"
  show $(find /etc/systemd/system -maxdepth 1 -type f \( -name '*.service' -o -name '*.timer' \) 2>/dev/null)
  run "for u in \$(cut -d: -f1 /etc/passwd); do c=\$(crontab -l -u \$u 2>/dev/null | grep -v -E '^\s*(#|\$)'); [ -n \"\$c\" ] && echo \"[\$u] \$c\"; done"
  show /etc/cron.d/*
  run "ls /etc/cron.hourly /etc/cron.daily /etc/cron.weekly /etc/cron.monthly"
  run "systemctl list-timers --all --no-pager | head -30"

  section "SCRIPTS AND EXTRAS"
  run "ls -la /usr/local/bin /usr/local/sbin /root"
  show /root/backup.sh
  show /etc/nut/*.conf /etc/postfix/main.cf
  run "grep -v -E '^\s*(#|$)' /etc/ssh/sshd_config; ls /etc/ssh/sshd_config.d/; wc -l /root/.ssh/authorized_keys 2>/dev/null"

  section "PACKAGES AND REPOS"
  run "grep -rhv '^#' /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null | grep -v '^\$'"
  run "apt-mark showmanual"

  section "PROXMOX CLUSTER CONFIG"
  show /etc/pve/datacenter.cfg /etc/pve/jobs.cfg /etc/pve/vzdump.cron /etc/pve/notifications.cfg /etc/pve/domains.cfg
  run "grep -E '^(user|group|role|token):' /etc/pve/user.cfg | cut -d: -f1-3"
  run "ls /etc/pve/firewall/ /etc/pve/nodes/*/ 2>/dev/null"
  show /etc/pve/firewall/cluster.fw /etc/pve/nodes/*/host.fw
  run "ls -l /etc/pve/local/*.pem 2>/dev/null"

  section "END"; date
}

main > "$OUT"
echo
echo "Done: $OUT ($(wc -l < "$OUT") lines)"
echo "Skim it before sharing: secrets are masked by pattern, not guaranteed."
