#!/bin/bash
# why-down.sh - after an unexpected reboot: what does the previous boot's log say?
# Run as root on the host that went down:  bash maintenance/why-down.sh
echo "== boots";                  journalctl --list-boots --no-pager | tail -4
echo; echo "== reboot/shutdown records"; last -x -n 8 | grep -E "reboot|shutdown|crash"
echo; echo "== last 25 lines of the previous boot"; journalctl -b -1 -n 25 --no-pager -o short-iso
echo; echo "== errors in the previous boot"; journalctl -b -1 -p err --no-pager -o short-iso | grep -vE "ACPI|smartd" | tail -20
echo; echo "== hardware / gpu / memory / thermal hints"
journalctl -b -1 -k --no-pager | grep -iE "mce|machine check|hardware error|xid|nvrm|oom|out of memory|thermal|throttl|panic|hung task|watchdog|nvme.*(timeout|reset)" | tail -20
echo; echo "== this boot: machine-check / pstore"; journalctl -b 0 -k --no-pager | grep -iE "mce|hardware error" | tail -5; ls /sys/fs/pstore/ 2>/dev/null
echo
echo "Reading it: log ends mid-normal-activity with no error = silent hard freeze (C-states / BIOS / hardware);"
echo "Xid/NVRM = GPU driver; MCE = CPU/RAM; 'Power key pressed' or shutdown lines = it was shut down."
