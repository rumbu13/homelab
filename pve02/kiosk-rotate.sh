#!/bin/bash
# kiosk-rotate.sh - the wall screen on pve02 cycles between Homepage and the Grafana dashboards.
#   Grafana (CT 142): anonymous READ-ONLY viewing + embedding allowed (it is only reachable inside the house / VPN)
#   Kiosk: a local page /home/kiosk/rotate.html shows each screen full-size for its own number of seconds,
#          pre-loads the next one (no white flash), and reloads everything every hour.
#   Edit the list at the top of /home/kiosk/rotate.html any time (no restart needed after the next rotation).
# Run on pve02:  sudo bash /tmp/kiosk-rotate.sh
set -u
step() { echo; echo "[$1/4] $2"; }; ok() { echo "      ✓ $1"; }; die() { echo "      ✗ $1 - stopping"; exit 1; }
[ "$(hostname)" = pve02 ] || die "run on pve02"
G=http://192.168.10.142:3000

step 1 "Grafana: read-only viewing without login + allow embedding (CT 142)"
pct status 142 2>/dev/null | grep -q running || die "CT 142 (metrics) not running - run setup-metrics.sh server first"
pct exec 142 -- bash -c 'cd /opt/metrics && grep -q GF_AUTH_ANONYMOUS_ENABLED docker-compose.yml || sed -i "s#      - GF_ANALYTICS_REPORTING_ENABLED=false#      - GF_ANALYTICS_REPORTING_ENABLED=false\n      - GF_AUTH_ANONYMOUS_ENABLED=true\n      - GF_AUTH_ANONYMOUS_ORG_ROLE=Viewer\n      - GF_AUTH_ANONYMOUS_HIDE_VERSION=true\n      - GF_SECURITY_ALLOW_EMBEDDING=true#" docker-compose.yml
  docker compose up -d grafana >/dev/null 2>&1'
sleep 8
curl -fs -m 5 -o /dev/null "$G/api/dashboards/uid/homelab-overview" && ok "dashboards readable without login" \
  || echo "      ! Grafana not answering for dashboards yet (installed? run install-dashboards.sh) - continuing"

step 2 "Rotation page /home/kiosk/rotate.html"
cat > /home/kiosk/rotate.html <<EOF
<!doctype html><html><head><meta charset="utf-8"><title>Kiosk</title>
<style>html,body{margin:0;height:100%;background:#0f1012;overflow:hidden}
iframe{position:absolute;inset:0;width:100%;height:100%;border:0;opacity:0;transition:opacity .8s ease}
iframe.on{opacity:1}</style></head><body>
<iframe id="a" class="on"></iframe><iframe id="b"></iframe>
<script>
// [address, seconds on screen] - edit freely
const SCREENS = [
  ["https://dash.rumbu.ro", 90],
  ["$G/d/homelab-house?kiosk&refresh=5m&theme=dark", 45],
  ["$G/d/homelab-overview?kiosk&refresh=1m&theme=dark", 45],
  ["$G/d/homelab-gpu?kiosk&refresh=30s&theme=dark", 30],
];
// quiet hours: only the first screen (Homepage) between these hours
const QUIET_FROM = 23, QUIET_TO = 6;
let i = 0, front = document.getElementById("a"), back = document.getElementById("b");
function quiet(){ const h = new Date().getHours(); return QUIET_FROM > QUIET_TO ? (h >= QUIET_FROM || h < QUIET_TO) : (h >= QUIET_FROM && h < QUIET_TO); }
function next(){
  const list = quiet() ? [SCREENS[0]] : SCREENS;
  i = (i + 1) % list.length;
  const [url, secs] = list[i];
  if (back.src !== url) back.src = url;
  setTimeout(() => { back.classList.add("on"); front.classList.remove("on"); [front, back] = [back, front]; }, 2500);
  setTimeout(next, secs * 1000);
}
front.src = SCREENS[0][0];
setTimeout(next, SCREENS[0][1] * 1000);
setTimeout(() => location.reload(), 3600 * 1000);   // fresh start every hour
</script></body></html>
EOF
chown kiosk:kiosk /home/kiosk/rotate.html
ok "4 screens: Homepage 90 s, House 45 s, Overview 45 s, GPU 30 s; quiet hours 23-06 = Homepage only"

step 3 "Kiosk starts the rotation page instead of Homepage"
cp -n /home/kiosk/.bash_profile /home/kiosk/.bash_profile.before-rotate
sed -i -E 's#("?)(https?://[^" ]+|file://[^" ]+)("?)[[:space:]]*2>/dev/null#"file:///home/kiosk/rotate.html" 2>/dev/null#' /home/kiosk/.bash_profile
grep -q 'rotate.html' /home/kiosk/.bash_profile && ok "kiosk -> file:///home/kiosk/rotate.html" || die "could not update /home/kiosk/.bash_profile (restore: .bash_profile.before-rotate)"
grep -q -- '--allow-file-access-from-files' /home/kiosk/.bash_profile || sed -i 's#chromium --kiosk#chromium --kiosk --allow-file-access-from-files#' /home/kiosk/.bash_profile

step 4 "Restarting the kiosk"
systemctl restart getty@tty1
ok "the screen restarts within ~10 s and starts rotating"
echo
echo "== Change order/timings: sudo nano /home/kiosk/rotate.html (the SCREENS list), takes effect at the next hourly reload"
echo "   Back to Homepage only: sudo cp /home/kiosk/.bash_profile.before-rotate /home/kiosk/.bash_profile; sudo systemctl restart getty@tty1"
