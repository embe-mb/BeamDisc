// Client for the BeamDisc server API (/api/v1).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'disc_structure.dart';

export 'disc_structure.dart';

enum DiscKind {
  dvdVideo('DVD'),
  dvdAudio('DVD-AUDIO'),
  bluray('BLU-RAY'),
  unknown('DISC');

  const DiscKind(this.label);
  final String label;

  static DiscKind parse(Object? s) => switch (s) {
        'dvd-video' => dvdVideo,
        'dvd-audio' => dvdAudio,
        'bluray' => bluray,
        _ => unknown,
      };
}

/// Where a user stopped in a disc: a title (mpv edition) and a position in it.
class ResumePoint {
  const ResumePoint(this.title, this.position, this.length);
  final int title;
  final Duration position;
  final Duration length;

  double get fraction => length.inSeconds == 0 ? 0 : (position.inSeconds / length.inSeconds).clamp(0.0, 1.0);

  static ResumePoint? fromJson(Object? j) {
    if (j is! Map || j['title'] is! int || j['pos'] is! int || j['dur'] is! int) return null;
    return ResumePoint(j['title'] as int, Duration(seconds: j['pos'] as int), Duration(seconds: j['dur'] as int));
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
  String? get imdb => _s('imdb');
  String? get poster => _s('poster');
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
          if (e.key != 'watched' && e.key != 'watched_at' && e.key != 'resume' && e.value != null)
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

  /// A DVD whose audio and video are still CSS-encrypted: its menus may show,
  /// but its titles can't be played.
  final bool encrypted;

  /// Updated in place when the metadata changes, so every screen showing
  /// this disc sees it.
  DiscMeta meta;

  /// The film's title if known, else the name from the disc's files.
  String get displayTitle => meta.title ?? title;

  factory Disc.fromJson(Map<String, dynamic> j) => Disc(
        id: j['id'] as String,
        title: j['title'] as String,
        library: j['library'] as int,
        path: j['path'] as String,
        isFolder: j['source'] == 'folder',
        kind: DiscKind.parse(j['kind']),
        size: j['size'] as int?,
        added: DateTime.fromMillisecondsSinceEpoch((j['added'] as int) * 1000),
        image: j['image'] as String,
        encrypted: j['encrypted'] == true,
        meta: DiscMeta.fromJson(j['meta']),
      );
}

class Library {
  Library(this.id, this.name, this.discCount, {this.path});
  final int id;
  final String name;
  final int discCount;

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
  BeamDiscApi(this.base, this.token);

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

  Map<String, String> get authHeaders =>
      token == null || token!.isEmpty ? const {} : {'Authorization': 'Bearer $token'};

  /// The URL mpv plays. The server only accepts ids it issued, so this
  /// can't name anything outside the libraries.
  String imageUrl(Disc d) => base.resolve(d.image).toString();

  Future<Object?> _request(String method, String path, {Map<String, String>? form}) async {
    try {
      final req = await _http.openUrl(method, base.resolve(path));
      authHeaders.forEach(req.headers.set);
      if (form != null) {
        final body = utf8.encode(Uri(queryParameters: form).query);
        req.headers.contentType = ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
        req.contentLength = body.length;
        req.add(body);
      }
      final res = await req.close().timeout(const Duration(seconds: 15));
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
        Library(l['id'] as int, l['name'] as String, l['discs'] as int, path: l['path'] as String?),
    ];
  }

  Future<void> addLibrary(String name, String path) async =>
      _request('POST', 'api/v1/libraries', form: {'name': name, 'path': path});

  Future<void> updateLibrary(int id, {String? name, String? path}) async =>
      _request('PUT', 'api/v1/libraries/$id', form: {if (name != null) 'name': name, if (path != null) 'path': path});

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

  String _metaPath(Disc d) => 'api/v1/discs/${Uri.encodeComponent(d.id)}/meta';

  Future<DiscMeta> meta(Disc d) async {
    final m = DiscMeta.fromJson(await _request('GET', _metaPath(d)));
    d.meta = m;
    return m;
  }

  /// Replace the disc's metadata with [fields] (watched state stays).
  Future<DiscMeta> saveMeta(Disc d, Map<String, String> fields) async {
    final m = DiscMeta.fromJson(await _request('PUT', _metaPath(d), form: fields));
    d.meta = m;
    return m;
  }

  Future<DiscMeta> clearMeta(Disc d) async {
    final m = DiscMeta.fromJson(await _request('DELETE', _metaPath(d)));
    d.meta = m;
    return m;
  }

  /// Remember where the user stopped (null: forget it).
  Future<DiscMeta> setResume(Disc d, ResumePoint? r) async {
    final id = Uri.encodeComponent(d.id);
    final m = DiscMeta.fromJson(r == null
        ? await _request('DELETE', 'api/v1/discs/$id/resume')
        : await _request('PUT',
            'api/v1/discs/$id/resume?title=${r.title}&pos=${r.position.inSeconds}&dur=${r.length.inSeconds}'));
    d.meta = m;
    return m;
  }

  Future<DiscMeta> setWatched(Disc d, bool watched) async {
    final m = DiscMeta.fromJson(
        await _request('PUT', 'api/v1/discs/${Uri.encodeComponent(d.id)}/watched?value=${watched ? 1 : 0}'));
    d.meta = m;
    return m;
  }

  Future<List<Disc>> discs() async {
    final j = await _request('GET', 'api/v1/discs') as Map<String, dynamic>;
    return [for (final d in j['discs'] as List) Disc.fromJson(d as Map<String, dynamic>)];
  }

  /// Ask the server to look for new discs. Returns false if a scan is
  /// already running.
  Future<bool> rescan() async {
    try {
      await _request('POST', 'api/v1/scan');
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

  void close() => _http.close(force: true);
}
