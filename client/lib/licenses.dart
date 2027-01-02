/// License notices for the native libraries bundled with the client, added
/// to the licenses page next to the Dart packages Flutter lists itself.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

const sourceUrl = 'https://github.com/embe-mb/BeamDisc';

const legalese = 'Copyright (C) 2026 BeamDisc contributors\n'
    'Licensed under the GNU General Public License, version 3 or later. '
    'This program comes with ABSOLUTELY NO WARRANTY. '
    'Source code: $sourceUrl';

const _native = <(String, String)>[
  ('mpv (libmpv), with BeamDisc patches', 'GNU GPL, version 2 or later (built with GPL features). https://mpv.io'),
  ('FFmpeg (libavcodec with a BeamDisc patch, and the other FFmpeg libraries)',
      'GNU GPL, version 3 or later (built with --enable-gpl --enable-version3). https://ffmpeg.org'),
  ('libdvdnav, with a BeamDisc patch', 'GNU GPL, version 2 or later. https://code.videolan.org/videolan/libdvdnav'),
  ('libdvdread', 'GNU GPL, version 2 or later. https://code.videolan.org/videolan/libdvdread'),
  ('OpenJDK 21 (Eclipse Temurin)', 'GNU GPL, version 2, with the Classpath Exception. https://adoptium.net'),
  ('libbluray and its BD-J jars', 'GNU LGPL, version 2.1 or later. https://code.videolan.org/videolan/libbluray'),
  ('libudfread', 'GNU LGPL, version 2.1 or later. https://code.videolan.org/videolan/libudfread'),
  ('libplacebo', 'GNU LGPL, version 2.1 or later. https://code.videolan.org/videolan/libplacebo'),
  ('libass', 'ISC license. https://github.com/libass/libass'),
  ('NNEDI3 scaling shader (mpv-prescalers)', 'GNU LGPL, version 3 or later. https://github.com/bjin/mpv-prescalers'),
  ('SDL (Linux, for gamepads)', 'zlib license. https://libsdl.org'),
  ('FreeType (Android)', 'FreeType License or GNU GPL, version 2 or later. https://freetype.org'),
  ('FriBidi (Android)', 'GNU LGPL, version 2.1 or later. https://github.com/fribidi/fribidi'),
  ('HarfBuzz (Android)', 'MIT license. https://harfbuzz.github.io'),
  ('Other bundled libraries',
      'The Windows, Linux and Android downloads include further libraries (codecs, fonts and text shaping, '
          'compression). Each is listed with its license in NOTICE.md, shipped with the download '
          'and in the source repository.'),
];

/// The fonts closed captions can be shown in.
const _fonts = ['CourierPrime', 'PTSerif', 'Cousine', 'PTSans', 'ComicNeue', 'Damion', 'AlegreyaSansSC'];

void registerNativeLicenses() {
  LicenseRegistry.addLicense(() async* {
    for (final f in _fonts) {
      yield LicenseEntryWithLineBreaks(['$f (caption font)'], await rootBundle.loadString('assets/fonts/$f-OFL.txt'));
    }
    yield LicenseEntryWithLineBreaks(
        ['edge264-mvc (3D Blu-rays)'], await rootBundle.loadString('assets/licenses/edge264-mvc.txt'));
    yield LicenseEntryWithLineBreaks(
        ['QuickJS-NG (HD DVD menus)'], await rootBundle.loadString('assets/licenses/quickjs-ng.txt'));
    yield LicenseEntryWithLineBreaks(['PDFium (PDFs on DVDs)'], await rootBundle.loadString('assets/licenses/pdfium.txt'));
    yield LicenseEntryWithLineBreaks(['flag-icons'], await rootBundle.loadString('assets/flags/LICENSE'));
  });
  LicenseRegistry.addLicense(() => Stream.fromIterable([
        const LicenseEntryWithLineBreaks(['BeamDisc'], legalese),
        for (final (name, text) in _native)
          LicenseEntryWithLineBreaks([name],
              '$text\n\nThe exact source code BeamDisc built it from, with its patches, is available at $sourceUrl.'),
      ]));
}
