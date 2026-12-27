#!/bin/bash
# pve-no-nag.sh - remove the "No valid subscription" popup from the Proxmox web UI, and keep it removed.
#   The popup is one check in proxmoxlib.js; this turns that check off.
#   An apt hook re-applies it after every Proxmox update (updates would otherwise bring the popup back).
#   Undo: rm /etc/apt/apt.conf.d/99-pve-no-nag; apt-get install --reinstall proxmox-widget-toolkit
#
# Run as root on each host:  bash maintenance/pve-no-nag.sh
#   (both at once from pve01:  bash maintenance/pve-no-nag.sh && ssh pve02 bash -s < maintenance/pve-no-nag.sh)
set -u
JS=/usr/share/javascript/proxmox-widget-toolkit/proxmoxlib.js
[ -f $JS ] || { echo "✗ $JS not found - is this a Proxmox host?"; exit 1; }

# The fix itself: the line that checks the subscription status ("... !== 'active'") is changed so it never fires.
cat > /usr/local/sbin/pve-no-nag <<'FIX'
#!/bin/bash
JS=/usr/share/javascript/proxmox-widget-toolkit/proxmoxlib.js
grep -q "NoMoreNagging" $JS && exit 0
sed -i '/data\.status/{s/!//;s/active/NoMoreNagging/}' $JS
systemctl restart pveproxy
FIX
chmod 755 /usr/local/sbin/pve-no-nag

# Re-apply after every apt run (only does something when the file was replaced by an update).
echo 'DPkg::Post-Invoke { "[ -x /usr/local/sbin/pve-no-nag ] && /usr/local/sbin/pve-no-nag || true"; };' \
  > /etc/apt/apt.conf.d/99-pve-no-nag

/usr/local/sbin/pve-no-nag
if grep -q "NoMoreNagging" $JS; then
  echo "✓ $(hostname): popup removed (reload the web page with Ctrl+F5)"
else
  echo "✗ $(hostname): the check wasn't found - Proxmox changed the file; tell Claude"
fi
