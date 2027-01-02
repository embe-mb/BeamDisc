#!/bin/bash
# Put the patched libmpv, every DLL it needs and the BD-J jars next to the
# client exe (replacing media_kit's stock libmpv-2.dll).
# Run in MSYS2 UCRT64:  bundle_libmpv.sh <folder with beamdisc.exe>
set -euo pipefail
DEST=$1
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
PREFIX=$ROOT/build/win/prefix
[ -f "$DEST/beamdisc.exe" ] || { echo "no beamdisc.exe in $DEST"; exit 1; }
export PATH="$PREFIX/bin:$PATH"
n=0
# ldd resolves the whole dependency tree; keep ours and MSYS2's, never Windows' own.
for dll in $(ldd "$PREFIX/bin/libmpv-2.dll" | awk '{print $3}' | grep -iE "^($PREFIX|/ucrt64)/" | sort -u) "$PREFIX/bin/libmpv-2.dll"; do
  cp -f "$dll" "$DEST/"; n=$((n+1))
done
# The script engine for HD DVD menus, from build_hdi.sh.
cp -f "$PREFIX/bin/beamdisc_hdi.dll" "$DEST/"
cp -f "$ROOT"/build/jars/libbluray-*j2se-*.jar "$DEST/"   # from build/build_bdj_jars.sh
# The cut-down Java for Blu-ray Java menus, from build/build_jre.sh.
[ -d "$ROOT/build/jre/windows" ] || { echo "no build/jre/windows: run build/build_jre.sh"; exit 1; }
rm -rf "$DEST/jre"; cp -r "$ROOT/build/jre/windows" "$DEST/jre"
# BeamDisc plays unencrypted backups and doesn't ship libdvdcss. Remove any
# copy an older bundle left here, so libdvdread can't load it from this folder.
rm -f "$DEST"/libdvdcss*.dll
echo "bundled $n DLLs and $(ls "$ROOT"/build/jars/*.jar | wc -l) BD-J jars into $DEST"
