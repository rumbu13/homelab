#!/bin/bash
# homepage-unifi.sh - UniFi-style look for Homepage (CT 163 on pve02): dark greys, Inter, UniFi blue,
# flat thin-bordered cards, small status dots, tighter spacing; works on phones (1 column) and the wall screen.
# Run as root on pve02:  sudo bash /tmp/homepage-unifi.sh       (undo: restore settings.yaml.bak, delete custom.css)
set -eu
pct exec 163 -- bash -c '
set -e
C=/opt/homepage/config
cp -n $C/settings.yaml $C/settings.yaml.bak
cat > $C/settings.yaml <<EOF
title: Rumbu home
theme: dark
color: slate
headerStyle: clean
statusStyle: dot
hideVersion: true
useEqualHeights: true
cardBlur: none
fiveColumns: false
layout:
  Media: {style: row, columns: 4}
  Downloads: {style: row, columns: 4}
  Home & AI: {style: row, columns: 4}
  Infrastructure: {style: row, columns: 4}
EOF
cat > $C/custom.css <<"EOF"
/* UniFi-style skin for Homepage */
@import url("https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600&display=swap");
:root { --u-bg:#131416; --u-card:#1c1e21; --u-card-hover:#232529; --u-line:#2b2d31;
        --u-text:#e6e7e9; --u-muted:#8b8f97; --u-blue:#006fff; }
html, body, #__next { background: var(--u-bg) !important; }
body, button, input { font-family: "Inter", -apple-system, "Segoe UI", sans-serif !important;
        color: var(--u-text); letter-spacing: 0; -webkit-font-smoothing: antialiased; }
/* page width + spacing */
#page_container, main { max-width: 1400px; margin: 0 auto; }
/* group titles: small caps label like UniFi section headers */
.services-group > div:first-child h2, .service-group-name, .bookmark-group-name {
  font-size: 11px !important; font-weight: 600 !important; text-transform: uppercase;
  letter-spacing: .06em; color: var(--u-muted) !important; margin-bottom: 6px; }
/* cards */
.service-card, li.service > div {
  background: var(--u-card) !important; border: 1px solid var(--u-line) !important;
  border-radius: 8px !important; box-shadow: none !important; backdrop-filter: none !important;
  transition: background .12s ease, border-color .12s ease; }
.service-card:hover, li.service > div:hover { background: var(--u-card-hover) !important; border-color: #3a3d43 !important; }
.service-name, .service-title { font-size: 13px !important; font-weight: 500 !important; color: var(--u-text) !important; }
.service-description { font-size: 12px !important; color: var(--u-muted) !important; }
.service-icon img { width: 28px !important; height: 28px !important; }
/* header widgets (date, weather) */
#information-widgets, .information-widget { color: var(--u-muted) !important; font-size: 13px; }
#information-widgets { border-bottom: 1px solid var(--u-line); padding-bottom: 10px; margin-bottom: 14px; }
/* links / focus in UniFi blue */
a:focus-visible, button:focus-visible { outline: 2px solid var(--u-blue) !important; outline-offset: 2px; }
/* phones: one column, full-width cards, larger touch targets */
@media (max-width: 640px) {
  main { padding: 12px !important; }
  .services-group { flex-basis: 100% !important; max-width: 100% !important; }
  .service-card, li.service > div { min-height: 52px; }
  .service-name, .service-title { font-size: 15px !important; }
}
/* wall screen: a bit larger text from 1920 px up */
@media (min-width: 1900px) { body { font-size: 15px; } .service-name, .service-title { font-size: 15px !important; } }
EOF
ls -l $C/custom.css $C/settings.yaml'
echo "== applied. Reload dash.rumbu.ro (Ctrl+F5); the kiosk picks it up on its next reload."
