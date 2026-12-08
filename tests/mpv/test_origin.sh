#!/bin/sh
export LD_LIBRARY_PATH=/out/dvdnav/lib ASAN_OPTIONS=detect_leaks=1
ISO="/isos/${DVD_ISO:?set DVD_ISO to a DVD-Video .iso in /isos}"
python3 -u /tests/hostile_server.py "$ISO" 18766 > /tmp/h.log 2>&1 &
sleep 2
M="/out/mpv-asan/mpv --no-config --vo=null --ao=null --length=3"
printf '#EXTM3U\nhttp://127.0.0.1:18766/good/disc.iso\n' > /tmp/list.m3u
echo "== local playlist referencing a remote .iso (origin FS):"
$M -v /tmp/list.m3u 2>&1 | grep -E 'ISO image detected|Detected file format|\[ifo_dvdnav\] Opening|unsafe|Playing:' | head
cd /tmp && python3 -m http.server 18767 >/dev/null 2>&1 &
sleep 1
echo "== remote playlist referencing a remote .iso (origin NET):"
$M -v http://127.0.0.1:18767/list.m3u 2>&1 | grep -E 'ISO image detected|Detected file format|\[ifo_dvdnav\] Opening|unsafe|Playing:' | head
echo "== same with --load-unsafe-playlists (user opted in):"
$M -v --load-unsafe-playlists /tmp/list.m3u 2>&1 | grep -E 'ISO image detected|Playing:' | head -3
echo "== control characters:"
$M "--dvd-device=$(printf 'http://127.0.0.1:18766/good/disc.iso\r\nX: 1')" dvd:// 2>&1 | grep -E 'Refusing|Couldn' 
