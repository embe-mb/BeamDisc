# BeamDisc

Stream your DVD and Blu-ray backups from a home server and play them like the
real disc: menus, warnings, trailers and all, or straight into the film.

BeamDisc plays disc images (`.iso`) and disc folders (`VIDEO_TS`, `BDMV`) of
discs you own. It is disc-only: it doesn't play loose video files. It does not
decrypt copy protection; rip your discs without it.

## What it does

- **Authentic Play:** starts the disc as a player would, with working DVD
  menus, Blu-ray HDMV menus and BD-J (Java) menus, driven by remote, keyboard,
  mouse, touch or gamepad.
- **Fast Play:** goes straight to the main film.
- **Disc-aware player:** chapter timeline, the disc's own audio and subtitle
  tracks named by language, controls hidden on menus and pre-menu clips, a
  skip button where the disc allows skipping, resume and watched marks.
- **Three layouts:** Desktop, TV (remote and gamepad) and Mobile.
- **Server:** a single binary with no dependencies. Fast library scans, user
  accounts with salted password hashes, film information from TMDB, and a
  per-disc structure cache (no video is ever copied).

## How it works

The server serves each disc as a read-only disc image over HTTP range
requests; disc folders are turned into a virtual UDF image on the fly. The
client uses libmpv with patches that let mpv's DVD and Blu-ray navigation
read an image over HTTP (see `patches/README.md` for each patch and its
security notes).

## Repository layout

| Folder | What |
|---|---|
| `server/` | Rust server (no third-party crates) |
| `client/` | Flutter client (Windows, Linux; Android in progress) |
| `patches/` | Patches to mpv, FFmpeg, libdvdnav and libdvdcss, with notes |
| `build/` | Scripts to fetch sources and build libmpv and the clients |
| `tests/mpv/` | Docker-based security and playback tests for the patched mpv |

## Running the server

```
beamdisc --bind 0.0.0.0
```

It listens on port 18080. On first start it prints a one-time setup code;
open the client, enter the server's address and the code, and create the
admin account. Add libraries (folders of discs) in Settings › Libraries.
Use `--bind 127.0.0.1` to accept connections from this computer only, and
`--data <folder>` to choose where it keeps its data. The server speaks plain
HTTP: on anything other than a home network, put it behind an HTTPS reverse
proxy.

## Building

**Server** (Windows and static Linux binaries, in Docker):
```
server/build_in_docker.sh
```

**Client sources and jars** (once):
```
build/fetch_sources.sh      # exact third-party sources + BeamDisc patches -> build/vendor
build/build_bdj_jars.sh     # libbluray's BD-J jars -> build/jars (Docker)
```

**Windows client** (needs Flutter, Visual Studio 2022 Build Tools with C++,
and MSYS2 UCRT64 with mpv's build dependencies):
```
bash -lc build/win/build_libmpv.sh       # in MSYS2 UCRT64
pwsh build/win/build_client.ps1
```

**Linux client** (Docker; runs on Ubuntu 24.04 or newer):
```
build/linux/build_in_docker.sh
```

A TMDB API key can be built in by putting it in `build/tmdb_key.txt` (never
committed); otherwise each user enters their own in Settings.

## License

GPL-3.0-or-later. See `LICENSE`, and `NOTICE.md` for the third-party
libraries the client bundles and their licenses.

This product uses the TMDB API but is not endorsed or certified by TMDB.
