# Remote disc image patches

- `mpv-0001-...patch`: lets mpv play DVD-Video, DVD-Audio and Blu-ray `.iso` images from http(s) URLs, with menus. Applies to mpv v0.42.0.
- `libdvdnav-0001-...patch`: needed by the mpv patch. Fixes a NULL function call in libdvdnav's stream-callback mode.

## Threat model

| Trust boundary | Attacker controls | Handled by |
|---|---|---|
| Who asks to open the URL | Playlists, remote references | mpv origin rules. The disc streams stay `STREAM_ORIGIN_UNSAFE`, so only a direct open (or `--load-unsafe-playlists`) works. Tested. |
| The URL | Length, characters, redirects | `disc_io_open`: http/https only, at most 8 KiB, no control characters, a redirect off http(s) is refused. Transport is forced to curl (or FFmpeg), never auto-probed, so no recursion back into a disc stream. |
| The server | Size, bytes, short replies, changing data, number of connections | `disc_io.c` invariants I1–I6: bounded fixed size, reads clamped before I/O, overflow-free offset math, short read = error, mutex for BD-J threads, at most 6 connections and each must report the same size. |
| The disc content (IFO, UDF, VOB, MPLS, BD-J) | Everything | **Not this patch.** It is parsed by libdvdread, libdvdnav, libbluray, libudfread and FFmpeg, exactly as for a local `.iso`. The patch makes no parser reachable that a local file couldn't already reach. |

Fake or malformed `.VOB` files and IFOs are a parser problem, not a transport problem. The patch neither fixes nor worsens it. The remaining risk is BD-J: Blu-ray Java menus run disc-supplied code in libbluray's Java sandbox. That is the same for local and remote images. If needed, policy for it (for example turning BD-J off for some sources) belongs in a separate change.

## libdvdnav bug (found while writing the patch)

`vm_reset(vm, NULL, NULL, NULL)` sets `vm->streamcb` to NULL while the open `dvd_reader_t` still uses `vm->dvdstreamcb`. Two paths reach it:
- `vm_start()` after the disc runs `Exit` (disc-controlled), then `dvdnav_title_play` or `dvdnav_menu_call`
- `dvdnav_reset()`

Repro (`tests/mpv/reset_repro.c`, stock libdvdnav 7.0.0):
- without libdvdcss: SIGSEGV
- with libdvdcss: playback fails ("Encrypted or faulty DVD")

With the fix, both cases play.

## libdvdnav leak (pre-existing, not fixed here)

When a DVD image returns corrupted data mid-playback, libdvdnav can lose track of a read-cache block, and `dvdnav_close()` then deliberately keeps about 1 MB alive (it waits for a block that never comes back). LeakSanitizer reports it in the "every 7th reply random" test. It happens inside libdvdnav's error handling, the same as with a damaged physical disc, and is a leak rather than memory corruption. It's worth a separate libdvdnav report.

## Tests (Linux, ASan + UBSan)

Real DVD-Video image, and a real Blu-ray with BD-J menus (folder turned into a UDF 2.50 ISO with `tests/mpv/make_bd_iso.ps1`).
Scripts: `tests/mpv/test_good.sh`, `test_hostile.sh`, `test_origin.sh`, `test_bd.sh`, `test_bd_menu.sh`, `test_bd_hostile.sh`, with `tests/mpv/hostile_server.py`.

| Case | Result |
|---|---|
| DVD: http `.iso` autodetect, menus, `dvd://` with `--dvd-device=http…` | Plays |
| Blu-ray: http `.iso` autodetect, main title (1 video, 9 audio, 21 subtitle tracks), seek to 1:30:00 | Plays |
| Blu-ray: BD-J menu over http (Java VM, intro playlist, menu reached) | Works, same as a local file |
| No range support / 4 KiB image / claims 1 TiB | Refused, falls back to FFmpeg as before |
| Redirect to `file://`, `ftp://` | Refused |
| Server truncates every reply at 3 MiB | Curl reconnects, plays |
| Server reports a different size on later connections (Blu-ray menu) | That connection refused, playback continues on the trusted ones |
| Every 7th reply random bytes / fuzzed UDF+IFO / 64 MiB garbage, DVD and Blu-ray | No memory errors (one libdvdnav leak, see above) |
| Forced `bd://`, `dvda://` on garbage/huge/tiny | Clean errors |
| URL with CR/LF | Refused |
| Playlist (local or remote) → remote `.iso` | Disc backend refused, origin rules hold |

## Network cost (Blu-ray BD-J menu, 120 s)

| | Requests | Transferred |
|---|---|---|
| Local file (baseline) | – | 67 MB read |
| One connection | 2642 | 2.8 GB |
| Pool of 6 connections | 69 | 444 MB |

The remaining overhead is read-ahead (each curl connection buffers up to 4 MiB, plus socket buffers) and the probe connections opened during auto-detection. Bounded range requests could reduce it further.

Not yet tested: DVD-Audio, and builds for Windows and Android.

## libdvdcss: crash in `dvdcpxm_init()` with stream handles (Windows)

`libdvdcss-0001-cpxm-don-t-fstat-a-stream-handle-in-dvdcpxm_init.patch`

**Trigger:** libdvdread calls `dvdcpxm_init(dvdcss, NULL)` for any disc
with an `AUDIO_TS` folder but no `DVDAUDIO.MKB`. That includes most
unencrypted DVD-Video images, since their `AUDIO_TS` is usually empty.

**Cause:** for a handle opened with `dvdcss_open_stream()`, which is how
images are read over HTTP, `i_fd` is -1, and the function calls
`fstat(-1)`. On the Windows UCRT that is an invalid parameter. Programs
built with MSVC (every Flutter Windows app) are terminated with
0xC0000409. MinGW programs such as mpv.exe install a handler that returns
instead, which hides the bug.

**Tested:** the BeamDisc client with MSYS2's libdvdread 7.1.1 and its
libdvdcss 1.6.0 crashed. With this patch applied to libdvdcss, it played.

**The BeamDisc client doesn't ship libdvdcss.** It plays unencrypted
backups. Its own libdvdread is built with `-Dlibdvdcss=disabled`, and the
bundling step removes any libdvdcss DLL. Without libdvdcss's headers,
libdvdread skips the DVD-Audio key setup altogether, so the code above is
never reached.

## mpv-0002: `disc-menu-pointer` property

Front ends drawing their own UI (BeamDisc's Flutter client) need to know
whether the mouse is over a disc menu button, to show a hand cursor.
libdvdnav (`dvdnav_mouse_select()`) and libbluray (`bd_mouse_select()`, HDMV)
already answer that on every mouse move; mpv discarded the answer. The patch
adds an output field to `struct stream_nav_cmd` that the DVD and Blu-ray
streams fill in, and a read-only property:

- `button`: the last `discnav mouse-move`/`mouse-click` landed on a button
- `none`: it didn't (also the state whenever a menu opens or closes)
- `unknown`: the disc can't tell. BD-J menus are drawn by the disc's Java
  code, and libbluray only forwards the event to it

Security: no new input reaches the disc libraries. The property only reports
a value the existing mouse commands already computed, and coordinates are
still range-checked in `cmd_discnav` before they get that far. The BD-J
check reads `index.bdmv` data libbluray already parsed (`bd_get_disc_info`),
and an unknown title number counts as BD-J, which only means "unknown".

Tested in the Windows client: a DVD reports `button` over each
menu entry and `none` between them; the hand cursor follows.

## mpv-0003: DVD subtitles and menus use the palette of their own PGC

**Symptom.** On a Japanese DVD, subtitles were flat
grey and unreadable when the disc was started at its menu, and fine with
`--disc-menu=no`.

**Cause.** A DVD stores the subpicture palette (16-entry CLUT) in each PGC.
Every menu and title can have its own. mpv read it once, when a subtitle
stream was declared, and passed it to the decoder as extradata. Started at
the menu, the streams were declared while the main menu's PGC was active.
On this disc that CLUT is 16 × `808080`, so the film's text (palette index
9, light grey) and outline (index 8, mid grey) both came out as the same grey.
The film's own CLUT (`108080 … b08080 …`) was never applied. Menu button
colours in a second menu with a different CLUT were affected the same way.

**Fix.**
- `demux_disc` tags every DVD subpicture with the palette of the PGC it was
  read from (`AV_PKT_DATA_NEW_EXTRADATA`, in the `palette: …` form).
- `sd_lavc` reopens the dvdsub decoder when that differs from the palette it
  is using.

**Security.**
- The side data is formatted by mpv from 16 integers, not copied from the
  disc, and is at most 140 bytes.
- `sd_lavc` honours it only for `dvd_subtitle`, only up to 1 KiB.
- A failed reopen keeps the previous decoder.

**Tested.** Started at the menu, the log shows "DVD palette changed" at the
first subtitle of the film, and the subtitles render as authored (light text,
dark outline) in mpv and in the BeamDisc client.

`CHG_COLCON` is handled by ffmpeg-0001 and mpv-0004 below.

## ffmpeg-0001 + mpv-0004: CHG_COLCON and subpictures that change while shown

**Symptom.** A Japanese DVD has 104 subpictures that fade in and
out, or reveal parts of themselves in stages. Most were never shown, and the
rest were shown wrongly. For example, the caption at 1:32.6 starts at
contrast 0 and is faded up by CHG_COLCON in ten steps.

**Cause (FFmpeg `dvdsubdec.c`).**
- It stops at the first command it doesn't know, so `CHG_COLCON` (0x07)
  and the rest of its control sequence are dropped.
- It takes a subpicture's colours from the control sequence that sets its
  bitmap, so later changes (fades, the stop-time "contrast 0") are ignored.
- A subtitle in FFmpeg's API is a single static image, so a subpicture that
  changes over time can't be returned as one.

**Fix.**
- ffmpeg-0001:
  - Parses `CHG_COLCON` and applies its line and pixel controls. Each
    region gets its own 4 palette entries after the subpicture's 4.
  - Splits a subpicture into states at every control sequence that changes
    it while it is shown, and returns them one per call. The first comes
    with the packet; the rest come from draining calls
    (`AV_CODEC_CAP_DELAY`).
- mpv-0004:
  - Drains those states after each DVD subpicture and holds them until
    playback reaches them. mpv's 4-entry queue would otherwise drop the
    early steps of a fade.
  - Accepts the next packet only once the held states are due, which keeps
    them in order.
  - Keeps menu button highlights working on recoloured regions.

**Build.**
- `build/win/build_ffmpeg.sh` builds only `avcodec-63.dll`, from the
  FFmpeg 9.1 release that MSYS2 ships, with MSYS2's exact configure flags.
- The other FFmpeg DLLs stay MSYS2's.
- `bundle_libmpv.sh` picks up the patched DLL from `build/win/prefix/bin`.

**Security.**
- **Bounds:**
  - `CHG_COLCON`: bounded by its own size field and by the packet.
  - Line controls: 1 to 8 pixel controls each.
  - Regions: at most 62, so the palette never exceeds 252 entries.
  - States: at most 64 per subpicture; mpv holds at most 64.
  - Dropped: states more than 60 s after their packet.
- **Fuzzing** (`build/dvdsub_fuzz`): the decoder alone, built with
  ASan + UBSan, ran 500,000 rounds. Each round took a real subpicture from
  the disc, corrupted it (bit flips, truncation, forged `CHG_COLCON`
  commands and line controls), decoded it, drained it and sometimes flushed.
  The harness also checks that every pixel indexes its own palette.
  - Result: 74,513 subtitles and 595,844 drained states, with no ASan or
    UBSan reports. The largest palette was 76 entries.

**Tested.** Frames rendered with stock and patched FFmpeg:
- 1:32.6: the "North Country Bank" caption now fades in, holds and fades
  out. Before, it never appeared.
- 9:50: the vertical caption now shows for about a second and the dialogue
  line stays. Before, both were shown together throughout.
- 1:32:16 and 1:39:18: also differ as expected.
- No regressions: a Blu-ray (H.264), three DVDs and their audio decode with
  no errors in the client.

## ffmpeg-0002: a NEON deinterlacer for 32-bit ARM

**Symptom.** Interlaced DVDs were choppy on a Chromecast with Google TV (HD),
which runs the 32-bit Android build.

**Cause (one of several).** BeamDisc deinterlaces with FFmpeg's `bwdif`, one
picture per field. FFmpeg has fast versions of it for x86 and 64-bit ARM
only, so 32-bit ARM ran the plain C code.

**Fix.** The filter's main loop in NEON, 8 pixels at a time. The first and
last lines of a picture still use the C code.

**Tested** in an ARM emulator (`qemu-arm`), built with the Android NDK:
- Same output as the C code over 21.6 million pixels of generated patterns,
  and over 60 frames of an interlaced PAL DVD.
- About 25 instructions per pixel instead of 126 on moving video.
- On that DVD, per second of video: about 1.5 billion instructions to
  deinterlace before, 0.24 billion now. Decoding the MPEG-2 itself took
  0.13 billion.
- Not timed on a real device.

The other causes were in the client (`client/lib/android_video.dart` and
`_moveTo` in `client/lib/screens/player.dart`).

## mpv-0005: a disc jump is not the end of the file

**Symptom.** After picking an item on a Blu-ray menu (e.g. a language menu),
about one time in three the next menu never
appeared: the screen stayed blank and playback sat paused.

**Cause.** At a jump the disc holds the stream until playback catches up,
so audio and video both run dry briefly. mpv's EOF handling took that as
the end of the file; with `keep-open` (set by media_kit) it paused, and a
BD-J disc only moves on while playback does.

**Fix.** EOF is held for 5 s after every disc discontinuity and while a
jump is being resynced. Tested in the client: 7 of 7 runs reached the main
menu, against roughly 1 in 3 freezing before (with and without other
changes).

## mpv-0006: disc-menu-call-allowed and disc-menu-buttons

Two read-only properties for front ends (BeamDisc's Skip button):

- `disc-menu-call-allowed`: false while the disc forbids jumping to its
  menus. DVD: both the title-menu and root-menu calls are masked in the
  current user operation restrictions (`dvdnav_get_restrictions`).
  Blu-ray: `BLURAY_UO_MENU_CALL` in the UO mask (`BD_EVENT_UO_MASK_CHANGED`).
- `disc-menu-buttons`: true only while a menu *with buttons* is on screen.
  DVDs often play their warnings and logos from a menu domain (VTSM) that
  has no buttons; `disc-menu-active` is true there as well, so a player
  couldn't tell those screens from a real menu (some Japanese DVDs
  do this). Blu-ray: same as `disc-menu-active`.

Both come from data the nav state already holds; nothing new is read from
the disc. Tested on such a DVD: allowed during the first warning, blocked on
the JIMCA warning, `disc-menu-buttons` false through both and true on the
Fast Play menu.

## mpv-0007: --sub-image-color and --sub-image-outline-color

Lets the viewer replace the colours of image subtitles (DVD VobSub and
Blu-ray PGS) with readable ones. BeamDisc's Settings → Subtitles uses it.

- Off by default (`--sub-image-color` fully transparent). Each palette
  entry keeps its own transparency, so fades and CHG_COLCON reveals still
  work; only the colour changes.
- **DVD:** a subpicture has 4 pixel values (background, pattern and two
  emphasis values, repeated per CHG_COLCON region). Which one is the text
  fill varies by disc, so it is worked out per subpicture: the value whose
  pixels least often border a transparent pixel is the fill, the others
  are outline and anti-aliasing.
- **Blu-ray PGS and other image subtitles:** each entry is shaded from the
  outline colour (darkest) to the text colour (brightest); if every entry
  has about the same brightness, all become the text colour.
- **Menus are never recoloured** (`menu_active` in sd_lavc), so DVD button
  highlights keep the disc's colours.
- Only palette entries change; no pixel data is read outside the rect
  (neighbour checks stay inside it), so it adds no new memory reads.

Tested on a Japanese DVD's subtitles: the disc's grey
text came out yellow with a black outline, and its burned-in title cards
were untouched.

## mpv-0009: the last frame before a still

With display-sync (BeamDisc's Smooth motion), a DVD menu or gallery page made
of a single still picture could stay black, with only its button highlight
showing, until a key was pressed. The last frame before a held still has no
known duration, so display-sync gave it 0 vsyncs and the frame was dropped.
Such a frame is now timed the way audio sync does it, and shown.

## mpv-0010: DVD titles worked with buttons

Bonus discs keep games, picture galleries and even menus in ordinary titles.
mpv only took buttons from the disc's menu domains, so in those titles no
highlight showed and nothing could be pressed.

- `--dvd-button-titles=2,7,...` names them. While one has buttons up, it
  counts as a menu (`disc-menu-active`, `disc-menu-buttons`, `discnav`);
  between its pages it is ordinary video. `current-edition` stays the title.
- It is a list from outside because buttons alone don't tell: some films and
  concerts have them too, and must keep playing as films. The BeamDisc server
  works the list out (`server/src/structure.rs`, class `interactive`): buttons
  in the title's navigation packs, together with short program chains or a
  run of short slides.
- When a menu closes, the disc's own subtitle choice is applied. The jump out
  of a menu was often seen while the menu still showed and then not again.

The button data read is what libdvdnav already parsed, with the button count
clamped as for menus.

## mpv-0011: a menu's highlights with the film's subtitles on

A DVD menu's buttons are drawn in the subpicture stream the disc chose for
the menu. mpv switched to that stream only when no DVD subtitle track was on,
so with the film's subtitles turned on (in the disc's own setup menu, say),
the menu kept showing the film's subtitle stream: it could still be worked,
but its buttons had no highlight. It now switches to the stream libdvdnav
names for the menu unless that one is already on; the film's track comes
back when the menu closes.

## mpv-0012: a looping menu keeps its buttons on screen

Some DVD menus are a still picture that the disc plays again and again by
jumping back to its start, with the buttons' subpicture sent once per pass.
The video reaches the end of that one frame and holds it, then the jump's
resync flushed the subtitle decoder, taking the subpicture read just after
the jump with it: from the second pass on, the menu could be worked but
showed no highlight.

- After a DVD jump in a menu, the subpictures read since that jump are
  delivered again, as was already done for held stills.
- Subtitles are drawn with each video frame, at its time. While the video
  holds its last frame there is no next frame, so a subpicture that arrived
  after it, or starts a moment later than it, was never drawn. It is now
  drawn at the playback time whenever what should show changes; the next
  video frame goes back to its own time.

## media_kit_video-0001: Linux video drawn with the GPU again

Since Flutter 3.38, no EGL context is current on the thread where
media_kit_video 2.0.1 creates its video outputs, so on Linux every output
fell back to software rendering: mpv decoded in software and each frame was
copied through the CPU, which stutters on DVDs and Blu-rays. On X11, GTK's
own GLX context also blocked `eglMakeCurrent` (`EGL_BAD_ACCESS`).

The patch is media-kit pull request #1466
(<https://github.com/media-kit/media-kit/pull/1466>, commit `5c533691f0f1`)
without its stand-alone test program. It takes the EGL display from GDK,
puts GDK's context aside while its own isolated context is current, and
checks that frames can be shared through an EGLImage before using the GPU
path; otherwise it falls back to software as before, and the log says why.

The patched package lives in `client/third_party/media_kit_video`, and
`client/pubspec.yaml` points `media_kit_video` there. Remove both once a
media_kit_video release includes the fix.

## media_kit_video-0003: Android output at the screen's size, no seek to the start

media_kit_video 2.0.1 drew Android video at the video's own size and
left Flutter to stretch it; mpv now draws at the screen's full size
(landscape, at most 1920x1080, which spares a 4K TV box's graphics chip)
and scales the video itself, which is sharper and keeps the
output's size fixed when a disc's picture changes shape (each change used
to make a new output).

Each new output also seeked to `player.state.position`. media_kit doesn't
follow the position of a disc loaded with `loadfile`, so that was always
0: every new output was a seek to the start of the disc's current title
(libdvdnav logged "previous chapter failed" for each). The picture is now
refreshed only when an output was shown before (coming back from the
background), with a relative seek of 0.

## media_kit_video-0004: Windows and Linux resize the video texture safely and on time

On Windows the app could crash as a disc's picture changed shape (a 4:3
menu, then a 16:9 film). A new texture's id was published before its
entry was stored, and Flutter's raster thread, looking the texture up in
that moment, hit an exception that ended the program. The Direct3D
textures were also rebuilt without the lock the raster thread takes to
copy the picture out. The id now changes under the same lock as the
entries, the lookups can't throw, and the rebuild takes the copy's lock.

On Windows and Linux the texture's size was checked only before a frame
was drawn. mpv can report a new size just after, and a still picture (a
disc's menu) has no next frame, so a 4:3 menu after a 16:9 film stayed in
the film's texture, shrunk inside black bars. The size is now checked
again after each frame; if it's wrong, the texture is resized and the
frame drawn again, once per change.

## media_kit-0001: property calls without blocking the app

media_kit 1.2.6, vendored as `client/third_party/media_kit`. Its
`setProperty`, `getProperty` and observed properties called libmpv
synchronously from the app's main thread, and a synchronous call waits for
mpv's core. On Android that could close a circle: the core waited for the
video output (a window title or format change), the video output waited
for a free picture buffer, and Flutter frees those buffers on the main
thread, which was waiting for the core. The app froze and Android closed
it; a skip to a disc's menu could do it. The calls now use mpv's
asynchronous API, observed values come with their events, observed
listeners no longer hold up the event loop, and `mpv_terminate_destroy`
runs in a short-lived isolate. Every client gets it, and the user
interface no longer stalls while mpv is busy.
