#!/bin/bash
# Build the cut-down Java 21 that runs Blu-ray Java menus, into build/jre/linux
# and build/jre/windows, from Eclipse Temurin's official JDKs (checked against
# their published SHA-256). To update: change VER and both checksums.
#
# Only what libbluray and discs use is in it. Left out on purpose, because a
# disc's program is untrusted: jdk.unsupported (sun.misc.Unsafe), attaching,
# debugging, instrumentation, management, scripting, compilers and the tools.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
w() { (cd "$1" && (pwd -W 2>/dev/null || pwd)); }
VER=21.0.13.1+2
LINUX_SHA=bb8a93f9ae6e7a693b2b721e85dbeff26ae1a77447985a8d7afcdd9c7cf6222e
WINDOWS_SHA=bbebea1469996b276683c9299c227b294f85c847039c82633218186a4ad4fbf2
# java.base/desktop/rmi/xml: what libbluray's jars need (jdeps).
# jdk.charsets: Shift_JIS and other encodings discs use for text.
# jdk.crypto.ec: jars signed with EC keys.
MODULES=java.base,java.desktop,java.rmi,java.xml,jdk.charsets,jdk.crypto.ec
D=$HERE/vendor/jdk; mkdir -p "$D"
get() { # file, sha256, name
  if ! echo "$2 *$1" | sha256sum -c --status 2>/dev/null; then
    curl -fsSL -o "$1" "https://github.com/adoptium/temurin21-binaries/releases/download/jdk-${VER/+/%2B}/$3"
    echo "$2 *$1" | sha256sum -c -
  fi
}
cd "$D"
get linux.tar.gz $LINUX_SHA "OpenJDK21U-jdk_x64_linux_hotspot_${VER/+/_}.tar.gz"
get windows.zip $WINDOWS_SHA "OpenJDK21U-jdk_x64_windows_hotspot_${VER/+/_}.zip"
rm -rf "$HERE/jre"; mkdir -p "$HERE/jre"
MSYS_NO_PATHCONV=1 docker run --rm --network none -e MODULES=$MODULES -e VER=$VER \
  -v "$(w "$D"):/jdk:ro" -v "$(w "$HERE/jre"):/out" beamdisc-linux-build bash -euc '
  mkdir /tmp/l /tmp/w; tar -C /tmp/l --strip-components=1 -xzf /jdk/linux.tar.gz
  (cd /tmp/w && unzip -q /jdk/windows.zip "*/jmods/*")
  for os in linux windows; do
    [ $os = linux ] && mods=/tmp/l/jmods || mods=$(echo /tmp/w/*/jmods)
    /tmp/l/bin/jlink --module-path "$mods" --add-modules $MODULES --output /tmp/$os \
      --strip-debug --no-header-files --no-man-pages --compress zip-6
    # Loaded as a library: the programs are not needed (Windows keeps its
    # DLLs in bin too).
    if [ $os = linux ]; then rm -rf /tmp/$os/bin; else rm -f /tmp/$os/bin/*.exe; fi
    # Sound and printing are not used by discs; ALSA is not asked for then.
    rm -f /tmp/$os/lib/libjsound.so /tmp/$os/bin/jsound.dll
    got=$(sed -n "s/^MODULES=\"\(.*\)\"/\1/p" /tmp/$os/release)
    for bad in jdk.unsupported jdk.attach java.instrument java.management jdk.jdwp.agent java.scripting java.compiler; do
      case " $got " in *" $bad "*) echo "$bad got in"; exit 1;; esac
    done
    echo "$os: $got"; cp -r /tmp/$os /out/; du -sh /tmp/$os
  done'
