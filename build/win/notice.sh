#!/bin/bash
# Print a Markdown table of the DLLs bundled with the Windows client, the
# MSYS2 package each came from and its license (for NOTICE.md).
# Run in MSYS2 UCRT64:  notice.sh <folder with beamdisc.exe>
set -euo pipefail
DEST=$1
# Built by BeamDisc from source (build_libmpv.sh), not taken from MSYS2.
declare -A OURS=(
  [libmpv-2.dll]="mpv 0.42.0 + BeamDisc patches|GPL-2.0-or-later"
  [avcodec-63.dll]="FFmpeg 9.1 libavcodec + BeamDisc patch (MSYS2 configuration)|GPL-3.0-or-later"
  [libbluray-4.dll]="libbluray 1.5.2|LGPL-2.1-or-later"
  [libdvdnav-4.dll]="libdvdnav (pinned commit) + BeamDisc patch|GPL-2.0-or-later"
  [libdvdread-8.dll]="libdvdread 7.1.1|GPL-2.0-or-later"
)
declare -A OTHER=(
  [flutter_windows.dll]="Flutter engine|BSD-3-Clause"
  [media_kit_libs_windows_video_plugin.dll]="media_kit|MIT"
  [media_kit_video_plugin.dll]="media_kit|MIT"
  [libEGL.dll]="ANGLE (media_kit)|BSD-3-Clause"
  [libGLESv2.dll]="ANGLE (media_kit)|BSD-3-Clause"
  [d3dcompiler_47.dll]="Microsoft Direct3D shader compiler, redistributable (media_kit)|Microsoft redistributable"
  [vk_swiftshader.dll]="SwiftShader (media_kit)|Apache-2.0"
  [msvcp140.dll]="Microsoft Visual C++ runtime|Microsoft redistributable"
  [vcruntime140.dll]="Microsoft Visual C++ runtime|Microsoft redistributable"
  [vcruntime140_1.dll]="Microsoft Visual C++ runtime|Microsoft redistributable"
)
echo "| File | From | Version | License |"
echo "|---|---|---|---|"
for f in "$DEST"/*.dll; do
  d=$(basename "$f")
  if [ -n "${OURS[$d]:-}" ]; then IFS='|' read -r what lic <<<"${OURS[$d]}"; echo "| $d | $what | built from source | $lic |"; continue; fi
  if [ -n "${OTHER[$d]:-}" ]; then IFS='|' read -r what lic <<<"${OTHER[$d]}"; echo "| $d | $what | | $lic |"; continue; fi
  p=$(pacman -Qqo "/ucrt64/bin/$d" 2>/dev/null || true)
  if [ -z "$p" ]; then echo "| $d | unknown | | check |"; continue; fi
  info=$(pacman -Qi "$p")
  lic=$(sed -n 's/^Licenses *: //p' <<<"$info" | sed 's/spdx://g; s/  */ /g')
  ver=$(sed -n 's/^Version *: //p' <<<"$info")
  case "$p" in  # packages that only say "custom"
    *-bzip2) lic="bzip2-1.0.6";; *-fontconfig) lic="HPND (fontconfig license)";; *-gsm) lic="TU Berlin GSM license (permissive)";;
    *-libpng) lic="libpng-2.0";; *-libvorbis) lic="BSD-3-Clause";; *-libx264) lic="GPL-2.0-or-later";;
    *-libjpeg-turbo) lic="IJG AND BSD-3-Clause AND Zlib";; *-libb2) lic="CC0-1.0";;
  esac
  echo "| $d | MSYS2 ${p#mingw-w64-ucrt-x86_64-} | $ver | $lic |"
done
