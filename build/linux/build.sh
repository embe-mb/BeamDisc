#!/bin/bash
# Builds the BeamDisc Linux client inside the build/linux image.
#   /src    build/vendor (read-only, from build/fetch_sources.sh): mpv, libdvdnav, libdvdread, libbluray, FFmpeg sources
#   /client the Flutter project (read-only; copied before building)
#   /jars   libbluray's BD-J jars (build/jars, from build/build_bdj_jars.sh)
#   /out    output: beamdisc-linux-x64/ and beamdisc-linux-x64.tar.gz
set -euo pipefail
PREFIX=/work/prefix
WORK=/work
mkdir -p "$PREFIX" "$WORK"
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig:$PREFIX/lib/x86_64-linux-gnu/pkgconfig"
export LD_LIBRARY_PATH="$PREFIX/lib"
JOBS=$(nproc)

build() { # name, srcdir, meson options...
  local name=$1 src=$2; shift 2
  [ -f "$WORK/$name/.done" ] && return
  echo "=== $name"
  rm -rf "$WORK/$name"
  meson setup "$WORK/$name" "$src" --prefix="$PREFIX" --libdir=lib --buildtype=release --default-library=shared "$@" \
    >"$WORK/$name.setup.log" 2>&1 || { tail -30 "$WORK/$name.setup.log"; exit 1; }
  ninja -C "$WORK/$name" -j"$JOBS" >"$WORK/$name.build.log" 2>&1 || { grep -E "error" -A3 "$WORK/$name.build.log" | head -40; exit 1; }
  ninja -C "$WORK/$name" install >/dev/null
  touch "$WORK/$name/.done"
}

# FFmpeg 9.1 with the dvdsub patch (patches/ffmpeg-0001-*), already
# applied in the vendored source. Only what playing discs needs.
if [ ! -f "$WORK/ffmpeg/.done" ]; then
  echo "=== ffmpeg"
  rm -rf "$WORK/ffmpeg" && mkdir -p "$WORK/ffmpeg" && cd "$WORK/ffmpeg"
  GIT_DIR=/dev/null /src/libsrc/ffmpeg-9.1/configure --prefix="$PREFIX" --libdir="$PREFIX/lib" \
    --enable-shared --disable-static --disable-programs --disable-doc --disable-debug \
    --enable-gpl --enable-version3 --enable-gnutls --enable-zlib --enable-lzma \
    --enable-vaapi --enable-vdpau --enable-libdrm >configure.out 2>&1 || { tail -20 configure.out; exit 1; }
  make -j"$JOBS" >make.out 2>&1 || { grep -E "error" -A3 make.out | head -40; exit 1; }
  make install >/dev/null
  touch .done
fi

build libbluray /src/libsrc/libbluray -Dbdj_jar=disabled -Dembed_udfread=true \
  -Denable_tools=false -Denable_examples=false -Denable_docs=false -Dfreetype=enabled -Dfontconfig=enabled -Dlibxml2=enabled
build libdvdread /src/libsrc/libdvdread-7.1.1 -Dlibdvdcss=disabled -Denable_docs=false
build libdvdnav /src/libsrc/libdvdnav -Denable_docs=false -Denable_examples=false
# libplacebo 7.387 (mpv 0.42 needs it; Ubuntu 24.04 has 6.338). OpenGL only:
# BeamDisc draws video through libmpv's OpenGL render API.
if [ ! -d "$WORK/libplacebo-src" ]; then
  git clone -q --depth 1 --branch v7.387.0 --recurse-submodules --shallow-submodules     https://code.videolan.org/videolan/libplacebo.git "$WORK/libplacebo-src"
fi
build libplacebo "$WORK/libplacebo-src" -Dvulkan=disabled -Dopengl=enabled -Dd3d11=disabled   -Dshaderc=disabled -Dglslang=disabled -Dlcms=enabled -Ddemos=false -Dtests=false -Dbench=false -Dfuzz=false
build mpv /src/mpv-src -Dlibmpv=true -Dcplayer=false -Dtests=false \
  -Ddvdnav=enabled -Dlibbluray=enabled -Ddvda=enabled -Dlibcurl=disabled \
  -Dgl=enabled -Degl=enabled -Dx11=disabled -Dwayland=disabled -Dvaapi=auto \
  -Dlua=disabled -Djavascript=disabled -Dmanpage-build=disabled -Dhtml-build=disabled -Dpdf-build=disabled
grep -E "^ *(dvdnav|libbluray|dvda|gl|egl|x11|wayland|vaapi|pipewire|pulse|alsa)\b" "$WORK/mpv/meson-logs/meson-log.txt" | head -20 || true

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
for f in "$B"/lib/*.so*; do
  case "$(basename "$f")" in libflutter_linux_gtk.so|libapp.so) continue;; esac
  patchelf --set-rpath '$ORIGIN' "$f"
done
cp /jars/*.jar "$B/lib/"
cat > "$B/beamdisc.desktop" <<'DESK'
[Desktop Entry]
Type=Application
Name=BeamDisc
Comment=Play your DVD and Blu-ray backups from a BeamDisc server
Exec=beamdisc
Icon=media-optical
Categories=AudioVideo;Video;Player;
DESK
ls "$B/lib" | sed 's/^/  /'
du -sh "$B"
tar -C /out -czf /out/beamdisc-linux-x64.tar.gz beamdisc-linux-x64
ls -la /out/beamdisc-linux-x64.tar.gz
