set -u
ID=176; AI=$(grep -h "mp=/srv/aimodels" /etc/pve/lxc/190.conf | sed -E 's/^mp[0-9]+: ([^,]+),.*/\1/')
if   [ -d "$AI/stable/models/loras" ]; then LORA=/mnt/aimodels/stable/models/loras/ai-toolkit
elif [ -d "$AI/stable/loras" ];        then LORA=/mnt/aimodels/stable/loras/ai-toolkit
else LORA=/mnt/stable/ai-toolkit/output; fi
pct exec $ID -- /opt/ai-toolkit/venv/bin/python -c "import torch; print('[1/3] torch', torch.__version__, torch.cuda.get_device_name(0))" || { echo "✗ install not finished - run aitk-install.sh first"; exit 1; }
TOKEN=$(head -c 200 /dev/urandom | tr -dc A-Za-z0-9 | head -c 24)
echo "[2/3] Paths + service (LoRAs -> $LORA)"
pct exec $ID -- bash -c "
mkdir -p /mnt/aimodels/huggingface '$LORA'
cd /opt/ai-toolkit; for d in datasets output; do [ -L \$d ] || rm -rf \$d; done
ln -sfn /mnt/stable/train datasets; ln -sfn '$LORA' output
printf 'HF_HOME=/mnt/aimodels/huggingface\nAI_TOOLKIT_AUTH=$TOKEN\nPATH=/opt/ai-toolkit/venv/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n' > /etc/ai-toolkit.env
chmod 600 /etc/ai-toolkit.env
printf '[Unit]\nDescription=Ostris AI Toolkit UI\nAfter=network-online.target\n[Service]\nWorkingDirectory=/opt/ai-toolkit/ui\nEnvironmentFile=/etc/ai-toolkit.env\nExecStart=/usr/bin/npm run build_and_start\nRestart=on-failure\nRestartSec=20\n[Install]\nWantedBy=multi-user.target\n' > /etc/systemd/system/ai-toolkit.service
systemctl daemon-reload && systemctl enable --now ai-toolkit >/dev/null 2>&1 && echo '      ✓ service started'"
umask 077; printf 'AI Toolkit\nURL: http://192.168.10.176:8675  (https://aitk.rumbu.ro)\ntoken: %s\n' "$TOKEN" > /root/aitk-token.txt
echo "[3/3] First UI build (npm install + build, ~3-5 min)"
for i in $(seq 1 20); do pct exec $ID -- curl -fs -m 3 -o /dev/null http://127.0.0.1:8675/ && { echo "      ✓ UI up: http://192.168.10.176:8675"; break; }
  echo "      $(date +%H:%M)  $(pct exec $ID -- journalctl -u ai-toolkit -n 1 --no-pager -o cat | cut -c1-100)"; sleep 30; done
echo "      password: sudo cat /root/aitk-token.txt"
