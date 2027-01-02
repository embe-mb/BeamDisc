#!/bin/bash
# Package a release from builds made at the tag: the downloads, the source
# archives the GPL asks for, and SHA256SUMS. Output: build/release/<version>/.
#   build/package_release.sh <version> [msys2 root]
# A trial run before the tag exists: REF=<commit or tree> build/package_release.sh <version>
# Needs: server/dist (server/build_in_docker.sh), build/ffmpeg/out (build/ffmpeg:
# build.sh for Windows, build_in_docker.sh for Linux), the Windows client Release
# folder (build/win/build_client.ps1), build/linux/out (build/linux/build_in_docker.sh),
# both release APKs in build/android/out (build/android/build_in_docker.sh), build/vendor
# (build/fetch_sources.sh) and the MSYS2 used for the Windows build.
set -euo pipefail
V=${1:?version, e.g. 0.1.0}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
MSYS=${2:-$ROOT/tools/msys64}
OUT=$ROOT/build/release/$V
android_abis=(arm64-v8a armeabi-v7a)
cd "$ROOT"
REF=${REF:-refs/tags/v$V}
git rev-parse -q --verify "$REF" >/dev/null || { echo "$REF missing"; exit 1; }
for abi in "${android_abis[@]}"; do
  apk=build/android/out/beamdisc-android-$abi.apk
  [ -s "$apk" ] || { echo "$apk missing; run bash build/android/build_in_docker.sh" >&2; exit 1; }
done

STAGE=$(mktemp -d)
rm -rf "$OUT"; mkdir -p "$OUT"
DOCS="LICENSE NOTICE.md"

# Server
mkdir -p "$STAGE/srv-win/BeamDisc-Server" "$STAGE/srv-lin/BeamDisc-Server"
cp server/dist/beamdisc.exe.new "$STAGE/srv-win/BeamDisc-Server/beamdisc.exe"
cp server/dist/beamdisc-linux-x64 "$STAGE/srv-lin/BeamDisc-Server/beamdisc"; chmod +x "$STAGE/srv-lin/BeamDisc-Server/beamdisc"
cp build/ffmpeg/out/beamdisc-ffmpeg.exe "$STAGE/srv-win/BeamDisc-Server/"
cp build/ffmpeg/out/beamdisc-ffmpeg "$STAGE/srv-lin/BeamDisc-Server/"; chmod +x "$STAGE/srv-lin/BeamDisc-Server/beamdisc-ffmpeg"
for d in srv-win srv-lin; do cp $DOCS "$STAGE/$d/BeamDisc-Server/"; done
(cd "$STAGE/srv-win" && python -I -m zipfile -c "$OUT/BeamDisc-Server-$V-windows-x64.zip" BeamDisc-Server)
(cd "$STAGE/srv-lin" && python -I "$ROOT/build/tarball.py" "$OUT/BeamDisc-Server-$V-linux-x64.tar.gz" BeamDisc-Server)

# Client
mkdir -p "$STAGE/cli-win"
cp -r client/build/windows/x64/runner/Release "$STAGE/cli-win/BeamDisc"
cp $DOCS "$STAGE/cli-win/BeamDisc/"
(cd "$STAGE/cli-win" && python -I -m zipfile -c "$OUT/BeamDisc-Client-$V-windows-x64.zip" BeamDisc)
mkdir -p "$STAGE/cli-lin"
tar -C "$STAGE/cli-lin" -xzf build/linux/out/beamdisc-linux-x64.tar.gz
mv "$STAGE/cli-lin/beamdisc-linux-x64" "$STAGE/cli-lin/BeamDisc"
cp $DOCS "$STAGE/cli-lin/BeamDisc/"
(cd "$STAGE/cli-lin" && python -I "$ROOT/build/tarball.py" "$OUT/BeamDisc-Client-$V-linux-x64.tar.gz" BeamDisc)
# Android: each release APK is named for its ABI.
for abi in "${android_abis[@]}"; do
  cp "build/android/out/beamdisc-android-$abi.apk" "$OUT/BeamDisc-Client-$V-android-$abi.apk"
done

# Source: BeamDisc itself, at the tag
git archive --format=tar.gz --prefix="BeamDisc-$V/" -o "$OUT/BeamDisc-$V-source.tar.gz" "$REF"

# Source: third-party code built into the clients, as build/fetch_sources.sh
# leaves it (BeamDisc patches applied), plus the original tarballs.
T=$STAGE/tp/BeamDisc-$V-third-party-source
mkdir -p "$T/libsrc"
cp -r build/vendor/mpv-src "$T/"
for d in libdvdnav libbluray edge264-mvc quickjs-0.19.0 quickjs-amalgam-0.19.0.zip libplacebo libdvdread-7.1.1 ffmpeg-9.1 ffmpeg-9.1.tar.xz libdvdread-7.1.1.tar.xz SDL3-3.4.22 SDL3-3.4.22.tar.gz \
    freetype-2.13.3 freetype-2.13.3.tar.xz fribidi-1.0.16 fribidi-1.0.16.tar.xz harfbuzz-11.2.1 harfbuzz-11.2.1.tar.xz libass-0.17.4 libass-0.17.4.tar.xz; do cp -r "build/vendor/libsrc/$d" "$T/libsrc/"; done
find "$T" -name .git -prune -exec rm -rf {} + ; find "$T" \( -name '*.orig' -o -name '.wraplock' \) -delete
cp -r patches "$T/patches"
# The source of the bundled Java (build/build_jre.sh).
JV=$(sed -n 's/^VER=//p' build/build_jre.sh)
curl -fsSL -o "$T/openjdk-$JV-sources.tar.gz" \
  "https://github.com/adoptium/temurin21-binaries/releases/download/jdk-${JV/+/%2B}/OpenJDK21U-jdk-sources_${JV/+/_}.tar.gz"
# And of the Android one, which is built from OpenJDK itself (build/android/java).
AJ=$(sed -n 's/^VER=//p' build/android/java/build_in_docker.sh)
cp "build/vendor/jdk/jdk21u-$AJ.tar.gz" "$T/"
cat > "$T/README.md" <<TXT
Third-party source code built into BeamDisc $V (FFmpeg also for the server's
beamdisc-ffmpeg, see build/ffmpeg), as build/fetch_sources.sh
fetches it: mpv, libdvdnav, libbluray and FFmpeg with the patches in patches/
applied, and libudfread (in libbluray), edge264-mvc, QuickJS-NG, libdvdread, libplacebo, SDL, FreeType,
FriBidi, HarfBuzz and libass unchanged. The original tarballs are included
as downloaded. The media_kit, media_kit_video and media_kit_libs_android_video
packages are part of BeamDisc's own source (client/third_party). Build
scripts are in BeamDisc's own source archive (build/).
TXT
(cd "$STAGE/tp" && python -I "$ROOT/build/tarball.py" "$OUT/BeamDisc-$V-third-party-source.tar.xz" "BeamDisc-$V-third-party-source")

# Source: the copyleft MSYS2 packages whose DLLs the Windows client bundles
M=$STAGE/ms/BeamDisc-$V-windows-msys2-source
mkdir -p "$M"
MSYSTEM=UCRT64 "$MSYS/usr/bin/bash" -lc "cd '$(cygpath -u "$ROOT" 2>/dev/null || echo "$ROOT")'; for d in \$(ls client/build/windows/x64/runner/Release/*.dll | xargs -n1 basename); do
    case \$d in libmpv-2.dll|avcodec-63.dll|avformat-63.dll|libbluray-4.dll|libdvdnav-4.dll|libdvdread-8.dll) continue;; esac
    p=\$(pacman -Qqo /ucrt64/bin/\$d 2>/dev/null) || continue
    v=\$(pacman -Q \$p | cut -d' ' -f2); b=\$(sed -n '/%BASE%/{n;p}' /var/lib/pacman/local/\$p-\$v/desc)
    l=\$(pacman -Qi \$p | sed -n 's/^Licenses *: //p'); echo \"\$b|\$v|\$l\"; done | sort -u" > "$STAGE/msys.txt"
grep -iE "GPL|MPL|libx264" "$STAGE/msys.txt" | grep -viE "GCC-exception" | cut -d'|' -f1,2 | sort -u > "$STAGE/msys-copyleft.txt"
while IFS='|' read -r b v; do
  curl -fsSL -o "$M/$b-$v.src.tar.zst" "https://repo.msys2.org/mingw/sources/$b-$v.src.tar.zst"
done < "$STAGE/msys-copyleft.txt"
{ echo "Sources (MSYS2 source packages: upstream tarball, PKGBUILD and patches) of the"
  echo "copyleft-licensed libraries the BeamDisc $V Windows client bundles from MSYS2."
  echo "From https://repo.msys2.org/mingw/sources/. Every bundled package and its"
  echo "license is listed below; permissively licensed ones are at the same address."
  echo; echo "package|version|license"; cat "$STAGE/msys.txt"; } > "$M/README.txt"
(cd "$STAGE/ms" && python -I "$ROOT/build/tarball.py" "$OUT/BeamDisc-$V-windows-msys2-source.tar" "BeamDisc-$V-windows-msys2-source")

(cd "$OUT" && sha256sum BeamDisc-* > SHA256SUMS.txt)
rm -rf "$STAGE"
ls -la "$OUT"
