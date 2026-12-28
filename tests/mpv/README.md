# Tests for the patched mpv

Docker-based checks that the patched mpv plays disc images over HTTP and
stays safe against hostile servers and damaged discs. They were used while
writing the patches in `../../patches` and are kept for regression testing.

Build the image (`Dockerfile`; `Dockerfile.bdj` adds Java for BD-J) and run
the scripts inside it with:

- `/tests` this folder
- `/src` the sources from `build/fetch_sources.sh` (mpv-src, libsrc/libdvdnav)
- `/out` build output (`build.sh` builds mpv, an ASan/UBSan mpv and libdvdnav)
- `/isos` your own unencrypted disc images; set `DVD_ISO` and `BD_ISO` to
  file names in it

| Script | Checks |
|---|---|
| `test_good.sh` | DVD image over HTTP: autodetect, menus, `dvd://` |
| `test_hostile.sh` | No range support, short reads, size lies, redirects, garbage, fuzzed data |
| `test_origin.sh` | Playlists can't point disc mode at a remote image |
| `test_bd.sh`, `test_bd_menu.sh`, `test_bd_hostile.sh` | Blu-ray title, BD-J menu, hostile server |
| `test_vdisc_*.sh` | Disc folders served as virtual images: contents, playback, symlink safety |
| `test_raw.sh` | Malformed HTTP requests to the server |
| `reset_repro.*` | The libdvdnav restart bug the libdvdnav patch fixes |
| `dvdsub_fuzz/` | ASan/UBSan fuzzing of the patched dvdsub decoder; `seeds.bin` holds subtitle packets you extract from your own disc (4-byte length, then the packet) |
| `bluray_fuzz/files.sh` | ASan/UBSan: randomly damaged playlist, clip, BDJO and movie object files |
| `bluray_fuzz/discs.sh` | ASan/UBSan: whole discs with randomly damaged menu data and Java programs, played with the bundled Java. Set `KINDS` (`none nav index bdjo jarraw jarres class assets`), `SEEDS`, `T`, `P` |
| `bench_*.sh` | Library scan speed on a synthetic 20,000-disc library |

`bluray_fuzz/` runs in the `beamdisc-linux-build` image with `/fuzz` (that folder),
`/bl` (the patched libbluray), `/work` (the volume `beamdisc-linux-work`),
`/jre` (`build/jre/linux`), `/jars` (`build/jars`), `/out`, and the `BDMV`
folders of your own discs under `/discs` (`a` and `b` for `discs.sh`).
