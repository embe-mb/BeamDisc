#!/bin/sh
V=/out/vdisc
mk() { rm -rf /tmp/d && mkdir -p /tmp/d/VIDEO_TS && head -c 300000 /dev/urandom > /tmp/d/VIDEO_TS/VIDEO_TS.IFO && head -c 900000 /dev/urandom > /tmp/d/VIDEO_TS/VTS_01_1.VOB; }
serve() { timeout 3 $V serve 18771 /tmp/d 2>&1 | head -3; }

echo "== 1: symlink inside VIDEO_TS pointing at /etc/passwd, and a symlinked dir"
mk; ln -s /etc/passwd /tmp/d/VIDEO_TS/VTS_02_1.VOB; ln -s /etc /tmp/d/VIDEO_TS/ETC
$V serve 18771 /tmp/d > /tmp/s.log 2>&1 & P=$!; sleep 1
curl -s http://127.0.0.1:18771/disc/0.iso -o /tmp/img.bin; kill $P
echo "   image size $(stat -c %s /tmp/img.bin); contains passwd text: $(grep -c 'root:x:0' /tmp/img.bin); contains name VTS_02_1: $(grep -c VTS_02_1 /tmp/img.bin); contains ETC entry: $(grep -ac 'ETC' /tmp/img.bin)"

echo "== 2: extra files next to the disc folders are not included"
mk; echo secret > /tmp/d/notes.txt; mkdir /tmp/d/Extras; echo x > /tmp/d/Extras/a.txt
$V serve 18771 /tmp/d > /tmp/s.log 2>&1 & P=$!; sleep 1
curl -s http://127.0.0.1:18771/disc/0.iso -o /tmp/img.bin; kill $P
echo "   contains notes.txt/secret/Extras: $(grep -ac 'notes\|secret\|EXTRAS\|Extras' /tmp/img.bin)"

echo "== 3: bad names and case collisions are refused"
mk; touch "/tmp/d/VIDEO_TS/bad
name.vob"; serve
mk; touch "/tmp/d/VIDEO_TS/vts_01_1.vob"; serve
mk; touch "/tmp/d/VIDEO_TS/$(printf 'caf\303\251.vob')"; serve

echo "== 4: a file changed after the scan is not served"
mk; $V serve 18771 /tmp/d > /tmp/s.log 2>&1 & P=$!; sleep 1
curl -s -r 0-100 http://127.0.0.1:18771/disc/0.iso -o /dev/null -w "   metadata read before change: %{http_code}\n"
sleep 1.1; head -c 900000 /dev/urandom > /tmp/d/VIDEO_TS/VTS_01_1.VOB
OFF=$(( (257 + 2) * 2048 )) # somewhere past the metadata; scan for the VOB below
curl -s http://127.0.0.1:18771/disc/0.iso -o /tmp/img.bin -w "   full read after change: http %{http_code}, got %{size_download} bytes of $(curl -sI http://127.0.0.1:18771/disc/0.iso | grep -i content-length | tr -d '\r' | cut -d' ' -f2)\n"
kill $P

echo "== 5: kind detection"
rm -rf /tmp/d && mkdir -p /tmp/d/AUDIO_TS /tmp/d/VIDEO_TS && head -c 300000 /dev/urandom > /tmp/d/AUDIO_TS/AUDIO_TS.IFO && touch /tmp/d/VIDEO_TS/VIDEO_TS.IFO; serve | head -1
rm -rf /tmp/d && mkdir -p /tmp/d/Random; serve
mkdir -p /tmp/e/BDMV && touch /tmp/e/BDMV/index.bdmv; timeout 3 $V serve 18771 /tmp/e/BDMV 2>&1 | head -1
