import 'package:flutter/material.dart';

import '../tracks.dart';

/// The flag of the country (or region) a language comes from, by the
/// language's name in English. A disc only says which language it is, not
/// which country's: that's "Portuguese" for Brazil's too.
const _flags = {
  'English': 'gb',
  'Japanese': 'jp',
  'French': 'fr',
  'Spanish': 'es',
  'German': 'de',
  'Italian': 'it',
  'Portuguese': 'pt',
  'Dutch': 'nl',
  'Swedish': 'se',
  'Norwegian': 'no',
  'Danish': 'dk',
  'Finnish': 'fi',
  'Icelandic': 'is',
  'Polish': 'pl',
  'Czech': 'cz',
  'Slovak': 'sk',
  'Hungarian': 'hu',
  'Romanian': 'ro',
  'Bulgarian': 'bg',
  'Greek': 'gr',
  'Turkish': 'tr',
  'Russian': 'ru',
  'Ukrainian': 'ua',
  'Croatian': 'hr',
  'Serbian': 'rs',
  'Slovenian': 'si',
  'Estonian': 'ee',
  'Latvian': 'lv',
  'Lithuanian': 'lt',
  'Hebrew': 'il',
  'Arabic': 'sa',
  'Persian': 'ir',
  'Hindi': 'in',
  'Thai': 'th',
  'Vietnamese': 'vn',
  'Indonesian': 'id',
  'Malay': 'my',
  'Tagalog': 'ph',
  'Filipino': 'ph',
  'Chinese': 'cn',
  'Korean': 'kr',
  'Catalan': 'es-ct',
  'Basque': 'es-pv',
  'Galician': 'es-ga',
  'Irish': 'ie',
  'Welsh': 'gb-wls',
  'Latin': 'va',
};

/// The name of the flag's picture for a disc's language code ("en", "eng"), or
/// null for a language without one.
String? flagFor(String lang) => lang.trim().isEmpty ? null : _flags[languageName(lang)];

/// A language's flag, before its name. Empty, but as wide, for a track without
/// a language, so that the names line up. The pictures are from flag-icons
/// (MIT license, see assets/flags/LICENSE).
class LanguageFlag extends StatelessWidget {
  const LanguageFlag(this.lang, {super.key, this.height = 18});
  final String lang;
  final double height;

  @override
  Widget build(BuildContext context) {
    final flag = flagFor(lang);
    return SizedBox(
      width: height * 4 / 3,
      height: height,
      child: flag == null
          ? null
          : DecoratedBox(
              position: DecorationPosition.foreground,
              // A thin edge: white flags would run into a white row.
              decoration: BoxDecoration(
                border: Border.all(color: const Color(0x40808080)),
                borderRadius: BorderRadius.circular(height / 7),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(height / 7),
                child: Image.asset('assets/flags/$flag.png',
                    fit: BoxFit.cover, filterQuality: FilterQuality.medium, excludeFromSemantics: true),
              ),
            ),
    );
  }
}
