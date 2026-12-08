#!/bin/bash
# setup-reel.sh - minimal TikTok-style video feed (nginx + one HTML page) in CT 191, VLAN 10.
# Ordered: newest first by default (also oldest first, or shuffle). Folder is mounted read-only.
# Run as root on pve01:  sudo bash /tmp/setup-reel.sh [host-folder]
set -eu
ID=191
IP=192.168.10.191
SRC=${1:-/hdd16tb/private/media/stable/output/dance}

pct status $ID >/dev/null 2>&1 && { echo "CT $ID already exists - remove it first (pct destroy $ID --purge) or pick another ID"; exit 1; }
mkdir -p "$SRC"

TPL=$(ls /var/lib/vz/template/cache/ | grep -E '^debian-13-standard_.*_amd64\.tar\.zst$' | sort -V | tail -1)
pct create $ID local:vztmpl/$TPL --hostname reel --ostype debian --unprivileged 1 \
  --features nesting=1 --cores 1 --memory 256 --swap 256 --rootfs local-zfs:2 \
  --mp0 "$SRC",mp=/srv/videos,ro=1 \
  --net0 name=eth0,bridge=vmbr0,tag=10,ip=$IP/24,gw=192.168.10.1 \
  --nameserver 192.168.10.1 --searchdomain home.rumbu.ro --onboot 1 --start 1
sleep 8

pct exec $ID -- bash -c '
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get -y -qq full-upgrade && apt-get -y -qq install nginx
mkdir -p /var/www/reel
cat > /etc/nginx/sites-available/default <<"EOF"
server {
  listen 80 default_server;
  root /var/www/reel;
  index index.html;
  location /v/ {
    alias /srv/videos/;
    autoindex on;
    autoindex_format json;
    add_header Cache-Control "no-cache";
  }
}
EOF
cat > /var/www/reel/index.html <<"EOF"
<!doctype html>
<html lang="en"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>Reel</title>
<style>
  html,body{margin:0;height:100%;background:#000;color:#fff;font:14px system-ui,sans-serif;overflow:hidden}
  #feed{height:100dvh;overflow-y:scroll;scroll-snap-type:y mandatory}
  .clip{height:100dvh;scroll-snap-align:start;position:relative;display:flex;align-items:center;justify-content:center}
  video{max-width:100%;max-height:100%;width:100%;height:100%;object-fit:contain}
  .name{position:absolute;left:12px;bottom:18px;right:70px;text-shadow:0 1px 3px #000;opacity:.85;word-break:break-all}
  #bar{position:fixed;top:0;left:0;right:0;display:flex;gap:6px;padding:10px;z-index:5;flex-wrap:wrap;
       background:linear-gradient(#000a,#0000)}
  #bar button{background:#fff2;color:#fff;border:0;border-radius:14px;padding:6px 11px;font:inherit}
  #bar button.on{background:#fff;color:#000}
  #empty{position:fixed;inset:0;display:none;align-items:center;justify-content:center;opacity:.6}
</style></head><body>
<div id="bar"></div><div id="feed"></div><div id="empty">No videos here yet</div>
<script>
const VID=/\.(mp4|webm|mov|m4v)$/i, feed=document.getElementById("feed"), bar=document.getElementById("bar");
const q=new URLSearchParams(location.search); let dir=q.get("dir")||"", order=q.get("order")||"new", muted=true;
const list=async p=>(await fetch("/v/"+(p?encodeURIComponent(p).replace(/%2F/g,"/")+"/":""))).json();
function btn(label,on,fn){const b=document.createElement("button");b.textContent=label;if(on)b.className="on";b.onclick=fn;bar.appendChild(b)}
function go(d,o){const u=new URLSearchParams();if(d)u.set("dir",d);if(o!=="new")u.set("order",o);location.search=u}
async function load(){
  const items=await list(dir); bar.innerHTML="";
  btn("All",!dir,()=>go("",order));
  items.filter(i=>i.type==="directory").forEach(d=>btn(d.name,dir===d.name,()=>go(d.name,order)));
  btn("Newest",order==="new",()=>go(dir,"new")); btn("Oldest",order==="old",()=>go(dir,"old"));
  btn("Shuffle",order==="rnd",()=>go(dir,"rnd")); btn("Sound",false,e=>{muted=!muted;
    document.querySelectorAll("video").forEach(v=>v.muted=muted);e.target.className=muted?"":"on"});
  let files=items.filter(i=>i.type==="file"&&VID.test(i.name)).map(i=>({...i,path:(dir?dir+"/":"")+i.name}));
  if(!dir){ // "All": also include videos one folder down
    for(const d of items.filter(i=>i.type==="directory"))
      (await list(d.name)).filter(i=>i.type==="file"&&VID.test(i.name)).forEach(i=>files.push({...i,path:d.name+"/"+i.name}));
  }
  const t=f=>Date.parse(f.mtime);
  if(order==="new")files.sort((a,b)=>t(b)-t(a)); else if(order==="old")files.sort((a,b)=>t(a)-t(b));
  else for(let i=files.length-1;i>0;i--){const j=Math.floor(Math.random()*(i+1));[files[i],files[j]]=[files[j],files[i]]}
  document.getElementById("empty").style.display=files.length?"none":"flex";
  const io=new IntersectionObserver(es=>es.forEach(e=>{const v=e.target.querySelector("video");
    if(e.isIntersecting){if(!v.src)v.src=v.dataset.src;v.play().catch(()=>{})}else v.pause()}),{threshold:.6});
  files.forEach(f=>{const c=document.createElement("div");c.className="clip";
    c.innerHTML=`<video loop playsinline preload="none" muted></video><div class="name"></div>`;
    const v=c.firstChild; v.dataset.src="/v/"+f.path.split("/").map(encodeURIComponent).join("/");
    v.onclick=()=>v.paused?v.play():v.pause();
    c.lastChild.textContent=f.path+" · "+new Date(t(f)).toLocaleString();
    feed.appendChild(c); io.observe(c)});
}
document.addEventListener("keydown",e=>{if(e.key==="ArrowDown"||e.key==="j")feed.scrollBy(0,innerHeight);
  if(e.key==="ArrowUp"||e.key==="k")feed.scrollBy(0,-innerHeight)});
load();
</script></body></html>
EOF
nginx -t && systemctl restart nginx && systemctl enable nginx >/dev/null
'
curl -s -o /dev/null -m 10 -w "Reel: HTTP %{http_code} at http://$IP\n" http://$IP/
curl -s -m 10 http://$IP/v/ | head -c 200; echo
echo "Showing (read-only): $SRC"
