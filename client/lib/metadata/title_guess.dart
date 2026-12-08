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

List<String> _words(String s) =>
    s.toLowerCase().split(RegExp(r'[^a-z0-9]+')).where((w) => w.isNotEmpty).toList();

/// A title reduced for comparing: lower case, "&" as "and", no punctuation,
/// no leading article.
String normalizeTitle(String s) {
  var w = _words(s.replaceAll('&', ' and '));
  if (w.isNotEmpty && const {'the', 'a', 'an'}.contains(w.first)) w = w.sublist(1);
  return w.join(' ');
}

/// How alike two titles are, 0 to 1 (shared words over all words).
double titleSimilarity(String a, String b) {
  final x = normalizeTitle(a).split(' ').where((w) => w.isNotEmpty).toSet();
  final y = normalizeTitle(b).split(' ').where((w) => w.isNotEmpty).toSet();
  if (x.isEmpty || y.isEmpty) return 0;
  return x.intersection(y).length / x.union(y).length;
}
