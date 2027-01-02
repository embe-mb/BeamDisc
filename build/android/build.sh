#!/bin/bash
# Builds the BeamDisc Android client inside the build/android image.
#   /src     build/vendor (read-only, from build/fetch_sources.sh)
#   /client  the Flutter project (read-only; copied before building)
#   /out     output: jars/beamdisc-libmpv-<abi>.jar and beamdisc-android-<abi>.apk
# ABIS picks the processor types (default arm64-v8a and armeabi-v7a).
#
# libmpv is built as one libmpv.so, with the patched mpv, FFmpeg (with
# MediaCodec), libdvdnav, libdvdread, libbluray and the subtitle libraries
# linked into it, as media_kit expects on Android. The Java for Blu-ray Java
# menus (BD-J) comes from build/android/java and goes into the same jar.
# Without it an APK plays those discs without their menus.
set -euo pipefail
read -r -a abis <<< "${ABIS:-arm64-v8a armeabi-v7a}"
[ "${#abis[@]}" -gt 0 ] || { echo "ABIS must contain at least one ABI" >&2; exit 1; }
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
    armeabi-v7a) echo "default-armeabi-v7a.jar 8ead114fc5a43348d89dc0eb8f41823e549b15115c29f73ee26973f973620995";;
  esac
}

# A finished build is kept only while its source, everything built before it
# and this script are unchanged: .done holds a checksum of all three.
CHAIN=$(sha256sum < "$0")
stamp() { # srcdir
  CHAIN=$({ echo "$CHAIN"; cd "$1"; find . -name .git -prune -o -type f -print0 | sort -z | xargs -0 sha256sum; } | sha256sum)
}
built() { [ "$(cat "$WORK/$1/.done" 2>/dev/null)" = "$CHAIN" ]; } # name
SCRIPT=$CHAIN

platforms=()
for ABI in "${abis[@]}"; do
  case $ABI in
    arm64-v8a)   CCT=aarch64-linux-android;    ARCH=aarch64; FAMILY=aarch64; CPU=armv8-a; platforms+=(android-arm64);;
    armeabi-v7a) CCT=armv7a-linux-androideabi; ARCH=arm;     FAMILY=arm;     CPU=armv7-a; platforms+=(android-arm);;
    x86_64)      CCT=x86_64-linux-android;     ARCH=x86_64;  FAMILY=x86_64;  CPU=x86-64;  platforms+=(android-x64);;
    *) echo "unknown ABI $ABI"; exit 1;;
  esac
  WORK=/work/$ABI
  PREFIX=$WORK/prefix
  mkdir -p "$PREFIX/lib/pkgconfig"
  CHAIN="$SCRIPT $ABI"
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
    stamp "$src"
    built "$name" && return
    echo "=== $ABI: $name"
    rm -rf "$WORK/$name"
    meson setup "$WORK/$name" "$src" --cross-file "$WORK/cross.txt" --prefix="$PREFIX" --libdir=lib \
      --buildtype=release --default-library=static --prefer-static "$@" \
      >"$WORK/$name.setup.log" 2>&1 || { tail -30 "$WORK/$name.setup.log"; exit 1; }
    ninja -C "$WORK/$name" -j"$JOBS" >"$WORK/$name.build.log" 2>&1 || { grep -E "error" -A3 "$WORK/$name.build.log" | head -40; exit 1; }
    ninja -C "$WORK/$name" install >/dev/null
    echo "$CHAIN" >"$WORK/$name/.done"
  }

  # FFmpeg 9.1 with the dvdsub patch (already applied in the vendored source).
  # MediaCodec for hardware decoding; no TLS (the server speaks plain http).
  stamp /src/libsrc/ffmpeg-9.1
  if ! built ffmpeg; then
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
    echo "$CHAIN" >.done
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

  # edge264-mvc: 3D Blu-rays.
  stamp /src/libsrc/edge264-mvc
  if ! built edge264mvc; then
    echo "=== $ABI: edge264mvc"
    rm -rf "$WORK/edge264mvc" && cp -r /src/libsrc/edge264-mvc "$WORK/edge264mvc"
    GIT_DIR=/dev/null make -C "$WORK/edge264mvc" -j"$JOBS" OS=android CC="$CC" AR="$TC/bin/llvm-ar" STATIC=yes BUILDTEST=no VARIANTS= \
      CFLAGS="$CFLAGS -fPIC -include /scripts/aligned_alloc.h" PREFIX="$PREFIX" install >"$WORK/edge264mvc.build.log" 2>&1 || { tail -30 "$WORK/edge264mvc.build.log"; exit 1; }
    echo "$CHAIN" >"$WORK/edge264mvc/.done"
  fi

  # mpv as the one shared library, the rest linked in statically. libc++ is
  # linked in too (harfbuzz and libplacebo use it).
  stamp /src/mpv-src
  if ! built mpv; then
    echo "=== $ABI: mpv"
    rm -rf "$WORK/mpv"
    meson setup "$WORK/mpv" /src/mpv-src --cross-file "$WORK/cross.txt" --prefix="$PREFIX" --libdir=lib \
      --buildtype=release --default-library=shared --prefer-static \
      -Dc_link_args="-Wl,-z,max-page-size=16384 -static-libstdc++ -lc++_static -lc++abi -Wl,--exclude-libs,ALL" \
      -Dlibmpv=true -Dcplayer=false -Dtests=false -Dfuzzers=false \
      -Ddvdnav=enabled -Dlibbluray=enabled -Dedge264mvc=enabled -Ddvda=enabled -Dlibcurl=disabled -Diconv=disabled -Duchardet=disabled \
      -Dgl=enabled -Degl-android=enabled -Dandroid-media-ndk=enabled -Dvulkan=disabled \
      -Daudiotrack=enabled -Daaudio=enabled -Dopensles=enabled \
      -Dlua=disabled -Djavascript=disabled -Dlcms2=disabled -Dzimg=disabled -Dlibarchive=disabled \
      -Dmanpage-build=disabled -Dhtml-build=disabled -Dpdf-build=disabled \
      >"$WORK/mpv.setup.log" 2>&1 || { tail -40 "$WORK/mpv.setup.log"; exit 1; }
    ninja -C "$WORK/mpv" -j"$JOBS" >"$WORK/mpv.build.log" 2>&1 || { grep -E "error" -A3 "$WORK/mpv.build.log" | head -40; exit 1; }
    echo "$CHAIN" >"$WORK/mpv/.done"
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
  if [ -d "/out/java/$ABI/lib" ]; then
    cp /out/java/$ABI/lib/*.so "$J/lib/$ABI/"
  elif [ "$ABI" = arm64-v8a ]; then
    echo "no Java for $ABI: run bash build/android/java/build_in_docker.sh" >&2; exit 1
  fi
  # The script engine for HD DVD menus.
  "$CC" -std=gnu11 -O2 -D_GNU_SOURCE -DNDEBUG -w -shared -fPIC -fvisibility=hidden -I /src/libsrc/quickjs-0.19.0 -Wl,-z,max-page-size=16384 -s -o "$J/lib/$ABI/libbeamdisc_hdi.so" /client/native/hdi/engine.c -lm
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
# Sign every build with the same key, or Android refuses to update the app.
if [ ! -s /keystore/debug.keystore ]; then
  "$JAVA_HOME/bin/keytool" -genkeypair -keystore /keystore/debug.keystore -storetype PKCS12 \
    -storepass android -keypass android -alias androiddebugkey -keyalg RSA -keysize 4096 \
    -validity 10950 -dname "CN=BeamDisc"
fi
install -d -o builder /home/builder/.android
install -o builder -m 600 /keystore/debug.keystore /home/builder/.android/debug.keystore
# DEV=1: a developer build, which reads test settings from dev.env on the
# phone (client/lib/dev_env.dart). Never for a release.
defines=""
[ "${DEV:-}" = 1 ] && defines="--dart-define=BEAMDISC_DEV=true"
apk_dir=/home/builder/app/build/app/outputs/flutter-apk
assets=/home/builder/app/android/app/src/main/assets
i=0
for ABI in "${abis[@]}"; do
  # Java's own files differ between processors, so each APK is built with its own.
  rm -rf "$assets" /tmp/java
  if [ -d "/out/java/$ABI/home" ]; then
    mkdir -p "$assets" /tmp/java/jars
    cp -rL "/out/java/$ABI/home" /tmp/java/java
    cp /jars/libbluray*.jar /tmp/java/jars/
    (cd /tmp/java && zip -q -r -X "$assets/java.zip" .)
    chown -R builder "$assets"
  fi
  # Preserve the app's version code across architectures for sideloaded updates.
  su builder -c "export PATH=/opt/flutter/bin:\$PATH ANDROID_HOME=$ANDROID_HOME JAVA_HOME=$JAVA_HOME BEAMDISC_ANDROID_LIBMPV=/out/jars GRADLE_USER_HOME=/work/gradle; \
    cd /home/builder/app && flutter pub get >/dev/null && \
    flutter build apk --release --split-per-abi --target-platform ${platforms[$i]} -P force-version-code-ignoring-abi=true $defines" 2>&1 | grep -vE "^\s*$" | tail -25
  i=$((i + 1))
  apk=$apk_dir/app-$ABI-release.apk
  entries=$(unzip -Z1 "$apk")
  native_abis=$(awk -F/ '$1 == "lib" && $3 ~ /\.so$/ { print $2 }' <<< "$entries" | sort -u)
  [ "$native_abis" = "$ABI" ] || { echo "$apk: expected $ABI, found $native_abis" >&2; exit 1; }
  for library in libapp.so libflutter.so libmpv.so libmediakitandroidhelper.so; do
    grep -Fxq "lib/$ABI/$library" <<< "$entries" || { echo "$apk: missing $library for $ABI" >&2; exit 1; }
  done
  if [ -d "/out/java/$ABI/home" ]; then
    for f in "lib/$ABI/libjvm.so" assets/java.zip; do
      grep -Fxq "$f" <<< "$entries" || { echo "$apk: missing $f" >&2; exit 1; }
    done
  fi
  name=beamdisc-android-$ABI${defines:+-DEV-not-for-release}.apk
  cp "$apk_dir/app-$ABI-release.apk" "/out/$name"
  ls -l "/out/$name"
done
