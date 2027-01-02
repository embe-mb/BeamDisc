<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/banner-dark.png">
    <img src="docs/images/banner-light.png" alt="BeamDisc" width="520">
  </picture>
</p>

# BeamDisc

Stream your DVD, Blu-ray, HD DVD and Video CD backups from a home server and
play them like the real disc: menus, warnings, trailers and all, or straight
into the film.

**[Install and set up](#install-and-set-up)** · [Using BeamDisc](#using-beamdisc) · [What it does](#what-it-does) · [Building](#building)

BeamDisc plays disc images and disc folders of discs you own. It is disc-only: it doesn't play loose video files. It does not
decrypt copy protection; rip your discs without it.

> [!NOTE]
> **BeamDisc is still very much in the building stages.** Expect missing
> features and rough edges. It will be improved upon over time.

**New in 0.1.9:** HD DVD, Video CD and Super Video CD with their menus, 3D
Blu-rays, picture-in-picture and much more. The
[release page](https://github.com/embe-mb/BeamDisc/releases/tag/v0.1.9)
explains all of it.

## What is left before BeamDisc is finished

- ~~**HD DVD** support~~ (0.1.9)
- ~~**Video CD (VCD)** support~~ (0.1.9)
- ~~**Super Video CD (SVCD)** support~~ (0.1.9)
- **A client for Mac**

<p align="center">
  <img src="docs/images/library.png" alt="The BeamDisc library" width="820"><br>
  <sub>The library in the Desktop layout: one case per film, with posters and details from TMDB.</sub>
</p>

## Install and set up

BeamDisc has two parts. The **server** runs on the computer that holds your
discs. The **client** is the app you watch with, on that computer or on others.

| Step | |
|---|---|
| 1 | [Install the server](#1-install-the-server) on [Windows](#server-on-windows) or [Linux](#server-on-linux) |
| 2 | Install a client on [Windows](#client-on-windows), [Linux](#client-on-linux), [an Android phone or tablet](#client-on-an-android-phone-or-tablet) or [an Android TV device](#client-on-an-android-tv-device) |
| 3 | [Connect and create your account](#3-connect-and-create-your-account) |
| 4 | [Add your discs](#4-add-your-discs) |

All downloads are on the [latest release](https://github.com/embe-mb/BeamDisc/releases/latest)
page, under **Assets**. Use the same version for the server and the clients.
There is no client for Mac yet.

### 1. Install the server

#### Server on Windows

1. Download `BeamDisc-Server-…-windows-x64.zip` and unzip it to a folder of
   its own, for example `C:\BeamDisc-Server`.
2. Double-click `beamdisc.exe`. If Windows says it protected your PC, choose
   **More info**, then **Run anyway**: BeamDisc isn't signed.
3. When Windows Firewall asks, allow it on **private networks**, so that your
   other devices can reach it.
4. The server has no window. Its icon is by the clock, at first under the
   **^** arrow. Click it to see the **address** to connect to and, the first
   time, **Show the setup code**.
5. To have it always ready, tick **Start with Windows** in the same menu.

#### Server on Linux

It runs on any 64-bit Linux.

1. Download `BeamDisc-Server-…-linux-x64.tar.gz`, then open a terminal in the
   folder it's in:
   ```
   tar xzf BeamDisc-Server-*-linux-x64.tar.gz
   cd BeamDisc-Server
   ./beamdisc
   ```
2. The terminal shows the **setup code** the first time. Keep it open while
   you watch: closing it stops the server.
3. If the computer has a firewall, open TCP port 18080. On Ubuntu:
   `sudo ufw allow 18080/tcp`.
4. Find the computer's address with `hostname -I`.

The server keeps its data in a folder named `beamdisc-data` where it was
started. The setup code is also in `beamdisc-data/setup-code.txt`.

### 2. Install a client

#### Client on Windows

1. Download `BeamDisc-Client-…-windows-x64.zip` and unzip it. Keep all its
   files together in one folder.
2. Run `beamdisc.exe`. If Windows says it protected your PC, choose
   **More info**, then **Run anyway**.

Nothing else has to be installed.

#### Client on Linux

It needs Ubuntu 24.04 or newer, or another distribution with glibc 2.39 or
newer. `ldd --version` shows which one you have.

1. Download `BeamDisc-Client-…-linux-x64.tar.gz`, then open a terminal in the
   folder it's in:
   ```
   tar xzf BeamDisc-Client-*-linux-x64.tar.gz
   cd BeamDisc
   ./install.sh
   ```
2. BeamDisc is now in your application menu. You can also start it with
   `./beamdisc`.

Run `./install.sh` again if you move the folder. `./install.sh --uninstall`
takes it out of the menu.

#### Client on an Android phone or tablet

It needs Android 8.0 or newer.

1. On the device, download `BeamDisc-Client-…-android-arm64-v8a.apk`.
2. Open it from the browser's downloads. When Android asks, allow your browser
   or file manager to install apps, then go back and choose **Install**.
3. If it says the app isn't compatible, use the `armeabi-v7a` one instead.

Turn on **Settings › Interface › Mobile** if it isn't chosen already.

#### Client on an Android TV device

For Android TV, Google TV and other boxes with Android 8.0 or newer.

**Which APK?** Many TV devices run 32-bit Android even when their chip is
64-bit. If one APK doesn't install, use the other.

| APK | For |
|---|---|
| `armeabi-v7a` | Chromecast with Google TV and most TV sticks |
| `arm64-v8a` | NVIDIA SHIELD TV Pro and other 64-bit boxes |

**With a computer** ([Android's platform tools](https://developer.android.com/tools/releases/platform-tools) are needed):

1. On the TV, open **Settings › System › About** and press OK on **Android TV
   OS build** seven times. This turns on the developer options.
2. In **Settings › System › Developer options**, turn on **USB debugging** (or
   **Network debugging**, if there is one).
3. Find the TV's IP address in its network settings. Then, on the computer:
   ```
   adb connect 192.168.1.50
   adb install BeamDisc-Client-…-android-armeabi-v7a.apk
   ```
   Use your TV's address and the name of the file you downloaded. Accept the
   question that appears on the TV.

**Without a computer:** copy the APK to a USB stick, or send it with a file
sending app, and open it with a file manager on the TV. Allow that app to
install unknown apps when asked.

The names of these settings differ a little between devices. Choose
**Settings › Interface › TV** in BeamDisc if it isn't chosen already.

> [!NOTE]
> **Android is the newest client.** The 32-bit version has mostly been tried in
> an emulator. Fire TV devices haven't been tested. Please report what you find.

**Correction:** ~~Android can't run Blu-ray Java (BD-J) menus, so those
Blu-rays play without their menus there.~~ Since 0.1.8 they work on 64-bit and
32-bit Android, with a modified Java that comes with BeamDisc. On 32-bit they
have only been tried in an emulator, not on a real device.

<p align="center">
  <img src="docs/images/0.1.8/android-32-bit-java-menu.png" alt="A Blu-ray Java menu and a DVD in the 32-bit Android client" width="820"><br>
  <sub>The 32-bit Android client in an emulator (a test build of the same code): a 4K Blu-ray's Java menu, then a DVD.</sub>
</p>

### 3. Connect and create your account

1. Start the client and enter the server's **address**, for example
   `192.168.1.20`. On the server's own computer, use `127.0.0.1`.
2. The first time, enter the **setup code**, then a name and a password. This
   makes the admin account.
3. For others in your home, add accounts under **Settings › Users**. They pick
   their profile when they connect, without the setup code.

**If it can't connect:** check that the server is running, that both devices
are on the same network, and that the firewall lets port 18080 through.

### 4. Add your discs

1. Open **Settings › Libraries › Add a library**.
2. Choose **Movies** or **TV Shows**, pick the folder on the server and give it
   a name.

Lay the folder out like this, with disc images or disc folders:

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

Each film or show is one case on the shelf, however many discs it has. A film's
page lists its discs, and a show's page has a card for each season. When a film
or season is on several discs, give each its own folder named `Disc 1`,
`Disc 2` and so on.

| Disc | What to copy it to |
|---|---|
| DVD | `.iso`, or a folder with `VIDEO_TS` |
| Blu-ray, 4K and 3D | `.iso`, or a folder with `BDMV` |
| HD DVD | `.iso`, or a folder with `HVDVD_TS` and `ADV_OBJ` |
| Video CD and Super Video CD | `.bin` with its `.cue` (an `.iso` can't hold them) |

<p align="center">
  <img src="docs/images/title-page-two-discs.png" alt="A film on two discs" width="820"><br>
  <sub>A film's page. Its two discs share one case, and each disc has its own Authentic Play and Fast Play.</sub>
</p>

### Updating

Update the server and every client together. Your library, accounts and
settings are kept. Copy the server's `beamdisc-data` folder somewhere safe
first: an older server may not be able to read what a newer one writes.

- **Server:** stop it (on Windows, from its icon), and put the new files over
  the old ones. Leave the `beamdisc-data` folder where it is.
- **Windows and Linux client:** replace the folder with the new one.
- **Android:** install the new APK over the old app.

## Using BeamDisc

### Watch

Pick a film or show to open its page, then, for the disc you want:

- **Authentic Play** starts the disc as a disc player would, with its own
  warnings, trailers and menus.
- **Fast Play** goes straight to the film. On a Blu-ray it plays the film alone, without the disc's menus.

<p align="center">
  <img src="docs/images/authentic-play-disc-menu.png" alt="A DVD menu in Authentic Play" width="820"><br>
  <sub>Authentic Play: the DVD's own menu, working as it would on a disc player.</sub>
</p>

<p align="center">
  <img src="docs/images/0.1.9/hd-dvd-menu.png" alt="An HD DVD menu" width="820"><br>
  <sub>HD DVD menus work too.</sub>
</p>

<p align="center">
  <img src="docs/images/0.1.9/tv-subtitles.png" alt="The subtitle list in the TV layout" width="820"><br>
  <sub>The TV layout's side menu, with a flag and a format badge for each subtitle track.</sub>
</p>

**Disc menus by touch:**

| To do this | Do this |
|---|---|
| Move the highlight | Hold a finger anywhere on the menu until it vibrates, then slide |
| Choose the highlighted button | Tap anywhere |
| Open a Blu-ray's pop-up menu during the film | Swipe up |
| Close the pop-up menu | Swipe down |
| Show the player's controls during the film | Tap |

<p align="center">
  <img src="docs/images/0.1.8/android-dvd-menu.gif" alt="Hold, slide and tap on a DVD menu" width="640"><br>
  <sub>A DVD menu on a phone. The white dot was added to show the finger.</sub>
</p>

<p align="center">
  <img src="docs/images/0.1.8/android-blu-ray-menu.gif" alt="Hold, slide and tap on a Blu-ray Java menu" width="640"><br>
  <sub>The same on a 4K Blu-ray's Java menu.</sub>
</p>

On a computer or TV, use the arrow keys and Enter (or the mouse) on disc menus. **Settings ›
Navigation** has a picture of the controls for keyboard and mouse, a remote
or a gamepad, and **Settings › Interface** switches between the Desktop, TV
and Mobile layouts.

### Good to know

- **Film information and posters** come from TMDB. Get a free API key at
  [themoviedb.org](https://www.themoviedb.org/settings/api) and paste it in
  **Settings › Film information**. Use **⋮ › Identify** on a disc page to
  fix a match or pick the disc's region.
- **Users who aren't admins** only get the settings of the app they're using
  (how it looks and plays). Libraries, users, API keys, film information,
  posters, names and the dashboard are for admins, and the server refuses
  changes to them from anyone else.
- **Your own posters:** an admin can use any picture for a title, from a file
  or a web address, with **⋮ › Change poster** on its page.
- **Posters in your folders** are used before TMDB's. BeamDisc looks for
  `poster`, `folder`, `cover`, `default` or `movie` (.jpg, .png or .webp), or
  a picture named after the disc, in the film's folder; a folder's only
  picture works whatever it's called. For a show: `Season01.jpg` in its
  folder or `poster.jpg` in the season's. `logo.png` and `disc.png` work too.
  Refresh the library after adding pictures.
- **Names for tracks and extras:** an admin can say what an audio track, a
  subtitle track or an extra is ("Director's commentary") with **⋮ › Name
  tracks and extras** on a title's page. Everyone sees the names in the
  player. They can also be looked up, with the chapters' names, on [TheDiscDB](https://thediscdb.com):
  turn that on in **Settings › Film information**. It only finds the same
  edition of a disc, is sent a number made from the disc's file sizes and
  nothing else, and never replaces names you gave. Copying programs often
  change a DVD's files, and then that number isn't known: **Look up on
  TheDiscDB** in the same window also sends TMDB's number for the film or show, and
  compares the lengths of the titles.
- **Technical details:** a title's page has badges for its disc, picture and
  sound, and a full report on the film's formats and bit rates below.
- **DVD picture quality** is in **Settings › Picture**. "High" and "Best"
  enlarge DVDs more carefully than plain scaling; "Best" needs a graphics
  card or a recent laptop or phone. It uses NNEDI3, a small neural network
  that redraws edges as clean lines. **Film look** below it adds a little
  sharpening and film grain to DVDs and Video CDs.

  <img src="docs/images/0.1.8/dvd-picture-quality.png" alt="Standard and Best compared on the same DVD frames" width="720">
- **HDR films** show in HDR on Windows when **Use HDR** is on for the screen in
  Windows' display settings. Otherwise, and on Linux and Android, their colours
  are converted for an ordinary screen. **Settings › Picture › HDR** turns it off.
- **Blu-ray Java (BD-J) menus** work with nothing to install: BeamDisc comes
  with the Java they need. ~~They need Java 8 or newer installed on the
  watching computer.~~ If a disc's menu can't run, its film plays without it.
  Discs can't use the network, so BD-Live extras don't work.
- **Lower quality for slow connections:** Blu-rays and HD DVDs need a fast connection. The
  **Quality** button in the player has the server convert the film while you
  watch, to 10, 8 or 6 Mbit/s in 1080p, or 4, 3 or 2 in 720p. It needs an
  NVIDIA graphics card in the server's computer, and `beamdisc-ffmpeg`
  next to the server (it comes with it). Two films at a time; from Authentic
  Play it asks first, because the disc's menus and extras stop working until
  you leave the player.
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
- **Fast Play:** goes straight to the main film (on Blu-ray, without the disc's menus).
- **Disc-aware player:** chapter timeline (with the chapters' names, on the few
  discs that carry them), the disc's own audio and subtitle tracks named by
  language, controls hidden on menus and pre-menu clips, a skip button where
  the disc allows skipping, resume and watched marks.
- **Camera angles:** an angle button, only on titles that have several.
- **Widescreen films in a 4:3 picture:** shown without the black bars around
  them, on the DVDs that say they are made this way.
- **Disc languages:** choose in Settings what discs are told when they ask for
  your language, for menus, sound and subtitles.
- **Timed pictures:** warning cards, slideshows and menus that move on by
  themselves stay up as long as the disc says.
- **Three layouts:** Desktop, TV (remote and gamepad) and Mobile.
- **Server:** a single binary with no dependencies. Fast library scans, user
  accounts with salted password hashes, film information from TMDB, and a
  per-disc structure cache (no video is ever copied).
- **Tracks named from the disc's own tables:** language, what a track is for
  (commentary, captions, audio description, forced) and its real speaker
  layout (mono, stereo, Dolby Surround, 5.1), read from the sound itself.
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
| `patches/` | Patches to mpv, FFmpeg, libdvdnav, libbluray and others, with notes |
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

**The server's converter** (after `build/fetch_sources.sh`; put it next to the
server):
```
bash -lc "build/ffmpeg/build.sh build/vendor/libsrc/ffmpeg-9.1 <work folder> build/ffmpeg/out"  # Windows, in MSYS2 UCRT64
bash build/ffmpeg/build_in_docker.sh                                                            # Linux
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

## Thank you

People whose ideas, reports and testing made BeamDisc better:

| Who | What they brought |
|---|---|
| [u/TurbinesAreAMust](https://www.reddit.com/user/TurbinesAreAMust) | Sorting titles without "The", using your own poster pictures from a film's folder, and reporting the hidden Play buttons, the faint highlight on TVs and the NVIDIA SHIELD problem |
| [u/Mr_Anderssarian](https://www.reddit.com/user/Mr_Anderssarian) | Asking about 3D Blu-rays, picture-in-picture and text subtitles, all added in 0.1.9 |
| [u/PurvisTV](https://www.reddit.com/user/PurvisTV) | The idea behind **Film look**: a little sharpening and film grain |
| [u/rockingit420](https://www.reddit.com/user/rockingit420) | Reporting the missing `VCRUNTIME140.dll` and `MSVCP140.dll` on Windows |
| [GruNostalgia](https://github.com/GruNostalgia) | The detailed NVIDIA SHIELD report in [#2](https://github.com/embe-mb/BeamDisc/issues/2) |
| [D1scoF1sh](https://github.com/D1scoF1sh) | The first 32-bit Android builds and a fix for typing passwords on TVs ([#1](https://github.com/embe-mb/BeamDisc/pull/1)), and testing on a Chromecast, which led to the on-screen keyboard and settings fixes |

## License

GPL-3.0-or-later. See `LICENSE`, and `NOTICE.md` for the third-party
libraries the client bundles and their licenses.

This product uses the TMDB API but is not endorsed or certified by TMDB.
