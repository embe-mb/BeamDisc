#!/bin/sh
# Runs inside the container. /src/mpv and /src/libdvdnav are mounted read-only.
set -e
# Patched libdvdnav, installed separately so it overrides the distro one.
if [ ! -f /out/dvdnav/lib/pkgconfig/dvdnav.pc ] || [ "$REBUILD_DVDNAV" = 1 ]; then
    rm -rf /tmp/dvdnav && cp -r /src/libdvdnav /tmp/dvdnav && cd /tmp/dvdnav
    meson setup b --prefix=/out/dvdnav --libdir=lib -Dbuildtype=release >/dev/null
    ninja -C b install >/dev/null
fi
export PKG_CONFIG_PATH=/out/dvdnav/lib/pkgconfig
export LD_LIBRARY_PATH=/out/dvdnav/lib
if [ ! -d ${BUILDDIR:-/out/mpv-build} ]; then
    meson setup ${BUILDDIR:-/out/mpv-build} /src/mpv -Dbuildtype=debugoptimized -Db_sanitize=${SANITIZE:-none} \
        -Dlibmpv=false -Dcplayer=true -Ddvdnav=enabled -Ddvda=enabled \
        -Dlibbluray=enabled -Dlibcurl=enabled -Dlua=disabled -Djavascript=disabled \
        -Dmanpage-build=disabled -Dhtml-build=disabled -Dwerror=true
fi
ninja -C ${BUILDDIR:-/out/mpv-build} mpv 2>&1 | grep -vE '^\[[0-9]+/[0-9]+\]' || true
test -x ${BUILDDIR:-/out/mpv-build}/mpv && ${BUILDDIR:-/out/mpv-build}/mpv --version | head -1
