#!/bin/bash
# Runs inside the image of build_in_docker.sh.
#   /jdk  the OpenJDK source and Temurin's JDK for this computer
#   /out  output: <abi>/lib/*.so and <abi>/home (everything else Java needs)
set -euo pipefail
read -r -a abis <<< "${ABIS:-arm64-v8a}"
API=26
TC=$ANDROID_NDK/toolchains/llvm/prebuilt/linux-x86_64
# The same modules as build/build_jre.sh, for the same reasons.
MODULES=java.base,java.desktop,java.rmi,java.xml,jdk.charsets,jdk.crypto.ec
unset JAVA_HOME
if [ ! -x /work/boot/bin/java ]; then
  mkdir -p /work/boot; tar -C /work/boot --strip-components=1 -xzf /jdk/linux.tar.gz
fi
# Configured again only when the options or the patches change.
P=$({ sed -n '/ FL=/,/setup.log/p' /scripts/build.sh; cat /scripts/patches/*; } | sha256sum)
for ABI in "${abis[@]}"; do
  case $ABI in
    arm64-v8a)   T=aarch64-linux-android; CCT=$T; OJT=$T; FEATURES="";;
    armeabi-v7a) T=arm-linux-androideabi; CCT=armv7a-linux-androideabi; OJT=$T; FEATURES="";;
    x86_64)      T=x86_64-linux-android; CCT=$T; OJT=$T; FEATURES="";;
    *) echo "unknown ABI $ABI"; exit 1;;
  esac
  CC=$TC/bin/$CCT$API-clang; CXX=$CC++
  W=/work/$ABI; S=$W/src
  if [ "$(cat "$S/.beamdisc" 2>/dev/null)" != "$VER $(cat /scripts/patches/* | sha256sum)" ]; then
    echo "=== $ABI: source"
    rm -rf "$W"; mkdir -p "$S"
    tar -C "$S" --strip-components=1 -xzf "/jdk/jdk21u-$VER.tar.gz"
    for p in /scripts/patches/*; do
      # Termux's own folders don't exist here. /system does, and is read-only.
      sed -e 's%@TERMUX_PREFIX@%/system%g; s%@TERMUX_TMPDIR_PATH_LENGTH@%11%g' "$p" | patch -d "$S" -p1 -s --no-backup-if-mismatch || { echo "$p doesn't apply"; exit 1; }
    done
    echo "$VER $(cat /scripts/patches/* | sha256sum)" >"$S/.beamdisc"
  fi
  # posix_spawn, and an empty libasound (libjsound is built but not shipped)
  # and libX11 (only its headers are used).
  mkdir -p "$W/dep/include"; cp /scripts/spawn/posix_spawn.h "$W/dep/include/spawn.h"
  "$CXX" -O2 -fPIC -I/scripts/spawn -c /scripts/spawn/posix_spawn.cpp -o "$W/dep/spawn.o"
  "$TC/bin/llvm-ar" rcs "$W/dep/libandroid-spawn.a" "$W/dep/spawn.o"
  # iconv came with Android 9. Only modules that aren't shipped use it.
  cat >"$W/dep/include/iconv.h" <<'I'
#pragma once
#include <stddef.h>
typedef void *iconv_t;
iconv_t iconv_open(const char *to, const char *from);
size_t iconv(iconv_t c, char **in, size_t *inl, char **out, size_t *outl);
int iconv_close(iconv_t c);
I
  printf '#include <iconv.h>\niconv_t iconv_open(const char *t, const char *f){return (iconv_t)-1;}\nsize_t iconv(iconv_t c, char **i, size_t *il, char **o, size_t *ol){return -1;}\nint iconv_close(iconv_t c){return 0;}\n' >"$W/dep/i.c"
  "$CC" -fPIC -w -I"$W/dep/include" -c "$W/dep/i.c" -o "$W/dep/i.o"; "$TC/bin/llvm-ar" rcs "$W/dep/libiconv.a" "$W/dep/i.o"
  # Android has these in its libc.
  for l in pthread rt; do "$TC/bin/llvm-ar" rcs "$W/dep/lib$l.a"; done
  sed 's/.*/void &(void){}/' /opt/headers/alsa.syms >"$W/dep/a.c"
  "$CC" -shared -fPIC -w -o "$W/dep/libasound.so" "$W/dep/a.c"
  echo 'void XOpenDisplay(void){}' >"$W/dep/x.c"; for l in X11 Xext SM ICE; do "$CC" -shared -fPIC -w -o "$W/dep/lib$l.so" "$W/dep/x.c"; done
  cd "$S"
  B=$W/build
  if [ "$(cat "$B/.configured" 2>/dev/null)" != "$P" ]; then
    echo "=== $ABI: configure"
    rm -rf "$B"; mkdir -p "$B"; cd "$B"
    FL="-DLE_STANDALONE -D__ANDROID__=1 -I$W/dep/include"
    bash "$S/configure" --build=x86_64-unknown-linux-gnu --openjdk-target=$OJT --with-toolchain-type=clang \
      --with-boot-jdk=/work/boot --with-build-jdk=/work/boot \
      --with-debug-level=release --with-native-debug-symbols=none --with-jvm-variants=server \
      --with-jvm-features="-zgc -shenandoahgc -epsilongc -jfr -dtrace $FEATURES" \
      --enable-headless-only --disable-precompiled-headers --disable-warnings-as-errors \
      --with-version-pre="" --with-version-opt="" --with-vendor-name=BeamDisc \
      --with-extra-cflags="$FL" --with-extra-cxxflags="$FL" \
      --with-extra-ldflags="-L$W/dep -static-libstdc++ -lc++_static -lc++abi -Wl,-z,max-page-size=16384 -Wl,--undefined-version -landroid-spawn -Wl,--as-needed" \
      --x-includes=/opt/headers --x-libraries="$W/dep" \
      --with-cups-include=/opt/headers --with-fontconfig-include=/opt/headers \
      --with-alsa-include=/opt/headers --with-alsa-lib="$W/dep" \
      --with-freetype=bundled --with-giflib=bundled --with-lcms=bundled --with-libjpeg=bundled --with-libpng=bundled --with-zlib=bundled \
      --with-jobs="${JOBS:-5}" --with-memory-size=2500 \
      CC="$CC" CXX="$CXX" AR="$TC/bin/llvm-ar" NM="$TC/bin/llvm-nm" STRIP="$TC/bin/llvm-strip" \
      OBJCOPY="$TC/bin/llvm-objcopy" OBJDUMP="$TC/bin/llvm-objdump" READELF="$TC/bin/llvm-readelf" CXXFILT="$TC/bin/llvm-cxxfilt" \
      BUILD_CC=/usr/bin/clang BUILD_CXX=/usr/bin/clang++ >"$W/setup.log" 2>&1 || { tail -40 "$W/setup.log"; exit 1; }
    tail -30 "$W/setup.log"
    echo "$P" >"$B/.configured"
  fi
  cd "$B"
  echo "=== $ABI: make"
  targets=(); for m in ${MODULES//,/ }; do targets+=("$m-jmod"); done
  make LOG=warn "${targets[@]}" >make.log 2>&1 || { grep -nE "error|Error" -A4 make.log | head -60; tail -30 make.log; exit 1; }
  echo "=== $ABI: image"
  rm -rf "$W/image"
  /work/boot/bin/jlink --module-path "$B/images/jmods" --add-modules $MODULES --output "$W/image" \
    --strip-java-debug-attributes --no-header-files --no-man-pages --compress zip-6
  rm -rf "/out/$ABI"; mkdir -p "/out/$ABI/lib" "/out/$ABI/home"
  cp -r "$W/image/." "/out/$ABI/home/"; rm -rf "/out/$ABI/home/bin"
  find "/out/$ABI/home" -name '*.so' -exec mv {} "/out/$ABI/lib/" \;
  rm -f "/out/$ABI/lib/"lib{jsound,jsig,jli,prefs,rmi}.so "/out/$ABI/home/lib/jspawnhelper"
  "$TC/bin/llvm-strip" --strip-unneeded "/out/$ABI/lib/"*.so
  ls -la "/out/$ABI/lib"; du -sh "/out/$ABI/lib" "/out/$ABI/home"
  # Every symbol must come from one of these libraries or from Android 8's own.
  SYS=$TC/sysroot/usr/lib/$T/$API
  have=$(for f in "/out/$ABI/lib/"*.so "$SYS"/lib{c,m,dl}.so; do "$TC/bin/llvm-nm" -D --defined-only "$f"; done | awk '{ sub(/@.*/, "", $NF); print $NF }' | sort -u)
  for f in "/out/$ABI/lib/"*.so; do
    miss=$("$TC/bin/llvm-nm" -D -u "$f" | awk '$1 == "U" { sub(/@.*/, "", $2); print $2 }' | sort -u | comm -23 - <(echo "$have"))
    [ -z "$miss" ] || { echo "$(basename "$f") lacks:" $miss; lacking=1; }
  done
  [ -z "${lacking:-}" ] || exit 1
  for f in "/out/$ABI/lib/"*.so; do echo "$(basename $f): $("$TC/bin/llvm-readelf" -d $f | grep -oE 'NEEDED.*\[.*\]' | grep -oE '\[.*\]' | tr '\n' ' ')"; done
done
