/// Client HDPlay4u — provider film/serial barat Pilem (pengganti HDPlay4u).
///
/// Katalog lewat API JSON `GET /api/search.php`. Halaman watch/episode
/// memuat `window.__PA_PLAY__` dengan alamat stream tersegel dua lapis:
/// 1. Blob `k:{s,c,m,b}` dibuka dengan proof-of-work SHA-256
///    (cari n sehingga SHA256(s+n) == c), kunci
///    SHA256("s:n:SECRET"), keystream SHA256(key || uint32BE(i)) XOR
///    base64(b) menghasilkan JSON daftar patch ke __PA_PLAY__/__PA_SERIES__.
/// 2. Nilai URL berawalan `pa!~` adalah base64url XOR berulang dengan
///    seal key halaman (`window.__PA_SEAL_KEY__`).
///
/// SECRET dan seal key adalah konstanta publik di JS situs; keduanya bisa
/// diganti lewat konfigurasi jarak jauh bila situs merotasinya. Stream
/// HLS wajib membawa header Referer situs + User-Agent browser, tanpa itu
/// CDN mengarahkan ke google.com. Tidak ada subtitle bawaan — subtitle
/// Indonesia tetap dari MovieBox/SubSource.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../models/catalog.dart';
import 'hls_referer_proxy.dart';
import 'provider_helpers.dart';
import 'remote_config.dart';

const String hdPlay4uBrowserUserAgent =
    'Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

const String defaultHdPlay4uBaseUrl = 'https://hdplay4u.net';
const String _defaultSecret =
    'f7329be5140bfa12d1865b74cb5b39a310bf83344e86a977dce89065d549f926';
const String _defaultSealKey = 'pa4u-stream-seal-v1';

/// Hasil resolve stream HDPlay4u: URL playlist final + header wajib.
class HdPlay4uResolved {
  const HdPlay4uResolved({
    required this.url,
    required this.headers,
    required this.label,
  });

  final String url;
  final Map<String, String> headers;
  final String label;
}

/// Buka segel lapis 2 (`pa!~...`). Nilai polos dikembalikan apa adanya.
String unsealHdPlay4uValue(String value, String sealKey) {
  if (!value.startsWith('pa!~')) return value;
  var encoded = value.substring(4).replaceAll('-', '+').replaceAll('_', '/');
  while (encoded.length % 4 != 0) {
    encoded += '=';
  }
  final raw = base64Decode(encoded);
  final seal = utf8.encode(sealKey);
  final out = List<int>.generate(
    raw.length,
    (i) => raw[i] ^ seal[i % seal.length],
  );
  return utf8.decode(out);
}

/// Buka segel lapis 1: kembalikan daftar patch `[[path, value], ...]`.
/// Fungsi murni agar bisa jalan di isolate (proof-of-work s.d. 150 ribu
/// SHA-256) dan diuji unit tanpa jaringan.
List<dynamic> unsealHdPlay4uPatches(Map<String, dynamic> args) {
  final s = args['s'] as String;
  final c = args['c'] as String;
  final m = (args['m'] as num).toInt();
  final b = args['b'] as String;
  final secret = args['secret'] as String;

  int? found;
  for (var n = 0; n <= m; n++) {
    if (sha256.convert(utf8.encode('$s$n')).toString() == c) {
      found = n;
      break;
    }
  }
  if (found == null) {
    throw StateError('Proof-of-work HDPlay4u tidak ditemukan');
  }
  final key = sha256.convert(utf8.encode('$s:$found:$secret')).bytes;
  final cipher = base64Decode(b);
  final plain = List<int>.filled(cipher.length, 0);
  for (var offset = 0; offset < cipher.length; offset += 32) {
    final blockIndex = offset ~/ 32;
    final counter = [
      (blockIndex >> 24) & 0xff,
      (blockIndex >> 16) & 0xff,
      (blockIndex >> 8) & 0xff,
      blockIndex & 0xff,
    ];
    final keystream = sha256.convert([...key, ...counter]).bytes;
    for (var i = 0; i < 32 && offset + i < cipher.length; i++) {
      plain[offset + i] = cipher[offset + i] ^ keystream[i];
    }
  }
  final decoded = jsonDecode(utf8.decode(plain));
  if (decoded is! List) throw StateError('Patch HDPlay4u tidak valid');
  return decoded;
}

/// Terapkan patch hasil unseal ke map __PA_PLAY__ ("p") / __PA_SERIES__ ("c").
void applyHdPlay4uPatches(
  List<dynamic> patches, {
  required Map<String, dynamic> play,
  Map<String, dynamic>? series,
  required String sealKey,
}) {
  const urlFields = {
    'video_url',
    'm3u8_url',
    'thumbs_url',
    'thumbs_vtt_url',
    'thumbs_sprite_url',
    'hls',
  };
  for (final patch in patches) {
    if (patch is! List || patch.length < 2) continue;
    final path = patch[0];
    if (path is! List || path.isEmpty) continue;
    var value = patch[1];
    if (value is String &&
        path.last is String &&
        urlFields.contains(path.last)) {
      value = unsealHdPlay4uValue(value, sealKey);
    }
    Map<String, dynamic>? root;
    if (path.first == 'p') {
      root = play;
    } else if (path.first == 'c') {
      root = series;
    }
    if (root == null) continue;
    dynamic node = root;
    for (var i = 1; i < path.length - 1; i++) {
      final seg = path[i];
      if (seg is String && node is Map) {
        node = node[seg];
      } else if (seg is num && node is List) {
        final idx = seg.toInt();
        node = (idx >= 0 && idx < node.length) ? node[idx] : null;
      } else {
        node = null;
        break;
      }
      if (node == null) break;
    }
    final last = path.last;
    if (last is String && node is Map) {
      node[last] = value;
    } else if (last is num && node is List) {
      final idx = last.toInt();
      if (idx >= 0 && idx < node.length) node[idx] = value;
    }
  }
}

/// Ekstrak objek JSON `window.<name> = {...}` dari HTML halaman.
Map<String, dynamic>? extractWindowJson(String html, String name) {
  final marker = 'window.$name';
  var start = html.indexOf(marker);
  if (start < 0) return null;
  start = html.indexOf('{', start);
  if (start < 0) return null;
  var depth = 0;
  var inString = false;
  var escaped = false;
  for (var i = start; i < html.length; i++) {
    final ch = html[i];
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (ch == r'\') {
        escaped = true;
      } else if (ch == '"') {
        inString = false;
      }
      continue;
    }
    if (ch == '"') {
      inString = true;
    } else if (ch == '{') {
      depth++;
    } else if (ch == '}') {
      depth--;
      if (depth == 0) {
        try {
          final decoded = jsonDecode(html.substring(start, i + 1));
          return decoded is Map
              ? Map<String, dynamic>.from(decoded)
              : null;
        } catch (_) {
          return null;
        }
      }
    }
  }
  return null;
}

/// Petakan satu item API pencarian menjadi [Title].
Title? hdPlay4uTitleFromItem(Map<String, dynamic> item) {
  final imdb = (item['imdb'] ?? item['imdb_id'] ?? item['key'])?.toString();
  final title = item['title']?.toString().trim() ?? '';
  if (imdb == null || imdb.isEmpty || title.isEmpty) return null;
  final year = int.tryParse(item['year']?.toString() ?? '');
  final runtime = (item['runtime_minutes'] as num?)?.toInt();
  final genresRaw = item['genres'] ?? item['genre'] ?? item['categories'];
  final genres = <String>[];
  if (genresRaw is List) {
    for (final g in genresRaw) {
      final name = g is Map ? g['name']?.toString() : g?.toString();
      if (name != null && name.trim().isNotEmpty) genres.add(name.trim());
    }
  } else if (genresRaw is String && genresRaw.trim().isNotEmpty) {
    genres.addAll(
      genresRaw.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty),
    );
  }
  final quality = item['quality']?.toString();
  return Title(
    provider: 'hdplay4u',
    subjectId: imdb,
    mediaType: item['media_type']?.toString() == 'series'
        ? MediaType.series
        : MediaType.movie,
    title: cleanDisplayTitle(title),
    originalTitle: cleanDisplayTitle(title) == title ? null : title,
    releaseYear: year,
    overview: item['overview']?.toString(),
    posterUrl: (item['poster'] ?? item['poster_url'])?.toString(),
    backdropUrl: item['backdrop']?.toString(),
    durationSeconds: runtime == null ? null : runtime * 60,
    genres: genres,
    qualityBadges: [
      if (quality != null && quality.isNotEmpty) quality,
    ],
    tmdbId: (item['tmdb_id'] as num?)?.toInt(),
  );
}

/// Parse __PA_SERIES__ menjadi daftar [Season] terurut.
List<Season> parseHdPlay4uSeasons(Map<String, dynamic>? series) {
  final seasonsRaw = series?['seasons'];
  if (seasonsRaw is! Map) return const [];
  final seasons = <Season>[];
  for (final entry in seasonsRaw.entries) {
    final number = int.tryParse(entry.key.toString());
    final seasonMap = entry.value;
    if (number == null || seasonMap is! Map) continue;
    final episodesRaw = seasonMap['episodes'];
    final episodes = <Episode>[];
    if (episodesRaw is Map) {
      for (final epEntry in episodesRaw.entries) {
        final epMap = epEntry.value;
        if (epMap is! Map) continue;
        final epNumber =
            (epMap['number'] as num?)?.toInt() ??
            int.tryParse(epEntry.key.toString());
        if (epNumber == null) continue;
        if (epMap['has'] == 0 || epMap['has'] == false) continue;
        final runtime = (epMap['runtime'] as num?)?.toInt();
        episodes.add(
          Episode(
            number: epNumber,
            title: epMap['title']?.toString(),
            overview: epMap['overview']?.toString(),
            durationSeconds: runtime == null ? null : runtime * 60,
            stillUrl: epMap['still']?.toString(),
          ),
        );
      }
    }
    episodes.sort((a, b) => a.number.compareTo(b.number));
    if (episodes.isNotEmpty) {
      seasons.add(Season(number: number, episodes: episodes));
    }
  }
  seasons.sort((a, b) => a.number.compareTo(b.number));
  return seasons;
}

class HdPlay4uClient {
  HdPlay4uClient({
    Dio? dio,
    String? baseUrl,
    Future<RemoteConfig> Function()? configProvider,
    this._hlsProxy,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 5),
               receiveTimeout: const Duration(seconds: 20),
               headers: {'User-Agent': hdPlay4uBrowserUserAgent},
               maxRedirects: 5,
             ),
           ),
       _baseUrl =
           baseUrl ??
           Platform.environment['HDPLAY4U_URL'] ??
           defaultHdPlay4uBaseUrl,
       _configProvider = configProvider; // ignore: prefer_initializing_formals

  final Dio _dio;
  final String _baseUrl;
  HlsRefererProxy? _hlsProxy;

  /// Proxy HLS loopback: CDN menolak segmen tanpa Referer dan header
  /// media_kit tidak sampai ke subrequest HLS mpv di Android, jadi stream
  /// diputar lewat proxy yang menyuntikkan Referer+UA ke semua permintaan.
  HlsRefererProxy get _proxy => _hlsProxy ??= HlsRefererProxy();

  /// Tutup proxy HLS (mis. saat client dibuang di tes).
  Future<void> close() async => _hlsProxy?.close();
  final Future<RemoteConfig> Function()? _configProvider;

  String get baseUrl => _baseUrl.replaceAll(RegExp(r'/+$'), '');
  String get browserUserAgent => hdPlay4uBrowserUserAgent;

  final Map<String, ({HdPlay4uResolved resolved, DateTime expiresAt})>
  _resolveCache = {};
  static const Duration _resolveCacheTtl = Duration(minutes: 5);

  void clearResolveCache() => _resolveCache.clear();

  Future<RemoteConfig> _config() async {
    try {
      return await _configProvider?.call() ?? RemoteConfig.empty;
    } catch (_) {
      return RemoteConfig.empty;
    }
  }

  Future<String> resolveBaseUrl() async {
    final remote = (await _config()).hdPlay4uBaseUrl;
    if (remote != null && remote.isNotEmpty) {
      return remote.replaceAll(RegExp(r'/+$'), '');
    }
    return baseUrl;
  }

  ProviderException _toProviderException(Object e) {
    if (e is ProviderException) return e;
    if (e is DioException) {
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.receiveTimeout) {
        return const ProviderException(
          providerKey: 'hdplay4u',
          userMessage: 'HDPlay4u kehabisan waktu, coba lagi sebentar lagi.',
        );
      }
      return ProviderException(
        providerKey: 'hdplay4u',
        userMessage: 'Tidak bisa menjangkau HDPlay4u. Periksa koneksi internet.',
        cause: e,
      );
    }
    return ProviderException(
      providerKey: 'hdplay4u',
      userMessage: 'HDPlay4u sedang bermasalah, coba lagi sebentar lagi.',
      cause: e,
    );
  }

  Future<String> _fetchText(String url) async {
    try {
      final response = await _dio.getUri(
        Uri.parse(url),
        options: Options(responseType: ResponseType.plain),
      );
      return response.data?.toString() ?? '';
    } on DioException catch (e) {
      throw _toProviderException(e);
    }
  }

  Future<void> healthCheck() async {
    await _fetchText(await resolveBaseUrl());
  }

  Future<List<Title>> _searchApi(Map<String, String> params) async {
    final base = await resolveBaseUrl();
    final uri = Uri.parse('$base/api/search.php').replace(
      queryParameters: params,
    );
    final text = await _fetchText(uri.toString());
    final decoded = jsonDecode(text);
    if (decoded is! Map) return const [];
    final items = decoded['items'];
    if (items is! List) return const [];
    final titles = <Title>[];
    final seen = <String>{};
    for (final item in items.whereType<Map>()) {
      final title = hdPlay4uTitleFromItem(Map<String, dynamic>.from(item));
      if (title != null && seen.add(title.subjectId)) titles.add(title);
    }
    return titles;
  }

  Future<List<Title>> search(String query) async {
    try {
      return await _searchApi({'q': query});
    } catch (e) {
      throw _toProviderException(e);
    }
  }

  /// Petakan nama genre kanonik ke slug yang dikenali API HDPlay4u.
  static String _toApiGenreSlug(String raw) {
    final g = raw.trim().toLowerCase();
    if (g == 'sci-fi' || g == 'scifi' || g == 'fiksi ilmiah') {
      return 'science-fiction';
    }
    return g;
  }

  /// Cari judul berdasarkan filter genre/tipe/industri/tag di `/api/search.php`
  /// dengan dukungan paginasi hingga 48 judul per halaman.
  Future<List<Title>> searchByFilter({
    String? genre,
    MediaType? mediaType,
    String? industry,
    String? tag,
    int page = 1,
    int perPage = 48,
  }) async {
    try {
      final params = <String, String>{
        'page': '$page',
        'per_page': '${perPage.clamp(12, 48)}',
      };
      if (genre != null && genre.trim().isNotEmpty) {
        params['genre'] = _toApiGenreSlug(genre);
      }
      if (mediaType != null) {
        params['type'] = mediaType == MediaType.series ? 'series' : 'movie';
      }
      if (industry != null && industry.trim().isNotEmpty) {
        params['industry'] = industry.trim().toLowerCase();
      }
      if (tag != null && tag.trim().isNotEmpty) {
        params['tag'] = tag.trim().toLowerCase();
      }
      if (params.length <= 2) return const [];
      return await _searchApi(params);
    } catch (e) {
      throw _toProviderException(e);
    }
  }

  /// Jelajah beranda: katalog Hollywood sebanyak mungkin (hingga 48 judul).
  Future<List<Title>> browse({int page = 1, int perPage = 48}) async {
    try {
      final hollywood = await _searchApi({
        'industry': 'hollywood',
        'page': '$page',
        'per_page': '${perPage.clamp(12, 48)}',
      });
      if (hollywood.isNotEmpty) return hollywood;
      final all = await _searchApi({
        'page': '$page',
        'per_page': '${perPage.clamp(12, 48)}',
      });
      final seen = hollywood.map((t) => t.subjectId).toSet();
      return [
        ...hollywood,
        ...all.where((t) => seen.add(t.subjectId)),
      ];
    } catch (e) {
      throw _toProviderException(e);
    }
  }

  Future<Title?> _lookup(String subjectId) async {
    final results = await _searchApi({'q': subjectId});
    for (final title in results) {
      if (title.subjectId == subjectId) return title;
    }
    return results.isEmpty ? null : results.first;
  }

  String _episodePath(String subjectId, int season, int episode) {
    final s = season.toString().padLeft(2, '0');
    final e = episode.toString().padLeft(2, '0');
    return '/series/$subjectId/s-$s/ep-$e';
  }

  /// Ambil halaman watch/episode lalu buka segelnya.
  Future<({Map<String, dynamic> play, Map<String, dynamic>? series, String base})>
  _fetchUnsealed(String path) async {
    final base = await resolveBaseUrl();
    final html = await _fetchText('$base$path');
    final play = extractWindowJson(html, '__PA_PLAY__');
    if (play == null) {
      throw const ProviderException(
        providerKey: 'hdplay4u',
        userMessage: 'Judul ini tidak ditemukan di HDPlay4u.',
      );
    }
    final series = extractWindowJson(html, '__PA_SERIES__');
    final sealMatch = RegExp(
      r'__PA_SEAL_KEY__\s*=\s*"([^"]+)"',
    ).firstMatch(html);
    final config = await _config();
    final sealKey = config.hdPlay4uSealKey ?? sealMatch?.group(1) ?? _defaultSealKey;
    final k = play['k'];
    if (k is Map) {
      final patches = await compute(unsealHdPlay4uPatches, {
        's': k['s'].toString(),
        'c': k['c'].toString(),
        'm': (k['m'] as num?)?.toInt() ?? 150000,
        'b': k['b'].toString(),
        'secret': config.hdPlay4uSecret ?? _defaultSecret,
      });
      applyHdPlay4uPatches(
        patches,
        play: play,
        series: series,
        sealKey: sealKey,
      );
    }
    return (play: play, series: series, base: base);
  }

  Title _titleFromPlay(Map<String, dynamic> play, Title? fallback) {
    final item = play['item'] is Map
        ? Map<String, dynamic>.from(play['item'] as Map)
        : const <String, dynamic>{};
    final movie = play['movie'] is Map
        ? Map<String, dynamic>.from(play['movie'] as Map)
        : const <String, dynamic>{};
    final releaseDate =
        (item['release_date'] ?? movie['release_date'])?.toString() ?? '';
    final year = int.tryParse(releaseDate.split('-').first);
    final runtime =
        (item['runtime_minutes'] as num?)?.toInt() ??
        (movie['runtime_minutes'] as num?)?.toInt();
    final categories = item['categories'];
    return Title(
      provider: 'hdplay4u',
      subjectId:
          (item['imdb_id'] ?? movie['imdb_id'] ?? fallback?.subjectId ?? '')
              .toString(),
      mediaType: fallback?.mediaType ?? MediaType.movie,
      title: cleanDisplayTitle(
        (item['title'] ?? movie['title'] ?? fallback?.title ?? '').toString(),
      ),
      originalTitle:
          item['original_title']?.toString() ??
          ((item['title'] ?? movie['title'])?.toString() != null &&
                  cleanDisplayTitle(
                        (item['title'] ?? movie['title']).toString(),
                      ) !=
                      (item['title'] ?? movie['title']).toString()
              ? (item['title'] ?? movie['title']).toString()
              : fallback?.originalTitle),
      releaseYear: year ?? fallback?.releaseYear,
      overview: (item['overview'] ?? movie['overview'] ?? fallback?.overview)
          ?.toString(),
      posterUrl:
          (item['poster'] ?? movie['poster_url'] ?? fallback?.posterUrl)
              ?.toString(),
      backdropUrl:
          (item['cover'] ?? movie['cover_url'] ?? fallback?.backdropUrl)
              ?.toString(),
      imdbRating: (item['vote_average'] as num?)?.toDouble(),
      durationSeconds: runtime == null ? fallback?.durationSeconds : runtime * 60,
      genres: categories is List
          ? categories.map((e) => e.toString()).toList()
          : fallback?.genres ?? const [],
      tmdbId: (item['tmdb_id'] as num?)?.toInt() ?? fallback?.tmdbId,
    );
  }

  Future<TitleDetails> details(String subjectId) async {
    try {
      final fallback = await _lookup(subjectId);
      final isSeries = fallback?.mediaType == MediaType.series;
      final page = await _fetchUnsealed(
        isSeries ? _episodePath(subjectId, 1, 1) : '/watch/$subjectId',
      );
      final title = _titleFromPlay(page.play, fallback);
      final seasons = isSeries ? parseHdPlay4uSeasons(page.series) : const <Season>[];
      return TitleDetails(
        title: Title(
          provider: title.provider,
          subjectId: subjectId,
          mediaType: title.mediaType,
          title: title.title,
          originalTitle: title.originalTitle,
          releaseYear: title.releaseYear,
          overview: title.overview,
          posterUrl: title.posterUrl,
          backdropUrl: title.backdropUrl,
          imdbRating: title.imdbRating,
          durationSeconds: title.durationSeconds,
          genres: title.genres,
          qualityBadges: title.qualityBadges,
          tmdbId: title.tmdbId,
          seasonCount: seasons.isEmpty ? null : seasons.length,
        ),
        seasons: seasons,
      );
    } catch (e) {
      throw _toProviderException(e);
    }
  }

  Future<List<Release>> releases(
    String subjectId, {
    int season = 0,
    int episode = 0,
  }) async {
    try {
      final isSeries = season > 0 || episode > 0;
      final page = await _fetchUnsealed(
        isSeries
            ? _episodePath(subjectId, season, episode)
            : '/watch/$subjectId',
      );
      final title = _titleFromPlay(page.play, null);
      final streams = page.play['streams'];
      final qualities = <ReleaseQuality>[];
      if (streams is List && streams.isNotEmpty && streams.first is Map) {
        final qRaw = (streams.first as Map)['qualities'];
        if (qRaw is List) {
          for (final q in qRaw.whereType<Map>()) {
            final height = (q['height'] as num?)?.toInt();
            final slug = q['slug']?.toString() ?? '';
            if (height != null && height >= 1080 || slug.contains('1080')) {
              qualities.add(ReleaseQuality.p1080);
            } else if (height != null && height >= 720 || slug.contains('720')) {
              qualities.add(ReleaseQuality.p720);
            } else {
              qualities.add(ReleaseQuality.p480);
            }
          }
        }
      }
      if (qualities.isEmpty) qualities.add(ReleaseQuality.p1080);
      final unique = qualities.toSet().toList()
        ..sort((a, b) => b.index.compareTo(a.index));
      // Urutan tampil: 1080, 720, 480 (index enum terbalik).
      unique.sort((a, b) => a.index.compareTo(b.index));
      return [
        for (final quality in unique)
          Release(
            provider: 'hdplay4u',
            filename: '${title.title} ${quality.label}',
            quality: quality,
            seasonNumber: isSeries ? season : null,
            episodeNumber: isSeries ? episode : null,
            resourceId: subjectId,
            mirrors: [
              Mirror(
                label: 'HDPlay4u ${quality.label}',
                resolverUrl:
                    'hdplay4u://$subjectId?s=$season&e=$episode&q=${quality.label}',
              ),
            ],
          ),
      ];
    } catch (e) {
      throw _toProviderException(e);
    }
  }

  Future<List<SubtitleTrack>> subtitles(
    String subjectId,
    String resourceId,
  ) async => const [];

  Future<HdPlay4uResolved> resolveRelease(
    Release release, {
    bool forDownload = false,
    bool bypassCache = false,
  }) async {
    if (release.provider != 'hdplay4u') {
      throw const ProviderException(
        providerKey: 'hdplay4u',
        userMessage: 'Rilis ini bukan dari HDPlay4u.',
      );
    }
    final subjectId = release.resourceId ?? '';
    final season = release.seasonNumber ?? 0;
    final episode = release.episodeNumber ?? 0;
    final cacheKey = '$subjectId|s${season}e$episode|${forDownload ? 'dl' : 'play'}';
    if (!bypassCache) {
      final cached = _resolveCache[cacheKey];
      if (cached != null && cached.expiresAt.isAfter(DateTime.now())) {
        return cached.resolved;
      }
      _resolveCache.remove(cacheKey);
    }
    try {
      final isSeries = season > 0 || episode > 0;
      final page = await _fetchUnsealed(
        isSeries
            ? _episodePath(subjectId, season, episode)
            : '/watch/$subjectId',
      );
      String? url;
      final streams = page.play['streams'];
      if (streams is List && streams.isNotEmpty && streams.first is Map) {
        url = (streams.first as Map)['m3u8_url']?.toString();
      }
      url ??= (page.play['item'] is Map)
          ? (page.play['item'] as Map)['video_url']?.toString()
          : null;
      if (url == null || url.isEmpty) {
        throw const ProviderException(
          providerKey: 'hdplay4u',
          userMessage: 'Stream HDPlay4u belum tersedia untuk judul ini.',
        );
      }
      final headers = {
        'Referer': '${page.base}/',
        'User-Agent': hdPlay4uBrowserUserAgent,
      };
      // Untuk unduhan, URL langsung + header diteruskan ke pengunduh;
      // untuk pemutaran, lewat proxy loopback agar segmen ikut ber-Referer.
      final playUrl = forDownload
          ? url
          : await _proxy.register(url, headers: headers);
      final resolved = HdPlay4uResolved(
        url: playUrl,
        headers: headers,
        label: 'HDPlay4u ${release.quality.label}',
      );
      _resolveCache[cacheKey] = (
        resolved: resolved,
        expiresAt: DateTime.now().add(_resolveCacheTtl),
      );
      return resolved;
    } catch (e) {
      throw _toProviderException(e);
    }
  }
}
