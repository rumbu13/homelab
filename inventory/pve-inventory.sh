#!/usr/bin/env bash
# pve-inventory.sh — READ-ONLY inventory dump of a Proxmox VE host and all its guests.
# Changes nothing: no apt update, no restarts, no writes except the report file.
# Usage (as root on the Proxmox host):  bash pve-inventory.sh
# Output: /root/pve-inventory-<host>-<date>.txt

set -u
HOST=$(hostname -s)
OUT="/root/pve-inventory-${HOST}-$(date +%Y%m%d-%H%M).txt"
TO=20   # timeout (s) for each command run inside a guest

[ "$(id -u)" -eq 0 ] || { echo "Run as root."; exit 1; }
command -v pveversion >/dev/null || { echo "This is not a Proxmox host."; exit 1; }

# Mask obvious secrets before they hit the report
redact() { sed -E 's/((pass(word|wd)?|secret|token|api[_-]?key|psk)[^=:]*[=:][[:space:]]*).*/\1<REDACTED>/I'; }
section() { printf '\n\n#################### %s ####################\n' "$1"; echo ">> $1" >&2; }
run()     { printf '\n$ %s\n' "$1"; timeout 60 bash -c "$1" 2>&1 | redact; }
gx()      { printf '\n[CT %s]$ %s\n' "$1" "$2"; timeout "$TO" pct exec "$1" -- sh -c "$2" 2>&1 | redact; }

main() {
  section "HOST"
  run "hostname -f; date; uptime"
  run "pveversion -v"
  run "lscpu | grep -E 'Model name|^CPU\(s\)|Thread|Socket'"
  run "free -h"
  run "dmidecode -t system -t baseboard 2>/dev/null | grep -E 'Manufacturer|Product Name|Version'"
  run "lspci | grep -Ei 'vga|3d|nvidia|sata|nvme|raid|ethernet|network|usb'"
  run "lsusb"
  run "command -v nvidia-smi >/dev/null && nvidia-smi --query-gpu=name,driver_version,memory.used,memory.total,temperature.gpu --format=csv || echo 'no nvidia-smi on host'"
  run "sensors 2>/dev/null || echo 'lm-sensors not installed'"
  run "cat /etc/modules; ls /etc/modprobe.d; cat /etc/kernel/cmdline 2>/dev/null; grep -v '^#' /etc/default/grub | grep -v '^$'"

  section "STORAGE"
  run "lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT,MODEL"
  run "df -hT -x tmpfs -x devtmpfs"
  run "cat /etc/fstab"
  run "pvesm status"
  run "cat /etc/pve/storage.cfg"
  run "zpool list 2>/dev/null && zpool status 2>/dev/null && zfs list -o name,used,avail,refer,mountpoint || echo 'no ZFS'"
  run "pvs; vgs; lvs"
  for d in $(lsblk -dn -o NAME,TYPE | awk '$2=="disk"{print $1}'); do
    run "smartctl -H -A /dev/$d 2>/dev/null | grep -Ei 'overall|result|Power_On_Hours|Reallocated|Pending|Wear|Percentage Used|Media and Data|Temperature' || echo 'no SMART data (smartmontools missing?)'"
  done

  section "NETWORK"
  run "ip -br addr"
  run "ip route"
  run "cat /etc/network/interfaces"
  run "cat /etc/resolv.conf; cat /etc/hosts"
  run "ss -tulpn"
  run "ls /etc/pve/firewall/ 2>/dev/null && cat /etc/pve/firewall/cluster.fw 2>/dev/null"
  run "pvecm status 2>&1 | head -25"

  section "UPDATES & REPOS (apt cache not refreshed)"
  run "grep -rhv '^#' /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null | grep -v '^$'"
  run "echo \"upgradable packages: \$(apt list --upgradable 2>/dev/null | tail -n +2 | wc -l)\""

  section "BACKUPS, JOBS, TASKS"
  run "cat /etc/pve/jobs.cfg 2>/dev/null; cat /etc/pve/vzdump.cron 2>/dev/null"
  for s in $(pvesm status --content backup 2>/dev/null | awk 'NR>1{print $1}'); do
    run "pvesm list $s --content backup"
  done
  run "pvenode task list --limit 40 2>/dev/null || tail -n 40 /var/log/pve/tasks/index"
  run "crontab -l 2>/dev/null; ls -l /etc/cron.d"
  run "systemctl list-timers --all --no-pager | head -40"

  section "EXTRA STUFF INSTALLED ON THE HOST"
  run "systemctl list-units --type=service --state=running --no-pager --no-legend --plain | cut -d' ' -f1"
  run "command -v docker >/dev/null && docker ps -a || echo 'no docker on host'"
  run "ls -la /var/lib/vz/snippets 2>/dev/null; ls /root /opt /srv 2>/dev/null"

  section "GUEST OVERVIEW"
  run "pvesh get /cluster/resources --type vm --noborder"
  run "pct list"
  run "qm list"

  for id in $(pct list | awk 'NR>1{print $1}'); do
    name=$(pct config "$id" | awk '/^hostname:/{print $2}')
    section "LXC $id — $name"
    run "pct config $id"
    run "pct status $id"
    run "pct listsnapshot $id"
    if pct status "$id" | grep -q running; then
      gx "$id" 'grep PRETTY_NAME /etc/os-release; uptime'
      gx "$id" 'df -h -x tmpfs -x devtmpfs -x overlay'
      gx "$id" 'ss -tulpn 2>/dev/null || netstat -tulpn'
      gx "$id" 'systemctl list-units --type=service --state=running --no-pager --no-legend --plain 2>/dev/null | cut -d" " -f1'
      gx "$id" 'ps -eo rss,comm --sort=-rss | head -8'
      gx "$id" 'command -v docker >/dev/null && { docker ps -a --format "table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}"; docker volume ls; docker system df; } || echo "no docker"'
      gx "$id" 'ls /opt /srv 2>/dev/null; ls -l /var/log/apt/history.log 2>/dev/null'
      gx "$id" 'last -n 5 2>/dev/null | head -5'
    else
      echo "(stopped — config only)"
    fi
  done

  for id in $(qm list | awk 'NR>1{print $1}'); do
    name=$(qm config "$id" | awk '/^name:/{print $2}')
    section "VM $id — $name"
    run "qm config $id"
    run "qm status $id"
    run "qm listsnapshot $id"
    if qm status "$id" | grep -q running; then
      run "qm guest cmd $id get-osinfo 2>&1 | head -20"
    fi
  done

  section "END"
  date
}

main > "$OUT"
echo
echo "Done: $OUT  ($(wc -l < "$OUT") lines)"
echo "Skim it before sharing: secrets are masked by pattern, not guaranteed."
