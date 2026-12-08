#!/bin/sh
# BD-J menu over HTTP: how far does it get in $T seconds, and at what I/O cost.
export LD_LIBRARY_PATH=/out/dvdnav/lib
export ASAN_OPTIONS=handle_segv=0:allow_user_segv_handler=1:detect_leaks=0:halt_on_error=1
export UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1
python3 -u /tests/iso_server.py "/isos/${BD_ISO:?set BD_ISO to a Blu-ray .iso in /isos}" 18765 > /tmp/server.log 2>&1 &
sleep 1
T=${T:-120}
timeout $T ${MPV:-/out/mpv-build/mpv} --no-config --vo=null --ao=null -v --disc-menu=yes --length=30 \
    "--msg-level=all=v,bdmv/bluray=debug" http://127.0.0.1:18765/disc/0.iso > /tmp/m.txt 2>&1
echo "rc=$? (124 = still in menu at ${T}s timeout)  sanitizer=$(grep -cE 'ERROR: AddressSanitizer|runtime error:' /tmp/m.txt)"
grep -E "Exception|ISO image detected|KEY_INTEREST|event PLAYLIST|playback restart|Short read" /tmp/m.txt | sort | uniq -c
echo "server: $(tail -1 /tmp/server.log | sed 's/  */ /g')"
