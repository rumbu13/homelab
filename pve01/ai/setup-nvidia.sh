#!/bin/bash
# setup-nvidia.sh - NVIDIA driver on pve01 (open kernel modules via DKMS) + automatic sync of the
# user-space libraries into every container tagged "gpu".
# Run as root:  sudo bash /tmp/setup-nvidia.sh [driver-version]
set -eu
VER=${1:-620.73.04}                       # latest Production Branch at the time of writing
RUN=/srv/shared/drivers/NVIDIA-Linux-x86_64-$VER.run
URL=https://us.download.nvidia.com/XFree86/Linux-x86_64/$VER/NVIDIA-Linux-x86_64-$VER.run

echo "== Driver $VER"

# 0. Secure Boot blocks unsigned DKMS modules
if [ -d /sys/firmware/efi ] && od -An -t u1 /sys/firmware/efi/efivars/SecureBoot-* 2>/dev/null | awk '{exit !($NF==1)}'; then
  echo "Secure Boot is ENABLED - disable it in the BIOS first (unsigned modules will not load)."; exit 1
fi

# 1. Build tools and kernel headers; keep nouveau away
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get -y -qq install proxmox-default-headers "proxmox-headers-$(uname -r)" build-essential dkms pkg-config
if [ ! -f /etc/modprobe.d/blacklist-nouveau.conf ]; then
  printf 'blacklist nouveau\noptions nouveau modeset=0\n' > /etc/modprobe.d/blacklist-nouveau.conf
  update-initramfs -u -k all >/dev/null
fi
if lsmod | grep -q '^nouveau'; then
  echo "nouveau is loaded - reboot once, then run this script again."; exit 1
fi

# 2. Installer into /srv/shared/drivers (kept for the containers)
mkdir -p /srv/shared/drivers
[ -f "$RUN" ] || curl -fL -o "$RUN" "$URL"
chmod 755 "$RUN"

# 3. Host install: open kernel modules (required for RTX 50), registered with DKMS
INSTALLED=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1 || true)
if [ "$INSTALLED" != "$VER" ]; then
  sh "$RUN" --silent --dkms --kernel-module-type=open --no-x-check --no-questions
fi

# 4. Modules and device nodes at every boot, persistence mode on
printf 'nvidia\nnvidia_uvm\n' > /etc/modules-load.d/nvidia.conf
cat > /etc/udev/rules.d/70-nvidia.rules <<'EOF'
KERNEL=="nvidia", RUN+="/bin/bash -c '/usr/bin/nvidia-smi -L >/dev/null; /bin/chmod 666 /dev/nvidia*'"
KERNEL=="nvidia_uvm", RUN+="/bin/bash -c '/usr/bin/nvidia-modprobe -c0 -u; /bin/chmod 666 /dev/nvidia-uvm*'"
EOF
cat > /etc/systemd/system/nvidia-persistence.service <<'EOF'
[Unit]
Description=NVIDIA persistence mode
After=systemd-modules-load.service
[Service]
Type=oneshot
ExecStart=/usr/bin/nvidia-smi -pm 1
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
modprobe nvidia; modprobe nvidia_uvm; nvidia-modprobe -c0 -u || true
systemctl daemon-reload; systemctl enable --now nvidia-persistence.service >/dev/null

# 5. Sync tool: same user-space version in every running container tagged "gpu"
cat > /usr/local/sbin/nvidia-sync <<'EOF'
#!/bin/bash
# nvidia-sync - keep NVIDIA user-space libraries in "gpu"-tagged containers equal to the host driver.
HOSTVER=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1)
[ -n "$HOSTVER" ] || { echo "host driver not loaded"; exit 1; }
RUN=/srv/shared/drivers/NVIDIA-Linux-x86_64-$HOSTVER.run
[ -f "$RUN" ] || { echo "installer $RUN missing"; exit 1; }
for id in $(pct list | awk 'NR>1{print $1}'); do
  pct config $id | grep -qE '^tags:.*\bgpu\b' || continue
  name=$(pct config $id | awk '/^hostname/{print $2}')
  # device passthrough (added once, needs a container restart)
  changed=0
  for d in /dev/nvidia0 /dev/nvidiactl /dev/nvidia-uvm /dev/nvidia-uvm-tools; do
    pct config $id | grep -q "^dev[0-9]*: $d\b" && continue
    n=0; while pct config $id | grep -q "^dev$n:"; do n=$((n+1)); done
    pct set $id --dev$n $d,mode=0666 && changed=1
  done
  if ! pct status $id | grep -q running; then echo "$id $name: stopped, skipped"; continue; fi
  [ $changed = 1 ] && { pct reboot $id; sleep 15; }
  CTVER=$(pct exec $id -- sh -c 'nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1')
  if [ "$CTVER" = "$HOSTVER" ]; then echo "$id $name: OK ($CTVER)"; continue; fi
  echo "$id $name: ${CTVER:-none} -> $HOSTVER"
  pct push $id "$RUN" /tmp/nvidia.run --perms 755
  pct exec $id -- sh /tmp/nvidia.run --silent --no-kernel-module --no-x-check --no-questions >/dev/null 2>&1 || echo "   install reported errors"
  pct exec $id -- rm -f /tmp/nvidia.run
  echo "   now: $(pct exec $id -- sh -c 'nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1')"
done
EOF
chmod 755 /usr/local/sbin/nvidia-sync
cat > /etc/systemd/system/nvidia-sync.service <<'EOF'
[Unit]
Description=Sync NVIDIA user-space into gpu containers
After=pve-guests.service nvidia-persistence.service
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nvidia-sync
EOF
cat > /etc/systemd/system/nvidia-sync.timer <<'EOF'
[Unit]
Description=Run nvidia-sync after boot and daily
[Timer]
OnBootSec=5min
OnUnitActiveSec=1d
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload; systemctl enable --now nvidia-sync.timer >/dev/null

# 6. Result
echo "== Host"
nvidia-smi --query-gpu=name,driver_version,memory.total --format=csv,noheader
dkms status | grep -i nvidia
echo "== Containers"
/usr/local/sbin/nvidia-sync
