#!/bin/sh
# Blu-ray over HTTP. MPV selects the build (default: release-ish build).
export LD_LIBRARY_PATH=/out/dvdnav/lib
# The JVM uses SIGSEGV internally; let it, and skip leak checks (JVM noise).
export ASAN_OPTIONS=handle_segv=0:allow_user_segv_handler=1:detect_leaks=0:halt_on_error=1
export UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1
python3 -u /tests/iso_server.py "/isos/${BD_ISO:?set BD_ISO to a Blu-ray .iso in /isos}" 18765 > /tmp/server.log 2>&1 &
sleep 1
M="${MPV:-/out/mpv-build/mpv} --no-config --vo=null --ao=null"
U=http://127.0.0.1:18765/disc/0.iso
san() { grep -cE 'ERROR: AddressSanitizer|runtime error:' $1; }

echo "== 1: autodetect, main title (no menu), 20 s"
$M -v --disc-menu=no --length=20 $U > /tmp/1.txt 2>&1; echo "rc=$? sanitizer=$(san /tmp/1.txt)"
grep -E 'ISO image detected|Selecting|Video  |Audio  |Subs  |Exiting' /tmp/1.txt | head -12

echo "== 2: menu mode with BD-J, 30 s"
$M -v --disc-menu=yes --length=30 --msg-level=all=v,bd=trace $U > /tmp/2.txt 2>&1; echo "rc=$? sanitizer=$(san /tmp/2.txt)"
grep -E 'ISO image detected|BD-J check|Created Java VM|First play|Disc Menu|KEY_INTEREST|Exiting' /tmp/2.txt | sort | uniq -c | head -12
echo "   BD-J reads of disc files (JAR/BDJO) via the image:"
grep -ciE 'udf.*(jar|bdjo)|(jar|bdjo).*udf|JAR/00001' /tmp/2.txt

echo "== 3: seek to 1:30:00 and play 5 s"
$M --disc-menu=no --start=1:30:00 --length=5 $U > /tmp/3.txt 2>&1; echo "rc=$? sanitizer=$(san /tmp/3.txt)"
grep -E 'Exiting' /tmp/3.txt

echo "== server: requests / MB"
tail -1 /tmp/server.log
