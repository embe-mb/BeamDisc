#!/bin/bash
# The script engine for HD DVD menus (client/native/hdi), as one DLL.
# Run in MSYS2 UCRT64:  build_hdi.sh <output folder>
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
gcc -std=gnu11 -O2 -DNDEBUG -D_GNU_SOURCE -w -shared -static -s -fvisibility=hidden \
  -I "$ROOT/build/vendor/libsrc/quickjs-0.19.0" -o "$1/beamdisc_hdi.dll" "$ROOT/client/native/hdi/engine.c" -lm -lpthread
