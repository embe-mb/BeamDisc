// Client for the BeamDisc server API (/api/v1).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'converted.dart';
import 'disc_structure.dart';

export 'disc_structure.dart';

enum DiscKind {
  dvdVideo('DVD'),
  dvdAudio('DVD-AUDIO'),
  bluray('BLU-RAY'),

  /// A Blu-ray with 4K video. The server lists it as a Blu-ray, with a mark.
  uhd('4K UHD'),
  unknown('DISC');

  const DiscKind(this.label);
  final String label;

  /// As written in a sentence or on a small tag.
  String get plainName => switch (this) {
        dvdVideo => 'DVD',
        dvdAudio => 'DVD-Audio',
        bluray => 'Blu-ray',
        uhd => '4K UHD',
        unknown => 'Disc',
      };

  /// Any Blu-ray, 4K or not: they play and navigate alike.
  bool get isBluray => this == bluray || this == uhd;

  static DiscKind parse(Object? s, {bool uhd = false}) => switch (s) {
        'dvd-video' => dvdVideo,
        'dvd-audio' => dvdAudio,
        'bluray' => uhd ? DiscKind.uhd : bluray,
        _ => unknown,
      };
}

/// Where a user stopped in a disc: a title (mpv edition) and a position in it,
/// and the tracks they had on.
class ResumePoint {
  const ResumePoint(this.title, this.position, this.length, {this.audio, this.sub});
  final int title;
  final Duration position;
  final Duration length;

  /// The streams of the sound and the subtitles (mpv's "src-id"), or null when
  /// not known. Subtitles 0: off.
  final int? audio;
  final int? sub;

  double get fraction => length.inSeconds == 0 ? 0 : (position.inSeconds / length.inSeconds).clamp(0.0, 1.0);

  static ResumePoint? fromJson(Object? j) {
    if (j is! Map || j['title'] is! int || j['pos'] is! int || j['dur'] is! int) return null;
    int? id(String k) => j[k] is int ? j[k] as int : null;
    return ResumePoint(j['title'] as int, Duration(seconds: j['pos'] as int), Duration(seconds: j['dur'] as int),
        audio: id('audio'), sub: id('sub'));
  }
}

/// What is known about the film on a disc (server: meta.rs). The disc list
/// carries a few fields; GET .../meta has them all.
class DiscMeta {
  const DiscMeta([this.fields = const {}]);
  final Map<String, dynamic> fields;

  String? _s(String k) {
    final v = fields[k];
    return v is String && v.isNotEmpty ? v : null;
  }

  String? get title => _s('title');
  String? get originalTitle => _s('original_title');
  int? get year => fields['year'] is int ? fields['year'] as int : null;
  String? get release => _s('release');
  int? get runtime => fields['runtime'] is int ? fields['runtime'] as int : null;
  String? get rating => _s('rating');
  String? get certification => _s('certification');
  String? get genres => _s('genres');
  String? get tagline => _s('tagline');
  String? get overview => _s('overview');
  String? get director => _s('director');
  String? get cast => _s('cast');
  String? get studio => _s('studio');
  int? get tmdb => fields['tmdb'] is int ? fields['tmdb'] as int : null;

  /// Whether [tmdb] names a TV series rather than a film.
  bool get isTv => fields['media'] == 'tv';
  String? get seasonName => _s('season_name');
  String? get imdb => _s('imdb');
  String? get poster => _s('poster');
  /// The user's own poster (a picture the server keeps), shown instead.
  String? get cover => _s('cover');
  bool get hasPoster => cover != null || poster != null;
  String? get backdrop => _s('backdrop');
  String? get source => _s('source');

  /// The edition the information was looked up for ("ja-JP").
  String? get region => _s('region');
  bool get edited => fields['edited'] == true;
  int? get tried => fields['tried'] is int ? fields['tried'] as int : null;
  bool get watched => fields['watched'] == true;

  /// Where the signed-in user stopped, if they did.
  ResumePoint? get resume => ResumePoint.fromJson(fields['resume']);

  /// Matched or filled in (not just tried and failed).
  bool get known => source != null || title != null;

  /// The fields as the server takes them back (PUT .../meta).
  Map<String, String> toForm() => {
        for (final e in fields.entries)
          if (e.key != 'watched' && e.key != 'watched_at' && e.key != 'resume' && e.key != 'cover' && e.value != null)
            e.key: e.value is bool ? (e.value == true ? '1' : '0') : '${e.value}',
      };

  factory DiscMeta.fromJson(Object? j) => DiscMeta(j is Map<String, dynamic> ? j : const {});
}

class Disc {
  Disc({
    required this.id,
    required this.title,
    required this.library,
    required this.path,
    required this.isFolder,
    required this.kind,
    required this.size,
    required this.added,
    required this.image,
    this.encrypted = false,
    this.set,
    this.meta = const DiscMeta(),
  });

  final String id;
  final String title;
  final int library;
  final String path;
  final bool isFolder;
  final DiscKind kind;
  final int? size;
  final DateTime added;
  final String image;

  /// A disc whose audio and video are still encrypted (CSS on a DVD, AACS on
  /// a Blu-ray): its menus may show, but its titles can't be played.
  final bool encrypted;

  /// Updated in place when the metadata changes, so every screen showing
  /// this disc sees it.
  DiscMeta meta;

  /// The film or show it belongs to (its folder) and its place there.
  final DiscSet? set;

  /// The film's title if known, else the film's or show's folder name.
  String get displayTitle => meta.title ?? set?.name ?? title;

  /// What the disc is called within its title: "Disc 2", or its own name
  /// ("Bonus Features"); null for the only disc of a film kept right in the
  /// film's folder, or a season's folder that is itself the disc.
  String? get discLabel {
    final s = set;
    if (s == null) return null;
    if (s.disc != null) return 'Disc ${s.disc}';
    if (s.label.isEmpty || s.label == seasonLabel || s.season != null && s.label.toLowerCase().startsWith('season')) {
      return null;
    }
    return s.label;
  }

  /// "Season 2" ("Specials" for season 0), for a disc of a series.
  String? get seasonLabel => switch (set?.season) {
        null => null,
        0 => 'Specials',
        final n => 'Season $n',
      };

  factory Disc.fromJson(Map<String, dynamic> j) => Disc(
        id: j['id'] as String,
        title: j['title'] as String,
        library: j['library'] as int,
        path: j['path'] as String,
        isFolder: j['source'] == 'folder',
        kind: DiscKind.parse(j['kind'], uhd: j['uhd'] == true),
        size: j['size'] as int?,
        added: DateTime.fromMillisecondsSinceEpoch((j['added'] as int) * 1000),
        image: j['image'] as String,
        encrypted: j['encrypted'] == true,
        set: DiscSet.fromJson(j['set']),
        meta: DiscMeta.fromJson(j['meta']),
      );
}

/// Seasons in order, then specials, then discs outside a season folder (as
/// the server orders them).
int seasonOrder(int? season) => switch (season) { null => 1 << 17, 0 => 1 << 16, final n => n };

/// Orders the discs of one title: by season, then disc number, then name.
int compareInSet(Disc a, Disc b) {
  final s = seasonOrder(a.set?.season).compareTo(seasonOrder(b.set?.season));
  if (s != 0) return s;
  final n = (a.set?.disc ?? 1 << 20).compareTo(b.set?.disc ?? 1 << 20);
  if (n != 0) return n;
  final l = (a.set?.label ?? '').toLowerCase().compareTo((b.set?.label ?? '').toLowerCase());
  return l != 0 ? l : a.path.toLowerCase().compareTo(b.path.toLowerCase());
}

/// The film or show a disc belongs to (server: sets.rs), from its library's
/// layout: `<Film>/<discs>` in a movie library, `<Show>/Season N/<discs>` in
/// a TV library.
class DiscSet {
  const DiscSet(
      {required this.key, required this.name, required this.tv, this.season, this.disc, this.label = '', this.next});

  /// Shared by every disc of the set.
  final String key;

  /// The film's or series' name from the folder or file names.
  final String name;
  final bool tv;
  final int? season;
  final int? disc;

  /// The disc's own file or folder name ("" when it is the title's folder).
  final String label;

  /// The id of the disc that follows this one, if any.
  final String? next;

  static DiscSet? fromJson(Object? j) {
    if (j is! Map || j['key'] is! String || j['name'] is! String) return null;
    return DiscSet(
      key: j['key'] as String,
      name: j['name'] as String,
      tv: j['tv'] == true,
      season: j['season'] is int ? j['season'] as int : null,
      disc: j['disc'] is int ? j['disc'] as int : null,
      label: j['label'] is String ? j['label'] as String : '',
      next: j['next'] is String ? j['next'] as String : null,
    );
  }
}

/// What a library holds; it decides how its folders are read.
enum LibraryKind {
  movies('movies', 'Movies'),
  tv('tv', 'TV Shows');

  const LibraryKind(this.wire, this.label);
  final String wire;
  final String label;

  static LibraryKind parse(Object? s) => s == 'tv' ? tv : movies;
}

class Library {
  Library(this.id, this.name, this.discCount, {this.path, this.kind = LibraryKind.movies});
  final int id;
  final String name;
  final int discCount;
  final LibraryKind kind;

  /// The folder on the server (only admins are told).
  final String? path;
}

/// One folder's subfolders on the server, for choosing a library folder.
class FolderListing {
  FolderListing({required this.path, required this.parent, required this.dirs});

  /// Null for the list of drives (or "/").
  final String? path;

  /// The folder above: null at the top, "" when that's the list of drives.
  final String? parent;
  final List<String> dirs;
}

class ApiException implements Exception {
  ApiException(this.message, [this.status]);
  final String message;
  final int? status;
  bool get unauthorized => status == 401;
  @override
  String toString() => message;
}

/// A user account on the server.
class Account {
  Account({required this.id, required this.name, this.admin = false, this.hidden = false});
  final String id;
  final String name;
  final bool admin;

  /// Left off the sign-in screen's profiles.
  final bool hidden;

  factory Account.fromJson(Object? j) {
    final m = j as Map<String, dynamic>;
    return Account(
      id: m['id'] as String,
      name: m['name'] as String,
      admin: m['admin'] == true,
      hidden: m['hidden'] == true,
    );
  }
}

class ServerInfo {
  const ServerInfo(this.name, {required this.needsSetup});
  final String name;

  /// No admin yet: the first person to connect sets the server up (with the
  /// code the server shows).
  final bool needsSetup;
}

class BeamDiscApi {
  BeamDiscApi(this.base, this.token) {
    current = this;
  }

  /// The server this app is using now, for reporting errors from anywhere.
  static BeamDiscApi? current;

  /// Server address as typed by the user: "host", "host:port" or a full
  /// http(s) URL. The default port is 18080.
  static Uri parseAddress(String input) {
    var s = input.trim();
    if (s.isEmpty) throw const FormatException('Enter the server address');
    if (!s.contains('://')) s = 'http://$s';
    final u = Uri.parse(s);
    if (u.scheme != 'http' && u.scheme != 'https') {
      throw const FormatException('The address must start with http:// or https://');
    }
    if (u.host.isEmpty) throw const FormatException('The address has no host name');
    return Uri(scheme: u.scheme, host: u.host, port: u.hasPort ? u.port : 18080, path: '/');
  }

  final Uri base;

  /// The session token from signing in.
  String? token;

  /// Who is signed in (after [me], [login] or [setup]).
  Account? account;
  bool get isAdmin => account?.admin ?? false;
  final HttpClient _http = HttpClient()..connectionTimeout = const Duration(seconds: 5);

  /// Tells this running app from another device with the same account, which
  /// then gets its own conversion.
  static final String _player = [
    for (var i = 0; i < 16; i++) Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0')
  ].join();

  Map<String, String> get authHeaders =>
      token == null || token!.isEmpty ? const {} : {'Authorization': 'Bearer $token'};

  /// The URL mpv plays. The server only accepts ids it issued, so this
  /// can't name anything outside the libraries.
  String imageUrl(Disc d) => base.resolve(d.image).toString();

  Future<Object?> _request(String method, String path, {Map<String, String>? form, Uint8List? data}) async {
    try {
      final req = await _http.openUrl(method, base.resolve(path));
      authHeaders.forEach(req.headers.set);
      req.headers.set('X-BeamDisc-Player', _player);
      if (form != null) {
        final body = utf8.encode(Uri(queryParameters: form).query);
        req.headers.contentType = ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
        req.contentLength = body.length;
        req.add(body);
      } else if (data != null) {
        req.headers.contentType = ContentType('application', 'octet-stream');
        req.contentLength = data.length;
        req.add(data);
      }
      final res = await req.close().timeout(Duration(seconds: data == null ? 15 : 120));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode >= 400) {
        String msg = 'Server error ${res.statusCode}';
        try {
          msg = (jsonDecode(body) as Map)['error'] as String? ?? msg;
        } catch (_) {}
        throw ApiException(msg, res.statusCode);
      }
      return body.isEmpty ? null : jsonDecode(body);
    } on SocketException catch (e) {
      throw ApiException("Can't reach the server (${e.osError?.message ?? e.message})");
    } on TimeoutException {
      throw ApiException('The server took too long to answer');
    } on FormatException {
      throw ApiException("That doesn't look like a BeamDisc server");
    }
  }

  Future<ServerInfo> info() async {
    final j = await _request('GET', 'api/v1/info') as Map<String, dynamic>;
    if (j['server'] != 'beamdisc') throw ApiException("That isn't a BeamDisc server");
    if ((j['api'] as int? ?? 1) < 2) throw ApiException('This server is too old for this app: update it');
    return ServerInfo(j['name'] as String, needsSetup: j['setup'] == true);
  }

  // ---- accounts ----------------------------------------------------------

  /// The profiles shown on the sign-in screen.
  Future<List<Account>> profiles() async {
    final j = await _request('GET', 'api/v1/auth/profiles') as Map<String, dynamic>;
    return [for (final p in j['profiles'] as List) Account.fromJson(p)];
  }

  Account _signedIn(Object? j) {
    final m = j as Map<String, dynamic>;
    token = m['token'] as String;
    return account = Account.fromJson(m['user']);
  }

  /// Create the first admin with the server's setup code.
  Future<Account> setup(String code, String name, String password) async =>
      _signedIn(await _request('POST', 'api/v1/auth/setup', form: {'code': code, 'name': name, 'password': password}));

  Future<Account> login(String name, String password) async =>
      _signedIn(await _request('POST', 'api/v1/auth/login', form: {'name': name, 'password': password}));

  /// Check the saved session; throws an unauthorized ApiException if it has ended.
  Future<Account> me() async => account = Account.fromJson(await _request('GET', 'api/v1/auth/me'));

  Future<void> logout() async {
    try {
      await _request('POST', 'api/v1/auth/logout');
    } on ApiException {
      // Signed out on this device either way.
    }
    token = null;
    account = null;
  }

  Future<void> changePassword(String current, String newPassword) async =>
      _request('POST', 'api/v1/auth/password', form: {'current': current, 'new': newPassword});

  Future<List<Account>> users() async {
    final j = await _request('GET', 'api/v1/users') as Map<String, dynamic>;
    return [for (final u in j['users'] as List) Account.fromJson(u)];
  }

  Future<Account> createUser(String name, String password, {bool admin = false, bool hidden = false}) async =>
      Account.fromJson(await _request('POST', 'api/v1/users', form: {
        'name': name,
        'password': password,
        'admin': admin ? '1' : '0',
        'hidden': hidden ? '1' : '0',
      }));

  /// Change a user; null leaves a field as it is.
  Future<Account> updateUser(String id, {String? name, String? password, bool? admin, bool? hidden}) async =>
      Account.fromJson(await _request('PUT', 'api/v1/users/${Uri.encodeComponent(id)}', form: {
        if (name != null) 'name': name,
        if (password != null) 'password': password,
        if (admin != null) 'admin': admin ? '1' : '0',
        if (hidden != null) 'hidden': hidden ? '1' : '0',
      }));

  Future<void> deleteUser(String id) async => _request('DELETE', 'api/v1/users/${Uri.encodeComponent(id)}');

  // ---- library ----------------------------------------------------------------

  Future<List<Library>> libraries() async {
    final j = await _request('GET', 'api/v1/libraries') as Map<String, dynamic>;
    return [
      for (final l in j['libraries'] as List)
        Library(l['id'] as int, l['name'] as String, l['discs'] as int,
            path: l['path'] as String?, kind: LibraryKind.parse(l['kind'])),
    ];
  }

  Future<void> addLibrary(String name, String path, LibraryKind kind) async =>
      _request('POST', 'api/v1/libraries', form: {'name': name, 'path': path, 'kind': kind.wire});

  Future<void> updateLibrary(int id, {String? name, String? path, LibraryKind? kind}) async =>
      _request('PUT', 'api/v1/libraries/$id', form: {
        if (name != null) 'name': name,
        if (path != null) 'path': path,
        if (kind != null) 'kind': kind.wire,
      });

  Future<void> removeLibrary(int id) async => _request('DELETE', 'api/v1/libraries/$id');

  /// The folders inside [path] on the server; the drives (or "/") for null.
  Future<FolderListing> browse(String? path) async {
    final q = path == null || path.isEmpty ? '' : '?${Uri(queryParameters: {'path': path}).query}';
    final j = await _request('GET', 'api/v1/browse$q') as Map<String, dynamic>;
    final parent = j['parent'] as String?;
    return FolderListing(
      path: j['path'] as String?,
      // A drive's parent is itself on some systems: treat it as the top.
      parent: parent != null && parent == j['path'] ? '' : parent,
      dirs: [for (final d in j['dirs'] as List) d as String],
    );
  }

  /// What the disc holds (titles, lengths, which is the programme), or null
  /// if the server can't read it. Only used to decide what the player shows,
  /// so a failure just means playing without it.
  Future<DiscStructure?> structure(Disc d) async {
    try {
      final j = await _request('GET', 'api/v1/discs/${Uri.encodeComponent(d.id)}/structure');
      return j is Map<String, dynamic> ? DiscStructure.fromJson(j) : null;
    } on ApiException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// Whether the server can convert Blu-rays for slow connections (null: it
  /// can't, or is an older one).
  Future<ConvertAbility?> convertAbility() async {
    try {
      final j = await _request('GET', 'api/v1/convert');
      return j is Map<String, dynamic> ? ConvertAbility.fromJson(j) : null;
    } on ApiException {
      return null;
    }
  }

  /// Have the server convert playlist [title] of a Blu-ray to [rate] Mbit/s.
  Future<Conversion> convert(Disc d, {required int title, required int rate, int? audio, int? sub}) async {
    final j = await _request('POST', 'api/v1/discs/${Uri.encodeComponent(d.id)}/convert', form: {
      'title': '$title',
      'rate': '$rate',
      if (audio != null) 'audio': '$audio',
      if (sub != null) 'sub': '$sub',
    });
    return Conversion.fromJson(j as Map<String, dynamic>);
  }

  /// Whether the server still has the conversion.
  Future<bool> conversionLives(String id) async {
    try {
      await _request('GET', 'api/v1/convert/$id');
      return true;
    } on ApiException catch (e) {
      if (e.status == 404) return false;
      rethrow;
    }
  }

  Future<void> endConversion(String id) => _request('DELETE', 'api/v1/convert/$id');

  String _metaPath(Disc d) => 'api/v1/discs/${Uri.encodeComponent(d.id)}/meta';

  Future<DiscMeta> meta(Disc d) async {
    final m = DiscMeta.fromJson(await _request('GET', _metaPath(d)));
    d.meta = m;
    _metaEvents.add(d);
    return m;
  }

  /// Replace the disc's metadata with [fields] (watched state stays).
  Future<DiscMeta> saveMeta(Disc d, Map<String, String> fields) async {
    final m = DiscMeta.fromJson(await _request('PUT', _metaPath(d), form: fields));
    d.meta = m;
    _metaEvents.add(d);
    return m;
  }

  String artUrl(String name) => base.resolve('api/v1/art/${Uri.encodeComponent(name)}').toString();

  /// Make [picture] the poster of these discs. It's sent once.
  Future<void> savePoster(List<Disc> discs, Uint8List picture) async {
    String? name;
    for (final d in discs) {
      final path = 'api/v1/discs/${Uri.encodeComponent(d.id)}/poster';
      try {
        d.meta = DiscMeta.fromJson(name == null
            ? await _request('PUT', path, data: picture)
            : await _request('PUT', '$path?art=${Uri.encodeComponent(name)}'));
      } on ApiException catch (e) {
        throw _oldServer(e);
      }
      name ??= d.meta.cover;
      _metaEvents.add(d);
    }
  }

  /// Back to the film database's poster.
  Future<void> clearPoster(Disc d) async {
    d.meta = DiscMeta.fromJson(await _request('DELETE', 'api/v1/discs/${Uri.encodeComponent(d.id)}/poster'));
    _metaEvents.add(d);
  }

  static ApiException _oldServer(ApiException e) => e.status == 404 && e.message == 'not found'
      ? ApiException('Your BeamDisc server is too old for this. Update it to change posters.', 404)
      : e;

  Future<DiscMeta> clearMeta(Disc d) async {
    final m = DiscMeta.fromJson(await _request('DELETE', _metaPath(d)));
    d.meta = m;
    _metaEvents.add(d);
    return m;
  }

  /// Remember where the user stopped (null: forget it).
  Future<DiscMeta> setResume(Disc d, ResumePoint? r) async {
    final id = Uri.encodeComponent(d.id);
    final m = DiscMeta.fromJson(r == null
        ? await _request('DELETE', 'api/v1/discs/$id/resume')
        : await _request('PUT',
            'api/v1/discs/$id/resume?title=${r.title}&pos=${r.position.inSeconds}&dur=${r.length.inSeconds}'
                '${r.audio == null ? '' : '&audio=${r.audio}'}${r.sub == null ? '' : '&sub=${r.sub}'}'));
    d.meta = m;
    _metaEvents.add(d);
    return m;
  }

  Future<DiscMeta> setWatched(Disc d, bool watched) async {
    final m = DiscMeta.fromJson(
        await _request('PUT', 'api/v1/discs/${Uri.encodeComponent(d.id)}/watched?value=${watched ? 1 : 0}'));
    d.meta = m;
    _metaEvents.add(d);
    return m;
  }

  Future<List<Disc>> discs() async {
    final j = await _request('GET', 'api/v1/discs') as Map<String, dynamic>;
    return [for (final d in j['discs'] as List) Disc.fromJson(d as Map<String, dynamic>)];
  }

  /// One disc, as the list has it.
  Future<Disc> disc(String id) async =>
      Disc.fromJson(await _request('GET', 'api/v1/discs/${Uri.encodeComponent(id)}') as Map<String, dynamic>);

  /// The other discs of [d]'s set, and [d], in order (season, then disc).
  Future<List<Disc>> setOf(Disc d) async {
    final key = d.set?.key;
    if (key == null) return [d];
    final all = (await discs()).where((x) => x.set?.key == key).toList()..sort(compareInSet);
    return all.isEmpty ? [d] : all;
  }

  /// Ask the server to look for new discs. Returns false if a scan is
  /// already running.
  ///
  /// [full]: read every folder and disc image again rather than trusting
  /// what hasn't changed since the last scan, after moving or renaming
  /// things.
  Future<bool> rescan({bool full = false}) async {
    try {
      await _request('POST', full ? 'api/v1/scan?full=1' : 'api/v1/scan');
      return true;
    } on ApiException catch (e) {
      if (e.status == 409) return false;
      rethrow;
    }
  }

  Future<bool> scanning() async {
    final j = await _request('GET', 'api/v1/scan') as Map<String, dynamic>;
    return j['scanning'] == true || (j['probing'] as int? ?? 0) > 0;
  }

  /// What the server is doing now (see [Activity]).
  Future<Activity> activity() async =>
      Activity.fromJson(await _request('GET', 'api/v1/activity') as Map<String, dynamic>);

  /// Tell the server where this player is in [d], every few seconds while
  /// playing; [stopPlaying] when it stops.
  Future<void> reportPlaying(Disc d, {required int pos, required int dur, required bool paused}) async {
    final id = Uri.encodeComponent(d.id);
    await _request('PUT', 'api/v1/discs/$id/playing?pos=$pos&dur=$dur&paused=${paused ? 1 : 0}');
  }

  Future<void> stopPlaying(Disc d) async {
    await _request('DELETE', 'api/v1/discs/${Uri.encodeComponent(d.id)}/playing');
  }

  final _reported = <String, DateTime>{};

  /// Add an event to the server's log (a playback error, a crash). Never
  /// throws; the same message isn't sent twice within ten minutes.
  Future<void> report(String level, String category, String message, {Disc? disc}) async {
    if (token == null) return;
    final key = '$category|$message';
    final last = _reported[key];
    final now = DateTime.now();
    if (last != null && now.difference(last) < const Duration(minutes: 10)) return;
    if (_reported.length > 200) _reported.clear();
    _reported[key] = now;
    try {
      await _request('POST', 'api/v1/events', form: {
        'level': level,
        'category': category,
        'message': message.length > 400 ? message.substring(0, 400) : message,
        if (disc != null) 'disc': disc.id,
      });
    } catch (_) {}
  }

  /// The server's figures, for the Dashboard (admins).
  Future<Map<String, dynamic>> dashboard() async =>
      await _request('GET', 'api/v1/dashboard') as Map<String, dynamic>;

  /// A day's log, newest first ([day] YYYY-MM-DD, today if null), and the
  /// days there are logs for (admins).
  Future<(List<LogEvent>, List<String>)> logs({String? day}) async {
    final j = await _request('GET', day == null ? 'api/v1/logs' : 'api/v1/logs?day=$day') as Map<String, dynamic>;
    final ev = (j['events'] as List? ?? const []).whereType<Map<String, dynamic>>().map(LogEvent.fromJson).toList();
    final days = (j['days'] as List? ?? const []).whereType<String>().toList();
    return (ev, days);
  }

  /// Restart the server (admins). It's back after a few seconds.
  Future<void> restartServer() => _request('POST', 'api/v1/server/restart');

  /// Stop the server (admins). Someone has to start it again on its computer.
  Future<void> shutdownServer() => _request('POST', 'api/v1/server/shutdown');

  final _metaEvents = StreamController<Disc>.broadcast();

  /// A disc whose film information, watched state or saved place has just
  /// changed (from this app), so every screen showing it can update.
  Stream<Disc> get metaChanges => _metaEvents.stream;

  void close() {
    _metaEvents.close();
    _http.close(force: true);
  }
}

/// One entry in the server's log.
class LogEvent {
  LogEvent(this.time, this.level, this.category, this.message, this.user, this.disc);
  final DateTime time;
  final String level; // info, success, warning, error
  final String category; // server, scan, disc, lookup, playback, account, app
  final String message;
  final String? user;
  final String? disc;

  factory LogEvent.fromJson(Map<String, dynamic> j) => LogEvent(
        DateTime.fromMillisecondsSinceEpoch(((j['time'] as num?) ?? 0).toInt() * 1000),
        j['level'] as String? ?? 'info',
        j['category'] as String? ?? 'server',
        j['message'] as String? ?? '',
        j['user'] as String?,
        j['disc'] as String?,
      );
}

/// Someone playing a disc, as the server last heard.
class NowPlaying {
  NowPlaying(this.user, this.disc, this.title, this.since, this.pos, this.dur, this.paused);
  final String user;
  final String disc;
  final String title;
  final DateTime since;
  final int pos;
  final int dur;
  final bool paused;

  static NowPlaying? fromJson(Object? j) {
    if (j is! Map) return null;
    final user = j['user'], disc = j['disc'], title = j['title'];
    if (user is! String || disc is! String || title is! String) return null;
    int n(Object? v) => v is int ? v : 0;
    return NowPlaying(user, disc, title, DateTime.fromMillisecondsSinceEpoch(n(j['since']) * 1000), n(j['pos']),
        n(j['dur']), j['paused'] == true);
  }
}

/// The server's work in progress: scanning folders, identifying new disc
/// images, reading disc structures, and who is playing what. [version]
/// changes whenever the list of discs does.
class Activity {
  Activity({this.version = 0, this.scanning = false, this.probing = 0, this.structures = 0, this.discs = 0,
      this.playing = const []});
  final int version;
  final bool scanning;
  final int probing;
  final int structures;
  final int discs;
  final List<NowPlaying> playing;

  bool get busy => scanning || probing > 0 || structures > 0;

  factory Activity.fromJson(Map<String, dynamic> j) {
    int n(Object? v) => v is int ? v : 0;
    final p = j['playing'];
    return Activity(
      version: n(j['version']),
      scanning: j['scanning'] == true,
      probing: n(j['probing']),
      structures: n(j['structures']),
      discs: n(j['discs']),
      playing: p is List ? p.map(NowPlaying.fromJson).whereType<NowPlaying>().toList() : const [],
    );
  }
}
