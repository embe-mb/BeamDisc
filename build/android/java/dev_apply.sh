#!/bin/bash
# While working on a patch: add just that one and go on with the last build,
# where build_in_docker.sh would start again. dev_apply.sh patches/<file>
set -euo pipefail
cd "$(dirname "$0")"; here=$(pwd -W 2>/dev/null || pwd)
MSYS_NO_PATHCONV=1 docker run --rm -v beamdisc-android-java:/work -v "$here:/scripts:ro" beamdisc-android-java bash -c 'cd "/work/$1/src"
  patch -p1 --no-backup-if-mismatch < "/scripts/$2"
  { sed -n "/ FL=/,/setup.log/p" /scripts/build.sh; cat /scripts/patches/*; } | sha256sum > ../build/.configured
  echo "$(sed -n "s/^VER=//p" /scripts/build_in_docker.sh) $(cat /scripts/patches/* | sha256sum)" > .beamdisc' - "${ABI:-arm64-v8a}" "$1"
