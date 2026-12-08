#!/bin/sh
export LD_LIBRARY_PATH=/out/dvdnav/lib
export ASAN_OPTIONS=handle_segv=0:allow_user_segv_handler=1:detect_leaks=0:halt_on_error=1
export UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1
python3 -u /tests/hostile_server.py "/isos/${BD_ISO:?set BD_ISO to a Blu-ray .iso in /isos}" 18766 > /tmp/h.log 2>&1 &
sleep 2
M="/out/mpv-asan/mpv --no-config --vo=null --ao=null -v --disc-menu=yes --length=30"
U=http://127.0.0.1:18766
for mode in sizeflip mutant fuzz short; do
    timeout 150 $M $U/$mode/disc.iso > /tmp/bd-$mode.txt 2>&1; rc=$?
    printf '%-9s rc=%-3s sanitizer=%s size-mismatch-refused=%s short-reads=%s | %s\n' $mode $rc \
        "$(grep -cE 'ERROR: AddressSanitizer|runtime error:' /tmp/bd-$mode.txt)" \
        "$(grep -c 'different disc image size' /tmp/bd-$mode.txt)" \
        "$(grep -c 'Short read' /tmp/bd-$mode.txt)" \
        "$(grep -E 'ISO image detected|event PLAYLIST|KEY_INTEREST|Exiting' /tmp/bd-$mode.txt | sort -u | tr '\n' ';' | cut -c1-160)"
    grep -E -A15 'ERROR: AddressSanitizer|runtime error:' /tmp/bd-$mode.txt | head -30
done
