#!/bin/bash
# Runs the Linux client in a virtual display, against the Linux server, and
# screenshots it. Inside the build/linux image:
#   /out     the bundle (beamdisc-linux-x64/)
#   /server  server/dist (beamdisc-linux-x64)
#   /media/discs  a folder of discs (read-only)
#   /shots   screenshots and logs
set -uo pipefail
D=/tmp/bdata
rm -rf "$D" /tmp/home && mkdir -p /tmp/home
/server/beamdisc-linux-x64 --data "$D" --port 18090 --bind 127.0.0.1 >/shots/server.log 2>&1 &
for i in $(seq 30); do [ -f "$D/setup-code.txt" ] && break; sleep 0.5; done
code=$(tr -d '\n' <"$D/setup-code.txt")
api=http://127.0.0.1:18090/api/v1
tok=$(curl -s -X POST --data-urlencode "code=$code" --data-urlencode name=Tester --data-urlencode password=testpass123 $api/auth/setup \
  | python3 -c 'import sys,json;print(json.load(sys.stdin)["token"])')
curl -s -X POST -H "Authorization: Bearer $tok" --data-urlencode name=Test --data-urlencode kind=movies --data-urlencode path=/media/discs $api/libraries; echo
sleep 6
curl -s -H "Authorization: Bearer $tok" $api/discs | python3 -c '
import sys,json
d=json.load(sys.stdin); d=d.get("discs",d)
for x in d: print(x["id"], x["kind"] if "kind" in x else "", x["title"])' | tee /shots/discs.txt

Xvfb :99 -screen 0 1280x720x24 >/dev/null 2>&1 &
export DISPLAY=:99
sleep 1
run() { # name, seconds, extra env...
  local name=$1 secs=$2; shift 2
  (cd /out/beamdisc-linux-x64 && env HOME=/tmp/home BEAMDISC_SERVER=127.0.0.1:18090 BEAMDISC_TOKEN="$tok" \
     BEAMDISC_MPV_LOGFILE=/shots/$name-mpv.log "$@" ./beamdisc >/shots/$name.log 2>&1) &
  local pid=$!
  sleep "$secs"
  import -window root /shots/$name.png
  kill $pid 2>/dev/null; sleep 1; pkill -f beamdisc-linux-x64/beamdisc 2>/dev/null || true; pkill -x beamdisc 2>/dev/null || true
  sleep 1
}
run linux-shelf 14
dvd=$(awk '$2=="dvd-video"{print $1; exit}' /shots/discs.txt)
bd=$(awk '$2=="bluray"{print $1; exit}' /shots/discs.txt)
[ -n "$dvd" ] && run linux-dvd-authentic 30 BEAMDISC_AUTOPLAY="$dvd" BEAMDISC_UI=desktop
echo done
