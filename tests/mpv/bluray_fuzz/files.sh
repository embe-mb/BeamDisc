#!/bin/bash
# Build libbluray with ASan + UBSan in the container, then fuzz its readers.
set -e
export PKG_CONFIG_PATH=/work/prefix/lib/pkgconfig
SAN="-fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer -g -O1"
CFLAGS="$SAN" LDFLAGS="$SAN" meson setup /tmp/b /bl --prefix=/tmp/p --libdir=lib --default-library=static --buildtype=plain -Dbdj_jar=disabled -Dembed_udfread=true -Denable_tools=false -Dfreetype=disabled -Dfontconfig=disabled -Dlibxml2=disabled > /tmp/s 2>&1 || { tail -20 /tmp/s; exit 1; }
ninja -C /tmp/b install > /tmp/o 2>&1 || { grep -B2 -A8 "error" /tmp/o | head -40; exit 1; }
ls /tmp/p/include/libbluray | tr '\n' ' '
gcc $SAN -I/tmp/p/include /fuzz/parse_fuzz.c $(find /tmp/b /tmp/p -name 'libbluray.a' | head -1) $(find /tmp/b -name '*udfread*.a' | head -1) -ldl -lpthread -lm -o /tmp/fz 2> /tmp/g || { cat /tmp/g; exit 1; }
mkdir -p /out/crashes
export ASAN_OPTIONS=detect_leaks=1:allocator_may_return_null=1:max_allocation_size_mb=700 UBSAN_OPTIONS=print_stacktrace=1
mkdir -p /tmp/seeds; i=0
for d in /discs/*/; do i=$((i+1)); for f in "$d"PLAYLIST/*.mpls "$d"CLIPINF/*.clpi "$d"BDJO/*.bdjo "$d"MovieObject.bdmv; do [ -f "$f" ] && [ $(stat -c %s "$f") -lt 300000 ] && cp "$f" /tmp/seeds/$i-$(basename "$f"); done; done || true
echo; echo "seeds: $(ls /tmp/seeds | sed 's/.*\.//' | sort | uniq -c | tr '\n' ' ')"
for k in mpls clpi bdjo bdmv; do for n in 1 2; do
  ( /tmp/fz ${SECS:-45} $n$RANDOM /tmp /tmp/seeds/*.$k > /tmp/r-$k-$n 2>&1; rc=$?; echo "$k $n rc=$rc $(tail -1 /tmp/r-$k-$n | cut -c1-120)"; if [ $rc != 0 ]; then cp /tmp/r-$k-$n /out/crashes/; fi ) &
done; done; wait
grep -hE "SUMMARY|runtime error" /tmp/r-* | sort | uniq -c
