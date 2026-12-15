<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/banner-dark.png">
    <img src="docs/images/banner-light.png" alt="BeamDisc" width="520">
  </picture>
</p>

# BeamDisc

Stream your DVD and Blu-ray backups from a home server and play them like the
real disc: menus, warnings, trailers and all, or straight into the film.

BeamDisc plays disc images (`.iso`) and disc folders (`VIDEO_TS`, `BDMV`) of
discs you own. It is disc-only: it doesn't play loose video files. It does not
decrypt copy protection; rip your discs without it.

> [!NOTE]
> **BeamDisc is still very much in the building stages.** Expect missing
> features and rough edges. It will be improved upon over time.

<p align="center">
  <img src="docs/images/library.png" alt="The BeamDisc library" width="820"><br>
  <sub>The library in the Desktop layout: one case per film, with posters and details from TMDB.</sub>
</p>

## How to use

### 1. Download

From the [latest release](https://github.com/embe-mb/BeamDisc/releases/latest),
get the **server** for the computer that holds your discs and the **client**
for each computer you'll watch on:

| | Windows | Linux | Android |
|---|---|---|---|
| Server | `BeamDisc-Server-…-windows-x64.zip` | `BeamDisc-Server-…-linux-x64.tar.gz` | |
| Client | `BeamDisc-Client-…-windows-x64.zip` | `BeamDisc-Client-…-linux-x64.tar.gz` | `BeamDisc-Client-…-android-<abi>.apk` |

The Linux client needs Ubuntu 24.04 or newer (or another distribution with
glibc 2.39 or newer). The Linux server runs on any 64-bit Linux.

> [!WARNING]
> **The Android client is in early development.** It plays discs, but not
> everything works properly yet. Expect rough edges, and please report what
> you find.

**Android** requires Android 8.0 or newer. Choose an APK that matches the
device's supported ABIs. Use `arm64-v8a` for most recent phones and tablets.
Use `armeabi-v7a` for TV devices that run 32-bit Android, including Chromecast
with Google TV. An app such as *Device Info HW* shows the supported ABIs.
The 32-bit build is new: on a Chromecast with Google TV (HD) it signs in and
opens discs, but playback was choppy in testing. 0.1.5 makes DVD playback much
lighter for it; it has not been tested on such a device yet.
Android can't run Blu-ray Java (BD-J) menus, so those Blu-rays play
without their menus there.
On a phone, work a disc's menu by holding a finger on the screen, then
sliding it to move the highlight; a tap chooses the highlighted button.

Install the APK by opening it on the device (allow installs from your
browser or file manager when Android asks).

### 2. Start the server

- **Windows:** unzip it to a folder of its own and double-click
  `beamdisc.exe`. Allow it through Windows Firewall when asked (private
  networks), so other devices can reach it.
- **Linux:** unpack it and run `./beamdisc`.

Keep the server window open while you watch. It keeps its data in a
`beamdisc-data` folder next to where it was started, and listens on port
18080. The first time, it prints a **setup code**; you'll need it in a moment
(it is also saved in `beamdisc-data/setup-code.txt`).

### 3. Set up from the client

1. Unzip the client and run `beamdisc.exe` (Windows) or `./beamdisc` (Linux).
   Keep every file in its folder together. On Linux, run `./install.sh`
   once to add BeamDisc to your application menu (`./install.sh --uninstall`
   removes it; run it again if you move the folder).
2. Enter the server's address: its IP address on your network (for example
   `192.168.1.20`), or `127.0.0.1` on the same computer.
3. Enter the setup code, then your name and a password. This creates the
   admin account.
4. Open **Settings › Libraries › Add a library**, choose **Movies** or
   **TV Shows**, pick the folder on the server and give it a name. Lay the
   folder out like this (disc images or disc folders with VIDEO_TS or BDMV):

   ```
   Movies                          TV Shows
     Film (2001)                     Show (2004)
       Disc 1.iso                      Season 1
       Disc 2.iso                        Disc 1.iso
     Other Film (1999)                   Disc 2
       VIDEO_TS                            VIDEO_TS
                                       Season 2
                                         VIDEO_TS
   ```

   Each film or show is one case on the shelf, however many discs it has;
   its page lists the discs (by season for a show).
5. To let others in your home watch, add them under **Settings › Users**.
   They then pick their profile when they connect.

<p align="center">
  <img src="docs/images/title-page-two-discs.png" alt="A film on two discs" width="820"><br>
  <sub>A film's page. Its two discs share one case, and each disc has its own Authentic Play and Fast Play.</sub>
</p>

### 4. Watch

Pick a film or show to open its page, then, for the disc you want:

- **Authentic Play** starts the disc as a disc player would, with its own
  warnings, trailers and menus.
- **Fast Play** goes straight to the film.

<p align="center">
  <img src="docs/images/authentic-play-disc-menu.png" alt="A DVD menu in Authentic Play" width="820"><br>
  <sub>Authentic Play: the DVD's own menu, working as it would on a disc player.</sub>
</p>

Use the arrow keys and Enter (or the mouse) on disc menus. **Settings ›
Navigation** has a picture of the controls for keyboard and mouse, a remote
or a gamepad, and **Settings › Interface** switches between the Desktop, TV
and Mobile layouts.

### Good to know

- **Film information and posters** come from TMDB. Get a free API key at
  [themoviedb.org](https://www.themoviedb.org/settings/api) and paste it in
  **Settings › Film information**. Use **⋮ › Identify** on a disc page to
  fix a match or pick the disc's region.
- **Blu-ray Java (BD-J) menus** need Java 8 or newer installed on the
  watching computer. Without it, those Blu-rays still play their films. On
  Ubuntu, Linux Mint and similar, `sudo apt install default-jre` is enough.
- **Gamepads** work on Windows (Xbox-style pads, through XInput) and on
  Linux (most USB and Bluetooth pads, including Xbox, PlayStation and Switch
  Pro controllers).
- **Copy-protected discs** don't play. Encrypted DVDs are marked on the shelf;
  rip them again without the protection.
- **Outside your home network**, put the server behind an HTTPS reverse
  proxy: on its own, it speaks plain HTTP.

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
- **DVD subtitles as the disc authored them:** fades and staged reveals
  (the CHG_COLCON command), each title's own subtitle colours, and optional
  recolouring for hard-to-read subtitles. Most players drop these effects;
  BeamDisc's patched FFmpeg and mpv show them.

<p align="center">
  <img src="docs/images/dvd-subtitle-fade.gif" alt="A DVD subtitle fading in and out" width="820"><br>
  <sub>A Japanese DVD subtitle fading in and out as the disc authored it, shown at half speed. Most players show it abruptly, or not at all.</sub>
</p>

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
| `client/` | Flutter client (Windows, Linux; Android in early development) |
| `patches/` | Patches to mpv, FFmpeg, libdvdnav and libdvdcss, with notes |
| `build/` | Scripts to fetch sources and build libmpv and the clients |
| `tests/mpv/` | Docker-based security and playback tests for the patched mpv |

## Server options

| Option | Default | |
|---|---|---|
| `--port N` | 18080 | Port to listen on |
| `--bind ADDRESS` | 0.0.0.0 | `127.0.0.1` accepts connections from this computer only |
| `--data FOLDER` | `beamdisc-data` | Where accounts, libraries and the disc index are kept |
| `--rescan-minutes N` | 15 | How often libraries are rescanned |

## Building

**Server** (Windows and static Linux binaries, in Docker):
```
server/build_in_docker.sh
```

**Client sources and jars** (once):
```
bash build/fetch_sources.sh # exact third-party sources + BeamDisc patches -> build/vendor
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

**Android client** (Docker) builds the `arm64-v8a` and `armeabi-v7a` APKs by
default in `build/android/out/beamdisc-android-<abi>.apk`. Set `ABIS` to build
for a specific ABI. Supported values also include `x86_64`.
```
bash build/android/build_in_docker.sh
ABIS=armeabi-v7a bash build/android/build_in_docker.sh
```

**App icons** (after changing the logo in `client/assets/brand`):
```
python build/make_icons.py
```

**Release packages** (downloads, source archives and checksums):
```
bash build/package_release.sh <version>
```

A TMDB API key can be built in by putting it in `build/tmdb_key.txt` (never
committed); otherwise each user enters their own in Settings.

## License

GPL-3.0-or-later. See `LICENSE`, and `NOTICE.md` for the third-party
libraries the client bundles and their licenses.

This product uses the TMDB API but is not endorsed or certified by TMDB.
