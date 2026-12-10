#!/bin/bash
# Builds the BeamDisc Android client inside the build/android image.
#   /src     build/vendor (read-only, from build/fetch_sources.sh)
#   /client  the Flutter project (read-only; copied before building)
#   /out     output: jars/beamdisc-libmpv-<abi>.jar and beamdisc-android.apk
# ABIS picks the processor types (default arm64-v8a; also armeabi-v7a, x86_64).
#
# libmpv is built as one libmpv.so, with the patched mpv, FFmpeg (with
# MediaCodec), libdvdnav, libdvdread, libbluray and the subtitle libraries
# linked into it, as media_kit expects on Android. Blu-ray Java menus (BD-J)
# can't run on Android, so libbluray is built without them.
set -euo pipefail
ABIS=${ABIS:-arm64-v8a}
API=26
JOBS=$(nproc)
TC=$ANDROID_NDK/toolchains/llvm/prebuilt/linux-x86_64
mkdir -p /out/jars

# libmediakitandroidhelper.so (media_kit's small JNI helper, MIT) comes from
# media_kit's own Android libmpv release, pinned by checksum.
helper_jar() { # abi -> url sha256
  case $1 in
    arm64-v8a) echo "default-arm64-v8a.jar 4363dfa5d3d415b91c1f16f6fb90c3fe59a77dfd3f9b824d2b24b492d6b09df9";;
    x86_64) echo "default-x86_64.jar 90268cd15f0766e07fb8e427388c621161177c9eb343c544f327bd63232bb236";;
    armeabi-v7a) echo "default-armeabi-v7a.jar ${HELPER_V7A_SHA256:?set HELPER_V7A_SHA256}";;
  esac
}

for ABI in $ABIS; do
  case $ABI in
    arm64-v8a)   TRIPLE=aarch64-linux-android;    CCT=aarch64-linux-android;     ARCH=aarch64; FAMILY=aarch64; CPU=armv8-a;;
    armeabi-v7a) TRIPLE=arm-linux-androideabi;    CCT=armv7a-linux-androideabi;  ARCH=arm;     FAMILY=arm;     CPU=armv7-a;;
    x86_64)      TRIPLE=x86_64-linux-android;     CCT=x86_64-linux-android;      ARCH=x86_64;  FAMILY=x86_64;  CPU=x86_64;;
    *) echo "unknown ABI $ABI"; exit 1;;
  esac
  WORK=/work/$ABI
  PREFIX=$WORK/prefix
  mkdir -p "$PREFIX/lib/pkgconfig"
  export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
  unset PKG_CONFIG_PATH
  CC="$TC/bin/$CCT$API-clang"
  CXX="$TC/bin/$CCT$API-clang++"
  CFLAGS="-fPIC -O2 -DNDEBUG"
  LDFLAGS="-Wl,-z,max-page-size=16384"

  cat >"$WORK/cross.txt" <<EOF
[binaries]
c = '$CC'
cpp = '$CXX'
ar = '$TC/bin/llvm-ar'
strip = '$TC/bin/llvm-strip'
ranlib = '$TC/bin/llvm-ranlib'
pkg-config = 'pkg-config'
[built-in options]
c_args = ['-fPIC', '-DNDEBUG']
cpp_args = ['-fPIC', '-DNDEBUG']
c_link_args = ['-Wl,-z,max-page-size=16384']
cpp_link_args = ['-Wl,-z,max-page-size=16384']
[properties]
needs_exe_wrapper = true
[host_machine]
system = 'android'
cpu_family = '$FAMILY'
cpu = '$CPU'
endian = 'little'
EOF

  build() { # name, srcdir, meson options... (static libraries)
    local name=$1 src=$2; shift 2
    [ -f "$WORK/$name/.done" ] && return
    echo "=== $ABI: $name"
    rm -rf "$WORK/$name"
    meson setup "$WORK/$name" "$src" --cross-file "$WORK/cross.txt" --prefix="$PREFIX" --libdir=lib \
      --buildtype=release --default-library=static --prefer-static "$@" \
      >"$WORK/$name.setup.log" 2>&1 || { tail -30 "$WORK/$name.setup.log"; exit 1; }
    ninja -C "$WORK/$name" -j"$JOBS" >"$WORK/$name.build.log" 2>&1 || { grep -E "error" -A3 "$WORK/$name.build.log" | head -40; exit 1; }
    ninja -C "$WORK/$name" install >/dev/null
    touch "$WORK/$name/.done"
  }

  # FFmpeg 9.1 with the dvdsub patch (already applied in the vendored source).
  # MediaCodec for hardware decoding; no TLS (the server speaks plain http).
  if [ ! -f "$WORK/ffmpeg/.done" ]; then
    echo "=== $ABI: ffmpeg"
    rm -rf "$WORK/ffmpeg" && mkdir -p "$WORK/ffmpeg" && cd "$WORK/ffmpeg"
    GIT_DIR=/dev/null /src/libsrc/ffmpeg-9.1/configure --prefix="$PREFIX" --libdir="$PREFIX/lib" \
      --target-os=android --enable-cross-compile --arch=$ARCH --cpu=$CPU \
      --cc="$CC" --cxx="$CXX" --ar="$TC/bin/llvm-ar" --nm="$TC/bin/llvm-nm" --ranlib="$TC/bin/llvm-ranlib" \
      --strip="$TC/bin/llvm-strip" --pkg-config=pkg-config --pkg-config-flags=--static \
      --extra-cflags="$CFLAGS" --extra-ldflags="$LDFLAGS" \
      --enable-static --disable-shared --enable-pic --disable-programs --disable-doc --disable-debug \
      --enable-gpl --enable-version3 --enable-jni --enable-mediacodec --enable-zlib \
      --disable-vulkan --disable-iconv --disable-avdevice >configure.out 2>&1 || { tail -20 configure.out; tail -30 ffbuild/config.log; exit 1; }
    make -j"$JOBS" >make.out 2>&1 || { grep -E "error" -A3 make.out | head -40; exit 1; }
    make install >/dev/null
    touch .done
  fi

  build freetype /src/libsrc/freetype-2.13.3 -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled -Dpng=disabled -Dzlib=disabled -Dtests=disabled
  build fribidi /src/libsrc/fribidi-1.0.16 -Ddocs=false -Dbin=false -Dtests=false
  build harfbuzz /src/libsrc/harfbuzz-11.2.1 -Dfreetype=enabled -Dglib=disabled -Dgobject=disabled -Dcairo=disabled \
    -Dicu=disabled -Dgraphite2=disabled -Dtests=disabled -Dintrospection=disabled -Ddocs=disabled -Dutilities=disabled
  # No system font lookup on Android: subtitles use embedded fonts or the
  # one mpv is given.
  build libass /src/libsrc/libass-0.17.4 -Dfontconfig=disabled -Drequire-system-font-provider=false -Dlibunibreak=disabled -Dasm=disabled
  build libbluray /src/libsrc/libbluray -Dbdj_jar=disabled -Djdk_home='' -Dembed_udfread=true \
    -Denable_tools=false -Denable_examples=false -Denable_docs=false -Dfreetype=enabled -Dfontconfig=disabled -Dlibxml2=disabled
  build libdvdread /src/libsrc/libdvdread-7.1.1 -Dlibdvdcss=disabled -Denable_docs=false
  build libdvdnav /src/libsrc/libdvdnav -Denable_docs=false -Denable_examples=false
  build libplacebo /src/libsrc/libplacebo -Dvulkan=disabled -Dopengl=enabled -Dd3d11=disabled \
    -Dshaderc=disabled -Dglslang=disabled -Dlcms=disabled -Dlibdovi=disabled -Ddemos=false -Dtests=false -Dbench=false -Dfuzz=false

  # mpv as the one shared library, the rest linked in statically. libc++ is
  # linked in too (harfbuzz and libplacebo use it).
  if [ ! -f "$WORK/mpv/.done" ]; then
    echo "=== $ABI: mpv"
    rm -rf "$WORK/mpv"
    meson setup "$WORK/mpv" /src/mpv-src --cross-file "$WORK/cross.txt" --prefix="$PREFIX" --libdir=lib \
      --buildtype=release --default-library=shared --prefer-static \
      -Dc_link_args="-Wl,-z,max-page-size=16384 -static-libstdc++ -lc++_static -lc++abi -Wl,--exclude-libs,ALL" \
      -Dlibmpv=true -Dcplayer=false -Dtests=false -Dfuzzers=false \
      -Ddvdnav=enabled -Dlibbluray=enabled -Ddvda=enabled -Dlibcurl=disabled -Diconv=disabled -Duchardet=disabled \
      -Dgl=enabled -Degl-android=enabled -Dandroid-media-ndk=enabled -Dvulkan=disabled \
      -Daudiotrack=enabled -Daaudio=enabled -Dopensles=enabled \
      -Dlua=disabled -Djavascript=disabled -Dlcms2=disabled -Dzimg=disabled -Dlibarchive=disabled \
      -Dmanpage-build=disabled -Dhtml-build=disabled -Dpdf-build=disabled \
      >"$WORK/mpv.setup.log" 2>&1 || { tail -40 "$WORK/mpv.setup.log"; exit 1; }
    ninja -C "$WORK/mpv" -j"$JOBS" >"$WORK/mpv.build.log" 2>&1 || { grep -E "error" -A3 "$WORK/mpv.build.log" | head -40; exit 1; }
    touch "$WORK/mpv/.done"
  fi
  grep -E "^ *(dvdnav|libbluray|dvda|egl-android|android-media-ndk|audiotrack|aaudio|opensles|libass)\b" "$WORK/mpv/meson-logs/meson-log.txt" | head -12 || true

  # The jar the Android libs package takes: lib/<abi>/libmpv.so and the helper.
  J=$WORK/jar && rm -rf "$J" && mkdir -p "$J/lib/$ABI"
  "$TC/bin/llvm-strip" --strip-unneeded -o "$J/lib/$ABI/libmpv.so" "$WORK/mpv/libmpv.so"
  read -r hjar hsum <<<"$(helper_jar "$ABI")"
  if [ ! -f "/work/$hjar" ] || ! echo "$hsum  /work/$hjar" | sha256sum -c - >/dev/null 2>&1; then
    curl -fsSL -o "/work/$hjar" "https://github.com/media-kit/libmpv-android-video-build/releases/download/v1.1.7/$hjar"
    echo "$hsum  /work/$hjar" | sha256sum -c - >/dev/null
  fi
  (cd "$J" && unzip -q -o "/work/$hjar" "lib/$ABI/libmediakitandroidhelper.so")
  # Nothing outside the NDK's own system libraries may be needed.
  "$TC/bin/llvm-readelf" -d "$J/lib/$ABI/libmpv.so" | grep NEEDED
  syms=$("$TC/bin/llvm-readelf" --dyn-syms -W "$J/lib/$ABI/libmpv.so")
  grep -q " mpv_lavc_set_java_vm$" <<<"$syms" || { echo "mpv_lavc_set_java_vm not exported"; exit 1; }
  rm -f "/out/jars/beamdisc-libmpv-$ABI.jar"
  (cd "$J" && zip -q -r -X "/out/jars/beamdisc-libmpv-$ABI.jar" lib)
  ls -la "/out/jars/beamdisc-libmpv-$ABI.jar"
done

# The Flutter app, from a copy of the project.
echo "=== flutter"
mkdir -p /work/gradle && chown builder /work/gradle
rm -rf /home/builder/app && mkdir -p /home/builder/app
tar -C /client --exclude=./build --exclude=./.dart_tool --exclude=./android/.gradle --exclude=./android/local.properties -cf - . | tar -C /home/builder/app -xf -
# Docker's VM may have little memory (WSL's default limit, or less): the
# template's 8 GB Gradle heap would exhaust it. Gradle and Kotlin share 2 GB.
sed -i 's/^org.gradle.jvmargs=.*/org.gradle.jvmargs=-Xmx2g -XX:MaxMetaspaceSize=768m -XX:ReservedCodeCacheSize=256m/' /home/builder/app/android/gradle.properties
printf '%s\n' 'kotlin.compiler.execution.strategy=in-process' 'org.gradle.workers.max=2' >>/home/builder/app/android/gradle.properties
chown -R builder /home/builder/app
platforms=$(for a in $ABIS; do case $a in arm64-v8a) echo -n android-arm64,;; armeabi-v7a) echo -n android-arm,;; x86_64) echo -n android-x64,;; esac; done)
su builder -c "export PATH=/opt/flutter/bin:\$PATH ANDROID_HOME=$ANDROID_HOME JAVA_HOME=$JAVA_HOME BEAMDISC_ANDROID_LIBMPV=/out/jars GRADLE_USER_HOME=/work/gradle; \
  cd /home/builder/app && flutter pub get >/dev/null && flutter build apk --release --target-platform ${platforms%,}" 2>&1 | grep -vE "^\s*$" | tail -25
cp /home/builder/app/build/app/outputs/flutter-apk/app-release.apk /out/beamdisc-android.apk
ls -la /out/beamdisc-android.apk
