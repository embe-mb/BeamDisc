#!/bin/sh
export LD_LIBRARY_PATH=/out/dvdnav/lib
/out/vdisc serve 18770 "/t/DVD_FOLDER_TEST" "/bd" "/t/BD_UPPERCASE_TEST" > /tmp/vd.log 2>&1 &
sleep 2
M="/out/mpv-build/mpv --no-config --vo=null --ao=null -v"
U=http://127.0.0.1:18770/disc
echo "== DVD folder: main title"
timeout 120 $M --disc-menu=no --length=10 $U/0.iso > /tmp/a.txt 2>&1; echo "rc=$?"
grep -E 'ISO image detected|Selecting title|Video  --vid|Exiting' /tmp/a.txt | head -5
echo "== DVD folder: disc menu"
timeout 120 $M --disc-menu=yes --length=10 $U/0.iso > /tmp/b.txt 2>&1; echo "rc=$?"
grep -E "ISO image detected|'Disc Menu'|Exiting" /tmp/b.txt | head -4
for n in 1 2; do
  echo "== Blu-ray folder $n: main title + seek"
  timeout 120 $M --disc-menu=no --length=10 $U/$n.iso > /tmp/c.txt 2>&1; echo "rc=$?"
  grep -E 'ISO image detected|Video  --vid|Exiting' /tmp/c.txt | head -3
  timeout 120 $M --disc-menu=no --start=1:30:00 --length=5 $U/$n.iso > /tmp/d.txt 2>&1; echo "seek rc=$?"
  echo "== Blu-ray folder $n: BD-J menu (timeout expected: menu waits for input)"
  timeout 120 $M --disc-menu=yes --length=30 "--msg-level=all=v,bdmv/bluray=debug" $U/$n.iso > /tmp/e.txt 2>&1; echo "rc=$?"
  grep -E 'Exception|ISO image detected|Created Java VM|event PLAYLIST|KEY_INTEREST' /tmp/e.txt | sort -u
done
