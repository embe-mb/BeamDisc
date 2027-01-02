# Third-party software

BeamDisc is licensed under the GNU General Public License, version 3 or
later (see `LICENSE`). The server is entirely BeamDisc's own code; the
converter next to it, `beamdisc-ffmpeg`, is FFmpeg (below). The
client bundles the libraries below; with them, the client as distributed is
offered under GPL-3.0-or-later.

## Built from source with BeamDisc patches

`build/fetch_sources.sh` downloads these exact versions and applies the
patches in `patches/`. Each release also carries a source archive.

| Component | Version | License | Patches |
|---|---|---|---|
| [mpv](https://mpv.io) (as libmpv) | 0.42.0 | GPL-2.0-or-later (GPL build) | `patches/mpv-*.patch` |
| [FFmpeg](https://ffmpeg.org) libavcodec | 9.1 | GPL-3.0-or-later (`--enable-gpl --enable-version3`) | `patches/ffmpeg-0001-*.patch` |
| [libdvdnav](https://code.videolan.org/videolan/libdvdnav) | commit `8147ccd3` | GPL-2.0-or-later | `patches/libdvdnav-0001-*.patch` |
| [libdvdread](https://code.videolan.org/videolan/libdvdread) | 7.1.1 | GPL-2.0-or-later | none (built without libdvdcss) |
| [libbluray](https://code.videolan.org/videolan/libbluray) and its BD-J jars | 1.5.2 | LGPL-2.1-or-later | `patches/libbluray-*.patch` |
| [libudfread](https://code.videolan.org/videolan/libudfread) (inside libbluray) | commit `139a2194` | LGPL-2.1-or-later | none |
| [edge264-mvc](https://github.com/jens-duttke/edge264-mvc) (inside libmpv, 3D Blu-rays) | commit `825f8a5a` | BSD-3-Clause (text below) | none |
| [QuickJS-NG](https://github.com/quickjs-ng/quickjs) (HD DVD menus) | 0.19.0 | MIT (text below) | none |
| [PDFium](https://pdfium.googlesource.com/pdfium) (PDFs on DVDs), as built by [pdfium-binaries](https://github.com/bblanchon/pdfium-binaries) | chromium/8244 | BSD-3-Clause and Apache-2.0, with further libraries (all texts in `client/assets/licenses/pdfium.txt`) | none |
| [pdfrx](https://github.com/espresso3389/pdfrx) (Flutter plugin) | 3.9.2 | MIT | none |
| [libplacebo](https://code.videolan.org/videolan/libplacebo) (Linux build) | 7.387.0 | LGPL-2.1-or-later | none |
| [SDL](https://libsdl.org) (Linux build, gamepads) | 3.4.22 | Zlib | none |
| [FreeType](https://freetype.org) (Android build) | 2.13.3 | FTL or GPL-2.0-or-later (used under GPL-2.0-or-later) | none |
| [FriBidi](https://github.com/fribidi/fribidi) (Android build) | 1.0.16 | LGPL-2.1-or-later | none |
| [HarfBuzz](https://harfbuzz.github.io) (Android build) | 11.2.1 | MIT | none |
| [libass](https://github.com/libass/libass) (Android build) | 0.17.4 | ISC | none |
| [media_kit_video](https://github.com/media-kit/media-kit) (Flutter plugin, in `client/third_party`) | 2.0.1 | MIT | `patches/media_kit_video-0001-*.patch` (media-kit pull request #1466), `patches/media_kit_video-0002-*.patch` |
| [media_kit_libs_android_video](https://github.com/media-kit/media-kit) (Flutter plugin, in `client/third_party`) | 1.3.8 | MIT | takes BeamDisc's libmpv instead of downloading the stock one |

## The server's converter

`beamdisc-ffmpeg` is a small build of [FFmpeg](https://ffmpeg.org) 9.1, made by
`build/ffmpeg/build.sh` without any GPL parts: LGPL-2.1-or-later. It is a
separate program that the server runs to convert Blu-rays. It is built with
[nv-codec-headers](https://github.com/FFmpeg/nv-codec-headers) 13.0.19.0 (MIT)
and uses the graphics driver's own encoder. Its source is in the release's
third-party source archive.

## Java

The Windows and Linux clients carry a cut-down Java 21 for Blu-ray Java
menus: parts of [Eclipse Temurin](https://adoptium.net) 21.0.13.1+2, put
together unchanged by `build/build_jre.sh`. OpenJDK is licensed under
GPL-2.0 with the Classpath Exception; its notices and those of the libraries
inside it are in the client's `jre/legal` folder (`lib/jre/legal` on Linux).
Each release carries its source.

The Android clients carry a cut-down OpenJDK 21.0.13.1 for the same
use, under the same license, built by `build/android/java` with the patches
there. Many of them come from
[Termux](https://github.com/termux/termux-packages), under OpenJDK's own
license. Its notices are in the APK's `assets/java.zip`, under `java/legal`.

## Shader

The scaling shaders in `client/assets/shaders`, for the "Best" DVD picture
quality, are from [mpv-prescalers](https://github.com/bjin/mpv-prescalers)
(commit `b3f0a59d68f33b7162051ea5970a5169558f0ea2`), LGPL-3.0-or-later,
unmodified. Their license is next to them.

`patches/libdvdcss-0001-*.patch` is a fix offered upstream. BeamDisc does not
ship libdvdcss.

## Caption fonts

The client's closed captions can be shown in these fonts, all under the SIL
Open Font License 1.1. They are unchanged, from the Google Fonts repository;
each licence is beside its font in `client/assets/fonts` and on the app's
licenses page: Cousine, Courier Prime, PT Serif, PT Sans, Comic Neue, Damion,
Alegreya Sans SC.

The language flags in `client/assets/flags` are from flag-icons (https://github.com/lipis/flag-icons),
under the MIT license in `client/assets/flags/LICENSE`.

## TheDiscDB

When it's turned on, names of extras and tracks come from TheDiscDB
(https://thediscdb.com), whose data is under the MIT license
(https://github.com/TheDiscDb/data). None of it is included in BeamDisc.

## Dart and Flutter packages

Flutter, media_kit and the other Dart packages are listed with their
licenses in the app: Settings › About › Licenses.

## Windows client: bundled DLLs

Generated with `build/win/notice.sh`. MSYS2 packages come from
<https://packages.msys2.org>; their sources are at
<https://github.com/msys2/MINGW-packages> and in each release's source archive.

| File | From | Version | License |
|---|---|---|---|
| avcodec-63.dll | FFmpeg 9.1 libavcodec + BeamDisc patch (MSYS2 configuration) | built from source | GPL-3.0-or-later |
| avdevice-63.dll | MSYS2 ffmpeg | 9.1-2 | GPL-3.0-or-later |
| avfilter-12.dll | MSYS2 ffmpeg | 9.1-2 | GPL-3.0-or-later |
| avformat-63.dll | MSYS2 ffmpeg | 9.1-2 | GPL-3.0-or-later |
| avutil-61.dll | MSYS2 ffmpeg | 9.1-2 | GPL-3.0-or-later |
| d3dcompiler_47.dll | Microsoft Direct3D shader compiler, redistributable (media_kit) | | Microsoft redistributable |
| flutter_windows.dll | Flutter engine | | BSD-3-Clause |
| ggml-1.dll | MSYS2 ggml | 1.2.0-1 | MIT |
| ggml-base-1.dll | MSYS2 ggml | 1.2.0-1 | MIT |
| libaom.dll | MSYS2 aom | 3.15.3-1 | BSD-2-Clause |
| libarchive-13.dll | MSYS2 libarchive | 3.8.11-3 | BSD-2-Clause |
| libass-9.dll | MSYS2 libass | 0.17.5-1 | ISC |
| libb2-1.dll | MSYS2 libb2 | 0.98.1-3 | CC0-1.0 |
| libbluray-4.dll | libbluray 1.5.2 | built from source | LGPL-2.1-or-later |
| libbrotlicommon.dll | MSYS2 brotli | 1.2.1-1 | MIT |
| libbrotlidec.dll | MSYS2 brotli | 1.2.1-1 | MIT |
| libbrotlienc.dll | MSYS2 brotli | 1.2.1-1 | MIT |
| libbz2-1.dll | MSYS2 bzip2 | 1.0.8-4 | bzip2-1.0.6 |
| libcaca-0.dll | MSYS2 libcaca | 0.99.beta20-8 | LGPL |
| libcairo-2.dll | MSYS2 cairo | 1.18.6-2 | LGPL-2.1-or-later OR MPL-1.1 |
| libcairo-gobject-2.dll | MSYS2 cairo | 1.18.6-2 | LGPL-2.1-or-later OR MPL-1.1 |
| libcrypto-4-x64.dll | MSYS2 openssl | 4.1.1-2 | Apache-2.0 |
| libcurl-4.dll | MSYS2 curl | 8.23.0-3 | MIT |
| libdatrie-1.dll | MSYS2 libdatrie | 0.2.14-1 | LGPL |
| libdav1d-7.dll | MSYS2 dav1d | 1.5.5-1 | BSD-2-Clause |
| libdeflate.dll | MSYS2 libdeflate | 1.27-1 | MIT |
| libdovi.dll | MSYS2 libdovi | 3.4.0-1 | MIT |
| libdvdnav-4.dll | libdvdnav (pinned commit) + BeamDisc patch | built from source | GPL-2.0-or-later |
| libdvdread-8.dll | libdvdread 7.1.1 | built from source | GPL-2.0-or-later |
| libEGL.dll | ANGLE (media_kit) | | BSD-3-Clause |
| libexpat-1.dll | MSYS2 expat | 2.11.0-1 | MIT |
| libffi-8.dll | MSYS2 libffi | 3.8.3-1 | MIT |
| libfftw3-3.dll | MSYS2 fftw | 3.3.11-2 | GPL-2.0-or-later |
| libfontconfig-1.dll | MSYS2 fontconfig | 2.18.4-1 | HPND (fontconfig license) |
| libfreetype-6.dll | MSYS2 freetype | 2.15.0-1 | GPL-2.0-or-later OR FTL |
| libfribidi-0.dll | MSYS2 fribidi | 1.0.18-1 | LGPL-2.1-or-later |
| libgcc_s_seh-1.dll | MSYS2 libgcc | 16.2.0-7 | GPL-3.0-or-later WITH GCC-exception-3.1 AND GFDL-1.3-or-later |
| libgdk_pixbuf-2.0-0.dll | MSYS2 gdk-pixbuf2 | 2.44.8-1 | LGPL-2.1-or-later |
| libgio-2.0-0.dll | MSYS2 glib2 | 2.90.2-1 | LGPL-2.1-or-later |
| libGLESv2.dll | ANGLE (media_kit) | | BSD-3-Clause |
| libglib-2.0-0.dll | MSYS2 glib2 | 2.90.2-1 | LGPL-2.1-or-later |
| libgme.dll | MSYS2 libgme | 0.6.6-1 | LGPL-2.1-or-later |
| libgmodule-2.0-0.dll | MSYS2 glib2 | 2.90.2-1 | LGPL-2.1-or-later |
| libgmp-10.dll | MSYS2 gmp | 6.3.0-2 | LGPL3 GPL |
| libgnutls-30.dll | MSYS2 gnutls | 3.8.14-1 | GPL-3.0-or-later LGPL-2.1-or-later |
| libgobject-2.0-0.dll | MSYS2 glib2 | 2.90.2-1 | LGPL-2.1-or-later |
| libgomp-1.dll | MSYS2 libgomp | 16.2.0-7 | GPL-3.0-or-later WITH GCC-exception-3.1 AND GFDL-1.3-or-later |
| libgraphite2.dll | MSYS2 graphite2 | 1.3.15-1 | LGPL-2.1-or-later |
| libgsm.dll | MSYS2 gsm | 1.0.24-1 | TU Berlin GSM license (permissive) |
| libharfbuzz-0.dll | MSYS2 harfbuzz | 15.2.0-1 | MIT |
| libhogweed-7.dll | MSYS2 nettle | 4.0-1 | GPL-2.0-or-later LGPL-3.0-or-later |
| libhwy.dll | MSYS2 highway | 1.4.0-3 | Apache-2.0 |
| libiconv-2.dll | MSYS2 libiconv | 1.19.1-1 | LGPL-2.1-or-later documentation:GPL-3.0-or-later |
| libidn2-0.dll | MSYS2 libidn2 | 2.3.8-5 | GPL-2.0-or-later LGPL-3.0-or-later |
| libintl-8.dll | MSYS2 gettext-runtime | 1.0-1 | GPL-3.0-or-later AND LGPL-2.1-or-later |
| libjbig-0.dll | MSYS2 jbigkit | 2.1-6 | GPL-2.0 |
| libjpeg-8.dll | MSYS2 libjpeg-turbo | 3.2.1-1 | IJG AND BSD-3-Clause AND Zlib |
| libjxl.dll | MSYS2 libjxl | 0.13.0-1 | BSD-3-Clause |
| libjxl_cms.dll | MSYS2 libjxl | 0.13.0-1 | BSD-3-Clause |
| libjxl_threads.dll | MSYS2 libjxl | 0.13.0-1 | BSD-3-Clause |
| liblc3-1.dll | MSYS2 liblc3 | 1.1.3-1 | Apache-2.0 |
| liblcms2-2.dll | MSYS2 lcms2 | 2.20-1 | MIT AND GPL-3.0-or-later |
| libLerc.dll | MSYS2 lerc | 4.1.1-1 | Apache-2.0 |
| liblz4.dll | MSYS2 lz4 | 1.11.1-2 | BSD-2-Clause AND GPL-2.0-or-later |
| liblzma-5.dll | MSYS2 xz | 5.8.5-1 | 0BSD AND LGPL-2.1-or-later AND GPL-2.0-or-later |
| libmodplug-1.dll | MSYS2 libmodplug | 0.8.9.2-1 | PublicDomain |
| libmp3lame-0.dll | MSYS2 lame | 4.0-1 | LGPL |
| libmpg123-0.dll | MSYS2 mpg123 | 1.33.7-2 | LGPL-2.1-or-later |
| libmpv-2.dll | mpv 0.42.0 + BeamDisc patches | built from source | GPL-2.0-or-later |
| libnettle-9.dll | MSYS2 nettle | 4.0-1 | GPL-2.0-or-later LGPL-3.0-or-later |
| libnghttp2-14.dll | MSYS2 nghttp2 | 1.71.0-1 | MIT |
| libnghttp3-9.dll | MSYS2 nghttp3 | 1.19.0-1 | MIT |
| libngtcp2_crypto_ossl-0.dll | MSYS2 ngtcp2 | 1.26.0-3 | MIT |
| libngtcp2-16.dll | MSYS2 ngtcp2 | 1.26.0-3 | MIT |
| libogg-0.dll | MSYS2 libogg | 1.3.6-1 | BSD-3-Clause |
| libopenal-1.dll | MSYS2 openal | 1.25.2-1 | GPL-2.0-or-later |
| libopencore-amrnb-0.dll | MSYS2 opencore-amr | 0.1.6-1 | Apache |
| libopencore-amrwb-0.dll | MSYS2 opencore-amr | 0.1.6-1 | Apache |
| libopenjp2-7.dll | MSYS2 openjpeg2 | 2.5.4-2 | BSD-2-Clause |
| libopus-0.dll | MSYS2 opus | 1.6.1-2 | BSD-3-Clause |
| libp11-kit-0.dll | MSYS2 p11-kit | 0.26.6-1 | BSD-3-Clause |
| libpango-1.0-0.dll | MSYS2 pango | 1.59.0-1 | LGPL-2.1 |
| libpangocairo-1.0-0.dll | MSYS2 pango | 1.59.0-1 | LGPL-2.1 |
| libpangoft2-1.0-0.dll | MSYS2 pango | 1.59.0-1 | LGPL-2.1 |
| libpangowin32-1.0-0.dll | MSYS2 pango | 1.59.0-1 | LGPL-2.1 |
| libpcre2-8-0.dll | MSYS2 pcre2 | 10.49-2 | BSD-3-Clause |
| libpixman-1-0.dll | MSYS2 pixman | 0.46.4-3 | MIT |
| libplacebo-387.dll | MSYS2 libplacebo | 7.387.0-1 | LGPL2.1 |
| libpng16-16.dll | MSYS2 libpng | 1.6.59-2 | libpng-2.0 |
| libpsl-5.dll | MSYS2 libpsl | 0.23.3-1 | MIT |
| librav1e.dll | MSYS2 rav1e | 0.8.1-1 | BSD-2-Clause |
| librsvg-2-2.dll | MSYS2 librsvg | 2.63.4-1 | LGPL-2.1-or-later |
| librtmp-1.dll | MSYS2 rtmpdump | 2.6-2 | GPL-2.0-or-later LGPL-2.1-or-later |
| librubberband-3.dll | MSYS2 rubberband | 4.0.0-1 | GPL-2.0-or-later |
| libsamplerate-0.dll | MSYS2 libsamplerate | 0.2.2-1 | BSD-2-Clause |
| libshaderc_shared.dll | MSYS2 shaderc | 2026.4-1 | Apache-2.0 |
| libsharpyuv-0.dll | MSYS2 libwebp | 1.6.0-1 | BSD-3-Clause |
| libsoxr.dll | MSYS2 libsoxr | 0.1.3-6 | LGPL-2.1-or-later |
| libspeex-1.dll | MSYS2 speex | 1.2.1-1 | BSD |
| libspirv-cross-c-shared.dll | MSYS2 spirv-cross | 1~1.4.363.0-1 | Apache-2.0 |
| libsrt.dll | MSYS2 srt | 1.5.7-2 | MPL-2.0 |
| libssh.dll | MSYS2 libssh | 0.12.2-2 | LGPL-2.1-or-later |
| libssh2-1.dll | MSYS2 libssh2 | 1.11.1-4 | BSD-3-Clause |
| libssl-4-x64.dll | MSYS2 openssl | 4.1.1-2 | Apache-2.0 |
| libstdc++-6.dll | MSYS2 libstdc++ | 16.2.0-7 | GPL-3.0-or-later WITH GCC-exception-3.1 AND GFDL-1.3-or-later |
| libSvtAv1Enc-4.dll | MSYS2 svt-av1 | 4.3.1-1 | BSD-3-Clause-Clear |
| libtasn1-6.dll | MSYS2 libtasn1 | 4.21.0-2 | GPL-3.0-or-later AND LGPL-2.1-or-later |
| libthai-0.dll | MSYS2 libthai | 0.1.30-1 | LGPL-2.1-or-later |
| libtheoradec-2.dll | MSYS2 libtheora | 1.2.0-2 | BSD-3-Clause |
| libtheoraenc-2.dll | MSYS2 libtheora | 1.2.0-2 | BSD-3-Clause |
| libtiff-6.dll | MSYS2 libtiff | 4.7.2-2 | MIT |
| libuchardet.dll | MSYS2 uchardet | 0.0.8-2 | MPL-1.1 |
| libunibreak-7.dll | MSYS2 libunibreak | 7.0-1 | Zlib |
| libunistring-5.dll | MSYS2 libunistring | 1.5-1 | LGPL-3.0-or-later OR GPL-3.0-or-later |
| libva.dll | MSYS2 libva | 2.24.1-1 | MIT |
| libva_win32.dll | MSYS2 libva | 2.24.1-1 | MIT |
| libvidstab.dll | MSYS2 vid.stab | 1.1.2-1 | GPL-2.0-or-later |
| libvorbis-0.dll | MSYS2 libvorbis | 1.3.7-3 | BSD-3-Clause |
| libvorbisenc-2.dll | MSYS2 libvorbis | 1.3.7-3 | BSD-3-Clause |
| libvpl-2.dll | MSYS2 libvpl | 2.17.0-1 | MIT |
| libvpx-1.dll | MSYS2 libvpx | 1.17.0-1 | BSD-3-Clause |
| libwebp-7.dll | MSYS2 libwebp | 1.6.0-1 | BSD-3-Clause |
| libwebpmux-3.dll | MSYS2 libwebp | 1.6.0-1 | BSD-3-Clause |
| libwhisper-1.dll | MSYS2 whisper.cpp | 1~1.9.6.r184.g197887742-1 | MIT |
| libwinpthread-1.dll | MSYS2 libwinpthread | 14.0.0.r777.g38da246f8-1 | MIT AND BSD-3-Clause |
| libx264-165.dll | MSYS2 libx264 | 0.165.r3222.b35605a-3 | GPL-2.0-or-later |
| libx265-217.dll | MSYS2 x265 | 4.3-1 | GPL |
| libxml2-16.dll | MSYS2 libxml2 | 2.15.4-3 | MIT |
| libz-1.dll | MSYS2 zlib | 1.4-2 | Zlib |
| libzimg-2.dll | MSYS2 zimg | 3.0.6-3 | WTFPL |
| libzstd.dll | MSYS2 zstd | 1.6.0-1 | BSD-3-Clause OR GPL-2.0-or-later |
| libzvbi-0.dll | MSYS2 zvbi | 0.2.46-1 | GPL-2.0-or-later AND BSD-2-Clause AND LGPL-2.1-or-later AND MIT |
| media_kit_libs_windows_video_plugin.dll | media_kit | | MIT |
| media_kit_video_plugin.dll | media_kit | | MIT |
| swresample-7.dll | MSYS2 ffmpeg | 9.1-2 | GPL-3.0-or-later |
| swscale-10.dll | MSYS2 ffmpeg | 9.1-2 | GPL-3.0-or-later |
| vk_swiftshader.dll | SwiftShader (media_kit) | | Apache-2.0 |
| vulkan-1.dll | MSYS2 vulkan-loader | 1~1.4.363.0-1 | Apache-2.0 |
| xvidcore.dll | MSYS2 xvidcore | 1.3.7-5 | GPL |
| zlib1.dll | MSYS2 zlib | 1.4-2 | Zlib |
| msvcp140.dll | Microsoft Visual C++ runtime | | Microsoft redistributable |
| vcruntime140.dll | Microsoft Visual C++ runtime | | Microsoft redistributable |
| vcruntime140_1.dll | Microsoft Visual C++ runtime | | Microsoft redistributable |

## Linux client: bundled libraries

Built from source as above: libmpv, the FFmpeg libraries (9.1, GPL-3.0-or-later),
libdvdnav, libdvdread, libbluray, libplacebo, SDL. Taken from Ubuntu 24.04
(sources at <https://packages.ubuntu.com>): libass (ISC), libdisplay-info
(MIT), ICU (Unicode-3.0), libjpeg-turbo (IJG, BSD-3-Clause, Zlib), Little CMS
(MIT), libunibreak (Zlib), libxml2 (MIT). The Flutter engine (BSD-3-Clause)
and the media_kit plugins (MIT) are listed in the app.

## Format names

DVD, Blu-ray, Ultra HD Blu-ray, Dolby, Dolby Digital, Dolby TrueHD, Dolby
Atmos, Dolby Vision, DTS, DTS-HD, DTS:X, HDR10+ and similar names are
trademarks of their owners. BeamDisc uses them only as words, to say what a
disc holds. It isn't made, licensed or endorsed by any of them, and its
badges are its own design, not their logos.

## QuickJS-NG's license

The MIT License (MIT)
 
Copyright (c) 2017-2026 Fabrice Bellard
Copyright (c) 2017-2024 Charlie Gordon
Copyright (c) 2023-2026 Ben Noordhuis
Copyright (c) 2023-2026 Saúl Ibarra Corretgé

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.

## edge264-mvc's license

```
Copyright (c) 2013-2014, Celticom / TVLabs
Copyright (c) 2014-2026 Thibault Raffaillac <traf@kth.se>
Copyright (c) 2026 Jens Duttke
All rights reserved.

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:
1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.
3. Neither the name of the copyright holder nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## Android client: bundled libraries

`libmpv.so` is one library with everything below linked in, built from
source by `build/android/build.sh`: mpv, FFmpeg (9.1, GPL-3.0-or-later,
with MediaCodec), libdvdnav, libdvdread, libbluray (without BD-J),
libudfread, edge264-mvc, libplacebo, FreeType, FriBidi, HarfBuzz, libass, and LLVM's
libc++ (Apache-2.0 WITH LLVM-exception) from the Android NDK.
`libmediakitandroidhelper.so` (media_kit's JNI helper, MIT) is taken
unchanged from media_kit's libmpv-android-video-build v1.1.7 release. The
Flutter engine (BSD-3-Clause) and the media_kit plugins (MIT) are listed in
the app.
