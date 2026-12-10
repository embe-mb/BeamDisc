# Build environment for the BeamDisc Android client: the Android SDK and NDK
# (the versions Flutter 3.50 expects), Java 17 for Gradle, the tools to
# cross-compile the patched libmpv and its libraries, and Flutter.
FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential cmake ninja-build meson nasm pkg-config git curl ca-certificates xz-utils unzip zip \
      python3 python3-jinja2 file openjdk-17-jdk-headless \
    && rm -rf /var/lib/apt/lists/*
ENV JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64

# Android SDK: command-line tools, then the platform, build tools and NDK.
# Installing them accepts the Android SDK licence on the builder's behalf.
ARG CLT=commandlinetools-linux-13114758_latest.zip
ARG CLT_SHA256=7ec965280a073311c339e571cd5de778b9975026cfcbe79f2b1cdcb1e15317ee
ENV ANDROID_HOME=/opt/android-sdk
ENV ANDROID_SDK_ROOT=/opt/android-sdk
ARG NDK_VERSION=28.2.13676358
ENV ANDROID_NDK=/opt/android-sdk/ndk/28.2.13676358
RUN mkdir -p $ANDROID_HOME/cmdline-tools \
    && curl -fsSL -o /tmp/clt.zip https://dl.google.com/android/repository/$CLT \
    && echo "$CLT_SHA256  /tmp/clt.zip" | sha256sum -c - \
    && unzip -q /tmp/clt.zip -d $ANDROID_HOME/cmdline-tools && mv $ANDROID_HOME/cmdline-tools/cmdline-tools $ANDROID_HOME/cmdline-tools/latest \
    && rm /tmp/clt.zip \
    && yes | $ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager --licenses >/dev/null \
    && $ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager --install \
         "platform-tools" "platforms;android-36" "build-tools;36.0.0" "ndk;$NDK_VERSION" >/dev/null

ARG FLUTTER=stable/linux/flutter_linux_3.50.2-stable.tar.xz
ARG FLUTTER_SHA256=7a625ddf6a3370342e36e9a8b81092150f02455457ba81a17286e1ad0fd71462
RUN curl -fsSL -o /tmp/flutter.tar.xz https://storage.googleapis.com/flutter_infra_release/releases/$FLUTTER \
    && echo "$FLUTTER_SHA256  /tmp/flutter.tar.xz" | sha256sum -c - \
    && tar -xJf /tmp/flutter.tar.xz -C /opt && rm /tmp/flutter.tar.xz \
    && git config --global --add safe.directory '*' \
    && useradd -m builder && chown -R builder /opt/flutter $ANDROID_HOME
ENV PATH=/opt/flutter/bin:$PATH
USER builder
RUN flutter config --no-analytics --android-sdk $ANDROID_HOME >/dev/null && flutter precache --android >/dev/null \
    && yes | flutter doctor --android-licenses >/dev/null 2>&1 || true
USER root
