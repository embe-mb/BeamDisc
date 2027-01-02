# Remote disc image patches

- `mpv-0001-...patch`: lets mpv play DVD-Video, DVD-Audio and Blu-ray `.iso` images from http(s) URLs, with menus. Applies to mpv v0.42.0.
- `libdvdnav-0001-...patch`: needed by the mpv patch. Fixes a NULL function call in libdvdnav's stream-callback mode.

## Threat model

| Trust boundary | Attacker controls | Handled by |
|---|---|---|
| Who asks to open the URL | Playlists, remote references | mpv origin rules. The disc streams stay `STREAM_ORIGIN_UNSAFE`, so only a direct open (or `--load-unsafe-playlists`) works. Tested. |
| The URL | Length, characters, redirects | `disc_io_open`: http/https only, at most 8 KiB, no control characters, a redirect off http(s) is refused. Transport is forced to curl (or FFmpeg), never auto-probed, so no recursion back into a disc stream. |
| The server | Size, bytes, short replies, changing data, number of connections | `disc_io.c` invariants I1–I7: bounded fixed size, reads clamped before I/O, overflow-free offset math, short read = error, mutex for BD-J threads, at most 6 connections and each must report the same size. |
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

## ffmpeg-0003: closed captions on DVDs that start with the even field

**Symptom.** With closed captions chosen, some DVDs showed none, though the
track was in the list.

**Cause.** A DVD keeps captions for both fields of the picture, and nearly
always only the odd one has any. FFmpeg's caption decoder settled on the field
of the very first pair of bytes, even an empty one. On discs whose blocks start
with the even field, that is padding, so every real caption was skipped.

**Fix.** The field is chosen by the first valid caption code or text.

**Tested** on such a disc: no captions before, and they show in time after.

## ffmpeg-0005: converting subtitles that fade

Only in the server's converter. An HD DVD's subtitles are DVD subpictures,
which it turns into DVB subtitles. `ffmpeg` asked the decoder for the later
states of a changing subpicture (ffmpeg-0001) only at the end of the file, so
one that fades in vanished after its first step. It now asks after every
subpicture. One without an end time stays up until the next, instead of being
cleared as soon as it was drawn.

Tested on discs whose subtitles fade in and out, and on ones whose don't.

## ffmpeg-0004: faster VC-1 on phones

**Symptom.** Phones have no video chip support for VC-1, so films in it are
decoded by the processor, and part of that work was plain C code.

**Fix.** The luma motion compensation is written in NEON for 64-bit ARM.

**Tested.** The decoded pictures of two films are identical with and without
it. On a phone's fast cores one of them decodes about 8% faster; the other is
unchanged.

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

## mpv-0013: timed stills and camera angles

A DVD can hold a picture for a set number of seconds (warning cards,
slideshows, menus that move on by themselves). Only stills without an end
were held; timed ones were skipped at once. They are now held for their
time, counted from when the picture is on screen and its sound is over,
and not while paused.

New properties: `disc-angles` (how many camera angles the playing title
has) and `disc-angle` (the one shown, from 1; can be set). Setting it reads
the disc again from the current position.

## libdvdnav-0002: seek and keep time in any camera angle

With an angle other than the first, the time and position counted the other
angles' data as film already played, and seeking could land in another
angle or lose its place and go to the start of the block. The angles of a
block now count as the same stretch of the title, and a seek follows the
disc's own pointers to the chosen angle.

## mpv-0014: languages told to the disc

Discs ask the player for its languages and start the matching menus, sound
and subtitles. `--alang` and `--slang` answer that, but also make the player
pick tracks by itself, so subtitles came on over speech in the same
language. `--dvd-audio-lang`, `--dvd-sub-lang`, `--dvd-menu-lang` and the
same three for `--bluray-` only answer the disc.

## libdvdnav-0003: a widescreen screen

Discs can ask what shape the screen is. libdvdnav said 4:3 at the start,
then the shape of whatever video played last. It now always says 16:9, so a
disc with two versions of its opening plays the widescreen one.

## mpv-0015: a menu keeps its own shape

BeamDisc sets the aspect ratio and the crop as titles and menus change. A
still picture has no next frame to pick that up, and mpv's answer, seeking
to the picture again, can't work on a disc's still: a menu reached from a
widescreen clip came out stretched, or cut at the top and bottom after a
zoomed film, and the seek told the disc to go to another menu page. The
picture on screen is now shown again in its right shape, without a seek.

## media_kit_video-0005: a new picture size draws the picture again

`setSize()` only took effect with the next frame, which a still menu never
has. On Windows and Linux it now draws the picture again.

## media_kit_video-0006: Linux drawing doesn't wait for the frame's time

`mpv_render_context_render()` waits until the frame is due unless told not
to. The Linux plugin calls it on Flutter's raster thread, so the whole app
was held up: 35 to 45 frames a second on a 60 Hz screen while a film played
(measured on integrated Radeon graphics). It now returns at once, as the
Windows plugin's already did, and mpv hands each frame over 25 ms before it's
due, about what Flutter needs to show it.

## media_kit_video-0008: Linux draws video on a thread of its own

0006 drew each picture on Flutter's raster thread, 25 ms before it was due. On
a small graphics chip one picture with the neural scaler takes about that long,
so pictures reached the screen a refresh early or late: visible stutter with no
dropped frames. Now mpv draws on its own thread into one of three textures,
and Flutter gets a picture once it's finished and due. Large draws go to the
chip in strips, two at a time, because the desktop's own drawing can't
overtake what has already been handed over. Needs mpv-0029.

Measured on a handheld PC at 60 Hz with a film DVD at Best: pictures held for
the wrong number of refreshes went from 25-29% to 2-7%.

## media_kit_video-0007: have the Windows graphics driver give memory back

NVIDIA's Direct3D driver keeps a record of about 650 bytes for each thing
drawn. A film made some 450 a second, and the driver seldom freed them by
itself, so the app grew by about 500 MB in half an hour. The plugin now calls
`IDXGIDevice3::Trim()` on its own device and on ANGLE's once a minute while
frames are drawn. Memory then stayed level, with no dropped frames.

## mpv-0016: remember look-ups on a remote disc, and keep tokens out of logs

Opening a disc reads the same few tables and menu blocks many times. Every
step back was a new request, usually on a new connection, so over a slow
link most of the wait was repeats. `disc_io.c` now keeps the pieces it reads
after a jump (256 of 32 KiB, least recently used out first), shares them
between probing a disc and opening it for up to four hours, and moves a
connection that only looked something up rather than opening another.
Continuous playback isn't kept.

The app also sets `stream-lavf-o=initial_request_size=131072,short_seek_size=131072`
so FFmpeg's transport (Linux, Android) keeps those look-ups on one connection.

Two DVDs, 150 ms round trip and 20 Mbit/s (`tc netem`), engine only, straight to the film:

| | Before | After |
|---|---|---|
| Requests while opening, both discs | 61 | 19 (without the FFmpeg setting) |
| Disc 1 open | 14.0 s | 5.5-6.0 s |
| Disc 2 open | 12.2-12.5 s | 8.1-9.1 s |

Reading the title tables before the video starts was tried too and left out:
one disc opened sooner, but the other's film started later.

Values of `http-header-fields` are written to the log as `<hidden>`, and
curl's request trace is left out when there are custom headers.

## HDR subtitles and menus

`mpv-0017-...patch`: a 4K HDR disc's subtitles and menus are stored in the
colours of its video (PQ, BT.2020), but were drawn as sRGB: white came out as
a dull grey (158 of 255). They're converted, with SDR white at 203 cd/m².
Checked on a real HDR disc with a BD-J menu (subtitles, menu), and that an
ordinary Blu-ray's menu looks the same as before.

## libbluray-0001: Java menus of streamed discs on Java 19 to 23

Java 18 and later ignore a security manager set at run time unless it was
allowed on the command line. libbluray set its own through a private method:
that raised no error, but Java never used it. Two things came of it:

- a disc's program ran without its sandbox;
- its read checks also copy a streamed disc's small files to where Java can
  read them. Without them the program found no playlists and never drew its
  menu. (A disc in a local folder is read directly, so its menu worked.)

Java 19 to 23 are now started with `-Djava.security.manager=allow`. Java 9 to
11 would take that for a class name and 24 and later refuse to start with it,
so the JNI versions a JVM supports are asked for first. Java 24 and later have
no security manager at all and count as no Java.

It also checks that the security manager is really the one in use, and stops
if not: a disc's program never runs without the sandbox, whatever the Java. A
Java without its graphics part (`-headless`) is refused too, instead of
carrying on half set up.

When none of a title's programs can start, libbluray now reports it
(`BD_EVENT_ERROR`, `BD_ERROR_BDJ`) so the film can play without menus. If one
fails and another is still running, that comes after 10 s, and only if nothing
plays by then. A program that starts and then hangs isn't noticed.

After a jump, a playlist mark right at the new position now counts. libbluray
only looked for later ones, and a menu that waits for that mark before it
draws its buttons never got them (seen when going back from the film).

Discs get no network: every socket and URL permission is refused. BD-Live
services are gone, and a disc's program could reach the home network. On Linux
a disc's files are unpacked in the user's own cache folder
(`~/.cache/bluray/tmp`) instead of `/tmp`, which other users share.

Checked over http with a UHD disc's menu: Java 8 and 21 show it.

## mpv-0018: read ahead when look-ups go on

Opening a Blu-ray reads every playlist: a file's entry, then its contents,
from two places in turn, and every switch was a new request for 32 KiB. A jump
that goes on right after pieces that are already known now fetches as many
pieces as are known before it, up to 16 (512 KiB), so it doubles each time. A
jump to somewhere new still fetches one.

150 ms round trip, no rate limit, engine only:

| | Before | After |
|---|---|---|
| Blu-ray with 285 titles, film playing | 29.3 s | 11.3 s |
| Connections | 57 | 21 |
| A DVD, menu showing | 4.1 s | 4.1 s |

## mpv-0019: the bundled Java, and films without it

`--bluray-java-home` says which Java runs a disc's menus. BeamDisc sets it to
its own (`build/build_jre.sh`). When a disc's program can't run, mpv plays the
main title without menus; it used to stop near the first picture. Checked with
Java 25 and with a headless Java 21.

## mpv-0020: menus that can't run

`disc-menus-failed` says whether the disc has menus that can't run here, so
BeamDisc can say so when Top menu is pressed. `bluray-open` turns off once a
disc is really closed, a moment after mpv goes idle: BeamDisc waits for it
before it exits, so that a disc's unpacked files are removed.

## mpv-0021: load ahead with disc menus on

With menus on, mpv never reads ahead, not even in the film: it would run the
disc's program ahead of the picture. The disc reader now loads what comes next
itself, below the disc library: 4 MiB at first, at most 32 MiB. After a skip it
loads from the new position, and a skip into what's loaded needs no download.
A stop for the network lasts until `cache-pause-wait` seconds are loaded.

A film started from its menu, 36 Mbit/s disc, simulated 20 Mbit/s and 150 ms:

| | Before | After |
|---|---|---|
| Stops | 22 in 36 s | 3 in 52 s, each longer |

Checked with ASan/UBSan and TSan, skipping around a DVD, and with
`tests/mpv/test_hostile.sh`.

## mpv-0022: load ahead only over a slow connection, wait for the disc's program

- The loading of mpv-0021 now starts only once playback stopped for want of
  data and the disc reader spent at least a fifth of its time waiting. A fast
  connection is read just in time, as before mpv-0021. Files that the disc's
  program reads from its own threads are not taken for the film.
- A stop to load no longer sets the disc's playback rate. That call waits for
  the read in progress, and held up the whole player.
- When a clip ends and the disc's Java program hasn't started the next one yet,
  the file doesn't end for up to a minute. Before, that took about a second,
  and with `keep-open` the film then began paused on a black screen.

libbluray-0001 belongs to it: the clock of a Java program's player now follows
the playback time, at most 1 s ahead of it. It ran on while the film stopped to
load.

Checked with ASan/UBSan and TSan with the loader always on, skipping around a
DVD, also with a server that sends too little or changes the disc's size.

## mpv-0023: with disc menus, stop only if data is really missing

With menus on, the demuxer never reads ahead, so it always looked dry. Any brief
underrun of the sound or picture then became a stop of under a millisecond,
which paused and restarted both and disturbed their sync. Playback now stops
only if a read takes 0.25 s or longer, or if the loading of mpv-0021 is running
and hasn't got enough. An underrun alone still asks for that loading.

## mpv-0024: play a clip to its end before the disc's jump

The disc is read ahead of playback. When it moved on to the next clip, the
player did the resync seek at once and dropped what it hadn't shown yet: 0.8 s
of a clip's end, or 1.7 s with `vd-queue-enable`. It now waits until picture and
sound have played out, at most 3 s. A jump the viewer asked for (a button, Top
menu, another title) still happens at once.

The Linux app needs this because it now sets `vd-queue-enable`: copying 4K
pictures back from the graphics chip on the player's main thread starved the
sound.

libbluray-0001 also changed: after a jump, the clock of a Java program's player
ignored playback times more than 3 s from where it started. If the first one
came later than that, on a slow connection, it was never corrected and ran on by
the wall clock, so a disc could save a place to resume up to 30 s too far on. It
now accepts any time playback can have reached since the jump.

mpv-0024 has two exceptions to the wait: sound that hasn't started or has run
silent, and a still picture without sound, both count as finished. A disc's
short clips before a film otherwise ran into the 3 s limit.

## mpv-0025: load as usual when a disc plays without its menus

The check of mpv-0023 was meant for discs with their menus on. It also applied
to a film opened by itself (`disc-menu=no`), which then stuttered about once a
second on a slow connection instead of stopping until enough was loaded.

`cache-speed` was always 0 for discs, because demux_disc didn't pass on what its
inner demuxer read. The app needs it to suggest a quality.

## mpv-0026: remember look-ups for four hours

The memory of mpv-0016 was dropped a minute after the disc was closed. Going back
to the disc after watching its film converted for longer than that read all of
its tables again, which took up to half a minute on a disc with 285 titles.

## mpv-0027: play without menus when Java doesn't start

mpv-0019 waits for libbluray's error and plays the film without menus. When Java
didn't start at all, mpv gave up on the disc before reading that error.

## mpv-0028: set the number locale instead of refusing to start

mpv only starts while the process writes numbers with "." (the "C" locale). A
library can change that after the application set it, and the next player then
couldn't be created. mpv now sets it itself.

## libbluray-0002: switch toggle buttons when they are pressed

A HAVi toggle button turns on or off when it is actioned, before its listeners
are called. libbluray only called the listeners, so the button always stayed
off. Some discs close a panel (audio, subtitles, scenes) only if the button that
opened it is on: opened over the film, that panel could never be closed again,
and its button wasn't shown as pressed.

The key press now goes through the component's own `processHActionEvent`, as the
specification has it, and a toggle button switches there. In a group the others
turn off, and with forced selection the one that is on stays on.

## libbluray-0003: start Java with a small heap

libbluray started Java with a fixed heap of 256 MB. A heap that begins at its
full size is filled before much is collected. It now starts at 16 MB, with the
same limit, and with the serial collector, which has no threads and tables of
its own. After 30 changes between a UHD menu and its film the heap held 63 MB
instead of 103, and was no slower.

## libbluray-0004: 32-bit Android: make sure there is room for Java

Java's heap has to be in one piece, and a 32-bit app has little address space
left. Java ends the whole process when it can't get it. The room is now looked
for first: 256 MB for the heap, or 128, or else the disc plays without menus.

## libbluray-0005: keep the number locale when Java starts

On Linux, Java sets the process's locale from the environment. After a
Blu-ray's Java menus the application read and wrote numbers in the user's own
format: opening another disc crashed it, and where decimals are written with a
comma the video shaders were broken (a plain blue picture). libbluray now puts
the number locale back once Java has started.

## mpv-0029: hand over the next frame early

`--video-timing-offset` can't make mpv hand over a frame before the one before
it is due. `--video-release-offset` lets go of that one earlier, for an
application that takes frames ahead of time and shows them itself.

## mpv-0030: a film that follows a single still

mpv takes a video with one lone picture at time 0 for an image, and keeps to
that. A DVD can open on such a still and go straight on to the film, which then
played without a clock: no position, no resume, no skipping from where you are.
The mark is now dropped when the disc jumps on.

## libdvdnav-0004: play on without a damaged NAV packet

A DVD's film is cut into short units that each begin with a NAV packet. When one
was unreadable, libdvdnav gave up, and playback jumped to the end of the film.
The picture and sound after it are usually intact, so they are now handed out as
they come until the next good NAV packet or the end of the cell. It still gives
up after 32 MB without one, and in a part with several camera angles.

## mpv-0031: forced subtitles while subtitles are off

A Blu-ray can mark single subtitles as forced: a sign or a few words in another
language, to be shown even with subtitles off. While the disc's menus are in
charge and it has subtitles off, mpv now keeps the disc's chosen subtitle stream
and shows only those marked (`--sub-forced-events-only`). Choosing a subtitle
track shows them all again. Tested with a small made-up disc.

## libbluray-0006: the size of 4K video for Java menus

A missing `break` meant that a disc's Java program asking for the size of a
3840x2160 video was told there was none.

## mpv-0032 and libbluray-0007: picture-in-picture

A Blu-ray can carry a second, small video with its own sound in the same stream
as the film. `disc-pip` turns it on and off, the disc's own menus can do so too,
and `disc-pip-available` tells whether the playing title has one.

- The small video is decoded in software and drawn as an overlay below the
  subtitles and menus. The film's own decoding doesn't change.
- libbluray read the position, size and "dark is see-through" level from the
  playlist but had no call to get them: `bd_get_pip_placements()`.
- Its sound is mixed into the film's, which goes down while there is some.
- Turning it on reads again from the current position, since what is buffered
  came without it.

Not covered: small videos that the disc keeps in a separate file, and a place
or size that a Java program sets by itself. Tested with one disc.

### mpv-0033 and libbluray-0008: a disc's own picture-in-picture switch

- **libbluray-0008** splits the Java `PiPControl` from the `AsynchronousPiPControl`. They were
  one object, and a disc that wants the first but not the second found neither, so its own
  picture-in-picture switch did nothing.
- **mpv-0033** stops a small badge that a disc's Java program keeps over the film from counting as a
  menu. The film was treated as a menu for as long as it played: no player controls, chapters or
  subtitles. An overlay is a badge if all that shows of it fits a box of 5% of the picture and a
  main title longer than 20 minutes is playing. `disc-badge` tells the player about it.
- Tested on a disc with both: its menu's switch and its badge turn the video on and off.

### mpv-0034: telling when there is something to see

- With picture-in-picture off, the small video's packets are now still read, and one picture per
  group is decoded to see whether it is more than black. `disc-pip-showing` tells the player, which
  can then offer it.
- `disc-badge-box` is where a disc's own badge is, in parts of the picture, so that it can be tapped.

## mpv-0035 and libbluray-0009: text subtitles

A Blu-ray can carry subtitles as text, each language in a small file of its own, with fonts from the
disc. All of them have the same stream number, so mpv listed a single track that showed nothing.

- **libbluray-0009** adds `bd_get_text_subtitle()`: the lines of one clip as ASS events with the
  disc's own font, size, colours, outline and place, and the font files. libbluray's own drawing of
  them has no smooth edges and no outline.
- **mpv-0035** lists each as a track and delivers its lines as the film gets to them. The size,
  position and colour settings for picture subtitles apply to these as well, and so do lines that a
  disc marks as always shown.
- The text and fonts come from the disc and aren't trusted: characters that ASS would take for
  commands are escaped. Both parsers were run on randomly damaged input under ASan and UBSan.

Not covered: text that isn't UTF-8 or UTF-16, text written from top to bottom or right to left by
the disc's own layout setting, and changes of position or colour during a line. Tested with one disc.

## mpv-0036 and libbluray-0010: camera angles, and images in Java menus

- Choosing another angle did nothing on a disc where the angles are only at some scenes.
  **mpv-0036** tells libbluray before the seek that follows, and **libbluray-0010** takes the new
  angle up at the next clip if the current one has no place left to change.
- A Java menu could hang while loading, now and then. libbluray reported some images as broken right
  after they had loaded, if the disc's program checked them a moment later. Also in libbluray-0010.

## mpv-0037 and libbluray-0011: the film in a small frame of a Java menu

A menu opened over the film can shrink the film into a frame on its page. libbluray only remembered
the size, so the film stayed as it was and a corner of it showed in the frame.

- **libbluray-0011** adds `bd_register_video_area_proc()`, which tells the player the place on the
  screen and the part of the video to show there. The values come from the disc and are limited.
- **mpv-0037** draws the video there. The menu and the subtitles stay in place. It ends with the
  disc's player or title.

Tested with one disc.

## mpv-0043 and libbluray-0014: menus made of stills

Some Blu-ray pages are slideshows: a held picture for each choice, and buttons that have no pictures
of their own. Such a page opened on the wrong picture and then took no keys.

- **libbluray-0014** lets invisible buttons take keys, and ends a still where the next picture
  starts. A picture that began exactly at the still's OUT time was shown instead of it, and its
  buttons were loaded too.
- **mpv-0043** counts such a page as a menu, and shows the next still when moving forward as well.

Invisible buttons have no known size, so the mouse can't point at them: use the arrow keys and
Enter.

## mpv-0042 and libbluray-0013: the mouse in Blu-ray menus

A Java menu usually listens only to the arrow keys, so the mouse did nothing there.

- **libbluray-0013** presses an arrow key and looks at which part of the menu changed. That is where the
  highlight went. It remembers the places, steers the highlight to the mouse and presses Enter only when
  the highlight is under the click. A page that changes a lot is learned afresh. Keys pressed by the
  viewer stop it at once. A menu with mouse support of its own gets the mouse events instead.
- In other menus a button can be just a line under a word that is part of the video. The word now counts too.
- **mpv-0042** reports a button under the mouse in Java menus, once it has been found.

Tested on Windows with two Java menus and two others.

## mpv-0041: the small video in step with the film

Picture-in-picture looked slower than it is. Its pictures were swapped whenever the player woke up,
up to 50 ms before the film's frame was drawn: some were never seen, others stayed too long. The
pictures around the current time now wait where the overlays are drawn, and each frame of the film
gets the one for its time. A small video with more pictures than the film (30 against 24 a second)
gets redraws in between. For those the film's frames are taken later than usual, since nothing can be
redrawn from when one is taken until it's shown.

Tested on Windows by logging what was drawn for ten seconds: 24 a second on a Blu-ray and 30 on an
HD DVD, none left out.

## mpv-0040: a small video over the film, where the app wants it

An HD DVD can carry a second, small video beside the film, and the disc's own program says when and
where to show it. BeamDisc runs that program itself, so mpv has to be told: `disc-pip-place` takes
"x y scale crop_x crop_y crop_w crop_h opacity" on a screen of 1920x1080 and shows the file's second
video there, in step with the film and below its subtitles. Empty shows none, and it ends with the
file. Numbers are checked and limited. It uses what mpv-0032 does for Blu-rays.

Tested with one disc, whose second video is H.264. The second video's own sound isn't mixed in.

## mpv-0039: text subtitles without a font after a seek

A Blu-ray's text subtitles bring their own font, sent with the first line. A seek soon after they
were chosen threw that line away, and the font with it: without a system font to fall back on, as
on Android, no text was drawn. The font now goes with the first line after each seek too; the
decoder already leaves out a font it has.

## mpv-0038 and libbluray-0012: Blu-ray 3D

A 3D Blu-ray has the film as usual, and what differs for the second eye (H.264 MVC) in a stream of
its own, in other files. FFmpeg can't decode that part.

- **libbluray-0012** finds those files through the playlist and gives the second eye's part of a
  picture by its decoding time, reading beside the playback. Sizes from the disc are checked and
  limited.
- **mpv-0038** puts that part behind the film's in each packet, so seeking and caching stay in
  step, and decodes both with [edge264-mvc](https://github.com/jens-duttke/edge264-mvc) on the
  processor. `--disc-3d` is `no` (the default), `sbs`, `tab`, `sbs-full` or `red-cyan`,
  `--disc-3d-swap` swaps the eyes, and `disc-3d-available` tells whether what plays is in 3D.
  Menus and subtitles are drawn once for each eye, without a depth of their own, and a menu can be
  pointed at in either. With 3D off, nothing of this is read or decoded.

Tested with one disc: the film's pictures were identical to FFmpeg's. The 3D effect wasn't checked
on a 3D screen.

## mpv-0044: warnings stored as one picture

Some Blu-rays keep each warning as a playlist with a single picture in it: ten
seconds long, but only one frame to read. That frame was read at once, and the
disc went straight on to the next screen, so several flashed by. The disc's
program is now held at the end of such a playlist (one that needs under 4 Mbit/s
for its length) until its time is over. Pausing pauses the wait too, and a
skip or any key the disc gets ends it. A new property, `disc-still`, is true
meanwhile, so that a player doesn't take the wait for loading.

Tested: four warnings in a row on such a disc each stay for the length the
disc gives (10, 10, 5 and 10 seconds), skipping and pausing in one, and the
menus of other discs.

## mpv-0045: where a disc's program saves

Blu-ray Java programs can save bookmarks, settings and scores. libbluray keeps
these in one folder for everyone on the computer. `bluray-saves-dir` names
another, in which `ada` (the program's own files) and `buda` (what belongs to
the disc) are made. BeamDisc gives each profile its own and keeps it in step
with the server. The sandbox is as before: a disc's program can only reach
these two folders and the disc.

## mpv-0046: the right names for a disc's tracks

A track kept the language of the first clip that was opened, often a menu or a
trailer. In the film the same stream can be another language, so a list could
name one subtitle wrongly. The details are asked for again whenever another
title starts.

## mpv-0047: timed stills inside playlists

A playlist can also hold its last picture for a set time. Those were passed
over at once too, which is how warnings flashed by. They now stay for the
length the disc gives. Pausing and skipping work as with mpv-0044.

## libbluray-0015: the mouse in more menus

The first version of the mouse support (libbluray-0013) got lost in menus with
lists that slide, boxes that open beside a list, or descriptions that change
with every step.

- The picture is held while the search is on, so nothing is seen flickering.
- An arrow that opened another part of the menu is taken back.
- A click on a word in a list that slides is followed to where the word went.
- In menus without Java, helper buttons nobody can see and pieces of the
  background no longer take the mouse.

A disc's program doesn't say where its buttons are: most draw them on their
own, with names removed from the program. So they are found by watching what
the arrow keys change. The first move on a new page can take two or three
seconds; after that it is quick.

Tested with five Java menus and one other.

## mpv-0048: a DVD's forced subtitles

With subtitles off, a player still shows what a disc marks as forced, such as
signs or lines in another language. There are two ways a DVD does that:
pictures marked inside an ordinary track, or a track of its own for a dubbed
language, where nothing is marked and all of it is meant. Both are shown now.

Tested on two DVDs with a track of its own. No disc with marked pictures
inside an ordinary track was found among 60, so that way is untested.

## mpv-0049: the sounds of a menu

A Blu-ray can have short sounds for moving and choosing in its menus. They're
in a file of their own, and nothing played them. The property `disc-sound` now
hands each one out as a WAV file when the disc asks for it, for the app to
play over whatever else is heard. Lengths are limited, and the data is the
disc's own PCM.

## mpv-0050: the sound of an HD DVD's small video

It's a stream of its own next to the film's. It is mixed in the same way as a
Blu-ray's (mpv-0032), only while the small video can be seen. Recorded from
the speakers, it matches the stream played alone, in time to about 10 ms.

## ffmpeg-0006 and mpv-0051: Super Video CD subtitles

Subtitles on a Super Video CD ("Overlay Graphics and Text") are small pictures
in a stream of their own, up to four languages. FFmpeg didn't know them: the
demuxer now puts their parts together, and a new decoder draws them.

The format was never published, so this follows the descriptions people made
from discs. They disagree on the order of the two colour values; the order
used here is a DVD's (Cr, then Cb). If a real disc's subtitles have red and
blue swapped, that's why.

No disc with such subtitles was at hand. It was tested with one made for it:
34 subtitles in two languages come out pixel for pixel as they went in, at the
right time and place. 40 damaged copies of it were read without a crash.
Sizes are limited to the picture's, and a missing part drops the subtitle.
The subtitles of China Video Discs are another format, which isn't supported.

## mpv-0052: switching tracks after a seek

Turning on subtitles on an HD DVD or a Video CD after a seek showed nothing
until the film had passed what was already loaded. mpv reads that part again
when a track is switched, but gave up on it when two frames of sound had the
same time, which is common in these files after a seek. It no longer does.

## media_kit-0002: screenshots on 32-bit devices

`Player.screenshot` always failed on 32-bit Android: the bindings declared
C's `size_t` as 64 bits, so the picture's length was read together with what
follows it in memory and refused as out of range. It is now as large as the
device makes it. The command's argument list was also given too little
memory and no null pointer at its end, which the call requires.

Tested on a 32-bit build in the Android emulator: a DVD's jacket picture,
which is read this way, now shows.
