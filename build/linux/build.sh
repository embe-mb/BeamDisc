#!/bin/bash
# Builds the BeamDisc Linux client inside the build/linux image.
#   /src    build/vendor (read-only, from build/fetch_sources.sh): mpv, libdvdnav, libdvdread, libbluray, FFmpeg, SDL sources
#   /client the Flutter project (read-only; copied before building)
#   /jars   libbluray's BD-J jars (build/jars, from build/build_bdj_jars.sh)
#   /jre    the cut-down Java (build/jre/linux, from build/build_jre.sh)
#   /out    output: beamdisc-linux-x64/ and beamdisc-linux-x64.tar.gz
set -euo pipefail
PREFIX=/work/prefix
WORK=/work
mkdir -p "$PREFIX" "$WORK"
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig:$PREFIX/lib/x86_64-linux-gnu/pkgconfig"
export LD_LIBRARY_PATH="$PREFIX/lib"
JOBS=$(nproc)

# A finished build is kept only while its source, everything built before it
# and this script are unchanged: .done holds a checksum of all three.
CHAIN=$(sha256sum < "$0")
stamp() { # srcdir
  CHAIN=$({ echo "$CHAIN"; cd "$1"; find . -name .git -prune -o -type f -print0 | sort -z | xargs -0 sha256sum; } | sha256sum)
}
built() { [ "$(cat "$WORK/$1/.done" 2>/dev/null)" = "$CHAIN" ]; } # name

build() { # name, srcdir, meson options...
  local name=$1 src=$2; shift 2
  stamp "$src"
  built "$name" && return
  echo "=== $name"
  rm -rf "$WORK/$name"
  meson setup "$WORK/$name" "$src" --prefix="$PREFIX" --libdir=lib --buildtype=release --default-library=shared "$@" \
    >"$WORK/$name.setup.log" 2>&1 || { tail -30 "$WORK/$name.setup.log"; exit 1; }
  ninja -C "$WORK/$name" -j"$JOBS" >"$WORK/$name.build.log" 2>&1 || { grep -E "error" -A3 "$WORK/$name.build.log" | head -40; exit 1; }
  ninja -C "$WORK/$name" install >/dev/null
  echo "$CHAIN" >"$WORK/$name/.done"
}

# FFmpeg 9.1 with the dvdsub patch (patches/ffmpeg-0001-*), already
# applied in the vendored source. Only what playing discs needs.
stamp /src/libsrc/ffmpeg-9.1
if ! built ffmpeg; then
  echo "=== ffmpeg"
  rm -rf "$WORK/ffmpeg" && mkdir -p "$WORK/ffmpeg" && cd "$WORK/ffmpeg"
  GIT_DIR=/dev/null /src/libsrc/ffmpeg-9.1/configure --prefix="$PREFIX" --libdir="$PREFIX/lib" \
    --enable-shared --disable-static --disable-programs --disable-doc --disable-debug \
    --enable-gpl --enable-version3 --enable-gnutls --enable-zlib --enable-lzma \
    --enable-vaapi --enable-vdpau --enable-libdrm >configure.out 2>&1 || { tail -20 configure.out; exit 1; }
  make -j"$JOBS" >make.out 2>&1 || { grep -E "error" -A3 make.out | head -40; exit 1; }
  make install >/dev/null
  echo "$CHAIN" >.done
fi

build libbluray /src/libsrc/libbluray -Dbdj_jar=disabled -Dembed_udfread=true \
  -Denable_tools=false -Denable_examples=false -Denable_docs=false -Dfreetype=enabled -Dfontconfig=enabled -Dlibxml2=enabled
build libdvdread /src/libsrc/libdvdread-7.1.1 -Dlibdvdcss=disabled -Denable_docs=false
build libdvdnav /src/libsrc/libdvdnav -Denable_docs=false -Denable_examples=false
# libplacebo 7.387 (mpv 0.42 needs it; Ubuntu 24.04 has 6.338). OpenGL only:
# BeamDisc draws video through libmpv's OpenGL render API.
build libplacebo /src/libsrc/libplacebo -Dvulkan=disabled -Dopengl=enabled -Dd3d11=disabled   -Dshaderc=disabled -Dglslang=disabled -Dlcms=enabled -Ddemos=false -Dtests=false -Dbench=false -Dfuzz=false
# edge264-mvc, linked into libmpv: 3D Blu-rays.
stamp /src/libsrc/edge264-mvc
if ! built edge264mvc; then
  echo "=== edge264mvc"
  rm -rf "$WORK/edge264mvc" && cp -r /src/libsrc/edge264-mvc "$WORK/edge264mvc"
  GIT_DIR=/dev/null make -C "$WORK/edge264mvc" -j"$JOBS" OS=linux CC=gcc STATIC=yes BUILDTEST=no CFLAGS="-march=x86-64 -fPIC" \
    VARIANTS=x86-64-v2,x86-64-v3 PREFIX="$PREFIX" install >"$WORK/edge264mvc.build.log" 2>&1 || { tail -30 "$WORK/edge264mvc.build.log"; exit 1; }
  echo "$CHAIN" >"$WORK/edge264mvc/.done"
fi
build mpv /src/mpv-src -Dlibmpv=true -Dcplayer=false -Dtests=false \
  -Ddvdnav=enabled -Dlibbluray=enabled -Dedge264mvc=enabled -Ddvda=enabled -Dlibcurl=disabled \
  -Dgl=enabled -Degl=enabled -Dx11=disabled -Dwayland=disabled -Dvaapi=auto \
  -Dlua=disabled -Djavascript=disabled -Dmanpage-build=disabled -Dhtml-build=disabled -Dpdf-build=disabled
grep -E "^ *(dvdnav|libbluray|dvda|gl|egl|x11|wayland|vaapi|pipewire|pulse|alsa)\b" "$WORK/mpv/meson-logs/meson-log.txt" | head -20 || true

# SDL 3, for gamepads only: its mapping database gives every known pad the
# same Xbox-style layout. Everything else in SDL is left out.
stamp /src/libsrc/SDL3-3.4.22
if ! built sdl; then
  echo "=== sdl"
  rm -rf "$WORK/sdl"
  cmake -S /src/libsrc/SDL3-3.4.22 -B "$WORK/sdl" -G Ninja -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_INSTALL_LIBDIR=lib \
    -DCMAKE_BUILD_TYPE=Release -DSDL_SHARED=ON -DSDL_STATIC=OFF -DSDL_TEST_LIBRARY=OFF -DSDL_TESTS=OFF -DSDL_EXAMPLES=OFF \
    -DSDL_AUDIO=OFF -DSDL_VIDEO=OFF -DSDL_GPU=OFF -DSDL_RENDER=OFF -DSDL_CAMERA=OFF -DSDL_DIALOG=OFF -DSDL_TRAY=OFF \
    -DSDL_JOYSTICK=ON -DSDL_HAPTIC=ON -DSDL_HIDAPI=ON -DSDL_SENSOR=ON -DSDL_POWER=OFF -DSDL_UNIX_CONSOLE_BUILD=ON \
    >"$WORK/sdl.setup.log" 2>&1 || { tail -30 "$WORK/sdl.setup.log"; exit 1; }
  ninja -C "$WORK/sdl" -j"$JOBS" >"$WORK/sdl.build.log" 2>&1 || { grep -E "error" -A3 "$WORK/sdl.build.log" | head -40; exit 1; }
  ninja -C "$WORK/sdl" install >/dev/null
  echo "$CHAIN" >"$WORK/sdl/.done"
fi

# The Flutter app, from a copy of the project.
echo "=== flutter"
rm -rf /home/builder/app && mkdir -p /home/builder/app
tar -C /client --exclude=./build --exclude=./.dart_tool -cf - . | tar -C /home/builder/app -xf -
chown -R builder /home/builder/app
su builder -c "export PATH=/opt/flutter/bin:$PATH; cd /home/builder/app && flutter pub get >/dev/null && flutter build linux --release" 2>&1 | grep -vE "^\s*$" | tail -5

# The bundle: Flutter's, plus libmpv and the libraries it needs that a
# desktop Linux system can't be counted on to have. Graphics drivers, the
# C/C++ runtimes, X11/Wayland, audio servers and GTK's own stack stay the
# system's.
echo "=== bundle"
B=/out/beamdisc-linux-x64
rm -rf "$B" && cp -r /home/builder/app/build/linux/x64/release/bundle "$B"
system='^(linux-vdso|ld-linux|libc|libm|libdl|libpthread|librt|libresolv|libutil|libstdc\+\+|libgcc_s|libGL|libEGL|libGLX|libGLdispatch|libOpenGL|libgbm|libdrm|libvulkan|libva|libvdpau|libX|libxcb|libxkbcommon|libwayland|libasound|libpulse|libpipewire|libsystemd|libdbus|libcap|libudev|libglib|libgobject|libgio|libgmodule|libgthread|libgtk|libgdk|libcairo|libpango|libatk|libatspi|libepoxy|libfontconfig|libfreetype|libharfbuzz|libfribidi|libpng|libz|libexpat|libuuid|libffi|libpcre|libselinux|libmount|libblkid|libbz2|liblzma|libzstd|libbrotli|libgnutls|libnettle|libhogweed|libgmp|libidn2|libunistring|libtasn1|libp11-kit|libgraphite2|libpixman)'
# Follows each library's own direct needs (not ldd's whole closure), so the
# libraries of system components such as the audio servers aren't copied.
copy_deps() {
  local where
  where=$(ldd "$1")
  for name in $(patchelf --print-needed "$1"); do
    [[ "$name" =~ $system ]] && continue
    [ -e "$B/lib/$name" ] && continue
    local path
    path=$(awk -v n="$name" '$1==n && $3 ~ /^\// {print $3}' <<<"$where")
    [ -n "$path" ] || { echo "missing $name for $1"; exit 1; }
    cp -L "$path" "$B/lib/$name"
    copy_deps "$B/lib/$name"
  done
}
cp -L "$PREFIX/lib/libmpv.so.2" "$B/lib/libmpv.so.2"
copy_deps "$B/lib/libmpv.so.2"
# The script engine for HD DVD menus.
gcc -std=gnu11 -O2 -D_GNU_SOURCE -DNDEBUG -w -shared -fPIC -fvisibility=hidden -I /src/libsrc/quickjs-0.19.0 -s -o "$B/lib/libbeamdisc_hdi.so" /client/native/hdi/engine.c -lm -lpthread
cp -L "$PREFIX/lib/libSDL3.so.0" "$B/lib/libSDL3.so.0"
copy_deps "$B/lib/libSDL3.so.0"
for f in "$B"/lib/*.so*; do
  case "$(basename "$f")" in libflutter_linux_gtk.so|libapp.so) continue;; esac
  patchelf --set-rpath '$ORIGIN' "$f"
done
cp /jars/*.jar "$B/lib/"
# The cut-down Java for Blu-ray Java menus (build/build_jre.sh).
cp -r /jre "$B/lib/jre"
# libdartjni.so comes with an Android-only dependency and needs a Java VM to
# load; nothing loads it on Linux
rm -f "$B/lib/libdartjni.so"
cp /scripts/install.sh "$B/install.sh"
# The menu icon install.sh gives the desktop entry (build/make_icons.py).
cp /client/linux/beamdisc.png "$B/beamdisc.png"
chmod 755 "$B/install.sh"
ls "$B/lib" | sed 's/^/  /'
du -sh "$B"
tar -C /out -czf /out/beamdisc-linux-x64.tar.gz beamdisc-linux-x64
ls -la /out/beamdisc-linux-x64.tar.gz
