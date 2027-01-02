#!/bin/bash
# Build libavcodec (FFmpeg 9.1, MSYS2's configuration) with the dvdsub patch
# (patches/ffmpeg-0001-*) and libavformat with the SVCD subtitles'
# (patches/ffmpeg-0006-*), for the client. Only these two DLLs change;
# the other FFmpeg DLLs stay MSYS2's, which this matches exactly.
#   tools/msys64/usr/bin/bash -lc build/win/build_ffmpeg.sh   (MSYSTEM=UCRT64)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC=$ROOT/build/vendor/libsrc/ffmpeg-9.1
WORK=$ROOT/build/win/work/ffmpeg
PREFIX=$ROOT/build/win/prefix
mkdir -p "$WORK" "$PREFIX/bin"
cd "$WORK"
export GIT_DIR=/dev/null
# (The prefix ends up in the DLLs, so not a folder of this computer.)
# (A codec added by a patch needs a new configuration.)
if [ ! -f config.h ] || ! grep -q SVCDSUB_DECODER config_components.h; then
  "$SRC/configure" --prefix=/beamdisc  --target-os=mingw32 --arch=x86_64 --cc=gcc --cxx=g++ --disable-debug --disable-stripping --disable-doc --enable-d3d11va --enable-d3d12va --enable-dxva2 --enable-frei0r --enable-gmp --enable-gnutls --enable-gpl --enable-iconv --enable-libaom --enable-libass --enable-libbluray --enable-libcaca --enable-libdav1d --enable-libfontconfig --enable-libfreetype --enable-libfribidi --enable-libgme --enable-libgsm --enable-libharfbuzz --enable-libjxl --enable-liblc3 --enable-libmodplug --enable-libmp3lame --enable-libopencore_amrnb --enable-libopencore_amrwb --enable-libopenjpeg --enable-libopus --enable-libplacebo --enable-librav1e --enable-librsvg --enable-librtmp --enable-libsoxr --enable-libspeex --enable-libsrt --enable-libssh --enable-libsvtav1 --enable-libtheora --enable-libvidstab --enable-libvorbis --enable-libvpl --enable-libvpx --enable-libwebp --enable-libx264 --enable-libx265 --enable-libxml2 --enable-libxvid --enable-libzimg --enable-libzvbi --enable-openal --enable-pic --enable-runtime-cpudetect --enable-swresample --enable-version3 --enable-vulkan --enable-zlib --enable-whisper --enable-amf --enable-nvenc  --enable-shared  --disable-programs >configure.out 2>&1 || { tail -20 configure.out; exit 1; }
fi
make -j"$(nproc)" libavcodec/avcodec-63.dll libavformat/avformat-63.dll >make.out 2>&1 || { grep -E "error" -A3 make.out | head -40; exit 1; }
cp -f libavcodec/avcodec-63.dll libavformat/avformat-63.dll "$PREFIX/bin/"
echo "built $PREFIX/bin/avcodec-63.dll"
