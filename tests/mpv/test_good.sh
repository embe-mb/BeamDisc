#!/bin/sh
export LD_LIBRARY_PATH=/out/dvdnav/lib
ISO="${DVD_ISO:?set DVD_ISO to a DVD-Video .iso in /isos}"
mkdir -p /tmp/srv && ln -sf "/isos/$ISO" /tmp/srv/disc.iso
python3 -u /tests/iso_server.py /tmp/srv/disc.iso 18765 > /tmp/server.log 2>&1 &
sleep 1
M="/out/mpv-build/mpv --no-config --vo=null --ao=null"
echo "== linked libdvdnav:"; ldd /out/mpv-build/mpv | grep dvdnav
echo "== 1: http .iso, autodetect, no menu"
$M -v --disc-menu=no --length=5 http://127.0.0.1:18765/disc/0.iso 2>&1 | grep -E 'ISO image detected|title: |Selecting|disc\] declared stream: type=video|Exiting|error|Error' | head -12
echo "== 2: http .iso with disc menu"
$M -v --disc-menu=yes --length=5 http://127.0.0.1:18765/disc/0.iso 2>&1 | grep -E 'ISO image detected|Disc Menu|edition=|Exiting' | head -10
echo "== 3: dvd:// with --dvd-device=http"
$M --length=3 --dvd-device=http://127.0.0.1:18765/disc/0.iso dvd:// 2>&1 | grep -E 'Video|Audio|Exiting|rror' | head -6
echo "== server requests:"; tail -3 /tmp/server.log
