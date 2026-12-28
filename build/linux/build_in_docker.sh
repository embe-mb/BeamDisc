#!/bin/bash
# Build the Linux client in Docker: build/linux/out/beamdisc-linux-x64.tar.gz.
# Needs build/vendor (build/fetch_sources.sh) and build/jars (build/build_bdj_jars.sh).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd)
w() { (cd "$1" && (pwd -W 2>/dev/null || pwd)); }
mkdir -p "$HERE/out"
docker build -t beamdisc-linux-build "$(w "$HERE")"
MSYS_NO_PATHCONV=1 docker run --rm \
  -v "$(w "$ROOT/build/vendor"):/src:ro" -v "$(w "$ROOT/client"):/client:ro" \
  -v "$(w "$ROOT/build/jars"):/jars:ro" -v "$(w "$ROOT/build/jre/linux"):/jre:ro" -v "$(w "$HERE/out"):/out" \
  -v "$(w "$HERE"):/scripts:ro" -v beamdisc-linux-work:/work \
  beamdisc-linux-build bash /scripts/build.sh
