import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import '../providers/auth_provider.dart';
import 'api_service.dart';
import 'tailscale_service.dart';

/// States that change on their own within minutes: worth polling while on screen.
const kLibrarianActive = {'searching', 'downloading', 'processing', 'adding'};

/// Still being worked on (`not_found`: server retries every few hours).
const kLibrarianOpen = {...kLibrarianActive, 'not_found'};

/// Terminal states.
const kLibrarianDone = {'ready', 'cancelled', 'missing'};

/// Search-result states where "Get" makes sense.
const kLibrarianGettable = {'available', 'requested_by_someone', 'cancelled', 'missing'};

/// "Ready to listen" notifications open the book in Absorb; server fills in `{library_item_id}`.
const kLibrarianClickTemplate = 'absorb://item/{library_item_id}';

const kNtfyPackage = 'io.heckel.ntfy';

const kLibrarianStateText = <String, String>{
  'available': 'Not in your library',
  'owned': 'In your library',
  'requested': 'Requested',
  'requested_by_someone': 'Someone else asked for this too',
  'searching': 'Looking for a download…',
  'not_found': 'Still looking',
  'downloading': 'Downloading',
  'processing': 'Finishing the download…',
  'adding': 'Adding to your library…',
  'ready': 'Ready to listen',
  'cancelled': 'Cancelled',
  'missing': 'Missing',
};

const kLibrarianChipText = <String, String>{
  'requested': 'Requested',
  'searching': 'Searching',
  'not_found': 'Still looking',
  'processing': 'Finishing',
  'adding': 'Adding',
};

const _kStateRank = <String, int>{
  'ready': 5,
  'adding': 4,
  'processing': 4,
  'downloading': 3,
  'searching': 2,
  'not_found': 1,
};

const _kClothColors = <Color>[
  Color(0xFF2D5E52),
  Color(0xFF3B4E6B),
  Color(0xFF6B3B3B),
  Color(0xFF4E5D2C),
  Color(0xFF5B4A6E),
  Color(0xFF2F4F5F),
  Color(0xFF6A5230),
];

/// Server timestamps (epoch seconds, milliseconds, or ISO-8601 string) in ms; 0 when missing.
int librarianToMs(dynamic t) {
  if (t == null || t == '') return 0;
  if (t is num) {
    final v = t.toDouble();
    return v < 1e12 ? (v * 1000).round() : v.round();
  }
  final s = t.toString().trim();
  final asNum = num.tryParse(s);
  if (asNum != null) return librarianToMs(asNum);
  final dt = DateTime.tryParse(s);
  return dt?.millisecondsSinceEpoch ?? 0;
}

/// "just now", "5 min ago", "3 h ago", "2 days ago", then a short date.
String librarianAgo(dynamic t, {DateTime? now}) {
  final ms = librarianToMs(t);
  if (ms == 0) return '';
  final ref = now ?? DateTime.now();
  final diffSec = ((ref.millisecondsSinceEpoch - ms) / 1000).clamp(0, double.infinity);
  if (diffSec < 60) return 'just now';
  if (diffSec < 3600) return '${diffSec ~/ 60} min ago';
  if (diffSec < 86400) return '${diffSec ~/ 3600} h ago';
  final days = diffSec ~/ 86400;
  if (days < 14) return '$days day${days == 1 ? '' : 's'} ago';
  final dt = DateTime.fromMillisecondsSinceEpoch(ms);
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final yearPart = dt.year == ref.year ? '' : ', ${dt.year}';
  return '${months[dt.month - 1]} ${dt.day}$yearPart';
}

/// "Author · Series #3 · 2021"
String librarianBookLine(Map<String, dynamic> b) {
  final parts = <String>[];
  final author = (b['author'] ?? '').toString().trim();
  if (author.isNotEmpty) parts.add(author);
  final series = (b['series'] ?? '').toString().trim();
  if (series.isNotEmpty) {
    final numVal = b['series_num'];
    final hasNum = numVal != null && numVal.toString().trim().isNotEmpty;
    parts.add(hasNum ? '$series #$numVal' : series);
  }
  final year = (b['year'] ?? '').toString().trim();
  if (year.isNotEmpty && year != '0') parts.add(year);
  return parts.join(' · ');
}

int librarianPercent(dynamic p) {
  if (p == null) return 0;
  final n = p is num ? p.toDouble() : double.tryParse(p.toString());
  if (n == null || n.isNaN) return 0;
  return n.round().clamp(0, 100);
}

Color librarianClothColor(String title) {
  var hash = 2166136261;
  for (final rune in title.runes) {
    hash ^= rune;
    hash = (hash * 16777619) & 0xffffffff;
  }
  return _kClothColors[hash % _kClothColors.length];
}

String librarianInitials(String title) {
  final cleaned = title.replaceFirst(RegExp(r'^(the|a|an)\s+', caseSensitive: false), '');
  final words = cleaned
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty && RegExp(r'^[A-Za-z0-9]').hasMatch(w))
      .toList();
  return words.take(2).map((w) => w[0].toUpperCase()).join();
}

int _byNewest(Map<String, dynamic> a, Map<String, dynamic> b) {
  final bt = librarianToMs(b['closed'] ?? b['updated'] ?? b['created']);
  final at = librarianToMs(a['closed'] ?? a['updated'] ?? a['created']);
  return bt.compareTo(at);
}

String _normalizeMatch(String? s) {
  var t = (s ?? '').toLowerCase();
  t = t.replaceAll(RegExp(r'\(.*?\)|\[.*?\]'), ' ');
  t = t.replaceAll('&', ' and ');
  t = t.replaceAll(RegExp(r"['’]"), '');
  t = t.replaceAll(RegExp(r'[^a-z0-9]+'), ' ');
  t = t.replaceAll(RegExp(r'\b(the|a|an)\b'), ' ');
  return t.replaceAll(RegExp(r'\s+'), ' ').trim();
}

String _cleanAudibleTitle(String? title) {
  return (title ?? '')
      .replaceAll(
        RegExp(
          r'\s*\((?:[^)]*\b(?:edition|unabridged|dramatized|dramatised|book \d+)\b[^)]*)\)',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(
        RegExp(r'[,:]?\s*(?:book|volume|vol\.?|part)\s*\d+(?:\.\d+)?\s*$', caseSensitive: false),
        '',
      )
      .replaceAll(RegExp(r':\s*a novel\s*$', caseSensitive: false), '')
      .trim();
}

bool _titlesMatch(String? a, String? b) {
  final na = _normalizeMatch(a);
  final nb = _normalizeMatch(b);
  if (na.isEmpty || nb.isEmpty) return false;
  if (na == nb) return true;
  final shorter = na.length < nb.length ? na : nb;
  final longer = na.length < nb.length ? nb : na;
  if (shorter.length >= 4 && longer.startsWith('$shorter ')) return true;
  if (shorter.length >= 5 && longer.endsWith(' $shorter')) return true;
  return false;
}

String _authorSurname(String? author) {
  final first = (author ?? '').split(RegExp(r',|&| and ')).first;
  final words = _normalizeMatch(first).split(' ').where((w) => w.isNotEmpty).toList();
  return words.isEmpty ? '' : words.last;
}

bool _authorsMatch(String? a, String? b) {
  final na = _normalizeMatch(a);
  final nb = _normalizeMatch(b);
  if (na.isEmpty || nb.isEmpty) return true;
  final ca = na.replaceAll(' ', '');
  final cb = nb.replaceAll(' ', '');
  if (na == nb || ca == cb) return true;
  final surname = _authorSurname(b);
  if (surname.isNotEmpty && na.split(' ').contains(surname)) return true;
  return cb.length >= 4 && (ca.contains(cb) || cb.contains(ca));
}

class LibrarianException implements Exception {
  final String message;
  final int status;
  final bool offline;

  const LibrarianException(this.message, {this.status = 0, this.offline = false});

  @override
  String toString() => message;
}

/// Client and state holder for the server's `/librarian/v1` API.
///
/// Uses Absorb's active Audiobookshelf server URL and bearer token (never stored
/// separately) and transparently refreshes on HTTP 401 via [ApiService].
class LibrarianService extends ChangeNotifier {
  static final LibrarianService _instance = LibrarianService._();
  factory LibrarianService() => _instance;
  LibrarianService._();

  static const _basePath = '/librarian/v1';
  static const _appLinksChannel = MethodChannel('com.barnabas.absorb/app_links');

  /// Parse `absorb://item/<id>` or legacy `absseries://item/<id>` deep links.
  static String? parseItemDeepLink(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if ((scheme != 'absorb' && scheme != 'absseries') || uri.host.toLowerCase() != 'item') {
      return null;
    }
    if (uri.pathSegments.isEmpty) return null;
    final id = Uri.decodeComponent(uri.pathSegments.first).trim();
    return id.isEmpty ? null : id;
  }

  AuthProvider? _auth;
  String? _accountKey;

  Map<String, dynamic>? _health;
  Map<String, dynamic>? _me;
  List<Map<String, dynamic>>? _open;
  List<Map<String, dynamic>>? _done;
  List<Map<String, dynamic>>? _follows;
  String _lastSearchQuery = '';
  List<Map<String, dynamic>>? _lastSearchResults;
  bool _online = true;
  bool? _availableOnServer;
  Future<List<Map<String, dynamic>>>? _refreshingOpen;
  final Set<String> _announcedReady = {};
  Timer? _backgroundPollTimer;

  /// Fired when a previously open request finishes and becomes `ready`.
  void Function(Map<String, dynamic> request)? onRequestReady;

  Map<String, dynamic>? get health => _health;
  Map<String, dynamic>? get me => _me;
  List<Map<String, dynamic>>? get openRequests => _open;
  List<Map<String, dynamic>>? get doneRequests => _done;
  List<Map<String, dynamic>>? get follows => _follows;
  String get lastSearchQuery => _lastSearchQuery;
  List<Map<String, dynamic>>? get lastSearchResults => _lastSearchResults;
  bool get online => _online;
  bool get isPaused => _health != null && _health!['librarian'] == false;
  bool get isAvailableOnServer => _availableOnServer == true;

  bool get signedIn =>
      _auth != null && _auth!.isAuthenticated && !_auth!.isBookOrbit && (_auth!.activeServerUrl?.isNotEmpty ?? false);

  bool get isAdmin {
    final u = _me?['user'];
    if (u is Map && u['admin'] == true) return true;
    if (_me?['is_admin'] == true) return true;
    return _auth?.isAdmin == true;
  }

  int get openCount => _open?.length ?? 0;

  int get activeCount =>
      (_open ?? const []).where((r) => kLibrarianActive.contains(r['state'])).length;

  void bindAuth(AuthProvider auth) {
    _auth = auth;
    final nextKey = '${auth.activeServerUrl ?? ''}|${auth.username ?? ''}|${auth.backend.key}';
    if (_accountKey != null && _accountKey != nextKey) {
      reset();
    }
    _accountKey = nextKey;
  }

  void reset() {
    _health = null;
    _me = null;
    _open = null;
    _done = null;
    _follows = null;
    _lastSearchQuery = '';
    _lastSearchResults = null;
    _online = true;
    _availableOnServer = null;
    _announcedReady.clear();
    notifyListeners();
  }

  void startBackgroundPolling() {
    _backgroundPollTimer?.cancel();
    _backgroundPollTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      if (signedIn && activeCount > 0) {
        unawaited(refreshOpen().catchError((_) => <Map<String, dynamic>>[]));
      }
    });
  }

  void stopBackgroundPolling() {
    _backgroundPollTimer?.cancel();
    _backgroundPollTimer = null;
  }

  Map<String, dynamic>? findRequestById(String? id) {
    if (id == null || id.isEmpty) return null;
    for (final r in _open ?? const <Map<String, dynamic>>[]) {
      if (r['id']?.toString() == id) return r;
    }
    for (final r in _done ?? const <Map<String, dynamic>>[]) {
      if (r['id']?.toString() == id) return r;
    }
    return null;
  }

  Map<String, dynamic>? findFollowById(String? id) {
    if (id == null || id.isEmpty) return null;
    for (final f in _follows ?? const <Map<String, dynamic>>[]) {
      if (f['id']?.toString() == id) return f;
    }
    return null;
  }

  String? coverUrl(dynamic cover) {
    if (cover == null) return null;
    final s = cover.toString().trim();
    if (s.isEmpty) return null;
    if (s.startsWith('http://') || s.startsWith('https://')) return s;
    final base = _auth?.activeServerUrl?.replaceAll(RegExp(r'/+$'), '');
    if (base == null || base.isEmpty || !s.startsWith('/')) return null;
    final token = _auth?.token;
    if (token == null || token.isEmpty) return '$base$s';
    final sep = s.contains('?') ? '&' : '?';
    return '$base$s${sep}token=${Uri.encodeQueryComponent(token)}';
  }

  Map<String, String> get coverHeaders {
    final api = _auth?.apiService;
    return api?.mediaHeaders ?? const {};
  }

  void _setOnline(bool value) {
    if (_online != value) {
      _online = value;
      notifyListeners();
    }
  }

  Future<dynamic> _api(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 20),
    bool auth = true,
  }) async {
    final authProv = _auth;
    final rawBase = authProv?.activeServerUrl?.replaceAll(RegExp(r'/+$'), '');
    if (rawBase == null || rawBase.isEmpty) {
      _setOnline(false);
      throw const LibrarianException('Not connected to your server', offline: true);
    }

    Future<http.Response> sendOnce() async {
      final uri = Uri.parse('$rawBase$_basePath$path');
      final headers = <String, String>{
        ...?authProv?.customHeaders,
        'Accept': 'application/json',
        'User-Agent': ApiService.userAgent,
      };
      final token = authProv?.token;
      if (auth && token != null && token.isNotEmpty) {
        headers['Authorization'] = 'Bearer $token';
      }
      if (body != null) {
        headers['Content-Type'] = 'application/json';
      }
      final encoded = body != null ? jsonEncode(body) : null;
      final req = switch (method) {
        'GET' => http.get(uri, headers: headers),
        'POST' => http.post(uri, headers: headers, body: encoded),
        'PUT' => http.put(uri, headers: headers, body: encoded),
        'DELETE' => http.delete(uri, headers: headers, body: encoded),
        _ => throw ArgumentError('Unsupported method $method'),
      };
      return req.timeout(timeout);
    }

    try {
      var res = await sendOnce();
      if (res.statusCode == 401 && auth) {
        final api = authProv?.apiService;
        final refreshed = api != null ? await api.refreshAccessTokenNow() : false;
        if (refreshed) {
          res = await sendOnce();
        }
        if (res.statusCode == 401) {
          throw const LibrarianException(
            'The Librarian didn\'t accept your sign-in. Try signing out and back in.',
            status: 401,
          );
        }
      }

      _setOnline(true);

      dynamic parsed;
      final trimmed = res.body.trim();
      if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
        try {
          parsed = jsonDecode(trimmed);
        } catch (_) {
          parsed = res.body;
        }
      } else {
        parsed = res.body;
      }

      if (res.statusCode >= 400) {
        String msg;
        if (parsed is Map && parsed['error'] != null) {
          msg = parsed['error'].toString();
        } else if (parsed is String && parsed.trim().isNotEmpty && parsed.length < 200 && !parsed.contains('<')) {
          msg = parsed.trim();
        } else if (res.statusCode == 404) {
          msg = 'Not found on your server';
        } else if (res.statusCode >= 500) {
          msg = 'Your server had a problem (HTTP ${res.statusCode})';
        } else {
          msg = 'HTTP ${res.statusCode}';
        }
        throw LibrarianException(msg, status: res.statusCode);
      }

      if (parsed is String && trimmed.startsWith('<')) {
        _availableOnServer = false;
        throw const LibrarianException('Your server doesn\'t have the Librarian', status: 404);
      }

      _availableOnServer = true;
      return parsed;
    } on LibrarianException {
      rethrow;
    } catch (e) {
      debugPrint('[Librarian] $method $path failed: $e');
      _setOnline(false);
      throw const LibrarianException('Can\'t reach your server', offline: true);
    }
  }

  Map<String, dynamic> _unwrapMap(dynamic res, String key) {
    if (res is Map<String, dynamic>) {
      final inner = res[key];
      if (inner is Map<String, dynamic>) return inner;
      return res;
    }
    return <String, dynamic>{};
  }

  /* ----- Server and account ----- */

  Future<Map<String, dynamic>> loadHealth() async {
    final res = await _api('GET', '/health', auth: false, timeout: const Duration(seconds: 8));
    final map = res is Map<String, dynamic> ? res : <String, dynamic>{};
    _health = map;
    notifyListeners();
    return map;
  }

  Future<bool> probeAvailable() async {
    if (!signedIn) return false;
    try {
      await loadHealth();
      return _availableOnServer == true;
    } catch (_) {
      return _availableOnServer == true;
    }
  }

  Future<Map<String, dynamic>> loadMe() async {
    final res = await _api('GET', '/me');
    final map = res is Map<String, dynamic> ? res : <String, dynamic>{};
    _me = map;
    notifyListeners();
    return map;
  }

  Future<Map<String, dynamic>> saveNotifications(Map<String, dynamic> patch) async {
    final res = await _api('PUT', '/me/notifications', body: patch);
    final map = res is Map<String, dynamic> ? res : <String, dynamic>{};
    if (map['notifications'] != null) {
      _me = map;
      notifyListeners();
    }
    return map;
  }

  Future<void> sendTestNotification([String? libraryItemId]) async {
    await _api(
      'POST',
      '/me/notifications/test',
      body: libraryItemId != null && libraryItemId.isNotEmpty
          ? {'library_item_id': libraryItemId}
          : <String, dynamic>{},
    );
  }

  /* ----- Finding and requesting ----- */

  Future<List<Map<String, dynamic>>> search(String query) async {
    final res = await _api(
      'GET',
      '/search?q=${Uri.encodeQueryComponent(query)}',
      timeout: const Duration(seconds: 30),
    );
    final rawList = (res is Map ? res['results'] : null) as List<dynamic>? ?? const [];
    final results = rawList
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
    _lastSearchQuery = query;
    _lastSearchResults = results;
    notifyListeners();
    return results;
  }

  void clearSearch() {
    _lastSearchQuery = '';
    _lastSearchResults = null;
    notifyListeners();
  }

  void patchSearchResult(String key, Map<String, dynamic> patch) {
    final list = _lastSearchResults;
    if (list == null) return;
    final idx = list.indexWhere((r) => r['key']?.toString() == key);
    if (idx < 0) return;
    list[idx] = {...list[idx], ...patch};
    notifyListeners();
  }

  Future<Map<String, dynamic>> request(Map<String, dynamic> result) async {
    final raw = await _api('POST', '/requests', body: {'book': result['_book']});
    final r = _unwrapMap(raw, 'request');
    if (r['id'] != null) _upsertRequest(r);
    return r;
  }

  Future<List<Map<String, dynamic>>> refreshOpen() {
    return _refreshingOpen ??= _doRefreshOpen().whenComplete(() {
      _refreshingOpen = null;
    });
  }

  Future<List<Map<String, dynamic>>> _doRefreshOpen() async {
    final before = _open;
    final res = await _api('GET', '/requests?status=open');
    final raw = (res is Map ? res['requests'] : null) as List<dynamic>? ?? const [];
    final list = raw.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
    final open = list.where((r) => !kLibrarianDone.contains(r['state'])).toList();
    final finished = list.where((r) => kLibrarianDone.contains(r['state'])).toList();
    _open = open;

    if (before != null) {
      for (final old in before) {
        final oldId = old['id']?.toString();
        if (oldId == null) continue;
        final stillHere = open.any((r) => r['id']?.toString() == oldId) ||
            finished.any((r) => r['id']?.toString() == oldId);
        if (stillHere) continue;
        try {
          final fetched = await getRequest(oldId);
          if (fetched['id'] != null) finished.add(fetched);
        } catch (_) {}
      }
    }

    for (final r in finished) {
      _upsertRequest(r, notify: false);
      final id = r['id']?.toString();
      if (r['state'] == 'ready' &&
          id != null &&
          before != null &&
          before.any((b) => b['id']?.toString() == id) &&
          _announcedReady.add(id)) {
        onRequestReady?.call(r);
      }
    }
    notifyListeners();
    return open;
  }

  Future<Map<String, dynamic>> getRequest(String id) async {
    final res = await _api('GET', '/requests/${Uri.encodeComponent(id)}');
    return _unwrapMap(res, 'request');
  }

  Future<List<Map<String, dynamic>>> loadDone() async {
    final res = await _api('GET', '/requests?status=done');
    final raw = (res is Map ? res['requests'] : null) as List<dynamic>? ?? const [];
    final list = raw.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList()
      ..sort(_byNewest);
    _done = list.take(50).toList();
    notifyListeners();
    return _done!;
  }

  Future<({List<Map<String, dynamic>> open, List<Map<String, dynamic>> done})> loadEveryone() async {
    final results = await Future.wait([
      _api('GET', '/requests?status=open&all=1'),
      _api('GET', '/requests?status=done&all=1'),
    ]);
    final openRaw = (results[0] is Map ? results[0]['requests'] : null) as List<dynamic>? ?? const [];
    final doneRaw = (results[1] is Map ? results[1]['requests'] : null) as List<dynamic>? ?? const [];
    final openAll = openRaw.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
    final doneAll = doneRaw.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();

    final open = openAll.where((r) => !kLibrarianDone.contains(r['state'])).toList();
    final done = [
      ...openAll.where((r) => kLibrarianDone.contains(r['state'])),
      ...doneAll,
    ]..sort(_byNewest);
    return (open: open, done: done.take(50).toList());
  }

  Future<Map<String, dynamic>> retry(String id) async {
    final res = _unwrapMap(await _api('POST', '/requests/${Uri.encodeComponent(id)}/retry'), 'request');
    if (res['id'] != null && _isMine(res)) _upsertRequest(res);
    return res;
  }

  Future<Map<String, dynamic>> cancel(String id) async {
    final res = _unwrapMap(await _api('DELETE', '/requests/${Uri.encodeComponent(id)}'), 'request');
    if (res['id'] == null || res['state'] == null) {
      _markCancelled(id);
    } else if (_isMine(res)) {
      _upsertRequest(res);
    }
    return res;
  }

  bool _isMine(Map<String, dynamic> request) {
    final meId = _auth?.userId;
    final reqUserId = (request['user'] is Map) ? request['user']['id']?.toString() : null;
    return reqUserId == null || meId == null || reqUserId == meId;
  }

  void _upsertRequest(Map<String, dynamic> r, {bool notify = true}) {
    final id = r['id']?.toString();
    if (id == null) return;
    final isDone = kLibrarianDone.contains(r['state']);
    if (_open != null) {
      _open = _open!.where((x) => x['id']?.toString() != id).toList();
      if (!isDone) _open!.insert(0, r);
    }
    if (_done != null) {
      _done = _done!.where((x) => x['id']?.toString() != id).toList();
      if (isDone) {
        _done!.insert(0, r);
        _done!.sort(_byNewest);
      }
    }
    if (notify) notifyListeners();
  }

  void _markCancelled(String id) {
    final existing = findRequestById(id);
    if (existing != null) {
      _upsertRequest({
        ...existing,
        'state': 'cancelled',
        'closed': DateTime.now().millisecondsSinceEpoch,
      });
    } else if (_open != null) {
      _open = _open!.where((x) => x['id']?.toString() != id).toList();
      notifyListeners();
    }
  }

  /* ----- Following ----- */

  Future<Map<String, dynamic>> itemFollow(String libraryItemId) async {
    final res = await _api('GET', '/items/${Uri.encodeComponent(libraryItemId)}/follow');
    return res is Map<String, dynamic> ? res : <String, dynamic>{};
  }

  Future<List<Map<String, dynamic>>> loadFollows() async {
    final res = await _api('GET', '/follows');
    final raw = (res is Map ? res['follows'] : null) as List<dynamic>? ?? const [];
    _follows = raw.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
    notifyListeners();
    return _follows!;
  }

  Future<Map<String, dynamic>> follow(Map<String, dynamic> body) async {
    final f = _unwrapMap(await _api('POST', '/follows', body: body), 'follow');
    if (f['id'] != null) _upsertFollow(f);
    return f;
  }

  Future<void> unfollow(String id) async {
    await _api('DELETE', '/follows/${Uri.encodeComponent(id)}');
    if (_follows != null) {
      _follows = _follows!.where((f) => f['id']?.toString() != id).toList();
      notifyListeners();
    }
  }

  Future<Map<String, dynamic>> checkFollow(String id) async {
    final f = _unwrapMap(await _api('POST', '/follows/${Uri.encodeComponent(id)}/check'), 'follow');
    if (f['id'] != null) _upsertFollow(f);
    return f;
  }

  void _upsertFollow(Map<String, dynamic> f) {
    final id = f['id']?.toString();
    if (id == null) return;
    final list = List<Map<String, dynamic>>.from(_follows ?? const []);
    final idx = list.indexWhere((x) => x['id']?.toString() == id);
    if (idx >= 0) {
      list[idx] = f;
    } else {
      list.insert(0, f);
    }
    _follows = list;
    notifyListeners();
  }

  /* ----- Series-missing book matching & ASIN-first requesting ----- */

  /// Match an Audible series book against current open + done Librarian requests.
  Map<String, dynamic>? findMatchingRequest(
    Map<String, dynamic> audibleBook, {
    String seriesName = '',
  }) {
    final all = <Map<String, dynamic>>[
      ...?_open,
      ...?_done,
    ];
    if (all.isEmpty) return null;

    final asin = (audibleBook['asin'] ?? '').toString().trim();
    final title = (audibleBook['title'] ?? '').toString().trim();
    final cleaned = _cleanAudibleTitle(title);
    final titles = <String>{
      if (title.isNotEmpty) title,
      if (cleaned.isNotEmpty) cleaned,
    }.toList();
    final bookSeq = (audibleBook['sequence'] ?? '').toString().trim();

    final matches = all.where((r) {
      final rb = r['book'];
      if (rb is! Map) return false;
      final rAsin = (rb['asin'] ?? '').toString().trim();
      if (asin.isNotEmpty && rAsin.isNotEmpty && rAsin == asin) return true;
      final rTitle = (rb['title'] ?? '').toString();
      final rSub = (rb['subtitle'] ?? '').toString();
      if (titles.any((t) =>
          _titlesMatch(rTitle, t) ||
          (rSub.isNotEmpty && _titlesMatch(rSub, t)) ||
          (rSub.isNotEmpty && _titlesMatch('$rTitle $rSub', t)))) {
        return true;
      }
      final rSeries = (rb['series'] ?? '').toString();
      final rSeq = (rb['series_num'] ?? '').toString().trim();
      if (seriesName.isNotEmpty &&
          bookSeq.isNotEmpty &&
          rSeries.isNotEmpty &&
          _titlesMatch(rSeries, seriesName) &&
          rSeq == bookSeq) {
        return true;
      }
      return false;
    }).toList();

    if (matches.isEmpty) return null;
    matches.sort((a, b) =>
        (_kStateRank[b['state']] ?? 0).compareTo(_kStateRank[a['state']] ?? 0));
    return matches.first;
  }

  /// Request an Audible book via Librarian: ASIN-first lookup, title/author/series
  /// fallback queries, and direct `_book` metadata POST when search has no match.
  Future<({String state, String? requestId, String? libraryItemId})> requestAudibleBook(
    Map<String, dynamic> book, {
    String seriesName = '',
  }) async {
    final rawAuthor = (book['authors'] ?? book['authorName'] ?? book['author'] ?? '').toString();
    final firstAuthor = rawAuthor.split(RegExp(r',|&| and ')).first.trim();
    final rawTitle = (book['title'] ?? '').toString().trim();
    final cleaned = _cleanAudibleTitle(rawTitle);
    final asin = (book['asin'] ?? '').toString().trim();
    final bookSeq = (book['sequence'] ?? '').toString().trim();
    final titles = <String>{
      if (rawTitle.isNotEmpty) rawTitle,
      if (cleaned.isNotEmpty) cleaned,
    }.toList();

    final queries = <String>[];
    if (asin.isNotEmpty) queries.add(asin);
    final q1 = '$cleaned $firstAuthor'.trim();
    if (q1.isNotEmpty) queries.add(q1);
    if (seriesName.isNotEmpty && !_normalizeMatch(cleaned).contains(_normalizeMatch(seriesName))) {
      queries.add('$seriesName $cleaned $firstAuthor'.trim());
    }
    final shortTitle = cleaned.split(':').first.trim();
    if (shortTitle.isNotEmpty && shortTitle != cleaned) {
      queries.add('$shortTitle $firstAuthor'.trim());
    }

    final uniqueQueries = queries.toSet().where((q) => q.isNotEmpty).toList();
    Map<String, dynamic>? hit;

    for (final q in uniqueQueries) {
      List<Map<String, dynamic>> results;
      try {
        final res = await _api(
          'GET',
          '/search?q=${Uri.encodeQueryComponent(q)}',
          timeout: const Duration(seconds: 30),
        );
        final raw = (res is Map ? res['results'] : null) as List<dynamic>? ?? const [];
        results = raw.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
      } on LibrarianException catch (e) {
        if (e.offline) rethrow;
        continue;
      }

      if (asin.isNotEmpty) {
        for (final r in results) {
          final innerBook = r['_book'];
          final rAsin = (r['asin'] ?? (innerBook is Map ? innerBook['asin'] : null) ?? '').toString().trim();
          if (rAsin == asin) {
            hit = r;
            break;
          }
        }
        if (hit != null) break;
      }

      final byAuthor = results.where((r) => _authorsMatch(r['author']?.toString(), firstAuthor)).toList();
      hit = byAuthor.where((r) => titles.any((t) => _titlesMatch(r['title']?.toString(), t))).firstOrNull ??
          byAuthor
              .where((r) {
                final sub = (r['subtitle'] ?? '').toString();
                if (sub.isEmpty) return false;
                final t0 = (r['title'] ?? '').toString();
                return titles.any((t) => _titlesMatch(sub, t) || _titlesMatch('$t0 $sub', t));
              })
              .firstOrNull ??
          (seriesName.isNotEmpty && bookSeq.isNotEmpty
              ? byAuthor
                  .where((r) =>
                      r['series'] != null &&
                      _titlesMatch(r['series'].toString(), seriesName) &&
                      (r['series_num'] ?? '').toString().trim() == bookSeq)
                  .firstOrNull
              : null);
      if (hit != null) break;
    }

    if (hit != null) {
      final st = (hit['state'] ?? '').toString();
      if (st == 'owned' || st == 'ready') {
        return (state: 'owned', requestId: null, libraryItemId: hit['library_item_id']?.toString());
      }
      if (st == 'requested' || kLibrarianOpen.contains(st)) {
        return (state: st, requestId: hit['request_id']?.toString(), libraryItemId: null);
      }
      final r = await request(hit);
      final rState = (r['state'] ?? 'searching').toString();
      if (rState == 'owned' || rState == 'ready') {
        return (state: 'owned', requestId: null, libraryItemId: r['library_item_id']?.toString());
      }
      return (state: rState, requestId: r['id']?.toString(), libraryItemId: null);
    }

    // Direct metadata fallback when search had no match.
    final releaseDate = (book['releaseDate'] ?? '').toString();
    final year = releaseDate.length >= 4 ? int.tryParse(releaseDate.substring(0, 4)) : null;
    final cover = (book['coverUrl'] ?? book['cover'] ?? '').toString();
    final fallbackBook = <String, dynamic>{
      'title': cleaned.isNotEmpty ? cleaned : rawTitle,
      'subtitle': (book['subtitle'] ?? '').toString(),
      'author': firstAuthor,
      'author_name': firstAuthor,
      'series': seriesName,
      'series_num': bookSeq,
      'year': year,
      'cover': cover,
      'cover_url': cover,
      'asin': asin,
    };
    final r = await request({'_book': fallbackBook});
    final rState = (r['state'] ?? 'searching').toString();
    if (rState == 'owned' || rState == 'ready') {
      return (state: 'owned', requestId: null, libraryItemId: r['library_item_id']?.toString());
    }
    return (state: rState, requestId: r['id']?.toString(), libraryItemId: null);
  }

  /* ----- Notifications (ntfy) ----- */

  String? ntfyLink([Map<String, dynamic>? n]) {
    final notif = n ?? (_me?['notifications'] as Map<String, dynamic>?);
    final topic = notif?['ntfy_topic']?.toString();
    if (topic == null || topic.isEmpty) return null;
    var host = 'ntfy.sh';
    var secure = true;
    final rawUrl = (notif?['ntfy_server'] ?? notif?['subscribe_url'])?.toString();
    if (rawUrl != null && rawUrl.isNotEmpty) {
      final parsed = Uri.tryParse(rawUrl);
      if (parsed != null && parsed.host.isNotEmpty) {
        host = parsed.hasPort ? '${parsed.host}:${parsed.port}' : parsed.host;
        secure = parsed.scheme != 'http';
      }
    }
    return 'ntfy://$host/${Uri.encodeComponent(topic)}?display=Audiobooks${secure ? '' : '&secure=false'}';
  }

  Future<bool> ntfyInstalled() async {
    try {
      final ok = await _appLinksChannel.invokeMethod<bool>('isInstalled', {'package': kNtfyPackage});
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _openExternal(String url) async {
    try {
      final ok = await _appLinksChannel.invokeMethod<bool>('open', {'url': url});
      if (ok == true) return true;
    } catch (_) {}
    try {
      return await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>?> prepareNotifications() async {
    var notif = _me?['notifications'] as Map<String, dynamic>?;
    if (notif == null) {
      final loaded = await loadMe();
      notif = loaded['notifications'] as Map<String, dynamic>?;
    }
    if (notif == null) return null;
    final patch = <String, dynamic>{};
    if (notif['enabled'] != true) patch['enabled'] = true;
    if (notif['click_template'] != kLibrarianClickTemplate) {
      patch['click_template'] = kLibrarianClickTemplate;
    }
    if (patch.isEmpty) return notif;
    final updated = await saveNotifications(patch);
    return updated['notifications'] as Map<String, dynamic>? ?? notif;
  }

  /// Opens ntfy subscribe screen, or Play Store if ntfy isn't installed.
  /// Returns `'opened'` or `'install'`.
  Future<String> subscribeInNtfy() async {
    final notif = await prepareNotifications();
    final link = ntfyLink(notif);
    if (link == null) {
      throw const LibrarianException('Your server didn\'t send a notification feed');
    }
    if (await _openExternal(link)) return 'opened';
    await installNtfy();
    return 'install';
  }

  Future<void> installNtfy() async {
    if (await _openExternal('market://details?id=$kNtfyPackage')) return;
    await launchUrl(
      Uri.parse('https://play.google.com/store/apps/details?id=$kNtfyPackage'),
      mode: LaunchMode.externalApplication,
    );
  }

  /// Turn on Tailscale if asked and wait for the server's Librarian health endpoint.
  Future<void> reconnect({bool turnOnTailscale = false}) async {
    if (turnOnTailscale) {
      final ts = TailscaleService();
      final s = await ts.refresh();
      if (s.installed && !s.connected) {
        final ok = await ts.turnOn();
        if (!ok) {
          throw const LibrarianException(
            'Tailscale didn\'t connect. Open the Tailscale app to check it\'s signed in.',
            offline: true,
          );
        }
      }
    }
    for (var i = 0; ; i++) {
      try {
        await loadHealth();
        return;
      } on LibrarianException catch (e) {
        if (!e.offline || i >= 2) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 1500));
      }
    }
  }
}
