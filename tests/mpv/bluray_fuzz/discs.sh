#!/bin/bash
set -e
export PKG_CONFIG_PATH=/work/prefix/lib/pkgconfig
SAN="-fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer -g -O1"
CFLAGS="$SAN" LDFLAGS="$SAN" meson setup /tmp/b /bl --prefix=/tmp/p --libdir=lib --buildtype=plain -Dbdj_jar=disabled -Dembed_udfread=true -Denable_tools=false -Dfreetype=enabled -Dfontconfig=enabled -Dlibxml2=enabled > /tmp/s 2>&1
ninja -C /tmp/b install > /tmp/o 2>&1
gcc $SAN -I/tmp/p/include /fuzz/disc_run.c -L/tmp/p/lib -lbluray -o /tmp/dr
export LD_LIBRARY_PATH=/tmp/p/lib LIBBLURAY_CP=/jars/libbluray-j2se-1.5.2.jar
export ASAN_OPTIONS=handle_segv=0:allow_user_segv_handler=1:detect_leaks=0:allocator_may_return_null=1:max_allocation_size_mb=1500 UBSAN_OPTIONS=print_stacktrace=1
one() { # disc seed kind
  local w=/tmp/w-$1-$3-$2; mkdir $w; mkdir $w/h
  python3 -I /fuzz/damage.py /discs/$1 $w/d $2 $3 || { echo "damage failed"; return; }
  (cd $w; HOME=$w/h XDG_CACHE_HOME=$w/h XDG_DATA_HOME=$w/h XDG_CONFIG_HOME=$w/h timeout -s KILL $((T+25)) /tmp/dr $w/d /jre $T > $w/o 2>&1); local rc=$?
  local bad=$(grep -cE "AddressSanitizer|runtime error|SIGSEGV|fatal error" $w/o)
  echo "$1 $3 $2 rc=$rc bad=$bad $(grep -a ^RUN $w/o | head -1) $(grep -ac ^closed $w/o)"
  if [ $rc != 0 ] || [ $bad != 0 ]; then mkdir -p /out/crashes; cp $w/o /out/crashes/$1-$3-$2.txt; cp $w/hs_err* /out/crashes/$1-$3-$2.hs 2>/dev/null; fi
  rm -rf $w; }
export -f one; export T=${T:-9}
for k in $KINDS; do for s in $SEEDS; do for d in a b; do echo "$d $s $k"; done; done; done | xargs -P ${P:-3} -L1 bash -c 'one $0 $1 $2'
