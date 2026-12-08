#!/bin/sh
export LD_LIBRARY_PATH=/out/dvdnav/lib
export ASAN_OPTIONS=abort_on_error=0:detect_leaks=1:halt_on_error=1
export UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1
ISO="/isos/${DVD_ISO:?set DVD_ISO to a DVD-Video .iso in /isos}"
python3 -u /tests/hostile_server.py "$ISO" 18766 > /tmp/h.log 2>&1 &
sleep 2
M="${MPV:-/out/mpv-asan/mpv} --no-config --vo=null --ao=null"
run() { # name, extra args...
    name=$1; shift
    out=/tmp/out-$name.txt
    timeout ${TMO:-90} $M "$@" > $out 2>&1; rc=$?
    san=$(grep -cE 'ERROR: AddressSanitizer|runtime error:|ERROR: LeakSanitizer' $out)
    disc=$(grep -cE 'disc_io' $out)
    printf '%-14s rc=%-3s sanitizer=%s disc_io_in_report=%s | %s\n' "$name" "$rc" "$san" "$disc" \
        "$(grep -E 'ISO image detected|refusing|range requests|invalid or unknown size|Short read|Detected file format|Couldn.t open|Exiting' $out | sort | uniq -c | tr -s ' ' | tr '\n' ';' | cut -c1-230)"
    [ "$san" != 0 ] && grep -E -A12 'ERROR: AddressSanitizer|runtime error:|ERROR: LeakSanitizer' $out | head -40
}
U=http://127.0.0.1:18766
run good      --length=4 --disc-menu=yes $U/good/disc.iso
run norange   --length=4 $U/norange/disc.iso
run short     --length=4 $U/short/disc.iso
run tiny      --length=4 $U/tiny/disc.iso
run huge      --length=4 $U/huge/disc.iso
run redir-file --length=4 $U/redir-file/disc.iso
run redir-ftp --length=4 $U/redir-ftp/disc.iso
run garbage   --length=4 $U/garbage/disc.iso
run mutant    --length=20 --disc-menu=yes $U/mutant/disc.iso
run fuzz      --length=8 --disc-menu=yes $U/fuzz/disc.iso
run forced-tiny  --length=4 --dvd-device=$U/tiny/disc.iso dvd://
run forced-huge  --length=4 --bluray-device=$U/huge/disc.iso bd://
run forced-garb  --length=4 --bluray-device=$U/garbage/disc.iso bd://
run forced-dvda  --length=4 --dvda-device=$U/garbage/disc.iso dvda://
run ctlchar   --length=2 "--dvd-device=$(printf 'http://127.0.0.1:18766/good/disc.iso\r\nX-Evil: 1')" dvd://
run sizeflip  --length=20 --disc-menu=yes $U/sizeflip/disc.iso
grep -c "different disc image size" /tmp/out-sizeflip.txt | sed 's/^/   size-mismatch connections refused: /'
