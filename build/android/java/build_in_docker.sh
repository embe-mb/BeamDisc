#!/bin/bash
# Build Java 21 for Android: build/android/out/java/<abi>. ABIS as in
# build/android/build_in_docker.sh. Needs build/build_jre.sh's downloads and
# the beamdisc-android-build image.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../../.." && pwd)
w() { (cd "$1" && (pwd -W 2>/dev/null || pwd)); }
VER=21.0.13.1
SHA=222ab0f4f790dc93fc244eca0bafaa60976154141cc77ccbd83e5012c6ce8b8d
D=$ROOT/build/vendor/jdk; mkdir -p "$D" "$HERE/../out/java"
F=$D/jdk21u-$VER.tar.gz
echo "$SHA *$F" | sha256sum -c --status 2>/dev/null || curl -fsSL -o "$F" "https://github.com/openjdk/jdk21u/archive/refs/tags/jdk-$VER-ga.tar.gz"
echo "$SHA *$F" | sha256sum -c -
docker build -q -t beamdisc-android-java "$(w "$HERE")"
MSYS_NO_PATHCONV=1 docker run --rm --name beamdisc-android-java --network none -e ABIS -e JOBS -e VER=$VER \
  -v "$(w "$D"):/jdk:ro" -v "$(w "$HERE"):/scripts:ro" -v "$(w "$HERE/../out/java"):/out" -v beamdisc-android-java:/work \
  beamdisc-android-java bash /scripts/build.sh
