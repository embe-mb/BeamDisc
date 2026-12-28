#!/bin/bash
# Build the test app: tests/android_java/out/beamdisc-java-test-<abi>.apk
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); B=$(cd "$HERE/../../build" && pwd)
w() { (cd "$1" && (pwd -W 2>/dev/null || pwd)); }
mkdir -p "$HERE/out"
MSYS_NO_PATHCONV=1 docker run --rm --network none -e ABI="${ABI:-arm64-v8a}" -v "$(w "$HERE"):/t" -v "$(w "$B"):/b:ro" -v beamdisc-android-java:/work:ro \
  beamdisc-android-java bash /t/build.sh
