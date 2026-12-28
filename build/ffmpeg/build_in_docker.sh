#!/bin/bash
# Builds the server's FFmpeg for Linux x64 into build/ffmpeg/out.
set -e
R=$(cd "$(dirname "$0")/../.." && (pwd -W 2>/dev/null || pwd))
MSYS_NO_PATHCONV=1 docker run --rm --memory 2600m -v "$R:/r" -v beamdisc-ffmpeg-work:/w beamdisc-linux-build bash -c '
  set -e
  apt-get update -qq >/dev/null; apt-get install -y -qq gcc make nasm clang git pkg-config diffutils >/dev/null 2>&1
  # NVIDIA interface headers (MIT), pinned
  [ -d /w/nv ] || git clone -q --depth 1 -b n13.0.19.0 https://github.com/FFmpeg/nv-codec-headers /w/nv
  make -s -C /w/nv install PREFIX=/usr/local; export PKG_CONFIG_PATH=/usr/local/lib/pkgconfig
  cp -r /r/build/vendor/libsrc/ffmpeg-9.1 /tmp/src; find /tmp/src -name "*.sh" -o -name configure | xargs sed -i "s/\r$//"
  JOBS=6 bash /r/build/ffmpeg/build.sh /tmp/src /w/build /r/build/ffmpeg/out; ldd /r/build/ffmpeg/out/beamdisc-ffmpeg'
