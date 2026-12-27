/// Layanan katalog nyata Pilem M0 — [RealCatalogService].
///
/// Menjalankan pencarian/detail/stream PARALEL ke provider aktif
/// (MovieBox utama + HDPlay4u cadangan), hasil pertama yang valid dipakai,
/// yang gagal dicatat di `providers.last_error` dan dilempar sebagai
/// [ProviderException] berbahasa Indonesia yang ramah. Hasil cadangan
/// tampil dengan lencana providernya (field `provider` di model).
///
/// Cache lewat [CacheRepository]: search 24 jam, details 12 jam,
/// streams dinamis 1 mnt–2 jam mengikuti `expiresAt` token, captions
/// 24 jam, homepage/browse 1 jam. `refreshStreams` melewati cache stream.
/// Judul/detail/rilis disimpan juga ke tabel `titles`/`releases`/
/// `mirrors`/`subtitles`/`tmdb_metadata` bila ada (best-effort —
///
/// kegagalan tulis DB tidak pernah menggagalkan katalog).
///
/// `catalogServiceProvider` default TETAP [FakeCatalogService] — pengalihan
/// ke layanan nyata dilakukan di langkah integrasi lewat override
/// [realCatalogServiceProvider] di `ProviderScope`.
library;

// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/app_database.dart';
import '../data/repositories.dart';
import '../models/catalog.dart';
import 'hdplay4u_client.dart';
import 'moviebox_client.dart';
import 'provider_helpers.dart';
import 'pusatfilm_client.dart';
import 'remote_config.dart';
import 'samehadaku_client.dart';
import 'subsource_client.dart';
import 'tmdb_client.dart';

// ---------------------------------------------------------------------------
// Serialisasi JSON untuk CacheRepository
// ---------------------------------------------------------------------------

Map<String, dynamic> titleToJson(Title t) => {
  'provider': t.provider,
  'subjectId': t.subjectId,
  'mediaType': t.mediaType.dbValue,
  'title': t.title,
  'originalTitle': t.originalTitle,
  'releaseYear': t.releaseYear,
  'overview': t.overview,
  'posterUrl': t.posterUrl,
  'backdropUrl': t.backdropUrl,
  'imdbRating': t.imdbRating,
  'durationSeconds': t.durationSeconds,
  'genres': t.genres,
  'qualityBadges': t.qualityBadges,
  'tmdbId': t.tmdbId,
  'seasonCount': t.seasonCount,
  'country': t.country,
};

Title titleFromJson(Map<String, dynamic> json) => Title(
  provider: json['provider'] as String? ?? 'moviebox',
  subjectId: json['subjectId'] as String? ?? '',
  mediaType: MediaType.fromDbValue(json['mediaType'] as String? ?? 'movie'),
  title: json['title'] as String? ?? 'Unknown',
  originalTitle: json['originalTitle'] as String?,
  releaseYear: (json['releaseYear'] as num?)?.toInt(),
  overview: json['overview'] as String?,
  posterUrl: json['posterUrl'] as String?,
  backdropUrl: json['backdropUrl'] as String?,
  imdbRating: (json['imdbRating'] as num?)?.toDouble(),
  durationSeconds: (json['durationSeconds'] as num?)?.toInt(),
  genres: (json['genres'] as List?)?.whereType<String>().toList() ?? const [],
  qualityBadges:
      (json['qualityBadges'] as List?)?.whereType<String>().toList() ??
      const [],
  tmdbId: (json['tmdbId'] as num?)?.toInt(),
  seasonCount: (json['seasonCount'] as num?)?.toInt(),
  country: json['country'] as String?,
);

Map<String, dynamic> titleDetailsToJson(TitleDetails d) => {
  'title': titleToJson(d.title),
  'seasons': d.seasons
      .map(
        (s) => {
          'number': s.number,
          'name': s.name,
          'episodes': s.episodes
              .map(
                (e) => {
                  'number': e.number,
                  'title': e.title,
                  'overview': e.overview,
                  'durationSeconds': e.durationSeconds,
                  'stillUrl': e.stillUrl,
                  'airDate': e.airDate,
                },
              )
              .toList(),
        },
      )
      .toList(),
  'audioTracks': d.audioTracks
      .map(
        (a) => {
          'subjectId': a.subjectId,
          'language': a.language,
          'label': a.label,
          'isDefault': a.isDefault,
        },
      )
      .toList(),
};

TitleDetails titleDetailsFromJson(Map<String, dynamic> json) {
  final seasons = <Season>[];
  final seasonsRaw = json['seasons'];
  if (seasonsRaw is List) {
    for (final seasonRaw in seasonsRaw) {
      if (seasonRaw is! Map) continue;
      final map = Map<String, dynamic>.from(seasonRaw);
      final episodes = <Episode>[];
      final episodesRaw = map['episodes'];
      if (episodesRaw is List) {
        for (final episodeRaw in episodesRaw) {
          if (episodeRaw is! Map) continue;
          final e = Map<String, dynamic>.from(episodeRaw);
          episodes.add(
            Episode(
              number: (e['number'] as num?)?.toInt() ?? 0,
              title: e['title'] as String?,
              overview: e['overview'] as String?,
              durationSeconds: (e['durationSeconds'] as num?)?.toInt(),
              stillUrl: e['stillUrl'] as String?,
              airDate: e['airDate'] as String?,
            ),
          );
        }
      }
      seasons.add(
        Season(
          number: (map['number'] as num?)?.toInt() ?? 0,
          name: map['name'] as String?,
          episodes: episodes,
        ),
      );
    }
  }
  final audioTracks = <AudioTrack>[];
  final tracksRaw = json['audioTracks'];
  if (tracksRaw is List) {
    for (final trackRaw in tracksRaw) {
      if (trackRaw is! Map) continue;
      final a = Map<String, dynamic>.from(trackRaw);
      audioTracks.add(
        AudioTrack(
          subjectId: a['subjectId'] as String? ?? '',
          language: a['language'] as String? ?? '',
          label: a['label'] as String? ?? '',
          isDefault: a['isDefault'] as bool? ?? false,
        ),
      );
    }
  }
  return TitleDetails(
    title: titleFromJson(
      Map<String, dynamic>.from(json['title'] as Map),
    ),
    seasons: seasons,
    audioTracks: audioTracks,
  );
}

Map<String, dynamic> releaseToJson(Release r) => {
  'provider': r.provider,
  'filename': r.filename,
  'quality': r.quality.dbValue,
  'codec': r.codec,
  'sizeBytes': r.sizeBytes,
  'isDash': r.isDash,
  'seasonNumber': r.seasonNumber,
  'episodeNumber': r.episodeNumber,
  'resourceId': r.resourceId,
  'expiresAt': r.expiresAt,
  'mirrors': r.mirrors
      .map(
        (m) => {
          'label': m.label,
          'resolverUrl': m.resolverUrl,
          'isDirect': m.isDirect,
          'headers': m.headers,
        },
      )
      .toList(),
};

Release releaseFromJson(Map<String, dynamic> json) {
  final mirrors = <Mirror>[];
  final mirrorsRaw = json['mirrors'];
  if (mirrorsRaw is List) {
    for (final mirrorRaw in mirrorsRaw) {
      if (mirrorRaw is! Map) continue;
      final m = Map<String, dynamic>.from(mirrorRaw);
      final headers = <String, String>{};
      final headersRaw = m['headers'];
      if (headersRaw is Map) {
        for (final entry in headersRaw.entries) {
          headers[entry.key.toString()] = entry.value.toString();
        }
      }
      mirrors.add(
        Mirror(
          label: m['label'] as String? ?? 'Direct',
          resolverUrl: m['resolverUrl'] as String? ?? '',
          isDirect: m['isDirect'] as bool? ?? false,
          headers: headers,
        ),
      );
    }
  }
  return Release(
    provider: json['provider'] as String? ?? 'moviebox',
    filename: json['filename'] as String? ?? 'Unknown Release',
    quality: ReleaseQuality.fromDbValue(json['quality'] as String?),
    codec: json['codec'] as String?,
    sizeBytes: (json['sizeBytes'] as num?)?.toInt(),
    isDash: json['isDash'] as bool? ?? false,
    seasonNumber: (json['seasonNumber'] as num?)?.toInt(),
    episodeNumber: (json['episodeNumber'] as num?)?.toInt(),
    resourceId: json['resourceId'] as String?,
    expiresAt: (json['expiresAt'] as num?)?.toInt(),
    mirrors: mirrors,
  );
}

Map<String, dynamic> subtitleToJson(SubtitleTrack s) => {
  'name': s.name,
  'url': s.url,
  'language': s.language,
  'format': s.format.dbValue,
};

SubtitleTrack subtitleFromJson(Map<String, dynamic> json) =>
    SubtitleTrack(
      name: json['name'] as String? ?? 'Unknown',
      url: json['url'] as String? ?? '',
      language: json['language'] as String?,
      format: SubtitleFormat.fromDbValue(json['format'] as String?),
    );

// ---------------------------------------------------------------------------
// Layanan
// ---------------------------------------------------------------------------

class RealCatalogService implements CatalogService {
  RealCatalogService({
    required MovieBoxClient movieBox,
    required HdPlay4uClient hdPlay4u,
    PusatFilmClient? pusatFilm,
    SamehadakuClient? samehadaku,
    required TmdbClient tmdb,
    SubSourceClient? subSource,
    required CacheRepository cache,
    required AppDatabase db,
    this.providerTimeout = const Duration(seconds: 20),
    this.listingTimeout = const Duration(seconds: 8),
  }) : _movieBox = movieBox,
       _hdPlay4u = hdPlay4u,
       _pusatFilm = pusatFilm,
       _samehadaku = samehadaku,
       _tmdb = tmdb,
       _subSource = subSource,
       _cache = cache,
       _db = db;

  final MovieBoxClient _movieBox;
  final HdPlay4uClient _hdPlay4u;
  final PusatFilmClient? _pusatFilm;
  final SamehadakuClient? _samehadaku;
  final TmdbClient _tmdb;
  final SubSourceClient? _subSource;
  final CacheRepository _cache;
  final AppDatabase _db;

  /// Timeout per provider untuk panggilan detail/stream/subtitle.
  final Duration providerTimeout;

  /// Timeout lebih singkat per provider pada feed Beranda & Pencarian agar
  /// satu provider lambat tidak menahan hasil provider lain terlalu lama.
  final Duration listingTimeout;

  Duration get _effectiveListingTimeout =>
      listingTimeout < providerTimeout ? listingTimeout : providerTimeout;

  final Map<String, Future<List<Title>>> _inFlightBrowseBase = {};
  final Map<String, ({List<Title> titles, DateTime expiresAt})>
  _browseMemoryCache = {};
  final Map<String, Future<List<Title>>> _inFlightSearch = {};
  final Map<String, Future<TitleDetails>> _inFlightDetails = {};

  // -- cache ---------------------------------------------------------------

  Future<String?> _readCache(String namespace, String key) async {
    try {
      return await _cache.get(namespace, key);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeCache(
    String namespace,
    String key,
    String payload,
    Duration ttl,
  ) async {
    try {
      await _cache.put(namespace, key, payload, ttl: ttl);
    } catch (_) {
      // Cache gagal — katalog tetap jalan tanpa cache.
    }
  }

  List<T>? _decodeList<T>(
    String raw,
    T Function(Map<String, dynamic>) fromJson,
  ) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return decoded
          .whereType<Map>()
          .map((m) => fromJson(Map<String, dynamic>.from(m)))
          .toList();
    } catch (_) {
      return null;
    }
  }

  T? _decodeObject<T>(
    String raw,
    T Function(Map<String, dynamic>) fromJson,
  ) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return fromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  // -- provider aktif ------------------------------------------------------

  /// Daftar kunci provider aktif dari tabel `providers` (urut sort_order).
  /// Fallback ke keduanya bila DB tidak bisa dibaca.
  Future<List<String>> _activeProviderKeys() async {
    try {
      final rows =
          await (_db.select(_db.providers)
                ..orderBy([
                  (t) => OrderingTerm.asc(t.sortOrder),
                ]))
              .get();
      final active = rows
          .where((r) => r.enabled)
          .map((r) => r.providerKey)
          .where(
            (k) =>
                (k == 'pusatfilm21' && _pusatFilm != null) ||
                (k == 'samehadaku' && _samehadaku != null) ||
                k == 'moviebox' ||
                k == 'hdplay4u',
          )
          .toList();
      if (active.isNotEmpty) return active;
    } catch (_) {
      // Fallback di bawah.
    }
    return [
      if (_pusatFilm != null) 'pusatfilm21',
      if (_samehadaku != null) 'samehadaku',
      'hdplay4u',
      'moviebox',
    ];
  }

  Future<void> _recordError(String key, String message) async {
    try {
      await (_db.update(
        _db.providers,
      )..where((t) => t.providerKey.equals(key))).write(
        ProvidersCompanion(
          lastError: Value(message),
          updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
        ),
      );
    } catch (_) {
      // Pencatatan error tidak boleh menggagalkan katalog.
    }
  }

  // -- penggabungan lintas-provider --------------------------------------

  /// Lengkapi metadata kosong pada [primary] dari [counterpart] sambil
  /// mempertahankan `provider` dan `subjectId` milik [primary].
  Title _enrichTitle(Title primary, Title counterpart) {
    return Title(
      provider: primary.provider,
      subjectId: primary.subjectId,
      mediaType: primary.mediaType,
      title: primary.title,
      originalTitle: primary.originalTitle ?? counterpart.originalTitle,
      releaseYear: primary.releaseYear ?? counterpart.releaseYear,
      overview: (primary.overview != null && primary.overview!.isNotEmpty)
          ? primary.overview
          : counterpart.overview,
      posterUrl: (primary.posterUrl != null && primary.posterUrl!.isNotEmpty)
          ? primary.posterUrl
          : counterpart.posterUrl,
      backdropUrl:
          (primary.backdropUrl != null && primary.backdropUrl!.isNotEmpty)
          ? primary.backdropUrl
          : counterpart.backdropUrl,
      imdbRating: primary.imdbRating ?? counterpart.imdbRating,
      durationSeconds: primary.durationSeconds ?? counterpart.durationSeconds,
      genres: primary.genres.isNotEmpty ? primary.genres : counterpart.genres,
      qualityBadges: primary.qualityBadges.isNotEmpty
          ? primary.qualityBadges
          : counterpart.qualityBadges,
      tmdbId: primary.tmdbId ?? counterpart.tmdbId,
      seasonCount: primary.seasonCount ?? counterpart.seasonCount,
      country: (primary.country != null && primary.country!.isNotEmpty)
          ? primary.country
          : counterpart.country,
    );
  }

  /// Cari kandidat paling cocok dengan [target] berdasarkan judul ternormalisasi,
  /// tipe media, dan toleransi tahun ±1.
  Title? _findMatchingTitle(Title target, List<Title> candidates) {
    final targetName = normalizeMatchTitle(target.title);
    if (targetName.isEmpty) return null;
    final matching = candidates.where((c) {
      if (c.mediaType != target.mediaType) return false;
      return normalizeMatchTitle(c.title) == targetName;
    }).toList();
    if (matching.isEmpty) return null;

    final targetYear = target.releaseYear;
    if (targetYear != null) {
      for (final c in matching) {
        if (c.releaseYear == targetYear) return c;
      }
      for (final c in matching) {
        if (c.releaseYear != null && (c.releaseYear! - targetYear).abs() <= 1) {
          return c;
        }
      }
      for (final c in matching) {
        if (c.releaseYear == null) return c;
      }
    }
    return matching.first;
  }

  /// Gabungkan daftar Indonesia & luar negeri dengan rasio 1 : 2 agar beranda
  /// dan jelajah menampilkan campuran keduanya secara merata.
  List<Title> _interleave(List<Title> indonesian, List<Title> foreign) {
    if (indonesian.isEmpty) return List<Title>.from(foreign);
    if (foreign.isEmpty) return List<Title>.from(indonesian);
    final out = <Title>[];
    var i = 0;
    var f = 0;
    while (i < indonesian.length || f < foreign.length) {
      if (i < indonesian.length) {
        out.add(indonesian[i++]);
      }
      for (var n = 0; n < 2 && f < foreign.length; n++) {
        out.add(foreign[f++]);
      }
    }
    return out;
  }

  // -- CatalogService ------------------------------------------------------

  @override
  Future<List<Title>> searchTitles(String query, {int page = 1}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final cacheKey = 'v6|q=${Uri.encodeComponent(trimmed)}|p=$page';
    final cachedRaw = await _readCache('search', cacheKey);
    if (cachedRaw != null) {
      final cached = _decodeList(cachedRaw, titleFromJson);
      if (cached != null) return cached;
    }

    final existing = _inFlightSearch[cacheKey];
    if (existing != null) return existing;

    final future = _fetchAndCacheSearch(trimmed, page, cacheKey);
    _inFlightSearch[cacheKey] = future;
    return future.whenComplete(() => _inFlightSearch.remove(cacheKey));
  }

  Future<List<Title>> _fetchAndCacheSearch(
    String trimmed,
    int page,
    String cacheKey,
  ) async {
    final active = await _activeProviderKeys();
    if (active.isEmpty) {
      throw const ProviderException(
        providerKey: 'moviebox',
        userMessage:
            'Tidak ada provider aktif. Aktifkan PusatFilm21, Samehadaku, MovieBox, '
            'atau HDPlay4u di Pengaturan.',
      );
    }

    final listTimeout = _effectiveListingTimeout;
    final results = await Future.wait(
      active.map((key) async {
        try {
          if ((key == 'hdplay4u' ||
                  key == 'pusatfilm21' ||
                  key == 'samehadaku') &&
              page > 1) {
            // Provider HTML tanpa paginasi — hanya halaman pertama.
            return (
              key: key,
              titles: const <Title>[],
              error: null as Object?,
            );
          }
          final List<Title> titles;
          if (key == 'pusatfilm21') {
            titles = await _pusatFilm!.search(trimmed).timeout(listTimeout);
          } else if (key == 'samehadaku') {
            titles = await _samehadaku!.search(trimmed).timeout(listTimeout);
          } else if (key == 'moviebox') {
            titles = await _movieBox
                .search(trimmed, page: page)
                .timeout(listTimeout);
          } else {
            titles = await _hdPlay4u.search(trimmed).timeout(listTimeout);
          }
          return (key: key, titles: titles, error: null as Object?);
        } catch (e) {
          return (key: key, titles: const <Title>[], error: e);
        }
      }),
    );

    final pfTitles = <Title>[];
    final shTitles = <Title>[];
    final mbTitles = <Title>[];
    final khTitles = <Title>[];
    final errors = <ProviderException>[];
    final seenRaw = <String>{};
    for (final result in results) {
      if (result.error != null) {
        final friendly = result.error is ProviderException
            ? result.error as ProviderException
            : ProviderException.unavailable(result.key, result.error);
        errors.add(friendly);
        unawaited(_recordError(result.key, friendly.userMessage));
        continue;
      }
      for (final title in result.titles) {
        if (!seenRaw.add('${title.provider}|${title.subjectId}')) continue;
        if (title.provider == 'pusatfilm21') {
          pfTitles.add(title);
        } else if (title.provider == 'samehadaku') {
          shTitles.add(title);
        } else if (title.provider == 'moviebox') {
          mbTitles.add(title);
        } else {
          khTitles.add(title);
        }
      }
    }

    if (pfTitles.isEmpty &&
        shTitles.isEmpty &&
        mbTitles.isEmpty &&
        khTitles.isEmpty &&
        errors.isNotEmpty) {
      if (errors.length == 1) throw errors.first;
      throw ProviderException(
        providerKey: active.first,
        userMessage:
            'Semua provider gagal: ${errors.map((e) => e.userMessage).join(' ')}',
      );
    }

    // Gabung terpadu: anime dari Samehadaku, film Indonesia dari PusatFilm21
    // (cadangan MovieBox), film luar dari HDPlay4u, dan sisa MovieBox.
    final shEnriched = shTitles.map((sh) {
      final counterpart =
          _findMatchingTitle(sh, khTitles) ?? _findMatchingTitle(sh, mbTitles);
      return counterpart == null ? sh : _enrichTitle(sh, counterpart);
    }).toList();

    final pfEnriched = pfTitles.map((pf) {
      final counterpart = _findMatchingTitle(pf, mbTitles);
      return counterpart == null ? pf : _enrichTitle(pf, counterpart);
    }).toList();
    final pfSelectedRaw = <Title>[];
    for (final pf in pfEnriched) {
      if (_findMatchingTitle(pf, shEnriched) != null) continue;
      if (isIndonesianTitle(pf) || _findMatchingTitle(pf, khTitles) == null) {
        pfSelectedRaw.add(pf);
      }
    }
    final pfPrimary = <Title>[
      ...pfSelectedRaw.where(isIndonesianTitle),
      ...pfSelectedRaw.where((t) => !isIndonesianTitle(t)),
    ];

    final indoMbFallback = <Title>[];
    for (final mb in mbTitles) {
      if (!isIndonesianTitle(mb)) continue;
      if (_findMatchingTitle(mb, pfPrimary) != null) continue;
      if (_findMatchingTitle(mb, shEnriched) != null) continue;
      indoMbFallback.add(mb);
    }

    final indoGuard = <Title>[
      ...pfPrimary.where(isIndonesianTitle),
      ...indoMbFallback,
    ];
    final foreignKh = <Title>[];
    for (final kh in khTitles) {
      if (_findMatchingTitle(kh, indoGuard) != null) continue;
      if (_findMatchingTitle(kh, shEnriched) != null) continue;
      final counterpart =
          _findMatchingTitle(kh, mbTitles) ?? _findMatchingTitle(kh, pfTitles);
      foreignKh.add(
        counterpart == null ? kh : _enrichTitle(kh, counterpart),
      );
    }

    final fallbackMb = <Title>[];
    for (final mb in mbTitles) {
      if (isIndonesianTitle(mb)) continue;
      if (_findMatchingTitle(mb, pfPrimary) != null) continue;
      if (_findMatchingTitle(mb, shEnriched) != null) continue;
      if (_findMatchingTitle(mb, khTitles) != null) continue;
      fallbackMb.add(mb);
    }

    // Urutkan menurut relevansi terhadap kata pencarian supaya judul yang
    // paling cocok selalu di atas, apa pun provider asalnya.
    final merged = rankTitlesByRelevance(<Title>[
      ...pfPrimary,
      ...shEnriched,
      ...indoMbFallback,
      ...foreignKh,
      ...fallbackMb,
    ], trimmed);

    unawaited(
      _writeCache(
        'search',
        cacheKey,
        jsonEncode(merged.map(titleToJson).toList()),
        const Duration(hours: 24),
      ),
    );
    unawaited(_persistTitles(merged));
    return merged;
  }

  @override
  Future<List<Title>> browse(BrowsePreset preset) async {
    final baseFeed = await _loadBrowseBaseFeed();
    return _sortBrowse(baseFeed, preset);
  }

  @override
  Future<List<Title>> refreshBrowse(BrowsePreset preset) async {
    _browseMemoryCache.clear();
    _inFlightBrowseBase.clear();
    try {
      await _cache.purgeNamespace('homepage');
    } catch (_) {
      // Abaikan kegagalan bersihkan cache; tetap ambil data segar.
    }
    final baseFeed = await _loadBrowseBaseFeed();
    return _sortBrowse(baseFeed, preset);
  }

  Future<List<Title>> _loadBrowseBaseFeed() async {
    final active = await _activeProviderKeys();
    if (active.isEmpty) return const [];
    final activeKey = active.join(',');

    final memCached = _browseMemoryCache[activeKey];
    if (memCached != null && DateTime.now().isBefore(memCached.expiresAt)) {
      return memCached.titles;
    }

    final cacheKey = 'v7_base|$activeKey';
    final cachedRaw = await _readCache('homepage', cacheKey);
    if (cachedRaw != null) {
      final cached = _decodeList(cachedRaw, titleFromJson);
      if (cached != null) {
        _browseMemoryCache[activeKey] = (
          titles: cached,
          expiresAt: DateTime.now().add(const Duration(minutes: 5)),
        );
        return cached;
      }
    }

    final inFlight = _inFlightBrowseBase[activeKey];
    if (inFlight != null) return inFlight;

    final future = _fetchBrowseBaseFeed(active, activeKey, cacheKey);
    _inFlightBrowseBase[activeKey] = future;
    return future.whenComplete(() => _inFlightBrowseBase.remove(activeKey));
  }

  Future<List<Title>> _fetchBrowseBaseFeed(
    List<String> active,
    String activeKey,
    String cacheKey,
  ) async {
    final listTimeout = _effectiveListingTimeout;
    final results = await Future.wait(
      active.map((key) async {
        try {
          final List<Title> titles;
          if (key == 'pusatfilm21') {
            titles = await _pusatFilm!.browse().timeout(listTimeout);
          } else if (key == 'samehadaku') {
            titles = await _samehadaku!.browse().timeout(listTimeout);
          } else if (key == 'moviebox') {
            titles = await _movieBox.browse().timeout(listTimeout);
          } else {
            titles = await _hdPlay4u.browse().timeout(listTimeout);
          }
          return (key: key, titles: titles, error: null as Object?);
        } catch (e) {
          return (key: key, titles: const <Title>[], error: e);
        }
      }),
    );

    final pfTitles = <Title>[];
    final shTitles = <Title>[];
    final mbTitles = <Title>[];
    final khTitles = <Title>[];
    final errors = <ProviderException>[];
    final seenRaw = <String>{};
    for (final result in results) {
      if (result.error != null) {
        final friendly = result.error is ProviderException
            ? result.error as ProviderException
            : ProviderException.unavailable(result.key, result.error);
        errors.add(friendly);
        unawaited(_recordError(result.key, friendly.userMessage));
        continue;
      }
      for (final title in result.titles) {
        if (!seenRaw.add('${title.provider}|${title.subjectId}')) continue;
        if (title.provider == 'pusatfilm21') {
          pfTitles.add(title);
        } else if (title.provider == 'samehadaku') {
          shTitles.add(title);
        } else if (title.provider == 'moviebox') {
          mbTitles.add(title);
        } else {
          khTitles.add(title);
        }
      }
    }

    if (pfTitles.isEmpty &&
        shTitles.isEmpty &&
        mbTitles.isEmpty &&
        khTitles.isEmpty &&
        errors.isNotEmpty) {
      if (errors.length == 1) throw errors.first;
      throw ProviderException(
        providerKey: active.first,
        userMessage:
            'Semua provider gagal: ${errors.map((e) => e.userMessage).join(' ')}',
      );
    }

    final shEnriched = shTitles.map((sh) {
      final counterpart =
          _findMatchingTitle(sh, khTitles) ?? _findMatchingTitle(sh, mbTitles);
      return counterpart == null ? sh : _enrichTitle(sh, counterpart);
    }).toList();

    final List<Title> nonAnimeMerged;
    if (pfTitles.isNotEmpty) {
      final pfEnriched = pfTitles.map((pf) {
        final counterpart = _findMatchingTitle(pf, mbTitles);
        return counterpart == null ? pf : _enrichTitle(pf, counterpart);
      }).toList();
      if (khTitles.isNotEmpty) {
        final pfFiltered = pfEnriched
            .where(
              (t) =>
                  _findMatchingTitle(t, shEnriched) == null &&
                  (isIndonesianTitle(t) ||
                      _findMatchingTitle(t, khTitles) == null),
            )
            .toList();
        final pfSelected = <Title>[
          ...pfFiltered.where(isIndonesianTitle),
          ...pfFiltered.where((t) => !isIndonesianTitle(t)),
        ];
        final indoMbFallback = mbTitles
            .where(
              (mb) =>
                  isIndonesianTitle(mb) &&
                  _findMatchingTitle(mb, pfSelected) == null &&
                  _findMatchingTitle(mb, shEnriched) == null,
            )
            .toList();
        final indoPool = <Title>[...pfSelected, ...indoMbFallback];
        final enrichedKh = <Title>[];
        for (final kh in khTitles) {
          if (_findMatchingTitle(kh, indoPool) != null) continue;
          if (_findMatchingTitle(kh, shEnriched) != null) continue;
          final counterpart =
              _findMatchingTitle(kh, mbTitles) ??
              _findMatchingTitle(kh, pfTitles);
          enrichedKh.add(
            counterpart == null ? kh : _enrichTitle(kh, counterpart),
          );
        }
        nonAnimeMerged = _interleave(indoPool, enrichedKh);
      } else {
        final extraMb = mbTitles
            .where(
              (mb) =>
                  _findMatchingTitle(mb, pfEnriched) == null &&
                  _findMatchingTitle(mb, shEnriched) == null,
            )
            .toList();
        nonAnimeMerged = [
          ...pfEnriched.where((t) => _findMatchingTitle(t, shEnriched) == null),
          ...extraMb,
        ];
      }
    } else if (mbTitles.isNotEmpty && khTitles.isNotEmpty) {
      final hasExplicitCountry = mbTitles.any(
        (t) => t.country != null && t.country!.isNotEmpty,
      );
      final List<Title> mbSelected;
      if (hasExplicitCountry) {
        mbSelected = mbTitles
            .where(
              (t) =>
                  isIndonesianTitle(t) &&
                  _findMatchingTitle(t, shEnriched) == null,
            )
            .toList();
      } else {
        final nonDup = mbTitles
            .where(
              (t) =>
                  _findMatchingTitle(t, khTitles) == null &&
                  _findMatchingTitle(t, shEnriched) == null,
            )
            .toList();
        mbSelected = [
          ...nonDup.where(isIndonesianTitle),
          ...nonDup.where((t) => !isIndonesianTitle(t)),
        ];
      }
      final enrichedKh = <Title>[];
      for (final kh in khTitles) {
        if (_findMatchingTitle(kh, mbSelected) != null) continue;
        if (_findMatchingTitle(kh, shEnriched) != null) continue;
        final counterpart = _findMatchingTitle(kh, mbTitles);
        enrichedKh.add(
          counterpart == null ? kh : _enrichTitle(kh, counterpart),
        );
      }
      nonAnimeMerged = _interleave(mbSelected, enrichedKh);
    } else if (mbTitles.isNotEmpty) {
      nonAnimeMerged = mbTitles
          .where((t) => _findMatchingTitle(t, shEnriched) == null)
          .toList();
    } else {
      nonAnimeMerged = khTitles
          .where((t) => _findMatchingTitle(t, shEnriched) == null)
          .toList();
    }

    final merged = shEnriched.isEmpty
        ? nonAnimeMerged
        : _interleave(shEnriched, nonAnimeMerged);

    _browseMemoryCache[activeKey] = (
      titles: merged,
      expiresAt: DateTime.now().add(const Duration(minutes: 5)),
    );
    unawaited(
      _writeCache(
        'homepage',
        cacheKey,
        jsonEncode(merged.map(titleToJson).toList()),
        const Duration(hours: 1),
      ),
    );
    unawaited(_persistTitles(merged));
    return merged;
  }

  /// Preset kurasi = pengurutan sisi client atas feed tab server.
  List<Title> _sortBrowse(List<Title> feed, BrowsePreset preset) {
    final list = List<Title>.from(feed);
    int byRating(Title a, Title b) =>
        (b.imdbRating ?? 0).compareTo(a.imdbRating ?? 0);
    int byYear(Title a, Title b) =>
        (b.releaseYear ?? 0).compareTo(a.releaseYear ?? 0);
    switch (preset) {
      case BrowsePreset.trending:
        return list; // Urutan feed server apa adanya.
      case BrowsePreset.topRatedSeries:
        final series = list
            .where((t) => t.mediaType == MediaType.series)
            .toList();
        series.sort(byRating);
        return series;
      case BrowsePreset.topRatedAllTime:
        list.sort(byRating);
        return list;
      case BrowsePreset.topRatedRecent:
        list.sort((a, b) {
          final rating = byRating(a, b);
          return rating != 0 ? rating : byYear(a, b);
        });
        return list;
      case BrowsePreset.latestReleases:
        list.sort((a, b) {
          final year = byYear(a, b);
          return year != 0 ? year : byRating(a, b);
        });
        return list;
      case BrowsePreset.mostWatched:
        return list; // Metrik popularitas tidak tersedia di model.
    }
  }

  List<Title> _dedupeCollectionTitles(Iterable<Title> items) {
    final seenIds = <String>{};
    final seenNames = <String>{};
    final out = <Title>[];
    for (final t in items) {
      if (!seenIds.add('${t.provider}|${t.subjectId}')) continue;
      final normKey = '${normalizeMatchTitle(t.title)}|${t.releaseYear ?? 0}';
      if (normKey.isNotEmpty && !seenNames.add(normKey)) continue;
      out.add(t);
    }
    return out;
  }

  @override
  Future<List<Title>> fetchCollection(
    CatalogCollection collection, {
    int page = 1,
  }) async {
    final active = await _activeProviderKeys();
    if (active.isEmpty) return const [];
    final cacheKey =
        'v1|${collection.id}|p$page|${active.join(',')}';
    final cachedRaw = await _readCache('collection', cacheKey);
    if (cachedRaw != null) {
      final cached = _decodeList(cachedRaw, titleFromJson);
      if (cached != null && cached.isNotEmpty) return cached;
    }

    final listTimeout = _effectiveListingTimeout;
    Future<List<Title>> safe(Future<List<Title>> Function() fn) async {
      try {
        return await fn().timeout(listTimeout);
      } catch (_) {
        return const <Title>[];
      }
    }

    final results = <Title>[];

    // 1. Katalog berbasis filter genre / industri / tag (48 judul per halaman).
    final hasServerFilter =
        (collection.genre != null && collection.genre!.isNotEmpty) ||
        (collection.industry != null && collection.industry!.isNotEmpty) ||
        (collection.tag != null && collection.tag!.isNotEmpty);

    if (hasServerFilter) {
      if (active.contains('hdplay4u')) {
        results.addAll(
          await safe(
            () => _hdPlay4u.searchByFilter(
              genre: collection.genre,
              industry: collection.industry,
              tag: collection.tag,
              mediaType: collection.mediaType,
              page: page,
              perPage: 48,
            ),
          ),
        );
      }
      // Di halaman 1, gabungkan juga dari feed lokal bila HDPlay4u nonaktif.
      if (page == 1 && results.isEmpty) {
        final base = await safe(_loadBrowseBaseFeed);
        final wantedGenre = collection.genre == null
            ? null
            : normalizeGenreKey(collection.genre!);
        results.addAll(
          base.where((t) {
            if (collection.mediaType != null &&
                t.mediaType != collection.mediaType) {
              return false;
            }
            if (wantedGenre != null && wantedGenre.isNotEmpty) {
              return t.genres.any((g) => normalizeGenreKey(g) == wantedGenre);
            }
            return true;
          }),
        );
      }
    } else if (collection.providerFilter == 'samehadaku') {
      // Katalog Anime: halaman 1 gabungkan Samehadaku + HDPlay4u Animation (48).
      final tasks = <Future<List<Title>>>[
        if (page == 1 && active.contains('samehadaku') && _samehadaku != null)
          safe(() => _samehadaku.browse()),
        if (active.contains('hdplay4u'))
          safe(
            () => _hdPlay4u.searchByFilter(
              genre: 'animation',
              mediaType: collection.mediaType,
              page: page,
              perPage: 48,
            ),
          ),
      ];
      final pools = await Future.wait(tasks);
      if (pools.length == 2 && pools[0].isNotEmpty && pools[1].isNotEmpty) {
        results.addAll(_interleave(pools[0], pools[1]));
      } else {
        for (final p in pools) {
          results.addAll(p);
        }
      }
    } else if (collection.providerFilter == 'pusatfilm21') {
      // Katalog Film Indonesia.
      if (page == 1) {
        final tasks = <Future<List<Title>>>[
          if (active.contains('pusatfilm21') && _pusatFilm != null)
            safe(() => _pusatFilm.browse()),
          safe(() async {
            final base = await _loadBrowseBaseFeed();
            return base.where(isIndonesianTitle).toList();
          }),
          if (active.contains('moviebox'))
            safe(() async {
              final found = await _movieBox.search('Indonesia', page: 1);
              return found.where(isIndonesianTitle).toList();
            }),
        ];
        final pools = await Future.wait(tasks);
        for (final p in pools) {
          results.addAll(p);
        }
      } else if (page <= 3 && active.contains('pusatfilm21') && _pusatFilm != null) {
        final extraQueries = page == 2
            ? const ['horor', 'komedi', 'cinta', 'setan']
            : const ['keluarga', 'aksi', 'malam', 'rahasia'];
        final pools = await Future.wait(
          extraQueries.map((q) => safe(() => _pusatFilm.search(q))),
        );
        for (final p in pools) {
          results.addAll(p.where(isIndonesianTitle));
        }
      }
    } else if (collection.curatedQueries.isNotEmpty) {
      // Katalog waralaba (mis. Marvel): ambil semua judul cocok dari tiap
      // kata kunci waralaba (dipecah per halaman agar cepat & banyak).
      const batchSize = 10;
      final start = (page - 1) * batchSize;
      if (start < collection.curatedQueries.length) {
        final slice = collection.curatedQueries
            .skip(start)
            .take(batchSize)
            .toList();
        final pools = await Future.wait(
          slice.map((q) async {
            final found = await safe(() => searchTitles(q));
            final wanted = normalizeMatchTitle(q);
            return found.where((t) {
              final norm = normalizeMatchTitle(t.title);
              return norm.contains(wanted);
            }).toList();
          }),
        );
        for (final p in pools) {
          results.addAll(p);
        }
      }
    } else {
      // Katalog berbasis preset (Top 10 / Untuk Kamu / Film / Serial & Anime).
      final tasks = <Future<List<Title>>>[
        if (page == 1)
          safe(() => browse(collection.preset ?? BrowsePreset.trending)),
        if (active.contains('hdplay4u'))
          safe(
            () => _hdPlay4u.searchByFilter(
              industry: 'hollywood',
              mediaType: collection.mediaType,
              page: page,
              perPage: 48,
            ),
          ),
      ];
      final pools = await Future.wait(tasks);
      for (final p in pools) {
        if (collection.mediaType != null) {
          results.addAll(p.where((t) => t.mediaType == collection.mediaType));
        } else {
          results.addAll(p);
        }
      }
    }

    final deduped = _dedupeCollectionTitles(results);
    if (deduped.isNotEmpty) {
      unawaited(
        _writeCache(
          'collection',
          cacheKey,
          jsonEncode(deduped.map(titleToJson).toList()),
          const Duration(hours: 1),
        ),
      );
      unawaited(_persistTitles(deduped));
    }
    return deduped;
  }

  @override
  Future<List<Title>> getSimilarTitles(Title title, {int limit = 10}) async {
    final active = await _activeProviderKeys();
    final cacheKey =
        'v1|${title.provider}|${title.subjectId}|$limit|${active.join(',')}';
    final cachedRaw = await _readCache('similar', cacheKey);
    if (cachedRaw != null) {
      final cached = _decodeList(cachedRaw, titleFromJson);
      if (cached != null && cached.isNotEmpty) return cached;
    }

    final listTimeout = _effectiveListingTimeout;
    final tasks = <Future<List<Title>>>[];
    Future<List<Title>> safe(Future<List<Title>> Function() fn) async {
      try {
        return await fn().timeout(listTimeout);
      } catch (_) {
        return const <Title>[];
      }
    }

    // 1. Cari judul satu waralaba / sekuel / prekuel (mis. "Dune: Part Two" → "Dune").
    final franchise = extractFranchiseQuery(title.title);
    if (franchise != null) {
      tasks.add(safe(() => searchTitles(franchise)));
    }

    final canonicalGenres = title.genres
        .map(normalizeGenreKey)
        .where((g) => g.isNotEmpty)
        .toSet()
        .toList();
    final isAnime = isAnimationOrAnimeTitle(title);
    final isIndo = isIndonesianTitle(title) || title.provider == 'pusatfilm21';

    // 2. Sumber khusus domain (Anime / Indonesia) + filter genre HDPlay4u.
    if (isAnime && active.contains('samehadaku') && _samehadaku != null) {
      tasks.add(safe(() => _samehadaku.browse()));
    }
    if (isIndo && active.contains('pusatfilm21') && _pusatFilm != null) {
      tasks.add(safe(() => _pusatFilm.browse()));
    }
    if (active.contains('hdplay4u')) {
      final genresToQuery = <String>[
        if (isAnime && !canonicalGenres.contains('animation')) 'animation',
        ...canonicalGenres,
      ].take(2).toList();
      for (final genre in genresToQuery) {
        tasks.add(
          safe(
            () => _hdPlay4u.searchByFilter(
              genre: genre,
              mediaType: title.mediaType,
            ),
          ),
        );
      }
      if (genresToQuery.isEmpty) {
        tasks.add(
          safe(() => _hdPlay4u.searchByFilter(mediaType: title.mediaType)),
        );
      }
    }

    // 3. Tambahkan feed beranda (umumnya sudah di-cache) sebagai kandidat
    // tambahan — tetap diseleksi ketat oleh rankSimilarTitles.
    tasks.add(safe(_loadBrowseBaseFeed));

    final pools = await Future.wait(tasks);
    final candidates = <Title>[
      for (final pool in pools) ...pool,
    ];

    final ranked = rankSimilarTitles(title, candidates, limit: limit);
    if (ranked.isNotEmpty) {
      unawaited(
        _writeCache(
          'similar',
          cacheKey,
          jsonEncode(ranked.map(titleToJson).toList()),
          const Duration(hours: 6),
        ),
      );
    }
    return ranked;
  }

  @override
  Future<TitleDetails> getTitleDetails(
    String provider,
    String subjectId, {
    String? audioId,
  }) async {
    final cacheKey = '$provider|$subjectId|${audioId ?? ''}';
    final cachedRaw = await _readCache('details', cacheKey);
    if (cachedRaw != null) {
      final cached = _decodeObject(cachedRaw, titleDetailsFromJson);
      if (cached != null) return cached;
    }

    final existing = _inFlightDetails[cacheKey];
    if (existing != null) return existing;

    final future = _fetchTitleDetails(
      provider,
      subjectId,
      audioId: audioId,
      cacheKey: cacheKey,
    );
    _inFlightDetails[cacheKey] = future;
    return future.whenComplete(() => _inFlightDetails.remove(cacheKey));
  }

  Future<TitleDetails> _fetchTitleDetails(
    String provider,
    String subjectId, {
    String? audioId,
    required String cacheKey,
  }) async {
    TitleDetails details;
    try {
      if (provider == 'pusatfilm21') {
        if (_pusatFilm == null) throw ProviderException.notFound(provider);
        details = await _pusatFilm.details(subjectId).timeout(providerTimeout);
      } else if (provider == 'samehadaku') {
        if (_samehadaku == null) throw ProviderException.notFound(provider);
        details = await _samehadaku.details(subjectId).timeout(providerTimeout);
      } else if (provider == 'moviebox') {
        details = await _movieBox
            .details(audioId ?? subjectId)
            .timeout(providerTimeout);
      } else if (provider == 'hdplay4u') {
        details = await _hdPlay4u.details(subjectId).timeout(providerTimeout);
      } else if (provider == '4khdhub') {
        // Riwayat lama dari provider yang sudah diganti HDPlay4u.
        throw const ProviderException(
          providerKey: '4khdhub',
          userMessage:
              'Judul ini dari sumber lama yang sudah diganti. Cari lagi judulnya, sekarang tersedia lewat HDPlay4u.',
        );
      } else {
        throw ProviderException.notFound(provider);
      }
    } on ProviderException catch (e) {
      unawaited(_recordError(provider, e.userMessage));
      rethrow;
    }

    // Enrichment TMDB setelah detail (dilewati diam-diam tanpa kunci).
    final enrichment = await _tmdb.enrich(details);
    details = enrichment.details;
    if (enrichment.tmdbId != null && enrichment.rawJson != null) {
      unawaited(
        _persistTmdb(
          enrichment.tmdbId!,
          details.title.mediaType,
          enrichment.rawJson!,
        ),
      );
    }

    unawaited(
      _writeCache(
        'details',
        cacheKey,
        jsonEncode(titleDetailsToJson(details)),
        const Duration(hours: 12),
      ),
    );
    unawaited(_persistDetails(details));
    return details;
  }

  @override
  Future<List<Release>> getStreams(
    String provider,
    String subjectId, {
    int? season,
    int? episode,
    String? audioId,
  }) {
    return _getStreams(
      provider,
      subjectId,
      season: season,
      episode: episode,
      audioId: audioId,
      bypassCache: false,
    );
  }

  @override
  Future<List<Release>> refreshStreams(
    String provider,
    String subjectId, {
    int? season,
    int? episode,
    String? audioId,
  }) {
    if (provider == 'hdplay4u') {
      _hdPlay4u.clearResolveCache();
    } else if (provider == 'pusatfilm21') {
      _pusatFilm?.clearCache();
    } else if (provider == 'samehadaku') {
      _samehadaku?.clearCache();
    }
    // Lewati cache stream — ambil token CDN segar.
    return _getStreams(
      provider,
      subjectId,
      season: season,
      episode: episode,
      audioId: audioId,
      bypassCache: true,
    );
  }

  Future<List<Release>> _getStreams(
    String provider,
    String subjectId, {
    int? season,
    int? episode,
    String? audioId,
    required bool bypassCache,
  }) async {
    if (provider == 'pusatfilm21') {
      if (_pusatFilm == null) throw ProviderException.notFound(provider);
      final List<Release> releases;
      try {
        releases = await _pusatFilm
            .streams(subjectId)
            .timeout(providerTimeout);
      } on ProviderException catch (e) {
        await _recordError(provider, e.userMessage);
        rethrow;
      }
      // Jangan cache token KotakAjaib/Streamtape di DB (IP-bound & cepat basi).
      unawaited(_persistReleases(provider, subjectId, releases));
      return releases;
    }

    final se = season ?? 0;
    final ep = episode ?? 0;
    final cacheKey = '$provider|$subjectId|s${se}e$ep|${audioId ?? ''}';
    if (!bypassCache) {
      final cachedRaw = await _readCache('streams', cacheKey);
      if (cachedRaw != null) {
        final cached = _decodeList(cachedRaw, releaseFromJson);
        if (cached != null) return cached;
      }
    }

    List<Release> releases;
    try {
      if (provider == 'samehadaku') {
        if (_samehadaku == null) throw ProviderException.notFound(provider);
        releases = await _samehadaku
            .streams(subjectId, season: se, episode: ep)
            .timeout(providerTimeout);
      } else if (provider == 'moviebox') {
        releases = await _movieBox
            .streams(audioId ?? subjectId, season: se, episode: ep)
            .timeout(providerTimeout);
      } else if (provider == 'hdplay4u') {
        releases = await _hdPlay4u
            .releases(subjectId, season: se, episode: ep)
            .timeout(providerTimeout);
      } else {
        throw ProviderException.notFound(provider);
      }
    } on ProviderException catch (e) {
      await _recordError(provider, e.userMessage);
      rethrow;
    }

    // TTL dinamis mengikuti expiresAt token (1 mnt–2 jam); default 30 mnt.
    var ttl = const Duration(minutes: 30);
    final expiries = releases
        .map((r) => r.expiresAt)
        .whereType<int>()
        .where((e) => e > DateTime.now().millisecondsSinceEpoch)
        .toList();
    if (expiries.isNotEmpty) {
      final soonest = expiries.reduce((a, b) => a < b ? a : b);
      final remaining =
          soonest - DateTime.now().millisecondsSinceEpoch;
      ttl = Duration(
        milliseconds: remaining.clamp(
          const Duration(minutes: 1).inMilliseconds,
          const Duration(hours: 2).inMilliseconds,
        ),
      );
    }
    unawaited(
      _writeCache(
        'streams',
        cacheKey,
        jsonEncode(releases.map(releaseToJson).toList()),
        ttl,
      ),
    );
    unawaited(_persistReleases(provider, subjectId, releases));
    return releases;
  }

  @override
  Future<List<SubtitleTrack>> getSubtitles(
    String provider,
    String subjectId,
    String resourceId, {
    String? title,
    int? releaseYear,
    int? season,
    int? episode,
  }) async {
    if (provider == 'hdplay4u') {
      return _getCrossProviderSubtitlesForHdPlay4u(
        subjectId,
        title: title,
        releaseYear: releaseYear,
        season: season,
        episode: episode,
      );
    }
    if (provider == 'pusatfilm21' || provider == 'samehadaku') {
      // PusatFilm21/Samehadaku tidak memuat SubSource otomatis saat putar;
      // pengguna memilih sendiri lewat menu Unduh Subtitle di pemutar.
      return const [];
    }
    if (provider != 'moviebox') {
      throw ProviderException.notFound(provider);
    }
    final cacheKey = 'v2|$provider|$subjectId|$resourceId';
    final cachedRaw = await _readCache('captions', cacheKey);
    if (cachedRaw != null) {
      final cached = _decodeList(cachedRaw, subtitleFromJson);
      if (cached != null) {
        return sortSubtitlesPreferIndonesian(cached);
      }
    }

    // Saudara dub dari detail yang sudah ter-cache (tanpa request baru).
    final siblingIds = <String>[];
    final detailsRaw = await _readCache(
      'details',
      '$provider|$subjectId|',
    );
    if (detailsRaw != null) {
      final details = _decodeObject(detailsRaw, titleDetailsFromJson);
      if (details != null) {
        for (final track in details.audioTracks) {
          if (track.subjectId != subjectId) {
            siblingIds.add(track.subjectId);
          }
        }
      }
    }

    List<SubtitleTrack> tracks = const [];
    try {
      tracks = await _movieBox
          .subtitles(
            subjectId,
            resourceId,
            siblingIds: siblingIds,
            season: season ?? 0,
            episode: episode ?? 0,
          )
          .timeout(providerTimeout);
    } on ProviderException catch (e) {
      await _recordError(provider, e.userMessage);
      // Subtitle gagal — lanjut fallback SubSource bila ada.
    }
    final sorted = sortSubtitlesPreferIndonesian(tracks);
    if (sorted.isNotEmpty) {
      await _writeCache(
        'captions',
        cacheKey,
        jsonEncode(sorted.map(subtitleToJson).toList()),
        const Duration(hours: 24),
      );
    }
    return sorted;
  }

  /// Cari subtitle lintas-provider (MovieBox) untuk judul HDPlay4u.
  /// Kegagalan apa pun mengembalikan list kosong agar pemutaran tidak terhenti.
  Future<List<SubtitleTrack>> _getCrossProviderSubtitlesForHdPlay4u(
    String subjectId, {
    String? title,
    int? releaseYear,
    int? season,
    int? episode,
  }) async {
    var effectiveTitle = title?.trim();
    var effectiveYear = releaseYear;
    if (effectiveTitle == null || effectiveTitle.isEmpty) {
      final detailsRaw = await _readCache('details', 'hdplay4u|$subjectId|');
      if (detailsRaw != null) {
        final cachedDetails = _decodeObject(detailsRaw, titleDetailsFromJson);
        if (cachedDetails != null) {
          effectiveTitle = cachedDetails.title.title.trim();
          effectiveYear ??= cachedDetails.title.releaseYear;
        }
      }
    }
    if (effectiveTitle == null || effectiveTitle.isEmpty) {
      return const [];
    }

    final se = season ?? 0;
    final ep = episode ?? 0;
    final cacheKey = 'hdplay4u_mb_sub|$subjectId|s${se}e$ep';
    final cachedRaw = await _readCache('captions', cacheKey);
    if (cachedRaw != null) {
      final cached = _decodeList(cachedRaw, subtitleFromJson);
      if (cached != null) return sortSubtitlesPreferIndonesian(cached);
    }

    try {
      final cleanQuery = cleanMovieboxTitle(effectiveTitle);
      if (cleanQuery.isEmpty) return const [];
      final candidates = await _movieBox
          .search(cleanQuery)
          .timeout(providerTimeout);
      final target = Title(
        provider: 'hdplay4u',
        subjectId: subjectId,
        mediaType: se > 0 ? MediaType.series : MediaType.movie,
        title: effectiveTitle,
        releaseYear: effectiveYear,
      );
      final match = _findMatchingTitle(target, candidates);
      if (match == null) return const [];

      final releases = await _movieBox
          .streams(match.subjectId, season: se, episode: ep)
          .timeout(providerTimeout);
      String? rid;
      for (final rel in releases) {
        if (rel.resourceId != null && rel.resourceId!.isNotEmpty) {
          rid = rel.resourceId;
          break;
        }
      }
      if (rid == null) return const [];

      final tracks = await _movieBox
          .subtitles(match.subjectId, rid, season: se, episode: ep)
          .timeout(providerTimeout);
      final sorted = sortSubtitlesPreferIndonesian(tracks);
      await _writeCache(
        'captions',
        cacheKey,
        jsonEncode(sorted.map(subtitleToJson).toList()),
        const Duration(hours: 24),
      );
      return sorted;
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<bool> hasOnlineSubtitleSearch() async =>
      await _subSource?.hasApiKey() ?? false;

  @override
  Future<List<SubtitleTrack>> searchOnlineSubtitles({
    required String query,
    String language = 'indonesian',
    int? releaseYear,
    int? season,
    int? episode,
  }) async {
    final subSource = _subSource;
    if (subSource == null || query.trim().isEmpty) return const [];
    try {
      return await subSource
          .searchSubtitles(
            title: query.trim(),
            releaseYear: releaseYear,
            season: season,
            episode: episode,
            language: language,
            maxResults: 25,
          )
          .timeout(providerTimeout);
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<SubtitleTrack> prepareSubtitle(
    SubtitleTrack track, {
    int? season,
    int? episode,
  }) async {
    final subSource = _subSource;
    if (subSource != null && track.url.startsWith('subsource://')) {
      try {
        return await subSource
            .downloadSubtitle(track, season: season, episode: episode)
            .timeout(providerTimeout);
      } catch (_) {
        return track;
      }
    }
    return track;
  }

  @override
  Future<PlaybackSource> resolvePlaybackSource(
    Release release, {
    ReleaseQuality? quality,
    SubtitleTrack? subtitle,
  }) async {
    final wanted = quality ?? release.quality;
    final title = _titleFromRelease(release);
    // Subtitle SubSource tidak diunduh sinkron di sini supaya video mulai
    // diputar secepat mungkin; PlaybackService._openSource menanganinya
    // secara asinkron tepat setelah stream dibuka.
    final resolvedSubtitle = subtitle;
    if (release.provider == 'pusatfilm21') {
      final pusatFilm = _pusatFilm;
      if (pusatFilm == null) {
        throw ProviderException.notFound('pusatfilm21');
      }
      PusatFilmResolved resolved;
      try {
        resolved = await pusatFilm
            .resolveRelease(release)
            .timeout(providerTimeout);
      } on ProviderException {
        rethrow;
      } catch (e) {
        throw ProviderException(
          providerKey: 'pusatfilm21',
          userMessage: 'Gagal memuat stream PusatFilm21 (Streamtape).',
          cause: e,
        );
      }
      return PlaybackSource(
        url: resolved.url,
        headers: resolved.headers,
        subtitles: resolvedSubtitle == null ? const [] : [resolvedSubtitle],
        selectedSubtitle: resolvedSubtitle,
        maxHeight: null,
        isDash: false,
        title: title,
        seasonNumber: release.seasonNumber,
        episodeNumber: release.episodeNumber,
      );
    }
    if (release.provider == 'samehadaku') {
      final samehadaku = _samehadaku;
      if (samehadaku == null) {
        throw ProviderException.notFound('samehadaku');
      }
      SamehadakuResolved resolved;
      try {
        resolved = await samehadaku
            .resolveRelease(release)
            .timeout(providerTimeout);
      } on ProviderException {
        rethrow;
      } catch (e) {
        throw ProviderException(
          providerKey: 'samehadaku',
          userMessage: 'Gagal memuat stream anime dari Samehadaku.',
          cause: e,
        );
      }
      return PlaybackSource(
        url: resolved.url,
        headers: resolved.headers,
        subtitles: resolvedSubtitle == null ? const [] : [resolvedSubtitle],
        selectedSubtitle: resolvedSubtitle,
        maxHeight: null,
        isDash: false,
        title: title,
        seasonNumber: release.seasonNumber,
        episodeNumber: release.episodeNumber,
      );
    }
    if (release.provider == 'hdplay4u') {
      HdPlay4uResolved resolved;
      try {
        resolved = await _hdPlay4u
            .resolveRelease(release)
            .timeout(providerTimeout);
      } on ProviderException {
        rethrow;
      } catch (e) {
        throw ProviderException(
          providerKey: 'hdplay4u',
          userMessage: 'Tidak ada mirror HDPlay4u yang bisa diputar.',
          cause: e,
        );
      }
      return PlaybackSource(
        url: resolved.url,
        headers: resolved.headers,
        subtitles: resolvedSubtitle == null ? const [] : [resolvedSubtitle],
        selectedSubtitle: resolvedSubtitle,
        // HDPlay4u satu master HLS adaptif: batasi trek awal mpv ke
        // kualitas rilis terpilih (default 720p), naik manual tetap bisa.
        maxHeight: maxHeightForQuality(wanted),
        isDash: false,
        title: title,
        seasonNumber: release.seasonNumber,
        episodeNumber: release.episodeNumber,
      );
    }

    // MovieBox: mirror pertama sudah URL final (manifest DASH / MP4).
    final mirror = release.mirrors.isEmpty
        ? null
        : release.mirrors.first;
    if (mirror == null || mirror.resolverUrl.isEmpty) {
      throw const ProviderException(
        providerKey: 'moviebox',
        userMessage: 'Rilis ini tidak punya mirror yang bisa diputar.',
      );
    }
    return PlaybackSource(
      url: mirror.resolverUrl,
      headers: mirror.headers,
      subtitles: resolvedSubtitle == null ? const [] : [resolvedSubtitle],
      selectedSubtitle: resolvedSubtitle,
      maxHeight: release.isDash ? maxHeightForQuality(wanted) : null,
      isDash: release.isDash,
      title: title,
      seasonNumber: release.seasonNumber,
      episodeNumber: release.episodeNumber,
    );
  }

  /// Judul minimal dari sebuah rilis (kontrak [CatalogService] tidak
  /// membawa subjectId di [Release], jadi judul dibangun dari nama file).
  Title _titleFromRelease(Release release) {
    return Title(
      provider: release.provider,
      subjectId: '',
      mediaType:
          release.seasonNumber != null || release.episodeNumber != null
          ? MediaType.series
          : MediaType.movie,
      title: cleanMovieboxTitle(release.filename),
    );
  }

  // -- persistensi best-effort ---------------------------------------------

  Future<int?> _titleRowId(String provider, String subjectId) async {
    try {
      final row =
          await (_db.select(_db.titles)..where(
                (t) =>
                    t.provider.equals(provider) &
                    t.subjectId.equals(subjectId),
              ))
              .getSingleOrNull();
      return row?.id;
    } catch (_) {
      return null;
    }
  }

  Future<void> _persistTitles(List<Title> titles) async {
    if (titles.isEmpty) return;
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      await _db.batch((b) {
        for (final title in titles) {
          final companion = TitlesCompanion.insert(
            provider: title.provider,
            subjectId: title.subjectId,
            mediaType: title.mediaType.dbValue,
            title: title.title,
            originalTitle: Value(title.originalTitle),
            releaseYear: Value(title.releaseYear),
            overview: Value(title.overview),
            posterUrl: Value(title.posterUrl),
            backdropUrl: Value(title.backdropUrl),
            imdbRating: Value(title.imdbRating),
            durationSeconds: Value(title.durationSeconds),
            seasonCount: Value(title.seasonCount),
            genres: Value(
              title.genres.isEmpty ? null : jsonEncode(title.genres),
            ),
            tmdbId: Value(title.tmdbId),
            fetchedAt: now,
            createdAt: now,
            updatedAt: now,
          );
          b.insert(
            _db.titles,
            companion,
            onConflict: DoUpdate(
              (_) => TitlesCompanion(
                mediaType: Value(title.mediaType.dbValue),
                title: Value(title.title),
                originalTitle: Value(title.originalTitle),
                releaseYear: Value(title.releaseYear),
                overview: Value(title.overview),
                posterUrl: Value(title.posterUrl),
                backdropUrl: Value(title.backdropUrl),
                imdbRating: Value(title.imdbRating),
                durationSeconds: Value(title.durationSeconds),
                seasonCount: Value(title.seasonCount),
                genres: Value(
                  title.genres.isEmpty ? null : jsonEncode(title.genres),
                ),
                tmdbId: Value(title.tmdbId),
                fetchedAt: Value(now),
                updatedAt: Value(now),
              ),
              target: [_db.titles.provider, _db.titles.subjectId],
            ),
          );
        }
      });
    } catch (_) {
      // Best-effort: abaikan kegagalan tulis.
    }
  }

  Future<void> _persistDetails(TitleDetails details) async {
    try {
      await _persistTitles([details.title]);
      final titleId = await _titleRowId(
        details.title.provider,
        details.title.subjectId,
      );
      if (titleId == null) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      await _db.transaction(() async {
        await (_db.delete(
          _db.seasons,
        )..where((t) => t.titleId.equals(titleId))).go();
        await (_db.delete(
          _db.audioTracks,
        )..where((t) => t.titleId.equals(titleId))).go();

        final episodeInserts = <EpisodesCompanion>[];
        for (final season in details.seasons) {
          final seasonId = await _db
              .into(_db.seasons)
              .insert(
                SeasonsCompanion.insert(
                  titleId: titleId,
                  number: season.number,
                  name: Value(season.name),
                  episodeCount: Value(season.episodes.length),
                  createdAt: now,
                  updatedAt: now,
                ),
              );
          for (final episode in season.episodes) {
            episodeInserts.add(
              EpisodesCompanion.insert(
                seasonId: seasonId,
                titleId: titleId,
                number: episode.number,
                title: Value(episode.title),
                overview: Value(episode.overview),
                durationSeconds: Value(episode.durationSeconds),
                stillUrl: Value(episode.stillUrl),
                airDate: Value(episode.airDate),
                createdAt: now,
                updatedAt: now,
              ),
            );
          }
        }
        final audioInserts = [
          for (final track in details.audioTracks)
            AudioTracksCompanion.insert(
              titleId: titleId,
              subjectId: track.subjectId,
              language: track.language,
              label: track.label,
              isDefault: Value(track.isDefault),
              createdAt: now,
              updatedAt: now,
            ),
        ];
        if (episodeInserts.isNotEmpty || audioInserts.isNotEmpty) {
          await _db.batch((b) {
            if (episodeInserts.isNotEmpty) {
              b.insertAll(_db.episodes, episodeInserts);
            }
            if (audioInserts.isNotEmpty) {
              b.insertAll(_db.audioTracks, audioInserts);
            }
          });
        }
      });
    } catch (_) {
      // Best-effort.
    }
  }

  Future<void> _persistReleases(
    String provider,
    String subjectId,
    List<Release> releases,
  ) async {
    if (releases.isEmpty) return;
    try {
      final titleId = await _titleRowId(provider, subjectId);
      if (titleId == null) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      await _db.transaction(() async {
        for (final release in releases) {
          try {
            final releaseId = await _db
                .into(_db.releases)
                .insertOnConflictUpdate(
                  ReleasesCompanion.insert(
                    titleId: titleId,
                    provider: provider,
                    filename: release.filename,
                    quality: Value(release.quality.dbValue),
                    codec: Value(release.codec),
                    sizeBytes: Value(release.sizeBytes),
                    isDash: Value(release.isDash),
                    seasonNumber: Value(release.seasonNumber),
                    episodeNumber: Value(release.episodeNumber),
                    resourceId: Value(release.resourceId),
                    fetchedAt: now,
                    expiresAt: Value(release.expiresAt),
                    createdAt: now,
                    updatedAt: now,
                  ),
                );
            await (_db.delete(
              _db.mirrors,
            )..where((t) => t.releaseId.equals(releaseId))).go();
            if (release.mirrors.isNotEmpty) {
              await _db.batch((b) {
                b.insertAll(_db.mirrors, [
                  for (var i = 0; i < release.mirrors.length; i++)
                    MirrorsCompanion.insert(
                      releaseId: releaseId,
                      label: release.mirrors[i].label,
                      resolverUrl: release.mirrors[i].resolverUrl,
                      isDirect: Value(release.mirrors[i].isDirect),
                      headers: Value(
                        release.mirrors[i].headers.isEmpty
                            ? null
                            : jsonEncode(release.mirrors[i].headers),
                      ),
                      sortOrder: Value(i),
                      createdAt: now,
                      updatedAt: now,
                    ),
                ]);
              });
            }
          } catch (_) {
            // Satu rilis gagal disimpan — lanjut ke rilis berikutnya.
          }
        }
      });
    } catch (_) {
      // Best-effort.
    }
  }

  Future<void> _persistTmdb(
    int tmdbId,
    MediaType mediaType,
    Map<String, dynamic> rawJson,
  ) async {
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final genres = rawJson['genres'];
      await _db
          .into(_db.tmdbMetadata)
          .insertOnConflictUpdate(
            TmdbMetadataCompanion.insert(
              tmdbId: tmdbId,
              mediaType: mediaType.dbValue,
              title:
                  (rawJson['title'] as String?) ??
                  (rawJson['name'] as String?) ??
                  '',
              originalTitle: Value(
                (rawJson['original_title'] as String?) ??
                    (rawJson['original_name'] as String?),
              ),
              overview: Value(rawJson['overview'] as String?),
              posterPath: Value(rawJson['poster_path'] as String?),
              backdropPath: Value(rawJson['backdrop_path'] as String?),
              releaseDate: Value(
                (rawJson['release_date'] as String?) ??
                    (rawJson['first_air_date'] as String?),
              ),
              voteAverage: Value(
                (rawJson['vote_average'] as num?)?.toDouble(),
              ),
              genres: Value(
                genres is List ? jsonEncode(genres) : null,
              ),
              rawJson: Value(jsonEncode(rawJson)),
              fetchedAt: now,
              expiresAt: Value(
                now + const Duration(days: 30).inMilliseconds,
              ),
              createdAt: now,
              updatedAt: now,
            ),
          );
    } catch (_) {
      // Best-effort.
    }
  }
}

// ---------------------------------------------------------------------------
// Riverpod
// ---------------------------------------------------------------------------

/// Materi kunci HMAC-MD5 MovieBox dari variabel lingkungan
/// `MOVIEBOX_HMAC_KEY_HEX` (hex). Kosong bila tidak diatur — tanda tangan
/// tetap terformat tapi server akan menolaknya (lihat moviebox_signing).
List<int> _hmacKeyFromEnvironment() {
  // Urutan: env runtime dulu; kalau kosong, pakai nilai build-time
  // (--dart-define) yang tertanam di exe.
  final envHex = Platform.environment['MOVIEBOX_HMAC_KEY_HEX'];
  final hex = (envHex == null || envHex.isEmpty)
      ? const String.fromEnvironment('MOVIEBOX_HMAC_KEY_HEX')
      : envHex;
  if (hex.isEmpty) return const [];
  try {
    final cleaned = hex.replaceAll(RegExp(r'\s+'), '');
    if (cleaned.length.isOdd) return const [];
    return List<int>.generate(
      cleaned.length ~/ 2,
      (i) => int.parse(cleaned.substring(i * 2, i * 2 + 2), radix: 16),
    );
  } catch (_) {
    return const [];
  }
}

/// Provider layanan katalog nyata (MovieBox + HDPlay4u + TMDB).
///
/// Dipakai sebagai override `catalogServiceProvider` di `main.dart`
/// (langkah integrasi M0). Bukan default provider itu sendiri, supaya
/// tes tetap bisa memakai [FakeCatalogService] tanpa jaringan.
final realCatalogServiceProvider = Provider<RealCatalogService>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final cache = ref.watch(cacheRepositoryProvider);
  final settings = ref.watch(settingsRepositoryProvider);

  final movieBox = MovieBoxClient(
    dio: Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 3),
        receiveTimeout: const Duration(seconds: 12),
      ),
    ),
    hmacKey: _hmacKeyFromEnvironment(),
    loadSession: () async {
      final raw = await cache.get('moviebox_session', 'visitor');
      if (raw == null) return null;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return Map<String, dynamic>.from(decoded);
        }
      } catch (_) {
        return null;
      }
      return null;
    },
    saveSession: (json) async {
      await cache.put(
        'moviebox_session',
        'visitor',
        jsonEncode(json),
        ttl: const Duration(days: 30),
      );
    },
    clearSession: () async {
      await cache.purgeNamespace('moviebox_session');
    },
  );

  // Konfigurasi jarak jauh: alamat provider terkini dari repo GitHub,
  // supaya domain yang berganti tidak memaksa pengguna pasang ulang.
  // Urutan prioritas alamat: konfigurasi jarak jauh, lalu pengaturan
  // manual tersembunyi, lalu nilai bawaan aplikasi.
  final remoteConfig = RemoteConfigService(
    readSetting: settings.getString,
    writeSetting: settings.setString,
  );

  final hdPlay4u = HdPlay4uClient(
    configProvider: remoteConfig.load,
    dio: Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 20),
        headers: {'User-Agent': hdPlay4uBrowserUserAgent},
        maxRedirects: 5,
      ),
    ),
  );

  final pusatFilm = PusatFilmClient(
    dio: createPusatFilmDio(),
    baseUrlProvider: () async =>
        (await remoteConfig.load()).pusatFilmBaseUrl ??
        await settings.getString(pusatFilmBaseUrlSettingKey),
  );
  ref.onDispose(pusatFilm.close);

  final samehadaku = SamehadakuClient(
    dio: createPusatFilmDio(),
    baseUrlProvider: () async =>
        (await remoteConfig.load()).samehadakuBaseUrl ??
        await settings.getString(samehadakuBaseUrlSettingKey),
  );

  final tmdb = TmdbClient(
    apiKeyProvider: () => settings.getString('tmdb_api_key'),
  );

  final subSource = SubSourceClient(
    apiKeyProvider: () => settings.getString(subSourceApiKeySettingKey),
  );

  return RealCatalogService(
    movieBox: movieBox,
    hdPlay4u: hdPlay4u,
    pusatFilm: pusatFilm,
    samehadaku: samehadaku,
    tmdb: tmdb,
    subSource: subSource,
    cache: cache,
    db: db,
  );
});
