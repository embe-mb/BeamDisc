#!/bin/bash
# Build the Android client in Docker: build/android/out/beamdisc-android-<abi>.apk.
# Needs build/vendor (build/fetch_sources.sh). ABIS=... picks the processor
# types (default arm64-v8a and armeabi-v7a).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd)
w() { (cd "$1" && (pwd -W 2>/dev/null || pwd)); }
mkdir -p "$HERE/out"
docker build -t beamdisc-android-build "$(w "$HERE")"
MSYS_NO_PATHCONV=1 docker run --rm -e ABIS \
  -v "$(w "$ROOT/build/vendor"):/src:ro" -v "$(w "$ROOT/client"):/client:ro" \
  -v "$(w "$HERE/out"):/out" -v "$(w "$HERE"):/scripts:ro" -v beamdisc-android-work:/work \
  beamdisc-android-build bash /scripts/build.sh
