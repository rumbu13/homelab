#!/bin/bash
# setup-comfy-idle.sh - free ComfyUI's VRAM after 10 minutes without work, so Ollama/Emby get the GPU back.
# Runs on the pve01 host as a systemd timer (every 2 min). Run as root:  sudo bash /tmp/setup-comfy-idle.sh
set -eu
cat > /usr/local/sbin/comfy-idle-free <<'EOF'
#!/usr/bin/env python3
# Unload ComfyUI models once its queue has been empty for IDLE_MIN minutes and it still holds VRAM.
import json, os, subprocess, time, urllib.request
URL, IDLE_MIN, STATE = "http://192.168.10.172:8188", 10, "/run/comfy-idle-last-busy"

def queue_busy():
    q = json.load(urllib.request.urlopen(URL + "/queue", timeout=5))
    return bool(q.get("queue_running") or q.get("queue_pending"))

def comfy_vram_mib():
    out = subprocess.run(["nvidia-smi", "--query-compute-apps=process_name,used_memory",
                          "--format=csv,noheader,nounits"], capture_output=True, text=True).stdout
    return sum(int(l.split(",")[1]) for l in out.splitlines() if "ComfyUI" in l)

try:
    busy = queue_busy()
except Exception:
    raise SystemExit(0)                      # ComfyUI down or restarting: nothing to do
now = time.time()
if busy or not os.path.exists(STATE):
    open(STATE, "w").write(str(now)); raise SystemExit(0)
idle_min = (now - float(open(STATE).read())) / 60
if idle_min >= IDLE_MIN and comfy_vram_mib() > 1024:
    req = urllib.request.Request(URL + "/free", data=b'{"unload_models":true,"free_memory":true}',
                                 headers={"Content-Type": "application/json"})
    urllib.request.urlopen(req, timeout=10)
    print(f"ComfyUI idle {idle_min:.0f} min: models unloaded")
EOF
chmod 755 /usr/local/sbin/comfy-idle-free

cat > /etc/systemd/system/comfy-idle-free.service <<'EOF'
[Unit]
Description=Free ComfyUI VRAM when idle
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/comfy-idle-free
EOF
cat > /etc/systemd/system/comfy-idle-free.timer <<'EOF'
[Unit]
Description=Check ComfyUI idleness every 2 minutes
[Timer]
OnBootSec=5min
OnUnitActiveSec=2min
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now comfy-idle-free.timer
systemctl list-timers comfy-idle-free.timer --no-pager
echo "Installed. Log: journalctl -u comfy-idle-free"
