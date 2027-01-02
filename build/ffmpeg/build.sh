#!/bin/bash
# The server's own FFmpeg: converts a Blu-ray's or HD DVD's film to a smaller picture on
# the graphics card. A separate program, LGPL, with only what that needs and
# no network code: the server hands it the disc's data and it writes pieces.
# Windows: in the MSYS2 UCRT64 shell. Linux: build/ffmpeg/build_in_docker.sh.
#   build.sh <ffmpeg source> <work folder> <output folder>
set -e
SRC=$(cd "$1" && pwd); mkdir -p "$2" "$3"; WORK=$(cd "$2" && pwd); OUT=$(cd "$3" && pwd)
cd "$WORK"
on() { local k=$1; shift; for x in "$@"; do echo "--enable-$k=$x"; done; }
case "$(uname -s)" in
  MINGW*|MSYS*) EXE=.exe; SYS=(--target-os=mingw32 --arch=x86_64 --extra-ldflags=-static --disable-w32threads --enable-pthreads) ;;
  *) EXE=; SYS=(--extra-ldflags=-static-libgcc) ;;
esac
# (The prefix ends up in the program, so not a folder of this computer.)
GIT_DIR=/dev/null "$SRC/configure" --prefix=/beamdisc "${SYS[@]}" \
  --disable-everything --disable-autodetect --disable-network --disable-doc --disable-debug \
  --disable-ffplay --disable-ffprobe --disable-avdevice --enable-small \
  --enable-ffnvcodec --enable-cuda --enable-cuvid --enable-nvdec --enable-nvenc --enable-cuda-llvm \
  $(on protocol file pipe) \
  $(on demuxer mpegts mpegps h264 mpegvideo) \
  $(on muxer mpegts segment null) \
  $(on decoder h264 hevc vc1 mpeg2video ac3 eac3 truehd mlp dca pcm_bluray pcm_dvd dvdsub) \
  $(on hwaccel h264_nvdec hevc_nvdec vc1_nvdec mpeg2_nvdec) \
  $(on encoder h264_nvenc hevc_nvenc ac3 dvbsub) \
  $(on parser h264 hevc vc1 mpegvideo ac3 mlp dca dvdsub) \
  $(on bsf extract_extradata h264_mp4toannexb hevc_mp4toannexb) \
  $(on filter scale_cuda bwdif_cuda hwupload_cuda aresample aformat format anull null setpts trim atrim)
make -j"${JOBS:-6}"
strip "ffmpeg$EXE"; cp "ffmpeg$EXE" "$OUT/beamdisc-ffmpeg$EXE"
"$OUT/beamdisc-ffmpeg$EXE" -hide_banner -L | head -3; ls -la "$OUT/beamdisc-ffmpeg$EXE"
