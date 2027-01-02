#!/bin/bash
# The decoder for 3D Blu-rays (edge264-mvc), as a static library for libmpv.
#   build_edge264mvc.sh SRC WORK PREFIX   (MSYS2 UCRT64)
set -euo pipefail
SRC=$1 WORK=$2/edge264mvc PREFIX=$3
rm -rf "$WORK" && cp -r "$SRC" "$WORK"
# _WHICH: its check for the compiler doesn't work in MSYS2's shell. No GIT_DIR:
# the version must not come from the repository around it.
GIT_DIR=/dev/null make -C "$WORK" -j"$(nproc)" OS=windows CC=gcc _WHICH=which STATIC=yes BUILDTEST=no \
  CFLAGS="-march=x86-64 ${CFLAGS:-}" VARIANTS=x86-64-v2,x86-64-v3 PREFIX="$PREFIX" install >"$2/edge264mvc.build.log" 2>&1 \
  || { tail -30 "$2/edge264mvc.build.log"; exit 1; }
ls -la "$PREFIX/lib/libedge264mvc.a"
