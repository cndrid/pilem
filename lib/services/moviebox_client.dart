/// Client MovieBox — provider utama Pilem M0.
///
/// Meniru aplikasi mobile MovieBox: sesi pengunjung (JWT), tiap request
/// ditandatangani (lihat `moviebox_signing.dart`), rotasi 7 host cadangan,
/// retry status retryable, dan penggabungan 3 sumber stream (detektor
/// detail + play-info DASH + daftar resource) dengan pemulihan tautan
/// rusak. Semua pesan error dilempar sebagai [ProviderException]
/// berbahasa Indonesia yang ramah.
///
/// ATURAN CLEAN-ROOM: perilaku ditulis ulang dari nol dalam Dart dari
/// riset `replica/provider-notes.md`; tidak ada blok kode target yang
/// disalin. Materi kunci HMAC TIDAK di-hardcode — disuntikkan lewat
/// [hmacKey] (lihat `moviebox_signing.dart`).
library;

// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';

import '../models/catalog.dart';
import 'moviebox_signing.dart';
import 'provider_helpers.dart';

/// Referer tetap yang wajib diteruskan ke pemutar untuk stream play-info.
const String movieBoxStreamReferer = 'https://sportslive.wine';

/// Host API cadangan MovieBox (dipakai berurutan; yang terakhir berhasil
/// dipakai dulu pada panggilan berikutnya).
const List<String> _hosts = [
  'https://api6.aoneroom.com',
  'https://api5.aoneroom.com',
  'https://api4.aoneroom.com',
  'https://api4sg.aoneroom.com',
  'https://api3.aoneroom.com',
  'https://api6sg.aoneroom.com',
  'https://api.inmoviebox.com',
];

/// Host yang dibalapkan saat play-info pertama masih Edge-Cache
/// (pratinjau): host yang sama dipakai aplikasi MovieBox resmi untuk
/// mencari manifest DASH di CDN yang tidak dibatasi pratinjau.
const List<String> _unpacedRaceHosts = [
  'https://api6.aoneroom.com',
  'https://api4sg.aoneroom.com',
  'https://api5.aoneroom.com',
  'https://api4.aoneroom.com',
  'https://api3.aoneroom.com',
];

/// Anggaran total balapan host play-info (mirip aplikasi MovieBox resmi).
const Duration _unpacedRaceBudget = Duration(seconds: 5);

/// Status yang memicu coba host berikutnya.
const List<int> _retryStatuses = [403, 406, 407, 429, 500, 502, 503, 504];

const String _visitorLoginPath =
    '/wefeed-mobile-bff/user-api/visitor-login';
const String _searchPath = '/wefeed-mobile-bff/subject-api/search/v2';

// ---------------------------------------------------------------------------
// Sesi pengunjung
// ---------------------------------------------------------------------------

/// Sesi pengunjung MovieBox (token JWT + masa berlaku dari klaim `exp`).
class MovieBoxSession {
  MovieBoxSession({
    required this.token,
    this.userId,
    this.expiresAt,
    int? createdAt,
  }) : createdAt =
            createdAt ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;

  factory MovieBoxSession.fromToken(
    String token, {
    String? explicitUid,
  }) {
    final (uid, exp) = parseJwtClaims(token);
    return MovieBoxSession(
      token: token,
      userId: explicitUid ?? uid,
      expiresAt: exp,
    );
  }

  factory MovieBoxSession.fromJson(Map<String, dynamic> json) {
    return MovieBoxSession(
      token: json['token'] as String? ?? '',
      userId: json['userId'] as String?,
      expiresAt: (json['expiresAt'] as num?)?.toInt(),
      createdAt: (json['createdAt'] as num?)?.toInt(),
    );
  }

  final String token;
  final String? userId;

  /// Masa kedaluwarsa token, detik epoch (null bila token tak membawa `exp`).
  final int? expiresAt;

  /// Kapan sesi dibuat, detik epoch.
  final int createdAt;

  /// Valid bila token tidak kosong dan `sekarang + 60 dtk < exp`;
  /// tanpa `exp`, fallback 7 hari sejak sesi dibuat.
  bool get isValid {
    if (token.trim().isEmpty) return false;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (expiresAt != null) return now + 60 < expiresAt!;
    return now < createdAt + 7 * 24 * 3600;
  }

  Map<String, dynamic> toJson() => {
    'token': token,
    'userId': userId,
    'expiresAt': expiresAt,
    'createdAt': createdAt,
  };
}

/// Urai klaim `exp` dan `userId`/`uid`/`sub` dari payload JWT (base64url,
/// tanpa verifikasi tanda tangan — hanya dibaca).
(String?, int?) parseJwtClaims(String token) {
  final parts = token.split('.');
  if (parts.length < 2) return (null, null);
  var payloadB64 = parts[1];
  final padding = (4 - payloadB64.length % 4) % 4;
  if (padding > 0) payloadB64 += '=' * padding;
  try {
    final bytes = base64Url.decode(payloadB64);
    final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    String? uid;
    final rawUid =
        json['userId'] ?? json['uid'] ?? json['sub'];
    if (rawUid is String) {
      uid = rawUid;
    } else if (rawUid is num) {
      uid = rawUid.toString();
    }
    int? exp;
    final rawExp = json['exp'];
    if (rawExp is num) {
      exp = rawExp.toInt();
    } else if (rawExp is String) {
      exp = int.tryParse(rawExp);
    }
    return (uid, exp);
  } catch (_) {
    return (null, null);
  }
}

// ---------------------------------------------------------------------------
// Error internal (dipetakan ke ProviderException di batas publik)
// ---------------------------------------------------------------------------

class _MbFailure implements Exception {
  _MbFailure({this.status, required this.kind, required this.message});

  /// Kode status HTTP terakhir yang bermakna, bila ada.
  final int? status;

  /// 'network' | 'status' | 'parse' | 'hostsExhausted' | 'missingToken'.
  final String kind;
  final String message;
}

// ---------------------------------------------------------------------------
// Client
// ---------------------------------------------------------------------------

/// Client HTTP MovieBox (dio diinjeksikan supaya bisa di-mock di tes).
class MovieBoxClient {
  MovieBoxClient({
    Dio? dio,
    List<int> hmacKey = const [],
    Future<Map<String, dynamic>?> Function()? loadSession,
    Future<void> Function(Map<String, dynamic> sessionJson)? saveSession,
    Future<void> Function()? clearSession,
  }) : _dio =
            dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 3),
                receiveTimeout: const Duration(seconds: 12),
              ),
            ),
       _hmacKey = hmacKey,
       _loadSession = loadSession,
       _saveSession = saveSession,
       _clearSession = clearSession {
    final info = generateClientInfoAndUa();
    userAgent = info.userAgent;
    _clientInfo = info.clientInfo;
    _spoofedIp = randomSpoofedIp();
  }

  final Dio _dio;

  /// Materi kunci HMAC-MD5 (disuntikkan runtime; TIDAK di-hardcode).
  final List<int> _hmacKey;
  final Future<Map<String, dynamic>?> Function()? _loadSession;
  final Future<void> Function(Map<String, dynamic>)? _saveSession;
  final Future<void> Function()? _clearSession;

  /// User-Agent instans ini (dipakai juga sebagai header putar MP4).
  late final String userAgent;
  late final String _clientInfo;
  late final String _spoofedIp;

  int _activeBaseIdx = 0;
  MovieBoxSession? _session;
  Future<MovieBoxSession>? _sessionFuture;
  bool _persistedChecked = false;

  // -- sesi ---------------------------------------------------------------

  /// Pastikan ada sesi yang valid; mengembalikan token.
  Future<String> ensureSession() async {
    final mem = _session;
    if (mem != null && mem.isValid) return mem.token;

    if (!_persistedChecked) {
      _persistedChecked = true;
      if (_loadSession != null) {
        try {
          final raw = await _loadSession();
          if (raw != null) {
            final persisted = MovieBoxSession.fromJson(raw);
            if (persisted.isValid) {
              _session = persisted;
              return persisted.token;
            }
          }
        } catch (_) {
          // Sesi tersimpan rusak — abaikan, minta sesi baru.
        }
      }
    }

    final pending = _sessionFuture;
    if (pending != null) return (await pending).token;
    final future = _fetchFreshSession().then((session) {
      _session = session;
      _persistSession(session);
      return session;
    });
    _sessionFuture = future;
    try {
      return (await future).token;
    } finally {
      _sessionFuture = null;
    }
  }

  Future<MovieBoxSession> _fetchFreshSession() async {
    final payload = await _requestHosts(
      'POST',
      _visitorLoginPath,
      body: '{}',
      token: null,
    );
    final token = payload['token'];
    if (token is! String || token.trim().isEmpty) {
      throw _MbFailure(
        kind: 'missingToken',
        message: 'Respons login pengunjung tidak berisi token.',
      );
    }
    String? uid;
    final rawUid = payload['uid'] ?? payload['userId'];
    if (rawUid is String) {
      uid = rawUid;
    } else if (rawUid is num) {
      uid = rawUid.toString();
    }
    return MovieBoxSession.fromToken(token, explicitUid: uid);
  }

  void _persistSession(MovieBoxSession session) {
    final save = _saveSession;
    if (save == null) return;
    unawaited(save(session.toJson()).catchError((_) {}));
  }

  /// Buang sesi (memori + tersimpan). Dipanggil saat 401/403/host habis.
  void invalidateSession() {
    _session = null;
    final clear = _clearSession;
    if (clear != null) unawaited(clear().catchError((_) {}));
  }

  Future<void> _absorbXUser(Response response) async {
    final raw = response.headers.value('x-user');
    if (raw == null || raw.isEmpty) return;
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final token = json['token'];
      if (token is String && token.isNotEmpty) {
        String? uid;
        final rawUid = json['uid'] ?? json['userId'];
        if (rawUid is String) {
          uid = rawUid;
        } else if (rawUid is num) {
          uid = rawUid.toString();
        }
        final session = MovieBoxSession.fromToken(
          token,
          explicitUid: uid,
        );
        _session = session;
        _persistSession(session);
      }
    } catch (_) {
      // Header x-user rusak — abaikan.
    }
  }

  // -- transport ----------------------------------------------------------

  /// Satu panggilan API (dengan sesi + ulang sekali saat 401/403 atau
  /// semua host habis). Mengembalikan isi `data` dari envelope.
  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    String? body,
  }) async {
    final token = await ensureSession();
    try {
      return await _requestHosts(method, path, body: body, token: token);
    } on _MbFailure catch (e) {
      if (e.status == 401 ||
          e.status == 403 ||
          e.kind == 'hostsExhausted') {
        invalidateSession();
        final fresh = await ensureSession();
        return await _requestHosts(method, path, body: body, token: fresh);
      }
      rethrow;
    }
  }

  /// Coba semua host cadangan berurutan untuk satu panggilan.
  Future<Map<String, dynamic>> _requestHosts(
    String method,
    String path, {
    String? body,
    String? token,
  }) async {
    var backoffMs = 50;
    int? lastStatus;
    var sawNetworkError = false;

    for (var i = 0; i < _hosts.length; i++) {
      if (i > 0) {
        await Future.delayed(Duration(milliseconds: backoffMs));
        backoffMs = 50;
      }
      final idx = (_activeBaseIdx + i) % _hosts.length;
      final url = '${_hosts[idx]}$path';
      final headers = buildSignedHeaders(
        method: method,
        url: url,
        body: body,
        authToken: token,
        userAgent: userAgent,
        clientInfo: _clientInfo,
        spoofedIp: _spoofedIp,
        hmacKey: _hmacKey,
      );
      try {
        final Response response;
        if (method == 'POST') {
          response = await _dio.postUri(
            Uri.parse(url),
            data: body,
            options: Options(headers: headers),
          );
        } else {
          response = await _dio.getUri(
            Uri.parse(url),
            options: Options(headers: headers),
          );
        }
        await _absorbXUser(response);
        final status = response.statusCode ?? 0;
        if (_retryStatuses.contains(status)) {
          _activeBaseIdx = (idx + 1) % _hosts.length;
          if (status == 429) {
            final retryAfter = response.headers.value('retry-after');
            final secs = int.tryParse(retryAfter ?? '');
            backoffMs = secs != null
                ? (secs * 1000).clamp(0, 3000)
                : 400;
          }
          lastStatus = status;
          continue;
        }
        if (status < 200 || status >= 300) {
          lastStatus = status;
          continue;
        }
        _activeBaseIdx = idx;
        final parsed = _unwrapEnvelope(response.data);
        if (parsed == null) continue; // Respons rusak → host berikut.
        return parsed;
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status != null) {
          lastStatus = status;
          if (status == 429) {
            final retryAfter = e.response?.headers.value('retry-after');
            final secs = int.tryParse(retryAfter ?? '');
            backoffMs = secs != null
                ? (secs * 1000).clamp(0, 3000)
                : 400;
          }
          if (_retryStatuses.contains(status)) {
            _activeBaseIdx = (idx + 1) % _hosts.length;
            continue;
          }
          // Status non-retryable (mis. 404): coba host berikut.
          continue;
        }
        sawNetworkError = true;
        _activeBaseIdx = (idx + 1) % _hosts.length;
        continue;
      }
    }

    if (lastStatus == 404) {
      throw _MbFailure(
        status: 404,
        kind: 'status',
        message: 'MovieBox mengembalikan 404.',
      );
    }
    if (lastStatus == 401 || lastStatus == 403) {
      throw _MbFailure(
        status: lastStatus,
        kind: 'status',
        message: 'MovieBox mengembalikan $lastStatus.',
      );
    }
    if (lastStatus == 429) {
      throw _MbFailure(
        status: 429,
        kind: 'status',
        message: 'MovieBox membatasi laju (429).',
      );
    }
    if (sawNetworkError && lastStatus == null) {
      throw _MbFailure(
        kind: 'network',
        message: 'Tidak bisa menjangkau MovieBox.',
      );
    }
    throw _MbFailure(
      kind: 'hostsExhausted',
      message: 'Semua host MovieBox habis dicoba.',
    );
  }

  /// Ambil play-info dengan isVip=true, lalu pastikan manifest DASH-nya
  /// tidak dibatasi pratinjau: bila respons pertama masih Edge-Cache
  /// (pratinjau 15 menit non-VIP), balapkan play-info yang sama ke
  /// [_unpacedRaceHosts] dan pakai respons pertama yang manifest-nya
  /// berada di CDN tidak-dibatasi ([unpacedDashCdnHost]). Bila tidak ada
  /// host yang memberi manifest tidak-dibatasi, kembalikan respons
  /// pertama apa adanya — stream pratinjau tetap lebih baik daripada
  /// tidak ada stream sama sekali.
  Future<({Map<String, dynamic>? value, Object? error})>
  _fetchPlayInfoUnpaced(String playInfoPath) async {
    final first = await _guarded(_request('GET', playInfoPath));
    final firstPayload = first.value;
    if (firstPayload == null) return first;
    final firstHost = playInfoManifestHost(firstPayload);
    if (firstHost == null || isUnpacedDashHost(firstHost)) return first;
    try {
      final raced = await Future.wait(
        _unpacedRaceHosts.map(
          (host) => _guarded(_requestSingleHost('GET', playInfoPath, host)),
        ),
      ).timeout(_unpacedRaceBudget);
      for (final result in raced) {
        final payload = result.value;
        if (payload != null &&
            isUnpacedDashHost(playInfoManifestHost(payload))) {
          return (value: payload, error: null);
        }
      }
    } catch (_) {
      // Balapan gagal/kelewat anggaran — pakai respons pertama.
    }
    return first;
  }

  /// Satu panggilan API ke satu host tertentu (tanpa rotasi host dan
  /// tanpa ulang sesi). Dipakai balapan play-info: kegagalan di sini
  /// bukan fatal, pemanggil lanjut ke host berikut.
  Future<Map<String, dynamic>> _requestSingleHost(
    String method,
    String path,
    String host,
  ) async {
    final token = await ensureSession();
    final url = '$host$path';
    final headers = buildSignedHeaders(
      method: method,
      url: url,
      body: null,
      authToken: token,
      userAgent: userAgent,
      clientInfo: _clientInfo,
      spoofedIp: _spoofedIp,
      hmacKey: _hmacKey,
    );
    final response = await _dio.getUri(
      Uri.parse(url),
      options: Options(headers: headers),
    );
    await _absorbXUser(response);
    final status = response.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      throw _MbFailure(
        status: status,
        kind: 'status',
        message: 'MovieBox mengembalikan $status.',
      );
    }
    final parsed = _unwrapEnvelope(response.data);
    if (parsed == null) {
      throw _MbFailure(
        kind: 'badPayload',
        message: 'Respons MovieBox rusak.',
      );
    }
    return parsed;
  }

  /// Buka envelope respons: bila badan punya field `data`, pakai isinya;
  /// bila tidak, pakai seluruh badan. Null bila badan bukan JSON objek.
  static Map<String, dynamic>? _unwrapEnvelope(dynamic data) {
    try {
      Map<String, dynamic> body;
      if (data is Map<String, dynamic>) {
        body = data;
      } else if (data is Map) {
        body = Map<String, dynamic>.from(data);
      } else if (data is String) {
        final decoded = jsonDecode(data);
        if (decoded is! Map) return null;
        body = Map<String, dynamic>.from(decoded);
      } else {
        return null;
      }
      final inner = body['data'];
      if (inner is Map) return Map<String, dynamic>.from(inner);
      if (inner is List) return {'list': inner};
      return body;
    } catch (_) {
      return null;
    }
  }

  static Map<String, dynamic> _asMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return {};
  }

  ProviderException _toProviderException(Object e) {
    if (e is ProviderException) return e;
    if (e is _MbFailure) {
      switch (e.kind) {
        case 'network':
          return ProviderException.noConnection('moviebox', e);
        case 'missingToken':
          return ProviderException.unavailable('moviebox', e);
        case 'status':
          if (e.status == 429) {
            return ProviderException.busy('moviebox', e);
          }
          if (e.status == 404) {
            return ProviderException.notFound('moviebox', e);
          }
          return ProviderException(
            providerKey: 'moviebox',
            userMessage:
                'MovieBox tidak merespons (HTTP ${e.status ?? '?'}), '
                'coba lagi sebentar lagi.',
            cause: e,
          );
        default:
          return ProviderException.unavailable('moviebox', e);
      }
    }
    if (e is DioException) {
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.connectionError) {
        return ProviderException.noConnection('moviebox', e);
      }
      final status = e.response?.statusCode;
      if (status == 429) return ProviderException.busy('moviebox', e);
      if (status == 404) return ProviderException.notFound('moviebox', e);
      return ProviderException.unavailable('moviebox', e);
    }
    return ProviderException.unavailable('moviebox', e);
  }

  // -- parsing primitif ---------------------------------------------------

  static String? _str(dynamic v) {
    if (v is String) return v;
    if (v is num) return v.toString();
    return null;
  }

  static int? _int(dynamic v) {
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }

  static MediaType _mediaType(dynamic stype) {
    return _int(stype) == 2 ? MediaType.series : MediaType.movie;
  }

  static String? _normalizeImageUrl(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('//')) return 'https:$trimmed';
    return trimmed;
  }

  static List<String> _parseGenres(dynamic genreRaw) {
    final genres = <String>[];
    if (genreRaw is List) {
      for (final g in genreRaw) {
        if (g is String && g.trim().isNotEmpty) {
          genres.add(g.trim());
        }
      }
    } else if (genreRaw is String && genreRaw.trim().isNotEmpty) {
      for (final part in genreRaw.split(',')) {
        final trimmed = part.trim();
        if (trimmed.isNotEmpty) genres.add(trimmed);
      }
    }
    return genres;
  }

  static double? _parseRating(dynamic ratingRaw) {
    if (ratingRaw is num) {
      final value = double.parse(ratingRaw.toStringAsFixed(1));
      return value > 0 ? value : null;
    }
    if (ratingRaw is String) {
      final value = double.tryParse(ratingRaw.trim());
      return value != null && value > 0 ? value : null;
    }
    return null;
  }

  static String? _extractImageField(dynamic value) {
    if (value is Map) return _normalizeImageUrl(_str(_asMap(value)['url']));
    return _normalizeImageUrl(_str(value));
  }

  /// Satu item judul dari JSON pencarian/detail/browse.
  Title? _subjectToTitle(
    Map<String, dynamic> s, {
    String? fallbackBackdrop,
  }) {
    final id = _str(s['subjectId'] ?? s['id']);
    if (id == null || id.isEmpty) return null;
    final title = _str(s['title'] ?? s['name']) ?? 'Unknown';
    final yearRaw = _str(
      s['releaseDate'] ?? s['year'] ?? s['releaseInfo'],
    );
    final year = yearRaw == null
        ? null
        : int.tryParse(extractYear(yearRaw));
    final poster = _extractImageField(s['cover']) ??
        _normalizeImageUrl(
          _str(s['coverUrl'] ?? s['poster'] ?? s['pic']),
        );
    final backdrop = _extractImageField(s['stills']) ??
        _extractImageField(s['horizontalCover']) ??
        _extractImageField(s['banner']) ??
        _normalizeImageUrl(_str(s['backdropUrl'] ?? s['backdrop'])) ??
        _normalizeImageUrl(fallbackBackdrop);
    final rating = _parseRating(s['imdbRatingValue'] ?? s['rating']);
    final genres = _parseGenres(s['genre'] ?? s['genres']);
    return Title(
      provider: 'moviebox',
      subjectId: id,
      mediaType: _mediaType(s['subjectType'] ?? s['stype']),
      title: title,
      releaseYear: year,
      overview: _str(s['description'] ?? s['intro']),
      posterUrl: poster,
      backdropUrl: backdrop,
      imdbRating: rating,
      genres: genres,
      seasonCount: _int(s['season']),
    );
  }

  // -- pencarian & browse -------------------------------------------------

  /// Cari judul (POST JSON, 15 hasil/halaman).
  Future<List<Title>> search(String query, {int page = 1}) async {
    try {
      final body = jsonEncode({
        'keyword': query,
        'page': page,
        'perPage': 15,
        'subjectType': 0,
      });
      final payload = await _request('POST', _searchPath, body: body);
      return _parseSearchPayload(payload);
    } catch (e) {
      throw _toProviderException(e);
    }
  }

  /// Urai daftar judul dari respons pencarian (bentuk utama
  /// `results[0].subjects` atau cadangan `list`).
  List<Title> _parseSearchPayload(Map<String, dynamic> payload) {
    List<dynamic>? subjects;
    final results = payload['results'];
    if (results is List && results.isNotEmpty) {
      final first = results.first;
      if (first is Map) {
        final subs = first['subjects'];
        if (subs is List) subjects = subs;
      }
    }
    subjects ??= payload['list'] is List
        ? (payload['list'] as List)
        : null;
    if (subjects == null) return const [];
    final items = <Title>[];
    for (final item in subjects) {
      if (item is Map) {
        final title = _subjectToTitle(_asMap(item));
        if (title != null) items.add(title);
      }
    }
    return items;
  }

  /// Feed tab server (browse). Preset kurasi adalah pengurutan sisi
  /// client atas feed ini — dilakukan di [RealCatalogService].
  Future<List<Title>> browse({String tabId = '2', int page = 1}) async {
    try {
      final path =
          '/wefeed-mobile-bff/tab-operating?page=$page&tabId=$tabId&version=';
      final payload = await _request('GET', path);
      return _parseBrowsePayload(payload);
    } catch (e) {
      throw _toProviderException(e);
    }
  }

  List<Title> _parseBrowsePayload(Map<String, dynamic> payload) {
    List<dynamic>? groups;
    if (payload['items'] is List) {
      groups = payload['items'] as List;
    } else if (payload['list'] is List) {
      groups = payload['list'] as List;
    }
    if (groups == null) return const [];
    final items = <Title>[];
    final seen = <String>{};
    for (final groupRaw in groups) {
      if (groupRaw is! Map) continue;
      final group = _asMap(groupRaw);
      final groupEntries = <(Map<String, dynamic>, String?)>[];
      final banner = group['banner'];
      if (banner is Map) {
        final banners = _asMap(banner)['banners'];
        if (banners is List) {
          for (final b in banners) {
            if (b is Map) {
              final bMap = _asMap(b);
              final subject = bMap['subject'];
              if (subject is Map) {
                final bannerImage =
                    _extractImageField(bMap['image']) ??
                    _normalizeImageUrl(_str(bMap['url']));
                groupEntries.add((_asMap(subject), bannerImage));
              }
            }
          }
        }
      }
      final customData = group['customData'];
      if (customData is Map) {
        final customItems = _asMap(customData)['items'];
        if (customItems is List) {
          for (final c in customItems) {
            if (c is Map) {
              final cMap = _asMap(c);
              final subject = cMap['subject'];
              if (subject is Map) {
                final bannerImage = _extractImageField(cMap['image']);
                groupEntries.add((_asMap(subject), bannerImage));
              }
            }
          }
        }
      }
      final subjects = group['subjects'];
      if (subjects is List) {
        for (final s in subjects) {
          if (s is Map) groupEntries.add((_asMap(s), null));
        }
      }
      for (final entry in groupEntries) {
        final title = _subjectToTitle(
          entry.$1,
          fallbackBackdrop: entry.$2,
        );
        if (title != null && seen.add(title.subjectId)) {
          items.add(title);
        }
      }
    }
    return items;
  }

  // -- detail -------------------------------------------------------------

  /// Detail judul (+ info season untuk serial + daftar dub).
  Future<TitleDetails> details(String subjectId) async {
    try {
      final encoded = Uri.encodeComponent(subjectId);
      final payload = await _request(
        'GET',
        '/wefeed-mobile-bff/subject-api/get?subjectId=$encoded',
      );
      final details = Map<String, dynamic>.from(payload);
      final stype = _int(details['subjectType'] ?? details['stype']) ?? 1;
      if (stype == 2) {
        try {
          final seasonInfo = await _request(
            'GET',
            '/wefeed-mobile-bff/subject-api/season-info?subjectId=$encoded',
          );
          details['seasons'] = seasonInfo;
        } catch (_) {
          // Info season gagal — detail tetap dipakai tanpa season.
        }
      }
      return _parseDetails(details);
    } catch (e) {
      throw _toProviderException(e);
    }
  }

  TitleDetails _parseDetails(Map<String, dynamic> payload) {
    final subjectRaw = payload['subject'];
    final subject = subjectRaw is Map
        ? _asMap(subjectRaw)
        : payload;
    final id = _str(subject['subjectId'] ?? subject['id']);
    if (id == null || id.isEmpty) {
      throw ProviderException.notFound('moviebox');
    }
    final title = _str(subject['title']) ?? 'Unknown';
    final yearRaw = _str(subject['releaseDate'] ?? subject['year']);
    final year = yearRaw == null
        ? null
        : int.tryParse(extractYear(yearRaw));
    final rating = _parseRating(subject['imdbRatingValue'] ?? subject['rating']);
    final poster = _extractImageField(subject['cover']) ??
        _normalizeImageUrl(_str(subject['coverUrl'] ?? subject['poster']));
    final backdrop = _extractImageField(subject['stills']) ??
        _extractImageField(subject['horizontalCover']) ??
        _normalizeImageUrl(
          _str(subject['backdropUrl'] ?? subject['backdrop']),
        ) ??
        poster;
    int? durationSeconds;
    final durationRaw = subject['duration'];
    if (durationRaw is num && durationRaw > 0) {
      durationSeconds = durationRaw.toInt();
    } else if (durationRaw is String) {
      final trimmed = durationRaw.trim();
      if (trimmed.isNotEmpty && trimmed != '0' && trimmed != '0m') {
        final minutes = int.tryParse(
          trimmed.replaceAll(RegExp(r'[^0-9]'), ''),
        );
        if (minutes != null) durationSeconds = minutes * 60;
      }
    }
    final genres = _parseGenres(subject['genre'] ?? subject['genres']);

    final seasons = _parseSeasons(subject['seasons']);

    final audioTracks = <AudioTrack>[];
    final dubs = subject['dubs'];
    if (dubs is List) {
      for (var i = 0; i < dubs.length; i++) {
        final dubRaw = dubs[i];
        if (dubRaw is! Map) continue;
        final dub = _asMap(dubRaw);
        final dubId = _str(dub['subjectId'] ?? dub['id']) ?? '';
        if (dubId.isEmpty) continue;
        final languageName =
            _str(dub['lanName'] ?? dub['language'] ?? dub['lang']) ??
            'Unknown';
        final label =
            _str(dub['title'] ?? dub['name'] ?? dub['lanName']) ??
            languageName;
        audioTracks.add(
          AudioTrack(
            subjectId: dubId,
            language: languageToCode(languageName) ?? languageName,
            label: label,
            isDefault: i == 0,
          ),
        );
      }
    }

    return TitleDetails(
      title: Title(
        provider: 'moviebox',
        subjectId: id,
        mediaType: _mediaType(subject['subjectType'] ?? subject['stype']),
        title: title,
        releaseYear: year,
        overview:
            _str(subject['description'] ?? subject['intro']),
        posterUrl: poster,
        backdropUrl: backdrop,
        imdbRating: rating,
        durationSeconds: durationSeconds,
        genres: genres,
        seasonCount: seasons.isEmpty ? _int(subject['season']) : seasons.length,
      ),
      seasons: seasons,
      audioTracks: audioTracks,
    );
  }

  List<Season> _parseSeasons(dynamic seasonsRaw) {
    List<dynamic>? arr;
    if (seasonsRaw is List) {
      arr = seasonsRaw;
    } else if (seasonsRaw is Map) {
      final inner = _asMap(seasonsRaw)['seasons'];
      if (inner is List) arr = inner;
    }
    if (arr == null) return const [];
    final seasons = <Season>[];
    for (final seasonRaw in arr) {
      if (seasonRaw is! Map) continue;
      final seasonMap = _asMap(seasonRaw);
      final seNum = _int(seasonMap['se']) ?? 1;
      final episodes = <Episode>[];
      final epNumbers = seasonMap['episodeNumbers'];
      if (epNumbers is List) {
        for (final ep in epNumbers) {
          final epNum = _int(ep);
          if (epNum != null) {
            episodes.add(Episode(number: epNum));
          }
        }
      } else {
        final maxEp = _int(seasonMap['maxEp']);
        if (maxEp != null) {
          for (var epNum = 1; epNum <= maxEp; epNum++) {
            episodes.add(Episode(number: epNum));
          }
        }
      }
      seasons.add(Season(number: seNum, episodes: episodes));
    }
    return seasons;
  }

  // -- stream -------------------------------------------------------------

  /// Daftar rilis/stream untuk satu film (season=0, episode=0) atau satu
  /// episode. Menggabungkan 3 sumber paralel: detektor detail, play-info
  /// (DASH), dan daftar resource.
  Future<List<Release>> streams(
    String subjectId, {
    int season = 0,
    int episode = 0,
  }) async {
    try {
      final encoded = Uri.encodeComponent(subjectId);
      final detailsPath =
          '/wefeed-mobile-bff/subject-api/get?subjectId=$encoded';
      final playInfoPath = season == 0 && episode == 0
          ? '/wefeed-mobile-bff/subject-api/play-info/v2?subjectId=$encoded&isVip=true'
          : '/wefeed-mobile-bff/subject-api/play-info/v2?subjectId=$encoded&se=$season&ep=$episode&isVip=true';
      final resourcePath =
          '/wefeed-mobile-bff/subject-api/resource/v2?subjectId=$encoded'
          '&page=1&perPage=20&all=0&startPosition=1&endPosition=1'
          '&pagerMode=2&resolution=0&se=$season&epFrom=$episode'
          '&epTo=$episode&isVip=true';

      final results = await Future.wait([
        _guarded(_request('GET', detailsPath)),
        _fetchPlayInfoUnpaced(playInfoPath),
        _guarded(_request('GET', resourcePath)),
      ]);
      final detailsRes = results[0];
      final playInfoRes = results[1];
      final resourcesRes = results[2];

      final releases = <Release>[];
      final seenBaseUrls = <String>{};
      var placeholders = 0;
      Object? playInfoError;

      bool addRelease(Release rel, {String? dedupKey}) {
        final mirror = rel.mirrors.isEmpty
            ? null
            : rel.mirrors.first.resolverUrl;
        if (mirror != null && mirror.isNotEmpty) {
          final base = mirror.split('?').first;
          final key = dedupKey ?? base;
          if (!seenBaseUrls.add(key)) return false;
        }
        releases.add(rel);
        return true;
      }

      // Durasi judul (dari detail) dipakai untuk mengenali stream
      // pratinjau di play-info: stream yang durasinya jauh lebih pendek
      // dari judul adalah pratinjau 15 menit, bukan film utuh.
      final titleDurationSeconds = _subjectDurationSeconds(
        detailsRes.value,
      );

      if (detailsRes.value != null) {
        for (final rel in _detectorReleases(
          detailsRes.value!,
          season,
          episode,
        )) {
          addRelease(rel);
        }
      }
      if (playInfoRes.value != null) {
        placeholders += _countPlaceholders(playInfoRes.value!);
        for (final rel in _playInfoReleases(
          playInfoRes.value!,
          season,
          episode,
          titleDurationSeconds: titleDurationSeconds,
        )) {
          // Rilis per resolusi dari satu stream play-info berbagi URL
          // manifest yang sama — entri terpisah yang sah, jadi dedup
          // memakai kunci URL + resolusi (provider-notes.md §3).
          final base = rel.mirrors.isEmpty
              ? ''
              : rel.mirrors.first.resolverUrl.split('?').first;
          addRelease(rel, dedupKey: '$base|${rel.quality.dbValue}');
        }
      } else {
        playInfoError = playInfoRes.error;
      }

      List<dynamic> resourceItems;
      if (resourcesRes.value != null) {
        final list = resourcesRes.value!['list'];
        resourceItems = list is List ? list : const [];
      } else if (releases.isEmpty) {
        // Daftar resource gagal total & belum ada rilis: coba satu
        // halaman lewat endpoint resource lama (propagasi error bila
        // halaman ini juga gagal).
        final page = episode <= 0 ? 1 : (episode - 1) ~/ 20 + 1;
        resourceItems = await fetchResourceItems(
          subjectId,
          season,
          episode,
          page,
        );
      } else {
        resourceItems = const [];
      }

      for (final itemRaw in resourceItems) {
        if (itemRaw is! Map) continue;
        final item = _asMap(itemRaw);
        var rel = _resourceItemToRelease(item);
        if ((season != 0 || episode != 0) &&
            (rel.seasonNumber != season || rel.episodeNumber != episode)) {
          continue;
        }
        if (rel.mirrors.isEmpty) {
          final origin = _str(item['resourceLink'] ?? item['url']);
          if (origin == null ||
              !isDeprecationNoticeUrl(origin) ||
              rel.resourceId == null) {
            continue;
          }
          placeholders += 1;
          final recovered = await _guarded(
            _recoverResourcePosition(subjectId, rel, origin),
          );
          if (recovered.value == null) continue;
          rel = recovered.value!;
        }
        addRelease(rel);
      }

      if (releases.isEmpty) {
        if (placeholders > 0) {
          throw const ProviderException(
            providerKey: 'moviebox',
            userMessage:
                'Provider hanya menyajikan klip pengumuman untuk judul ini.',
          );
        }
        if (playInfoError != null) {
          throw _toProviderException(playInfoError);
        }
        throw const ProviderException(
          providerKey: 'moviebox',
          userMessage: 'Tidak ada sumber stream untuk judul ini.',
        );
      }

      releases.sort((a, b) {
        final res = resolutionValue(b.quality.dbValue).compareTo(
          resolutionValue(a.quality.dbValue),
        );
        if (res != 0) return res;
        return (b.sizeBytes ?? -1).compareTo(a.sizeBytes ?? -1);
      });
      // Rilis pratinjau (stream resmi 15 menit non-VIP) diurutkan di
      // belakang rilis utuh — sort stabil, jadi urutan resolusi/ukuran
      // di dalam tiap kelompok tetap terjaga. Pemutaran default,
      // lanjutkan-menonton, dan unduhan memakai releases.first, jadi
      // semuanya memakai mirror full bila ada.
      releases.sort(
        (a, b) => (a.isPreview ? 1 : 0).compareTo(b.isPreview ? 1 : 0),
      );
      return releases;
    } on ProviderException {
      rethrow;
    } catch (e) {
      throw _toProviderException(e);
    }
  }

  /// Jumlah stream play-info yang URL-nya klip pengumuman.
  int _countPlaceholders(Map<String, dynamic> payload) {
    final data = payload['streams'];
    if (data is! List) return 0;
    var count = 0;
    for (final stream in data) {
      if (stream is Map) {
        final url = _str(_asMap(stream)['url']);
        if (url != null && isDeprecationNoticeUrl(url)) count++;
      }
    }
    return count;
  }

  /// Rilis dari `resourceDetectors` di detail judul.
  List<Release> _detectorReleases(
    Map<String, dynamic> detailsJson,
    int season,
    int episode,
  ) {
    final data = detailsJson['data'];
    final root = data is Map ? _asMap(data) : detailsJson;
    final detectors = root['resourceDetectors'];
    if (detectors is! List) return const [];
    final title = _str(root['title']) ?? '';
    final items = <Map<String, dynamic>>[];
    for (final detectorRaw in detectors) {
      if (detectorRaw is! Map) continue;
      final detector = _asMap(detectorRaw);
      final resolutionList = detector['resolutionList'];
      if (resolutionList is List && resolutionList.isNotEmpty) {
        for (final item in resolutionList) {
          if (item is Map) items.add(_asMap(item));
        }
        continue;
      }
      final downloadUrl = _str(detector['downloadUrl']);
      if (downloadUrl == null || downloadUrl.isEmpty) continue;
      final source = _str(detector['resourceLink']) ?? '';
      final item = <String, dynamic>{
        'title': title,
        'resourceLink': downloadUrl,
        'se': 0,
        'ep': 0,
      };
      for (final entry in {
        'firstSize': 'size',
        'codecName': 'codecName',
        'resourceId': 'resourceId',
        'uploadBy': 'uploadBy',
      }.entries) {
        final value = detector[entry.key];
        if (value != null) item[entry.value] = value;
      }
      final res = _resolutionFromSourceLink(source);
      if (res != null) item['resolution'] = res;
      items.add(item);
    }

    final releases = <Release>[];
    for (final item in items) {
      final rel = _resourceItemToRelease(item);
      final se = rel.seasonNumber ?? 0;
      final ep = rel.episodeNumber ?? 0;
      if (se != season || ep != episode) continue;
      final url = rel.mirrors.isEmpty
          ? null
          : rel.mirrors.first.resolverUrl;
      if (url == null) continue;
      final uri = Uri.tryParse(url);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https')) {
        continue;
      }
      releases.add(
        _withDirectUaHeaders(rel),
      );
    }
    return releases;
  }

  /// Tebak resolusi dari teks tautan sumber (mis. `"480P"` di URL/nama).
  int? _resolutionFromSourceLink(String link) {
    final upper = link.toUpperCase();
    for (var i = 0; i < upper.length; i++) {
      if (upper[i] != 'P') continue;
      var start = i;
      while (start > 0 &&
          upper.codeUnitAt(start - 1) >= 0x30 &&
          upper.codeUnitAt(start - 1) <= 0x39) {
        start--;
      }
      final digits = upper.substring(start, i);
      if (digits.length >= 3 && digits.length <= 4) {
        return int.tryParse(digits);
      }
    }
    return null;
  }

  /// Durasi judul (detik) dari payload detail, bila ada — dipakai
  /// untuk membedakan stream utuh dan pratinjau di play-info.
  static int? _subjectDurationSeconds(Map<String, dynamic>? detailsJson) {
    if (detailsJson == null) return null;
    final data = detailsJson['data'];
    final root = data is Map ? _asMap(data) : detailsJson;
    return parseDurationSeconds(root['duration']);
  }

  /// Rilis dari play-info: satu stream dipecah per resolusi; URL putar
  /// final adalah manifest DASH dari `signCookie` (atau URL file bila
  /// cookie tidak menghasilkan manifest dan URL bukan klip pengumuman).
  List<Release> _playInfoReleases(
    Map<String, dynamic> payload,
    int season,
    int episode, {
    int? titleDurationSeconds,
  }) {
    final data = payload['data'];
    final root = data is Map ? _asMap(data) : payload;
    final rawTitle = _str(root['title']) ?? 'MovieBox Stream';
    final titlePrefix = cleanMovieboxTitle(rawTitle);
    final streams = root['streams'];
    if (streams is! List) return const [];
    final releases = <Release>[];
    for (final streamRaw in streams) {
      if (streamRaw is! Map) continue;
      final stream = _asMap(streamRaw);
      final streamId = _str(stream['id']);
      final format = _str(stream['format']) ?? 'MP4';
      final codec = _str(stream['codecName'] ?? stream['codec']);
      final sizeBytes = _int(stream['size']);
      final resolutionsStr =
          _str(stream['resolutions'] ?? root['displayResolutions']) ??
          '1080,720,480';
      final signCookie = _str(stream['signCookie']) ?? '';
      final streamUrl = _str(stream['url']) ?? '';
      // Pratinjau: URL /preview/ atau durasi stream jauh lebih pendek
      // dari durasi judul (stream resmi non-VIP hanya 15 menit).
      final streamDurationSeconds = _int(stream['duration']);
      final isPreview =
          isPreviewStreamUrl(streamUrl) ||
          isPreviewDuration(
            streamSeconds: streamDurationSeconds,
            titleSeconds: titleDurationSeconds,
          );

      String? playableUrl;
      var isDash = false;
      final manifest = resolveDashManifestFromPolicy(signCookie);
      if (manifest != null) {
        playableUrl = manifest;
        isDash = true;
      } else if (!isDeprecationNoticeUrl(streamUrl) &&
          streamUrl.startsWith('http')) {
        playableUrl = streamUrl;
      }
      if (playableUrl == null) continue;

      final headers = <String, String>{
        'Referer': movieBoxStreamReferer,
        'User-Agent': userAgent,
      };
      if (signCookie.isNotEmpty) {
        headers['Cookie'] = cleanSignCookie(signCookie);
      }
      final expiryMs = signCookieExpiryMs(signCookie);

      final resolutions = resolutionsStr
          .split(',')
          .map((s) => int.tryParse(s.trim()))
          .whereType<int>()
          .toSet()
          .toList()
        ..sort((a, b) => b.compareTo(a));
      final resList = resolutions.isEmpty ? [1080] : resolutions;
      final codecDisplay = codec ?? format;
      final highest = resList.first.toDouble();

      for (final res in resList) {
        final resLabel = '${res}p';
        final filename = season > 0 && episode > 0
            ? '$titlePrefix S${season.toString().padLeft(2, '0')}'
                  'E${episode.toString().padLeft(2, '0')} $resLabel $codecDisplay'
            : '$titlePrefix $resLabel $codecDisplay';
        int? scaledSize;
        if (sizeBytes != null) {
          if (res >= highest || highest <= 0) {
            scaledSize = sizeBytes;
          } else {
            final scale = pow(res / highest, 1.6).clamp(0.15, 1.0);
            scaledSize = (sizeBytes * scale).toInt();
          }
        }
        releases.add(
          Release(
            provider: 'moviebox',
            filename: filename,
            quality: qualityFromLabel(resLabel),
            codec: codec,
            sizeBytes: scaledSize,
            isDash: isDash,
            seasonNumber: season > 0 ? season : null,
            episodeNumber: episode > 0 ? episode : null,
            resourceId: streamId,
            expiresAt: expiryMs,
            durationSeconds: streamDurationSeconds,
            isPreview: isPreview,
            mirrors: [
              Mirror(
                label: '$resLabel $codecDisplay',
                resolverUrl: playableUrl,
                isDirect: true,
                headers: headers,
              ),
            ],
          ),
        );
      }
    }
    return releases;
  }

  /// Satu item resource → [Release] (mirror awalnya bukan file langsung).
  Release _resourceItemToRelease(Map<String, dynamic> item) {
    final filename =
        _str(item['fileName'] ?? item['title']) ?? 'Unknown Release';
    final resolutionRaw = item['resolution'];
    String? resolutionLabel;
    if (resolutionRaw is num) {
      resolutionLabel = '${resolutionRaw.toInt()}p';
    } else if (resolutionRaw is String) {
      resolutionLabel = resolutionRaw;
    }
    final codec = _str(item['codecName'] ?? item['codec']);
    final sizeBytes = _int(item['size']);
    final link = _str(item['resourceLink'] ?? item['url']);
    final mirrors = <Mirror>[];
    if (link != null &&
        link.isNotEmpty &&
        !isDeprecationNoticeUrl(link)) {
      final label =
          _str(item['uploadBy'] ?? item['source']) ?? 'Direct';
      mirrors.add(
        Mirror(label: label, resolverUrl: link, isDirect: false),
      );
    }
    return Release(
      provider: 'moviebox',
      filename: filename,
      quality: qualityFromLabel(resolutionLabel),
      codec: codec,
      sizeBytes: sizeBytes,
      seasonNumber: _int(item['se']),
      episodeNumber: _int(item['ep']),
      resourceId: _str(item['resourceId'] ?? item['id']),
      // Mirror resource umumnya file utuh; tandai pratinjau hanya bila
      // tautannya sendiri berada di bawah /preview/.
      isPreview: isPreviewStreamUrl(link ?? ''),
      mirrors: mirrors,
    );
  }

  /// Tandai semua mirror sebuah rilis sebagai file langsung dengan
  /// header hanya `User-Agent` (rilis resource/detektor).
  Release _withDirectUaHeaders(Release rel) {
    return Release(
      provider: rel.provider,
      filename: rel.filename,
      quality: rel.quality,
      codec: rel.codec,
      sizeBytes: rel.sizeBytes,
      isDash: rel.isDash,
      seasonNumber: rel.seasonNumber,
      episodeNumber: rel.episodeNumber,
      resourceId: rel.resourceId,
      expiresAt: rel.expiresAt,
      durationSeconds: rel.durationSeconds,
      isPreview: rel.isPreview,
      mirrors: rel.mirrors
          .map(
            (m) => Mirror(
              label: m.label,
              resolverUrl: m.resolverUrl,
              isDirect: true,
              headers: {'User-Agent': userAgent},
            ),
          )
          .toList(),
    );
  }

  /// Pemulihan tautan rusak lewat endpoint resource-position.
  Future<Release?> _recoverResourcePosition(
    String subjectId,
    Release original,
    String failedUrl,
  ) async {
    final resourceId = original.resourceId;
    if (resourceId == null) return null;
    final query = Uri(
      queryParameters: {
        'subjectId': subjectId,
        'resourceId': resourceId,
        'failUrl': failedUrl,
        'failCode': '404',
        'resourceNum': '0',
        'isVip': 'true',
      },
    ).query;
    final payload = await _request(
      'GET',
      '/wefeed-mobile-bff/subject-api/resource-position/v2?$query',
    );
    final list = payload['list'];
    if (list is! List) return null;
    for (final itemRaw in list) {
      if (itemRaw is! Map) continue;
      final candidate = _resourceItemToRelease(_asMap(itemRaw));
      if (candidate.resourceId != resourceId ||
          candidate.seasonNumber != original.seasonNumber ||
          candidate.episodeNumber != original.episodeNumber) {
        continue;
      }
      if (candidate.mirrors.isEmpty) continue;
      final url = candidate.mirrors.first.resolverUrl;
      final uri = Uri.tryParse(url);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https')) {
        continue;
      }
      return Release(
        provider: original.provider,
        filename: original.filename,
        quality: original.quality,
        codec: original.codec,
        sizeBytes: candidate.sizeBytes ?? original.sizeBytes,
        isDash: original.isDash,
        seasonNumber: original.seasonNumber,
        episodeNumber: original.episodeNumber,
        resourceId: original.resourceId,
        expiresAt: original.expiresAt,
        durationSeconds: original.durationSeconds,
        // Pratinjau mengikuti mirror pengganti (bukan rilis asal).
        isPreview: candidate.isPreview,
        mirrors: candidate.mirrors
            .map(
              (m) => Mirror(
                label: m.label,
                resolverUrl: m.resolverUrl,
                isDirect: true,
                headers: {'User-Agent': userAgent},
              ),
            )
            .toList(),
      );
    }
    return null;
  }

  /// Satu halaman resource lewat endpoint resource lama.
  Future<List<Map<String, dynamic>>> fetchResourceItems(
    String subjectId,
    int season,
    int episode,
    int page,
  ) async {
    try {
      final encoded = Uri.encodeComponent(subjectId);
      final path = season == 0 && episode == 0
          ? '/wefeed-mobile-bff/subject-api/resource?subjectId=$encoded&page=$page&perPage=20'
          : '/wefeed-mobile-bff/subject-api/resource?subjectId=$encoded&se=$season&ep=$episode&page=$page&perPage=20';
      final payload = await _request('GET', path);
      final list = payload['list'];
      if (list is! List) return const [];
      return list
          .whereType<Map>()
          .map(_asMap)
          .toList();
    } catch (e) {
      throw _toProviderException(e);
    }
  }

  /// Daftar resolusi koleksi (untuk pemilih resolusi): dari
  /// `collectionResolutions`, bila kosong dari `list[].resolution`,
  /// bila tetap kosong fallback `[1080, 720, 480, 360]`.
  Future<List<int>> fetchCollectionResolutions(String subjectId) async {
    try {
      final encoded = Uri.encodeComponent(subjectId);
      final payload = await _request(
        'GET',
        '/wefeed-mobile-bff/subject-api/resource?subjectId=$encoded&page=1&perPage=20',
      );
      final resolutions = <int>[];
      final cols = payload['collectionResolutions'];
      if (cols is List) {
        for (final col in cols) {
          if (col is Map) {
            final r = _int(_asMap(col)['resolution']);
            if (r != null && r > 0) resolutions.add(r);
          }
        }
      }
      if (resolutions.isEmpty) {
        final list = payload['list'];
        if (list is List) {
          for (final item in list) {
            if (item is Map) {
              final r = _int(_asMap(item)['resolution']);
              if (r != null && r > 0 && !resolutions.contains(r)) {
                resolutions.add(r);
              }
            }
          }
        }
      }
      resolutions.sort((a, b) => b.compareTo(a));
      return resolutions.isEmpty ? [1080, 720, 480, 360] : resolutions;
    } catch (e) {
      throw _toProviderException(e);
    }
  }

  // -- subtitle -----------------------------------------------------------

  /// Respons mentah endpoint caption eksternal.
  Future<Map<String, dynamic>> getExtCaptions(
    String subjectId,
    String resourceId,
  ) async {
    final encodedSubject = Uri.encodeComponent(subjectId);
    final encodedResource = Uri.encodeComponent(resourceId);
    return _request(
      'GET',
      '/wefeed-mobile-bff/subject-api/get-ext-captions'
      '?subjectId=$encodedSubject&resourceId=$encodedResource',
    );
  }

  /// Daftar subtitle untuk satu rilis, digabung dari judul utama dan
  /// maksimal 3 subjectId saudara (dub lain), masing-masing timeout
  /// 6 detik. Gagal mengambil subtitle tidak melempar — pemutaran
  /// tetap jalan tanpa subtitle.
  Future<List<SubtitleTrack>> subtitles(
    String subjectId,
    String resourceId, {
    List<String> siblingIds = const [],
    int season = 0,
    int episode = 0,
  }) async {
    final all = <SubtitleTrack>[];
    final seenUrls = <String>{};

    void appendUnique(List<SubtitleTrack> tracks) {
      for (final track in tracks) {
        if (seenUrls.add(track.url)) all.add(track);
      }
    }

    final primary = await _guarded(_captionsFor(subjectId, resourceId));
    if (primary.value != null) appendUnique(primary.value!);

    final siblingFutures = <Future<List<SubtitleTrack>>>[];
    for (final sibling in siblingIds.take(3)) {
      if (sibling.isEmpty || sibling == subjectId) continue;
      siblingFutures.add(
        _siblingCaptions(sibling, season, episode).timeout(
          const Duration(seconds: 6),
          onTimeout: () => const <SubtitleTrack>[],
        ),
      );
    }
    if (siblingFutures.isNotEmpty) {
      final results = await Future.wait(siblingFutures);
      for (final tracks in results) {
        appendUnique(tracks);
      }
    }

    // Dedup per label bahasa yang sudah dibersihkan (satu per bahasa).
    final deduplicated = <SubtitleTrack>[];
    final seenLanguages = <String>{};
    for (final track in all) {
      final label = sanitizeLanguageLabel(track.name);
      if (seenLanguages.add(label)) deduplicated.add(track);
    }
    deduplicated.sort((a, b) {
      final cleanA = sanitizeLanguageLabel(a.name);
      final cleanB = sanitizeLanguageLabel(b.name);
      if (cleanA.toLowerCase() == 'english') return -1;
      if (cleanB.toLowerCase() == 'english') return 1;
      return cleanA.compareTo(cleanB);
    });
    return deduplicated;
  }

  Future<List<SubtitleTrack>> _siblingCaptions(
    String siblingId,
    int season,
    int episode,
  ) async {
    try {
      final page = episode > 0 ? (episode - 1) ~/ 20 + 1 : 1;
      final items = await fetchResourceItems(
        siblingId,
        season,
        episode,
        page,
      );
      for (final item in items) {
        final se = _int(item['se']);
        final ep = _int(item['ep']);
        if (season == 0 && episode == 0 || (se == season && ep == episode)) {
          final rid = _str(item['resourceId'] ?? item['id']);
          if (rid == null) return const [];
          return await _captionsFor(siblingId, rid);
        }
      }
      return const [];
    } catch (_) {
      return const [];
    }
  }

  Future<List<SubtitleTrack>> _captionsFor(
    String subjectId,
    String resourceId,
  ) async {
    final payload = await getExtCaptions(subjectId, resourceId);
    return _parseCaptions(payload);
  }

  /// Urai `extCaptions` dengan penyaringan target: buang tanpa URL,
  /// URL rusak yang dikenal, ukuran 0 < size ≤ 50, dan label `"in"`
  /// dengan size ≤ 100; dedup per URL.
  List<SubtitleTrack> _parseCaptions(Map<String, dynamic> payload) {
    final data = payload['data'];
    final root = data is Map ? _asMap(data) : payload;
    final captions = root['extCaptions'];
    if (captions is! List) return const [];
    final tracks = <SubtitleTrack>[];
    final seenUrls = <String>{};
    for (final capRaw in captions) {
      if (capRaw is! Map) continue;
      final cap = _asMap(capRaw);
      final url = _str(cap['url']);
      if (url == null ||
          url.isEmpty ||
          url.contains('aa348f2541d13ffe')) {
        continue;
      }
      final size = _int(cap['size']) ?? 0;
      if (size > 0 && size <= 50) continue;
      final rawName =
          _str(cap['lanName'])?.trim().isNotEmpty == true
              ? _str(cap['lanName'])
              : _str(cap['lan']);
      final name = (rawName == null || rawName.trim().isEmpty)
          ? 'Unknown'
          : rawName;
      if (name.toLowerCase() == 'in' && size <= 100) continue;
      if (!seenUrls.add(url)) continue;
      tracks.add(
        SubtitleTrack(
          name: name,
          url: url,
          language: languageToCode(name),
          format: SubtitleFormat.fromFileName(url),
        ),
      );
    }
    return tracks;
  }

  // -- util ---------------------------------------------------------------

  static Future<({T? value, Object? error})> _guarded<T>(
    Future<T> future,
  ) async {
    try {
      return (value: await future, error: null);
    } catch (e) {
      return (value: null, error: e);
    }
  }
}
