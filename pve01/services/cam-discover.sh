#!/bin/bash
# cam-discover.sh - find the Techage cameras (or their NVR) on the network and the RTSP address that works.
#   1. scans the LAN for devices with RTSP (554), the Xiongmai/XMeye port (34567) or ONVIF (8899/8000)
#   2. tries the usual RTSP address patterns of Chinese OEM cameras with the user/password you give
#   3. writes /root/frigate-cameras.tsv  (name, main stream, sub stream, sub width, sub height) for setup-frigate.sh
# Changes nothing on the cameras.  Run on pve01:  sudo bash /tmp/cam-discover.sh [subnet ...]
set -u
NETS=${*:-192.168.1.0/24}
OUT=/root/frigate-cameras.tsv
step() { echo; echo "[$1/4] $2"; }; ok() { echo "      ✓ $1"; }

step 1 "Tools (nmap, ffprobe)"
command -v nmap >/dev/null && command -v ffprobe >/dev/null || DEBIAN_FRONTEND=noninteractive apt-get -y -qq install nmap ffmpeg >/dev/null
ok "ready"

step 2 "Scanning $NETS for cameras (~1 min)"
HOSTS=$(nmap -n -Pn -p 554,34567,8899,8000 --open -oG - $NETS 2>/dev/null | awk '/Ports:/{print $2, $0}' \
  | awk '{ip=$1; p=""; if ($0~/554\/open/)p=p"rtsp "; if ($0~/34567\/open/)p=p"xmeye "; if ($0~/8899\/open|8000\/open/)p=p"onvif "; print ip"|"p}')
[ -n "$HOSTS" ] || { echo "      ✗ nothing with RTSP found in $NETS - are the cameras on another subnet, or behind their own NVR? Try: sudo bash $0 192.168.20.0/24"; exit 1; }
echo "$HOSTS" | while IFS='|' read -r ip p; do echo "      - $ip   ($p)"; done

step 3 "Trying RTSP addresses (asks for the camera login once)"
read -r -p "      camera/NVR user [admin]: " U; U=${U:-admin}
read -r -s -p "      password (empty if none): " PW; echo
# main | sub pairs; NVRs use channel N - tried per channel 1..8 if the host looks like an NVR
PATTERNS=(
 "/user=$U&password=$PW&channel=1&stream=0.sdp?real_stream|/user=$U&password=$PW&channel=1&stream=1.sdp?real_stream"
 "/11|/12"
 "/stream1|/stream2"
 "/h264/ch1/main/av_stream|/h264/ch1/sub/av_stream"
 "/cam/realmonitor?channel=1&subtype=0|/cam/realmonitor?channel=1&subtype=1"
 "/live/ch00_0|/live/ch00_1"
 "/onvif1|/onvif2"
 "/h264Preview_01_main|/h264Preview_01_sub"
)
auth() { [[ "$1" == /user=* ]] && echo "rtsp://$2:554$1" || echo "rtsp://$U:$PW@$2:554$1"; }
probe() { timeout 8 ffprobe -v error -rtsp_transport tcp -select_streams v:0 -show_entries stream=width,height -of csv=p=0 "$1" 2>/dev/null | head -1; }
: > $OUT.new
i=0
for ip in $(echo "$HOSTS" | grep rtsp | cut -d'|' -f1); do
  echo -n "      $ip: "
  found=""
  for pat in "${PATTERNS[@]}"; do
    m=$(auth "${pat%%|*}" $ip); s=$(auth "${pat##*|}" $ip)
    mr=$(probe "$m"); [ -n "$mr" ] || continue
    sr=$(probe "$s"); [ -n "$sr" ] || { s=$m; sr=$mr; }
    i=$((i+1)); found=1
    printf 'cam%d\t%s\t%s\t%s\t%s\n' $i "$m" "$s" "${sr%,*}" "${sr#*,}" >> $OUT.new
    echo "✓ main ${mr/,/x}, sub ${sr/,/x}  (${pat%%|*})" | sed "s/$PW/***/g"
    # an NVR: try further channels with the same pattern
    if [[ "$pat" == *channel=1* ]]; then
      for ch in 2 3 4 5 6 7 8; do
        m2=${m//channel=1/channel=$ch}; s2=${s//channel=1/channel=$ch}; r=$(probe "$m2"); [ -n "$r" ] || continue
        r2=$(probe "$s2"); i=$((i+1)); printf 'cam%d\t%s\t%s\t%s\t%s\n' $i "$m2" "$s2" "${r2%,*}" "${r2#*,}" >> $OUT.new
        echo "         channel $ch ✓"
      done
    fi
    break
  done
  [ -n "$found" ] || echo "✗ no known RTSP address worked (wrong password, or an unusual URL - see the camera's web page / XMeye app)"
done

step 4 "Result"
if [ -s $OUT.new ]; then
  mv $OUT.new $OUT; chmod 600 $OUT
  ok "$(wc -l < $OUT) camera streams in $OUT"
  echo "      Rename cam1, cam2... to real names (first column, lowercase, no spaces):  nano $OUT"
  echo "      Then:  sudo bash /tmp/setup-frigate.sh"
else rm -f $OUT.new; echo "      ✗ no working stream - send Claude the output above"; fi
