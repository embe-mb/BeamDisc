#!/bin/bash
# Build the patched libmpv for Windows in MSYS2 UCRT64.
#   tools/msys64/usr/bin/bash -lc build/win/build_libmpv.sh   (MSYSTEM=UCRT64)
# Output: build/win/prefix (libmpv-2.dll and the disc libraries it needs).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC=$ROOT/build/vendor   # from build/fetch_sources.sh
OUT=$ROOT/build/win
PREFIX=$OUT/prefix
WORK=$OUT/work
mkdir -p "$PREFIX" "$WORK"
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig:${PKG_CONFIG_PATH:-}"
JOBS=$(nproc)
# System headers with assert() put their own full path in the binary, which
# can hold the name of whoever builds it: cut it down to /ucrt64.
HDR=$(echo '#include <assert.h>' | gcc -E - | tr '\\' '/' | sed -n 's|^# [0-9]* "\(.*\)/[^/]*/assert.h".*|\1|p' | head -1)
[ -n "$HDR" ] || { echo "can't tell where the system headers are"; exit 1; }
HDR=$(sed 's|//*|/|g' <<<"$HDR")
export CFLAGS="${CFLAGS:-} -fmacro-prefix-map=$HDR=/ucrt64" CXXFLAGS="${CXXFLAGS:-} -fmacro-prefix-map=$HDR=/ucrt64"

build() { # name, srcdir, meson options...
  local name=$1 src=$2; shift 2
  echo "=== $name"
  rm -rf "$WORK/$name"
  meson setup "$WORK/$name" "$src" --prefix="$PREFIX" --buildtype=release --default-library=shared "$@" >"$WORK/$name.setup.log" 2>&1 \
    || { tail -30 "$WORK/$name.setup.log"; exit 1; }
  ninja -C "$WORK/$name" -j"$JOBS" >"$WORK/$name.build.log" 2>&1 || { grep -E "error|Error" -A3 "$WORK/$name.build.log" | head -40; exit 1; }
  ninja -C "$WORK/$name" install >/dev/null
}

# libavcodec with the dvdsub patch (patches/ffmpeg-0001-*): only
# avcodec-63.dll, which the bundle takes from $PREFIX/bin.
bash "$OUT/build_ffmpeg.sh"

# libbluray 1.5.2 with BD-J support (its Java part is built separately, from
# the same source, by build_bdj_jar.sh) and its own copy of udfread.
build libbluray "$SRC/libsrc/libbluray" -Dbdj_jar=disabled -Dembed_udfread=true \
  -Denable_tools=false -Denable_examples=false -Denable_docs=false -Dfreetype=enabled -Dfontconfig=enabled -Dlibxml2=enabled

# libdvdread 7.1.1 without a direct libdvdcss link. BeamDisc plays unencrypted
# backups, so the client doesn't ship libdvdcss; libdvdread only loads it if
# it happens to be installed. (MSYS2's libdvdread links it directly.)
build libdvdread "$SRC/libsrc/libdvdread-7.1.1" -Dlibdvdcss=disabled -Denable_docs=false

# libdvdnav with the stream-callback fix (patches/libdvdnav-0001-*).
build libdvdnav "$SRC/libsrc/libdvdnav" -Denable_docs=false -Denable_examples=false

# edge264-mvc, linked into libmpv: 3D Blu-rays.
bash "$OUT/build_edge264mvc.sh" "$SRC/libsrc/edge264-mvc" "$WORK" "$PREFIX"

# mpv with the http(s) disc image patch: only libmpv, the player isn't needed.
build mpv "$SRC/mpv-src" -Dlibmpv=true -Dcplayer=false -Dtests=false \
  -Ddvdnav=enabled -Dlibbluray=enabled -Dedge264mvc=enabled -Ddvda=enabled -Dlibcurl=auto \
  -Dlua=disabled -Djavascript=disabled -Dmanpage-build=disabled -Dhtml-build=disabled -Dpdf-build=disabled

grep -E "dvdnav|libbluray|dvda|curl|libarchive|gl|d3d11" "$WORK/mpv/meson-logs/meson-log.txt" | grep -E "^ *(dvdnav|libbluray|dvda|libcurl|gl|d3d11) *:? *(YES|NO|true|false)" | head
ls -la "$PREFIX/bin"
