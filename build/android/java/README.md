# Java 21 for Android

`build_in_docker.sh` builds OpenJDK 21 for Android, cut down like the Java in
the Windows and Linux apps, to run Blu-ray Java menus.

- `patches/`: Termux's Android patches for OpenJDK 21, from
  https://github.com/termux/termux-packages (commit ca9be023f39d,
  `packages/openjdk-21`). GPL-2.0, like OpenJDK itself.
- `patches/0100-*` to `0104-*`: ours. The last two are for 32-bit ARM.
- `spawn/`: `posix_spawn` for Android before 9, from the same place
  (`packages/libandroid-spawn`). BSD, see `spawn/LICENSE`.
