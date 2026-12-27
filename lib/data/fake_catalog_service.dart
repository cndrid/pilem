import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/catalog.dart';
import '../services/provider_helpers.dart';

/// Provider layanan katalog. Default ke [FakeCatalogService] (data seed
/// lokal, tanpa jaringan) supaya UI bisa dibangun dan diuji tanpa provider
/// nyata. Aplikasi produksi MENG-OVERRIDE provider ini dengan layanan
/// nyata (MovieBox + HDPlay4u) di `main.dart` lewat
/// `realCatalogServiceProvider`; tes meng-override dengan Fake ini.
final catalogServiceProvider = Provider<CatalogService>((ref) {
  return FakeCatalogService();
});

/// Implementasi [CatalogService] dengan data seed lokal.
///
/// Dipakai UI tanpa jaringan. JANGAN memanggil jaringan apa pun di sini:
/// semua URL stream/subtitle/poster adalah string palsu (domain
/// `.local`/picsum seed) dan tidak pernah di-fetch oleh service ini.
class FakeCatalogService implements CatalogService {
  FakeCatalogService();

  static const _poster = 'https://picsum.photos/seed/pilem-';

  static final List<Title> _titles = [
    const Title(
      provider: 'moviebox',
      subjectId: 'mb-film-dune-2',
      mediaType: MediaType.movie,
      title: 'Dune: Part Two',
      originalTitle: 'Dune: Part Two',
      releaseYear: 2024,
      overview:
          'Paul Atreides bersatu dengan kaum Fremen dan memulai perjalanan '
          'balas dendam terhadap para konspirator yang menghancurkan '
          'keluarganya.',
      posterUrl: '${_poster}dune2/400/600',
      backdropUrl: '${_poster}dune2-bg/1280/720',
      imdbRating: 8.5,
      durationSeconds: 10020,
      genres: ['Fiksi Ilmiah', 'Petualangan', 'Drama'],
      qualityBadges: ['HDR', 'ATMOS', 'HEVC'],
      seasonCount: null,
    ),
    const Title(
      provider: 'moviebox',
      subjectId: 'mb-film-interstellar',
      mediaType: MediaType.movie,
      title: 'Interstellar',
      originalTitle: 'Interstellar',
      releaseYear: 2014,
      overview:
          'Sekelompok penjelajah melakukan perjalanan melalui lubang cacing '
          'di luar angkasa demi menyelamatkan umat manusia.',
      posterUrl: '${_poster}interstellar/400/600',
      backdropUrl: '${_poster}interstellar-bg/1280/720',
      imdbRating: 8.7,
      durationSeconds: 10140,
      genres: ['Fiksi Ilmiah', 'Drama', 'Petualangan'],
      qualityBadges: ['HDR', 'WEB-DL'],
      seasonCount: null,
    ),
    const Title(
      provider: 'hdplay4u',
      subjectId: 'kh-film-parasite',
      mediaType: MediaType.movie,
      title: 'Parasite',
      originalTitle: 'Gisaengchung',
      releaseYear: 2019,
      overview:
          'Keluarga miskin menyusup ke kehidupan keluarga kaya dengan '
          'rencana yang perlahan lepas kendali.',
      posterUrl: '${_poster}parasite/400/600',
      backdropUrl: '${_poster}parasite-bg/1280/720',
      imdbRating: 8.5,
      durationSeconds: 7920,
      genres: ['Drama', 'Thriller', 'Komedi'],
      qualityBadges: ['HEVC', '5.1'],
      seasonCount: null,
    ),
    const Title(
      provider: 'moviebox',
      subjectId: 'mb-film-spirited',
      mediaType: MediaType.movie,
      title: 'Spirited Away',
      originalTitle: 'Sen to Chihiro no Kamikakushi',
      releaseYear: 2001,
      overview:
          'Chihiro tersesat di dunia roh dan harus bekerja di pemandian air '
          'panas untuk membebaskan orang tuanya.',
      posterUrl: '${_poster}spirited/400/600',
      backdropUrl: '${_poster}spirited-bg/1280/720',
      imdbRating: 8.6,
      durationSeconds: 7500,
      genres: ['Animasi', 'Fantasi', 'Keluarga'],
      qualityBadges: ['WEB-DL'],
      seasonCount: null,
    ),
    const Title(
      provider: 'hdplay4u',
      subjectId: 'kh-film-dark-knight',
      mediaType: MediaType.movie,
      title: 'The Dark Knight',
      originalTitle: 'The Dark Knight',
      releaseYear: 2008,
      overview:
          'Batman menghadapi Joker, penjahat yang menyebarkan kekacauan di '
          'Gotham demi membuktikan bahwa semua orang bisa jatuh.',
      posterUrl: '${_poster}darkknight/400/600',
      backdropUrl: '${_poster}darkknight-bg/1280/720',
      imdbRating: 9.0,
      durationSeconds: 9120,
      genres: ['Aksi', 'Kriminal', 'Drama'],
      qualityBadges: ['HDR', 'ATMOS', 'HEVC'],
      seasonCount: null,
    ),
    const Title(
      provider: 'moviebox',
      subjectId: 'mb-series-breaking-bad',
      mediaType: MediaType.series,
      title: 'Breaking Bad',
      originalTitle: 'Breaking Bad',
      releaseYear: 2008,
      overview:
          'Guru kimia yang didiagnosis kanker beralih memproduksi sabu '
          'demi masa depan keluarganya.',
      posterUrl: '${_poster}breakingbad/400/600',
      backdropUrl: '${_poster}breakingbad-bg/1280/720',
      imdbRating: 9.5,
      durationSeconds: 2940,
      genres: ['Drama', 'Kriminal', 'Thriller'],
      qualityBadges: ['HEVC', '5.1'],
      seasonCount: 2,
    ),
    const Title(
      provider: 'moviebox',
      subjectId: 'mb-series-aot',
      mediaType: MediaType.series,
      title: 'Attack on Titan',
      originalTitle: 'Shingeki no Kyojin',
      releaseYear: 2013,
      overview:
          'Eren Yeager bersumpah memusnahkan para Titan yang menghancurkan '
          'kota dan menelan ibunya.',
      posterUrl: '${_poster}aot/400/600',
      backdropUrl: '${_poster}aot-bg/1280/720',
      imdbRating: 9.1,
      durationSeconds: 1440,
      genres: ['Animasi', 'Aksi', 'Fantasi'],
      qualityBadges: ['HEVC', 'WEB-DL'],
      seasonCount: 2,
    ),
    const Title(
      provider: 'hdplay4u',
      subjectId: 'kh-series-squid-game',
      mediaType: MediaType.series,
      title: 'Squid Game',
      originalTitle: 'Ojing-eo Geim',
      releaseYear: 2021,
      overview:
          'Ratusan orang terlilit utang mempertaruhkan nyawa dalam '
          'permainan anak-anak demi hadiah miliaran won.',
      posterUrl: '${_poster}squidgame/400/600',
      backdropUrl: '${_poster}squidgame-bg/1280/720',
      imdbRating: 8.0,
      durationSeconds: 3300,
      genres: ['Drama', 'Thriller', 'Aksi'],
      qualityBadges: ['HDR', 'HEVC'],
      seasonCount: 2,
    ),
  ];

  /// Data seed (8 judul: 5 film + 3 serial). Hanya baca — untuk tes/UI.
  List<Title> get seedTitles => List.unmodifiable(_titles);

  Title? _find(String provider, String subjectId) {
    for (final title in _titles) {
      if (title.provider == provider && title.subjectId == subjectId) {
        return title;
      }
    }
    // Dub memakai subject_id lain: cocokkan awalan subject_id asal.
    for (final title in _titles) {
      if (subjectId.startsWith(title.subjectId)) return title;
    }
    return null;
  }

  List<Season> _seasonsFor(Title title) {
    if (title.mediaType != MediaType.series) return const [];
    final count = title.seasonCount ?? 1;
    return List.generate(count, (index) {
      final number = index + 1;
      return Season(
        number: number,
        name: 'Season $number',
        episodes: List.generate(3, (episodeIndex) {
          final episodeNumber = episodeIndex + 1;
          return Episode(
            number: episodeNumber,
            title: 'Episode $episodeNumber',
            overview:
                'Sinopsis palsu ${title.title} Season $number '
                'Episode $episodeNumber untuk pengujian UI.',
            durationSeconds: title.durationSeconds,
            airDate: '2024-0$number-1$episodeNumber',
          );
        }),
      );
    });
  }

  List<AudioTrack> _audioTracksFor(Title title) {
    return [
      AudioTrack(
        subjectId: title.subjectId,
        language: 'en',
        label: 'Original',
        isDefault: true,
      ),
      AudioTrack(
        subjectId: '${title.subjectId}-dub-id',
        language: 'id',
        label: 'Dub Indonesia',
      ),
    ];
  }

  List<Release> _releasesFor(Title title, {int? season, int? episode}) {
    final suffix = title.mediaType == MediaType.series
        ? '-s${season ?? 1}e${episode ?? 1}'
        : '';
    const headers = {'User-Agent': 'Pilem/0.1.0'};
    return [
      Release(
        provider: title.provider,
        filename: '${title.title} 1080p HEVC$suffix',
        quality: ReleaseQuality.p1080,
        seasonNumber: season,
        episodeNumber: episode,
        codec: 'HEVC',
        sizeBytes: 2400000000,
        resourceId: '${title.subjectId}$suffix-res-1080p',
        mirrors: [
          Mirror(
            label: 'Mirror 1',
            resolverUrl: 'https://stream.pilem.local/1080p$suffix',
            isDirect: true,
            headers: headers,
          ),
          Mirror(
            label: 'Mirror 2',
            resolverUrl: 'https://stream2.pilem.local/1080p$suffix',
            isDirect: false,
            headers: headers,
          ),
        ],
      ),
      Release(
        provider: title.provider,
        filename: '${title.title} 720p H.264$suffix',
        quality: ReleaseQuality.p720,
        seasonNumber: season,
        episodeNumber: episode,
        codec: 'H.264',
        sizeBytes: 1200000000,
        resourceId: '${title.subjectId}$suffix-res-720p',
        mirrors: [
          Mirror(
            label: 'Mirror 1',
            resolverUrl: 'https://stream.pilem.local/720p$suffix',
            isDirect: true,
            headers: headers,
          ),
        ],
      ),
      Release(
        provider: title.provider,
        filename: '${title.title} 4K HDR$suffix',
        quality: ReleaseQuality.fourK,
        seasonNumber: season,
        episodeNumber: episode,
        codec: 'HEVC',
        sizeBytes: 12000000000,
        isDash: true,
        resourceId: '${title.subjectId}$suffix-res-4k',
        mirrors: [
          Mirror(
            label: 'Mirror 1 (DASH)',
            resolverUrl: 'https://stream.pilem.local/4k$suffix/manifest.mpd',
            isDirect: true,
            headers: headers,
          ),
        ],
      ),
    ];
  }

  List<SubtitleTrack> _subtitlesFor(String resourceId) {
    return [
      SubtitleTrack(
        name: 'Indonesia — SRT',
        language: 'id',
        url: 'https://sub.pilem.local/$resourceId/id.srt',
        format: SubtitleFormat.srt,
      ),
      SubtitleTrack(
        name: 'Inggris — VTT',
        language: 'en',
        url: 'https://sub.pilem.local/$resourceId/en.vtt',
        format: SubtitleFormat.vtt,
      ),
    ];
  }

  @override
  Future<List<Title>> searchTitles(String query, {int page = 1}) async {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return const [];
    if (page > 1) return const [];
    return _titles
        .where((t) => t.title.toLowerCase().contains(needle))
        .toList();
  }

  @override
  Future<List<Title>> browse(BrowsePreset preset) async {
    final series = _titles
        .where((t) => t.mediaType == MediaType.series)
        .toList();
    final movies = _titles
        .where((t) => t.mediaType == MediaType.movie)
        .toList();
    switch (preset) {
      case BrowsePreset.trending:
        return List.of(_titles);
      case BrowsePreset.topRatedSeries:
        series.sort((a, b) => (b.imdbRating ?? 0).compareTo(a.imdbRating ?? 0));
        return series;
      case BrowsePreset.topRatedAllTime:
        final all = List.of(_titles)
          ..sort((a, b) => (b.imdbRating ?? 0).compareTo(a.imdbRating ?? 0));
        return all;
      case BrowsePreset.topRatedRecent:
        final recent = List.of(_titles)
          ..sort((a, b) => (b.releaseYear ?? 0).compareTo(a.releaseYear ?? 0));
        return recent;
      case BrowsePreset.latestReleases:
        final latest = List.of(_titles)
          ..sort((a, b) => (b.releaseYear ?? 0).compareTo(a.releaseYear ?? 0));
        return latest;
      case BrowsePreset.mostWatched:
        return [...series, ...movies];
    }
  }

  @override
  Future<TitleDetails> getTitleDetails(
    String provider,
    String subjectId, {
    String? audioId,
  }) async {
    final title = _find(provider, audioId ?? subjectId);
    if (title == null) {
      throw ProviderException.notFound(provider);
    }
    return TitleDetails(
      title: title,
      seasons: _seasonsFor(title),
      audioTracks: _audioTracksFor(title),
    );
  }

  @override
  Future<List<Release>> getStreams(
    String provider,
    String subjectId, {
    int? season,
    int? episode,
    String? audioId,
  }) async {
    final title = _find(provider, audioId ?? subjectId);
    if (title == null) {
      throw ProviderException.notFound(provider);
    }
    return _releasesFor(title, season: season, episode: episode);
  }

  @override
  Future<List<Release>> refreshStreams(
    String provider,
    String subjectId, {
    int? season,
    int? episode,
    String? audioId,
  }) {
    // Fake: tidak ada cache, jadi sama dengan getStreams.
    return getStreams(
      provider,
      subjectId,
      season: season,
      episode: episode,
      audioId: audioId,
    );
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
    final found = _find(provider, subjectId);
    if (found == null) {
      throw ProviderException.notFound(provider);
    }
    return _subtitlesFor(resourceId);
  }

  @override
  Future<SubtitleTrack> prepareSubtitle(
    SubtitleTrack track, {
    int? season,
    int? episode,
  }) async => track;

  @override
  Future<List<Title>> refreshBrowse(BrowsePreset preset) => browse(preset);

  @override
  Future<List<Title>> fetchCollection(
    CatalogCollection collection, {
    int page = 1,
  }) async {
    if (page > 1) return const [];
    final genre = collection.genre == null
        ? null
        : normalizeGenreKey(collection.genre!);
    final matched = _titles.where((t) {
      if (collection.mediaType != null && t.mediaType != collection.mediaType) {
        return false;
      }
      if (genre != null && genre.isNotEmpty) {
        return t.genres.any((g) => normalizeGenreKey(g) == genre);
      }
      if (collection.providerFilter == 'pusatfilm21') {
        return isIndonesianTitle(t);
      }
      if (collection.providerFilter == 'samehadaku') {
        return isAnimationOrAnimeTitle(t);
      }
      if (collection.curatedQueries.isNotEmpty) {
        final norm = normalizeMatchTitle(t.title);
        return collection.curatedQueries.any(
          (q) => norm.contains(normalizeMatchTitle(q)),
        );
      }
      return true;
    }).toList();
    if (matched.isNotEmpty) return matched;
    if (collection.preset != null) return browse(collection.preset!);
    return const [];
  }

  @override
  Future<List<Title>> getSimilarTitles(Title title, {int limit = 10}) async {
    final ranked = rankSimilarTitles(title, _titles, limit: limit);
    if (ranked.isNotEmpty) return ranked;
    return _titles
        .where(
          (t) =>
              !(t.provider == title.provider && t.subjectId == title.subjectId),
        )
        .take(limit)
        .toList();
  }

  @override
  Future<bool> hasOnlineSubtitleSearch() async => false;

  @override
  Future<List<SubtitleTrack>> searchOnlineSubtitles({
    required String query,
    String language = 'indonesian',
    int? releaseYear,
    int? season,
    int? episode,
  }) async => const [];

  @override
  Future<PlaybackSource> resolvePlaybackSource(
    Release release, {
    ReleaseQuality? quality,
    SubtitleTrack? subtitle,
  }) async {
    final wanted = quality ?? release.quality;
    final mirror = release.mirrors.isNotEmpty
        ? release.mirrors.first
        : const Mirror(label: 'Langsung', resolverUrl: '', isDirect: true);
    final title = _titles.firstWhere(
      (t) => t.provider == release.provider,
      orElse: () => _titles.first,
    );
    final subtitles = release.resourceId == null
        ? const <SubtitleTrack>[]
        : _subtitlesFor(release.resourceId!);
    return PlaybackSource(
      url: mirror.resolverUrl,
      headers: mirror.headers,
      subtitles: subtitles,
      selectedSubtitle: subtitle,
      maxHeight: release.isDash
          ? switch (wanted) {
              ReleaseQuality.fourK => 2160,
              ReleaseQuality.p1080 => 1080,
              ReleaseQuality.p720 => 720,
              ReleaseQuality.p480 => 480,
              _ => null,
            }
          : null,
      isDash: release.isDash,
      title: title,
      seasonNumber: release.seasonNumber,
      episodeNumber: release.episodeNumber,
    );
  }
}
