#!/bin/bash
# Test the server and build it for Windows and Linux in Docker (rust:1).
#   server/build_in_docker.sh            tests, then dist/beamdisc.exe.new and dist/beamdisc-linux-x64
# Run from Git Bash. Docker volumes cache the toolchain registry and targets.
set -euo pipefail
cd "$(dirname "$0")"
MSYS_NO_PATHCONV=1 docker run --rm \
  -v "$(pwd -W 2>/dev/null || pwd):/src" \
  -v beamdisc-cargo:/usr/local/cargo/registry \
  -v beamdisc-target:/target \
  -v beamdisc-target-win:/target-win \
  rust:1 bash -c '
    set -e
    cd /src
    cargo test --release --target-dir /target 2>&1 | grep -E "^(test result|test .*FAILED|error|warning: unused)|panicked" || true
    cargo test --release --target-dir /target --quiet >/dev/null 2>&1 || { echo "TESTS FAILED"; exit 1; }
    if ! command -v x86_64-w64-mingw32-gcc >/dev/null; then
      apt-get update -qq >/dev/null && apt-get install -y -qq gcc-mingw-w64-x86-64 >/dev/null
    fi
    rustup target add x86_64-pc-windows-gnu >/dev/null 2>&1
    cargo build --release --target x86_64-pc-windows-gnu --target-dir /target-win >/tmp/build.log 2>&1 && ok=1 || ok=0
    grep -E "^(warning|error)" -A5 /tmp/build.log || true
    [ $ok = 1 ] || { echo "BUILD FAILED"; exit 1; }
    mkdir -p dist
    cp /target-win/x86_64-pc-windows-gnu/release/beamdisc.exe dist/beamdisc.exe.new
    cp /target-win/x86_64-pc-windows-gnu/release/discinfo.exe dist/discinfo.exe
    echo "built dist/beamdisc.exe.new"
    # Linux: a static (musl) build, so it runs on any x86-64 distribution.
    if ! command -v musl-gcc >/dev/null; then
      apt-get update -qq >/dev/null && apt-get install -y -qq musl-tools >/dev/null
    fi
    rustup target add x86_64-unknown-linux-musl >/dev/null 2>&1
    cargo build --release --target x86_64-unknown-linux-musl --target-dir /target >/tmp/build.log 2>&1 && ok=1 || ok=0
    grep -E "^(warning|error)" -A5 /tmp/build.log || true
    [ $ok = 1 ] || { echo "BUILD FAILED"; exit 1; }
    cp /target/x86_64-unknown-linux-musl/release/beamdisc dist/beamdisc-linux-x64
    cp /target/x86_64-unknown-linux-musl/release/discinfo dist/discinfo-linux-x64
    echo "built dist/beamdisc-linux-x64"
  '
