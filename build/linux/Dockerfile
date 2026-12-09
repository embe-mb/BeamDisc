# Build environment for the BeamDisc Linux client: the patched libmpv and
# its disc libraries, and Flutter. Ubuntu 24.04, so the result runs on it
# and on newer distributions (glibc 2.39 or later).
FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential clang cmake ninja-build meson nasm pkg-config git curl ca-certificates xz-utils unzip zip \
      patchelf file python3 \
      libgtk-3-dev liblzma-dev libstdc++-12-dev \
      libass-dev libplacebo-dev libxml2-dev libfreetype-dev libfontconfig-dev libfribidi-dev libharfbuzz-dev \
      libgnutls28-dev zlib1g-dev libva-dev libvdpau-dev libdrm-dev libgbm-dev libegl-dev libgl-dev \
      libx11-dev libxext-dev libxpresent-dev libxrandr-dev libxss-dev libxinerama-dev libxkbcommon-dev \
      libwayland-dev wayland-protocols libasound2-dev libpulse-dev libpipewire-0.3-dev \
      libjpeg-dev liblcms2-dev libdisplay-info-dev openjdk-8-jdk-headless \
      xvfb xauth x11-utils imagemagick xdotool libgl1-mesa-dri mesa-utils \
    && rm -rf /var/lib/apt/lists/*
ENV JAVA_HOME=/usr/lib/jvm/java-8-openjdk-amd64
ARG FLUTTER=stable/linux/flutter_linux_3.50.2-stable.tar.xz
ARG FLUTTER_SHA256=7a625ddf6a3370342e36e9a8b81092150f02455457ba81a17286e1ad0fd71462
RUN curl -fsSL -o /tmp/flutter.tar.xz https://storage.googleapis.com/flutter_infra_release/releases/$FLUTTER \
    && echo "$FLUTTER_SHA256  /tmp/flutter.tar.xz" | sha256sum -c - \
    && tar -xJf /tmp/flutter.tar.xz -C /opt && rm /tmp/flutter.tar.xz \
    && git config --global --add safe.directory '*' \
    && useradd -m builder && chown -R builder /opt/flutter
ENV PATH=/opt/flutter/bin:$PATH
USER builder
RUN flutter config --no-analytics --enable-linux-desktop >/dev/null && flutter precache --linux >/dev/null
USER root
# SDL's gamepad support (hotplug through libudev, loaded at run time)
RUN apt-get update && apt-get install -y --no-install-recommends libudev-dev     && rm -rf /var/lib/apt/lists/*
