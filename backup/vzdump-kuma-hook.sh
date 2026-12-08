#!/bin/bash
# vzdump-kuma-hook.sh - tell Uptime Kuma when a nightly backup job finished cleanly.
# Kuma "Push" monitors go red if no "up" arrives within their heartbeat window (set 26 h),
# so a job that fails OR never runs raises an alert.
# Install on pve01 as root:  sudo bash /tmp/vzdump-kuma-hook.sh install
set -eu
if [ "${1:-}" = install ]; then
  install -m 755 "$0" /usr/local/sbin/vzdump-kuma
  grep -q '^script:' /etc/vzdump.conf 2>/dev/null || echo 'script: /usr/local/sbin/vzdump-kuma' >> /etc/vzdump.conf
  [ -f /root/.kuma-push ] || { printf '# storage=push token (the part after /api/push/ in the Kuma URL)\nbackup=\nnvr-backup=\n' > /root/.kuma-push; chmod 600 /root/.kuma-push; }
  echo "installed. Put the two push tokens into /root/.kuma-push (nano /root/.kuma-push)"; exit 0
fi
# vzdump calls: <phase> <mode> <vmid>; job-end/job-abort carry no vmid; STOREID is in the environment
PHASE=$1
FLAG=/run/vzdump-failed-${STOREID:-none}
case "$PHASE" in
  job-start) rm -f "$FLAG"; exit 0 ;;
  backup-abort) echo "${3:-?}" >> "$FLAG"; exit 0 ;;   # one guest failed: remember it
  job-end|job-abort) ;;
  *) exit 0 ;;
esac
TOKEN=$(sed -n "s/^${STOREID:-none}=//p" /root/.kuma-push 2>/dev/null)
[ -n "$TOKEN" ] || exit 0
if [ "$PHASE" = job-end ] && [ ! -s "$FLAG" ]; then ST=up; MSG="backup to $STOREID OK"
elif [ "$PHASE" = job-end ]; then ST=down; MSG="backup to $STOREID: failed for $(tr '\n' ' ' < "$FLAG")"
else ST=down; MSG="backup to $STOREID ABORTED"; fi
curl -fsS -m 10 "https://kuma.rumbu.ro/api/push/$TOKEN?status=$ST&msg=$(echo "$MSG" | sed 's/ /%20/g')" >/dev/null || true
exit 0
