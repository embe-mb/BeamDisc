/// Turns a disc's file or folder name into a film title and year to search
/// for: "The.Long.Summer.1965.REMASTERED.COMPLETE.BLURAY-GROUP" becomes
/// "The Long Summer", 1965.
library;

class TitleGuess {
  const TitleGuess(this.title, this.year);
  final String title;
  final int? year;

  @override
  bool operator ==(Object other) => other is TitleGuess && other.title == title && other.year == year;
  @override
  int get hashCode => Object.hash(title, year);
  @override
  String toString() => year == null ? title : '$title ($year)';
}

/// Words that describe the rip, not the film. Everything from the first of
/// these on is dropped.
const _ripWords = {
  'dvd', 'dvdrip', 'dvd5', 'dvd9', 'dvdr', 'ntsc', 'pal', 'vob', 'ifo', 'vob_ifo', 'iso', 'remastered', 'complete',
  'bluray', 'blu-ray', 'bdrip', 'brrip', 'bd25', 'bd50', 'bdmv', 'uhd', 'remux', 'x264', 'x265', 'h264', 'hevc',
  'avc', 'mpeg2', 'dd', 'dts', 'ac3', 'aac', 'lpcm', '1080p', '720p', '480p', '576p', '2160p', 'proper', 'repack',
  'unrated', 'extended', 'criterion', 'region', 'r1', 'r2', 'multi', 'subs', 'retail',
};

/// [path] is the disc's path in its library ("Folder/FILE.iso", or one
/// name). A file inside a folder that names the film (with a year, or more
/// words) is guessed from the folder.
TitleGuess guessTitle(String path, {String? fallback}) {
  final parts = path.split('/').where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return TitleGuess(fallback ?? '', null);
  final own = _guess(parts.last);
  if (parts.length >= 2) {
    final parent = _guess(parts[parts.length - 2]);
    final parentWords = parent.title.split(' ').length;
    if (parent.title.isNotEmpty &&
        (parent.year != null || parentWords > own.title.split(' ').length) &&
        _words(parent.title).toSet().containsAll(_words(own.title).take(1))) {
      return TitleGuess(parent.title, parent.year ?? own.year);
    }
  }
  if (own.title.isEmpty && fallback != null) return _guess(fallback);
  return own;
}

TitleGuess _guess(String name) {
  var s = name.trim();
  s = s.replaceFirst(RegExp(r'\.(iso|img)$', caseSensitive: false), '');
  // Dots or underscores as word separators ("The.Long.Summer", "NINE_LIVES"),
  // but not initials ("R.U.R.") or one dotted name ("Spam.com").
  if (RegExp(r'[A-Za-z0-9\$]{2,}\.').allMatches(s).length >= 2) s = s.replaceAll('.', ' ');
  s = s.replaceAll('_', ' ');

  // The year: in brackets anywhere, or a bare one after the title.
  int? year;
  final bracketed = RegExp(r'[\(\[]((?:18|19|20)\d\d)[\)\]]').allMatches(s).lastOrNull;
  if (bracketed != null) {
    year = int.parse(bracketed.group(1)!);
    s = s.substring(0, bracketed.start);
  } else {
    final bare = RegExp(r'(?<=\s)((?:18|19|20)\d\d)(?=\s|$)').firstMatch(s);
    if (bare != null && bare.start > 0) {
      year = int.parse(bare.group(1)!);
      s = s.substring(0, bare.start);
    }
  }
  // Which disc of a set, or which season: "Disc 2", "D2", "S01D02", "Season 3".
  s = s.replaceAll(
      RegExp(r'(?<![A-Za-z0-9])(?:(?:disc|disk|cd)[\s\-#]*(?:\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten)'
          r'|(?:season|series)\s*\d{1,3}'
          // Bare "D2" / "S01" only after the title's first word ("D2: The
          // Mighty Ducks" is a film).
          r'|(?<=\S\s+)(?:s\d{1,3}\s*d\d{1,2}|d\d{1,2}|s\d{1,3}))(?![A-Za-z0-9])',
          caseSensitive: false),
      ' ');
  // Notes in brackets: "(Japanese DVD)", "[PAL]".
  s = s.replaceAll(RegExp(r'[\(\[][^\)\]]*[\)\]]'), ' ');
  // A release group on the end: "...BLURAY-GROUP".
  s = s.replaceFirst(RegExp(r'-[A-Za-z0-9]+$'), (s.contains(' -') || s.contains('- ')) ? s.substring(s.lastIndexOf('-')) : '');

  final words = s.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  final cut = words.indexWhere((w) => _ripWords.contains(w.toLowerCase()) || RegExp(r'^\d\.\d$').hasMatch(w));
  final kept = cut > 0 ? words.sublist(0, cut) : words;
  var title = kept.join(' ').trim();
  title = title.replaceAll(RegExp(r'[\s\-:]+$'), '').trim();
  return TitleGuess(title, year);
}

/// A folder's or file's name as a title to show: without the year, the
/// notes and the words about the rip. The name itself if nothing is left.
String tidyName(String name) {
  final t = guessTitle(name).title;
  return t.isEmpty ? name : t;
}

List<String> _words(String s) =>
    s.toLowerCase().split(RegExp(r'[^a-z0-9]+')).where((w) => w.isNotEmpty).toList();

/// A title reduced for comparing: lower case, "&" as "and", no punctuation,
/// no leading article.
String normalizeTitle(String s) {
  var w = _words(s.replaceAll('&', ' and '));
  if (w.isNotEmpty && const {'the', 'a', 'an'}.contains(w.first)) w = w.sublist(1);
  return w.join(' ');
}

const _roman = {
  'i': '1', 'ii': '2', 'iii': '3', 'iv': '4', 'v': '5', 'vi': '6', 'vii': '7', 'viii': '8', 'ix': '9', 'x': '10',
};
const _numberWords = {
  'one': '1', 'two': '2', 'three': '3', 'four': '4', 'five': '5', 'six': '6', 'seven': '7', 'eight': '8',
  'nine': '9', 'ten': '10',
};

/// A title reduced further for matching: apostrophes dropped ("Mary's"
/// and "Marys" agree), Roman numerals and number words as digits ("Part
/// III" and "Part 3" agree), full-width forms as plain ones, and no
/// articles anywhere.
String compareKey(String s) {
  final plain = String.fromCharCodes(s.runes.map((c) {
    if (c >= 0xFF01 && c <= 0xFF5E) return c - 0xFEE0; // full-width ASCII
    if (c >= 0x2160 && c <= 0x2169) return 0x30 + (c - 0x2160 + 1) % 10; // Ⅰ..Ⅹ (Ⅹ as 0: rare)
    return c;
  })).replaceAll(RegExp("['’`]"), '')
      // "Comet³", "[GATE]²": the number as a word of its own.
      .replaceAll('¹', ' 1 ').replaceAll('²', ' 2 ').replaceAll('³', ' 3 ');
  final words = _words(plain.replaceAll('&', ' and '))
      .where((w) => !const {'the', 'a', 'an'}.contains(w))
      .map((w) => _roman[w] ?? _numberWords[w] ?? w)
      .toList();
  return words.join(' ');
}

/// How alike two titles are, 0 to 1: the better of shared words over all
/// words, and how few letters differ (so typos like "Requium" still match
/// "Requiem").
double titleSimilarity(String a, String b) {
  final ka = compareKey(a), kb = compareKey(b);
  if (ka.isEmpty || kb.isEmpty) return 0;
  if (ka == kb) return 1;
  final x = ka.split(' ').toSet(), y = kb.split(' ').toSet();
  final words = x.intersection(y).length / x.union(y).length;
  final longest = ka.length > kb.length ? ka.length : kb.length;
  final letters = 1 - _distance(ka, kb) / longest;
  var best = words > letters ? words : letters;
  // One is the other with a subtitle or a name before it ("Cold Snap 2" /
  // "Cold Snap 2: Thaw", "Curse 2" / "Elsie: Curse II").
  final within = ka.startsWith('$kb ') || kb.startsWith('$ka ') || ka.endsWith(' $kb') || kb.endsWith(' $ka');
  if (best < 0.85 && within) best = 0.85;
  // A differing number is a different film ("Cold Snap 2" isn't "Cold Snap 4"), however
  // alike the rest is; a number on one side only is a weaker hint ("National
  // Treasure 2 - Book of Secrets" is "National Treasure: Book of Secrets").
  final na = RegExp(r'\d+').allMatches(ka).map((m) => m[0]).join(' ');
  final nb = RegExp(r'\d+').allMatches(kb).map((m) => m[0]).join(' ');
  if (na == nb) return best;
  return na.isEmpty || nb.isEmpty ? best * 0.85 : best * 0.6;
}

/// Letters to change, add or remove to turn [a] into [b].
int _distance(String a, String b) {
  var prev = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final cur = List<int>.filled(b.length + 1, 0)..[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      final del = prev[j] + 1, ins = cur[j - 1] + 1, sub = prev[j - 1] + cost;
      cur[j] = del < ins ? (del < sub ? del : sub) : (ins < sub ? ins : sub);
    }
    prev = cur;
  }
  return prev[b.length];
}

/// The year a disc image's own file name gives, if any: "-1984(...)",
/// "(1985)", "-2001年". Taken from after a dash or bracket, the last one,
/// so a year in the title ("2001年宇宙の旅") isn't mistaken for it.
int? yearInFileName(String name) {
  final m = RegExp(r'[-_(\[（]\s*((?:19|20)\d\d)(?!\d)').allMatches(name).lastOrNull;
  if (m == null) return null;
  final y = int.parse(m.group(1)!);
  return y >= 1900 && y <= DateTime.now().year + 1 ? y : null;
}
