#!/bin/bash
# Build the Android client in Docker: build/android/out/beamdisc-android-<abi>.apk.
# Needs build/vendor (build/fetch_sources.sh), build/jars and, for arm64-v8a,
# Java (build/android/java/build_in_docker.sh). ABIS=... picks the processor
# types (default arm64-v8a and armeabi-v7a).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd)
w() { (cd "$1" && (pwd -W 2>/dev/null || pwd)); }
# The APKs' signing key (keystore/debug.keystore), made by the first build.
# Android only installs an update signed with the same key as the app it
# replaces: keep this folder, back it up, and never publish it.
mkdir -p "$HERE/out" "$HERE/keystore"
docker build -t beamdisc-android-build "$(w "$HERE")"
MSYS_NO_PATHCONV=1 docker run --rm -e ABIS -e DEV \
  -v "$(w "$ROOT/build/vendor"):/src:ro" -v "$(w "$ROOT/client"):/client:ro" \
  -v "$(w "$HERE/out"):/out" -v "$(w "$ROOT/build/jars"):/jars:ro" -v "$(w "$HERE"):/scripts:ro" -v "$(w "$HERE/keystore"):/keystore" -v beamdisc-android-work:/work \
  beamdisc-android-build bash /scripts/build.sh
