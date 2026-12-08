#!/bin/sh
# Build libbluray's BD-J jars (platform independent) from the same source as
# the Windows DLL, with JDK 8 so they run on a Java 8 or newer runtime.
# Run in docker: eclipse-temurin:8-jdk, /src = libbluray source, /dist = output.
set -e
apt-get update -qq >/dev/null
apt-get install -y -qq ant meson ninja-build pkg-config gcc libxml2-dev libfreetype-dev libfontconfig-dev >/dev/null 2>&1
meson setup /tmp/b /src -Dbdj_jar=enabled -Denable_tools=false -Denable_examples=false -Denable_docs=false >/tmp/setup.log 2>&1 || { tail -30 /tmp/setup.log; exit 1; }
ninja -C /tmp/b src/libbluray/bdj/libbluray-j2se-1.5.2.jar >/tmp/jar.log 2>&1 || { tail -30 /tmp/jar.log; exit 1; }
cp /tmp/b/src/libbluray/bdj/*.jar /dist/ && ls -la /dist/*.jar
