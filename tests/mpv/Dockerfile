FROM archlinux:latest
RUN pacman -Syu --noconfirm --needed base-devel git meson ninja nasm pkgconf \
      ffmpeg libplacebo libass libbluray libdvdread libdvdnav libdvdcss curl \
      python && pacman -Scc --noconfirm
