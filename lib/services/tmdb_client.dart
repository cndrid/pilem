/// Client TMDB — enrichment metadata SETELAH detail provider.
///
/// Memakai endpoint PUBLIK TMDB (`/3/search/movie`, `/3/search/tv`,
/// `/3/movie/{id}`, `/3/tv/{id}`) dengan kunci API milik Pak sendiri.
/// Kunci dibaca dari [SettingsRepository] key `tmdb_api_key` lewat
/// [apiKeyProvider] — BILA kunci kosong, enrichment dilewati diam-diam
/// (detail dikembalikan apa adanya, TANPA error, TANPA meminta kunci).
/// JANGAN pernah hardcode kunci apa pun di sini.
library;

// ignore_for_file: prefer_initializing_formals

import 'package:dio/dio.dart';

import '../models/catalog.dart';
import 'provider_helpers.dart';

/// Hasil enrichment TMDB: detail yang diperkaya + data mentah untuk
/// disimpan ke tabel `tmdb_metadata` (cache 30 hari poster).
class TmdbEnrichment {
  const TmdbEnrichment({
    required this.details,
    this.tmdbId,
    this.mediaType,
    this.rawJson,
  });

  final TitleDetails details;
  final int? tmdbId;
  final MediaType? mediaType;

  /// JSON mentah detail TMDB (untuk kolom `raw_json`).
  final Map<String, dynamic>? rawJson;
}

class TmdbClient {
  TmdbClient({Dio? dio, Future<String?> Function()? apiKeyProvider})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              baseUrl: 'https://api.themoviedb.org/3',
              connectTimeout: const Duration(seconds: 3),
              receiveTimeout: const Duration(seconds: 12),
            ),
          ),
      _apiKeyProvider = apiKeyProvider;

  final Dio _dio;
  final Future<String?> Function()? _apiKeyProvider;

  /// Kunci API (null/kosong bila belum diatur).
  Future<String?> get _apiKey async {
    try {
      final key = await _apiKeyProvider?.call();
      if (key == null || key.trim().isEmpty) return null;
      return key.trim();
    } catch (_) {
      return null;
    }
  }

  /// Cari kandidat TMDB terbaik untuk judul bersih + tahun.
  /// Mengembalikan map hasil pencarian pertama yang cocok tahunnya
  /// (atau hasil pertama bila tidak ada yang cocok tahun).
  Future<Map<String, dynamic>?> _searchBest({
    required String title,
    required int? year,
    required bool isSeries,
  }) async {
    final key = await _apiKey;
    if (key == null) return null;
    final path = isSeries ? '/search/tv' : '/search/movie';
    final response = await _dio.get(
      path,
      queryParameters: {
        'api_key': key,
        'query': title,
        'language': 'id-ID',
        'page': 1,
        'include_adult': false,
      },
    );
    final data = response.data;
    if (data is! Map) return null;
    final results = data['results'];
    if (results is! List || results.isEmpty) return null;
    Map<String, dynamic>? first;
    for (final result in results) {
      if (result is! Map) continue;
      final map = Map<String, dynamic>.from(result);
      first ??= map;
      if (year != null) {
        final dateStr =
            map['release_date'] as String? ?? map['first_air_date'] as String?;
        final resultYear = dateStr == null
            ? null
            : int.tryParse(extractYear(dateStr));
        if (resultYear == year) return map;
      }
    }
    return first;
  }

  /// Detail TMDB (film/serial) + credits bila tersedia.
  Future<Map<String, dynamic>?> _getDetails({
    required int tmdbId,
    required bool isSeries,
  }) async {
    final key = await _apiKey;
    if (key == null) return null;
    final path = isSeries ? '/tv/$tmdbId' : '/movie/$tmdbId';
    final response = await _dio.get(
      path,
      queryParameters: {
        'api_key': key,
        'language': 'id-ID',
        'append_to_response': 'credits',
      },
    );
    final data = response.data;
    if (data is! Map) return null;
    return Map<String, dynamic>.from(data);
  }

  /// Perkaya [details] dengan metadata TMDB bila kuncinya ada dan ada
  /// kecocokan judul + tahun. Tanpa kunci → [details] apa adanya.
  /// Kegagalan jaringan/TMDB tidak pernah melempar — detail provider
  /// dipakai apa adanya.
  Future<TmdbEnrichment> enrich(TitleDetails details) async {
    try {
      final key = await _apiKey;
      if (key == null) {
        return TmdbEnrichment(details: details);
      }
      final title = details.title;
      final isSeries = title.mediaType == MediaType.series;
      final cleanTitle = subtitleSearchQuery(title.title);
      final best = await _searchBest(
        title: cleanTitle,
        year: title.releaseYear,
        isSeries: isSeries,
      );
      if (best == null) {
        return TmdbEnrichment(details: details);
      }
      final tmdbId = best['id'];
      if (tmdbId is! num) {
        return TmdbEnrichment(details: details);
      }
      final full = await _getDetails(
        tmdbId: tmdbId.toInt(),
        isSeries: isSeries,
      );
      if (full == null) {
        return TmdbEnrichment(details: details);
      }
      return TmdbEnrichment(
        details: _merge(details, full, isSeries),
        tmdbId: tmdbId.toInt(),
        mediaType: title.mediaType,
        rawJson: full,
      );
    } catch (_) {
      return TmdbEnrichment(details: details);
    }
  }

  final Map<String, Title> _imageCache = {};

  static bool _isTmdbImage(String? url) =>
      url != null && url.contains('image.tmdb.org');

  /// Ganti poster/backdrop judul dengan gambar TMDB (w500/w1280) bila
  /// cocok judul+tahun+tipe. Tanpa kunci TMDB / tanpa cocok / gagal
  /// jaringan: judul dikembalikan apa adanya. Hasil di-cache per sesi.
  Future<Title> enrichTitleImages(Title title) async {
    if (_isTmdbImage(title.posterUrl) && _isTmdbImage(title.backdropUrl)) {
      return title;
    }
    final cacheKey =
        '${title.mediaType.name}|${subtitleSearchQuery(title.title).toLowerCase()}|${title.releaseYear ?? ''}';
    final cached = _imageCache[cacheKey];
    if (cached != null) {
      return Title(
        provider: title.provider,
        subjectId: title.subjectId,
        mediaType: title.mediaType,
        title: title.title,
        originalTitle: title.originalTitle,
        releaseYear: title.releaseYear,
        overview: title.overview,
        posterUrl: cached.posterUrl ?? title.posterUrl,
        backdropUrl: cached.backdropUrl ?? title.backdropUrl,
        imdbRating: title.imdbRating,
        durationSeconds: title.durationSeconds,
        genres: title.genres,
        qualityBadges: title.qualityBadges,
        tmdbId: title.tmdbId ?? cached.tmdbId,
        seasonCount: title.seasonCount,
        country: title.country,
      );
    }
    try {
      final best = await _searchBest(
        title: subtitleSearchQuery(title.title),
        year: title.releaseYear,
        isSeries: title.mediaType == MediaType.series,
      );
      if (best == null) return title;
      final posterPath = best['poster_path'] as String?;
      final backdropPath = best['backdrop_path'] as String?;
      final enriched = Title(
        provider: title.provider,
        subjectId: title.subjectId,
        mediaType: title.mediaType,
        title: title.title,
        originalTitle: title.originalTitle,
        releaseYear: title.releaseYear,
        overview: title.overview,
        posterUrl: posterPath != null && posterPath.isNotEmpty
            ? 'https://image.tmdb.org/t/p/w500$posterPath'
            : title.posterUrl,
        backdropUrl: backdropPath != null && backdropPath.isNotEmpty
            ? 'https://image.tmdb.org/t/p/w1280$backdropPath'
            : title.backdropUrl,
        imdbRating: title.imdbRating,
        durationSeconds: title.durationSeconds,
        genres: title.genres,
        qualityBadges: title.qualityBadges,
        tmdbId: best['id'] is num ? (best['id'] as num).toInt() : title.tmdbId,
        seasonCount: title.seasonCount,
        country: title.country,
      );
      _imageCache[cacheKey] = enriched;
      return enriched;
    } catch (_) {
      return title;
    }
  }

  /// Enrich daftar judul (maks [limit] pertama) paralel dengan batas
  /// waktu keseluruhan; sisanya apa adanya agar paint pertama cepat.
  Future<List<Title>> enrichTitlesImages(
    List<Title> titles, {
    int limit = 24,
  }) async {
    if (titles.isEmpty) return titles;
    final head = titles.take(limit).toList();
    try {
      final enriched = await Future.wait(head.map(enrichTitleImages))
          .timeout(const Duration(seconds: 4));
      return [...enriched, ...titles.skip(limit)];
    } catch (_) {
      return titles;
    }
  }

  TitleDetails _merge(
    TitleDetails details,
    Map<String, dynamic> tmdb,
    bool isSeries,
  ) {
    final title = details.title;
    // Poster/backdrop TMDB diprioritaskan: poster provider sering error.
    final posterPath = tmdb['poster_path'] as String?;
    String? posterUrl = posterPath != null && posterPath.isNotEmpty
        ? 'https://image.tmdb.org/t/p/w500$posterPath'
        : title.posterUrl;
    final backdropPath = tmdb['backdrop_path'] as String?;
    String? backdropUrl = backdropPath != null && backdropPath.isNotEmpty
        ? 'https://image.tmdb.org/t/p/w1280$backdropPath'
        : title.backdropUrl;
    final overview = title.overview?.isNotEmpty == true
        ? title.overview
        : (tmdb['overview'] as String?);
    double? rating = title.imdbRating;
    final vote = tmdb['vote_average'];
    if (rating == null && vote is num) {
      rating = vote.toDouble();
    }
    var genres = title.genres;
    if (genres.isEmpty) {
      final tmdbGenres = tmdb['genres'];
      if (tmdbGenres is List) {
        genres = tmdbGenres
            .whereType<Map>()
            .map((g) => g['name'] as String?)
            .whereType<String>()
            .toList();
      }
    }
    int? durationSeconds = title.durationSeconds;
    if (durationSeconds == null) {
      final runtime = tmdb['runtime'];
      if (runtime is num) {
        durationSeconds = runtime.toInt() * 60;
      } else {
        final episodeRunTime = tmdb['episode_run_time'];
        if (episodeRunTime is List && episodeRunTime.isNotEmpty) {
          final first = episodeRunTime.first;
          if (first is num) durationSeconds = first.toInt() * 60;
        }
      }
    }
    int? seasonCount = title.seasonCount;
    if (isSeries && seasonCount == null) {
      final numberOfSeasons = tmdb['number_of_seasons'];
      if (numberOfSeasons is num) {
        seasonCount = numberOfSeasons.toInt();
      }
    }
    return TitleDetails(
      title: Title(
        provider: title.provider,
        subjectId: title.subjectId,
        mediaType: title.mediaType,
        title: title.title,
        originalTitle:
            title.originalTitle ??
            (tmdb['original_title'] as String?) ??
            (tmdb['original_name'] as String?),
        releaseYear: title.releaseYear,
        overview: overview,
        posterUrl: posterUrl,
        backdropUrl: backdropUrl,
        imdbRating: rating,
        durationSeconds: durationSeconds,
        genres: genres,
        qualityBadges: title.qualityBadges,
        tmdbId: tmdb['id'] is num ? (tmdb['id'] as num).toInt() : title.tmdbId,
        seasonCount: seasonCount,
      ),
      seasons: details.seasons,
      audioTracks: details.audioTracks,
    );
  }
}
