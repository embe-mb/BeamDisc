#!/bin/bash
# Build the patched dvdsub decoder alone with ASan + UBSan and run fuzz.c.
set -e
mkdir -p /tmp/ff && cd /tmp/ff
SAN="-fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer -g -O1"
/ffmpeg/configure --disable-everything --enable-decoder=dvdsub --disable-programs --disable-doc \
  --disable-autodetect --disable-asm --enable-static --disable-shared \
  --extra-cflags="$SAN" --extra-ldflags="$SAN" >/dev/null
make -j"$(nproc)" libavcodec/libavcodec.a libavutil/libavutil.a >/dev/null 2>make.err || { tail -30 make.err; exit 1; }
gcc $SAN -I/tmp/ff -I/ffmpeg /fuzz/fuzz.c libavcodec/libavcodec.a libavutil/libavutil.a -lm -lpthread -o fuzz
./fuzz /fuzz/seeds.bin "${1:-300000}"
