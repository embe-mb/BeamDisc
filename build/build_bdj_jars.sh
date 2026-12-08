#!/bin/bash
# Build libbluray's BD-J jars (Java, platform independent) into build/jars,
# from the libbluray source in build/vendor, with JDK 8 in Docker.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$HERE/jars"
w() { (cd "$1" && (pwd -W 2>/dev/null || pwd)); }
MSYS_NO_PATHCONV=1 docker run --rm \
  -v "$(w "$HERE/vendor/libsrc/libbluray"):/src:ro" -v "$(w "$HERE/jars"):/dist" \
  -v "$(w "$HERE"):/b:ro" eclipse-temurin:8-jdk sh /b/bdj_jar_in_docker.sh
