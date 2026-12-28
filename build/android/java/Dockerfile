# Adds what OpenJDK's build needs to the Android build image. The headers are
# copied out alone: the rest of /usr/include is for this computer's Linux.
FROM beamdisc-android-build
RUN apt-get update && apt-get install -y --no-install-recommends autoconf m4 patch clang \
      libcups2-dev libfontconfig-dev libasound2-dev \
      libx11-dev libxext-dev libxrender-dev libxrandr-dev libxtst-dev libxt-dev \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /opt/headers && cp -r /usr/include/cups /usr/include/fontconfig /usr/include/alsa /usr/include/X11 /opt/headers/ \
    && nm -D --defined-only /usr/lib/x86_64-linux-gnu/libasound.so.2 | awk '$2 == "T" { sub(/@.*/, "", $3); print $3 }' | sort -u >/opt/headers/alsa.syms
