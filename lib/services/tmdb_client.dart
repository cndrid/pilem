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
  TmdbClient({
    Dio? dio,
    Future<String?> Function()? apiKeyProvider,
  }) : _dio =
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
            map['release_date'] as String? ??
            map['first_air_date'] as String?;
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
      final cleanTitle = cleanMovieboxTitle(title.title);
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

  TitleDetails _merge(
    TitleDetails details,
    Map<String, dynamic> tmdb,
    bool isSeries,
  ) {
    final title = details.title;
    String? posterUrl = title.posterUrl;
    final posterPath = tmdb['poster_path'] as String?;
    if ((posterUrl == null || posterUrl.isEmpty) && posterPath != null) {
      posterUrl = 'https://image.tmdb.org/t/p/w500$posterPath';
    }
    String? backdropUrl = title.backdropUrl;
    final backdropPath = tmdb['backdrop_path'] as String?;
    if ((backdropUrl == null || backdropUrl.isEmpty) &&
        backdropPath != null) {
      backdropUrl = 'https://image.tmdb.org/t/p/w1280$backdropPath';
    }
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
