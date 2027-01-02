#!/bin/bash
# Download the exact third-party sources the BeamDisc client is built from
# and apply BeamDisc's patches (patches/). Everything lands in build/vendor,
# which the Windows and Linux build scripts read.
#   build/fetch_sources.sh [dest]
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(dirname "$HERE")
DEST=${1:-$HERE/vendor}
P=$ROOT/patches
mkdir -p "$DEST/libsrc"
cd "$DEST"

# name  url  sha256
fetch_tarball() {
  local dir=$1 url=$2 sum=$3 file
  file=$(basename "$url")
  [ -d "libsrc/$dir" ] && { echo "have $dir"; return; }
  curl -fsSL -o "libsrc/$file" "$url"
  echo "$sum  libsrc/$file" | sha256sum -c -
  tar -C libsrc -xf "libsrc/$file"
}
# name  repo  commit
fetch_git() {
  local dir=$1 repo=$2 rev=$3
  [ -n "$(ls -A "$dir" 2>/dev/null)" ] && { echo "have $dir"; return; }
  git init -q "$dir"
  git -C "$dir" fetch -q --depth 1 "$repo" "$rev"
  git -C "$dir" -c advice.detachedHead=false checkout -q FETCH_HEAD
  [ "$(git -C "$dir" rev-parse HEAD)" = "$rev" ] || { echo "$dir: wrong commit"; exit 1; }
}
apply() { # dir patch...
  local dir=$1; shift
  for p in "$@"; do git -C "$dir" apply --whitespace=nowarn "$p"; echo "patched $dir: $(basename "$p")"; done
}

if [ ! -d mpv-src ]; then
  fetch_git mpv-src https://github.com/mpv-player/mpv.git b0841e8c4d156b8403dc1876c4cbd9011eb583f3
  apply mpv-src "$P"/mpv-*.patch
fi
if [ ! -d libsrc/libdvdnav ]; then
  fetch_git libsrc/libdvdnav https://code.videolan.org/videolan/libdvdnav.git 8147ccd35e5aae4afdd21171cf7b6b4d8f179d28
  apply libsrc/libdvdnav "$P"/libdvdnav-*.patch
fi
if [ ! -d libsrc/libbluray ]; then
  fetch_git libsrc/libbluray https://code.videolan.org/videolan/libbluray.git 9a9f9c7c10c911dcf5bb95548947b5047c72159d
  fetch_git libsrc/libbluray/contrib/libudfread https://code.videolan.org/videolan/libudfread.git 139a2194525f2745b98a98e4d8fa627d07440176
  apply libsrc/libbluray "$P"/libbluray-*.patch
fi
# edge264-mvc: decodes both eyes of 3D Blu-rays (BSD-3-Clause).
fetch_git libsrc/edge264-mvc https://github.com/jens-duttke/edge264-mvc.git 825f8a5aa5995ed9f7889404ea0803ebe776bd68
# QuickJS-NG: runs the scripts of HD DVD menus (MIT).
if [ ! -d libsrc/quickjs-0.19.0 ]; then
  curl -fsSL -o libsrc/quickjs-amalgam-0.19.0.zip https://github.com/quickjs-ng/quickjs/releases/download/v0.19.0/quickjs-amalgam.zip
  echo "755a7a2f1c432402e31d7b7e903be09ce30d73a3be6ed4c9f219e1c0621946c7  libsrc/quickjs-amalgam-0.19.0.zip" | sha256sum -c - >/dev/null
  mkdir libsrc/quickjs-0.19.0 && unzip -q libsrc/quickjs-amalgam-0.19.0.zip -d libsrc/quickjs-0.19.0
fi
# libplacebo: the Linux build only (Ubuntu 24.04's is too old for mpv 0.42).
if [ ! -d libsrc/libplacebo ]; then
  git -c advice.detachedHead=false clone -q --depth 1 --branch v7.387.0 --recurse-submodules --shallow-submodules     https://code.videolan.org/videolan/libplacebo.git libsrc/libplacebo
  [ "$(git -C libsrc/libplacebo rev-parse HEAD)" = 275f7dea27924cdd34ab2e6c20e448b6bc4fab65 ] || { echo "libplacebo: wrong commit"; exit 1; }
fi
fetch_tarball libdvdread-7.1.1 https://download.videolan.org/pub/videolan/libdvdread/7.1.1/libdvdread-7.1.1.tar.xz a0d47876548bec806774bbf8dbf20bb19ba139464383156b32eb8e59915b90a9
if [ ! -d libsrc/ffmpeg-9.1 ]; then
  fetch_tarball ffmpeg-9.1 https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz 1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
  for p in "$P"/ffmpeg-*.patch; do (cd libsrc/ffmpeg-9.1 && patch -s -p1 < "$p"); echo "patched ffmpeg-9.1: $(basename "$p")"; done
fi
# SDL: gamepads in the Linux client.
fetch_tarball SDL3-3.4.22 https://github.com/libsdl-org/SDL/releases/download/release-3.4.22/SDL3-3.4.22.tar.gz 60311d7eb782ba4db8dcf29c01c25e04071973a464a31dd96016dcdbe3ec9427
# Subtitle rendering for the Android client's libmpv (the other builds use
# the system's or MSYS2's).
fetch_tarball freetype-2.13.3 https://download.savannah.gnu.org/releases/freetype/freetype-2.13.3.tar.xz 0550350666d427c74daeb85d5ac7bb353acba5f76956395995311a9c6f063289
fetch_tarball fribidi-1.0.16 https://github.com/fribidi/fribidi/releases/download/v1.0.16/fribidi-1.0.16.tar.xz 1b1cde5b235d40479e91be2f0e88a309e3214c8ab470ec8a2744d82a5a9ea05c
fetch_tarball harfbuzz-11.2.1 https://github.com/harfbuzz/harfbuzz/releases/download/11.2.1/harfbuzz-11.2.1.tar.xz 093714c8548a285094685f0bdc999e202d666b59eeb3df2ff921ab68b8336a49
fetch_tarball libass-0.17.4 https://github.com/libass/libass/releases/download/0.17.4/libass-0.17.4.tar.xz 78f1179b838d025e9c26e8fef33f8092f65611444ffa1bfc0cfac6a33511a05a
echo "sources ready in $DEST"
