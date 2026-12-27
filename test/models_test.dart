import 'package:flutter_test/flutter_test.dart';
import 'package:pilem/data/fake_catalog_service.dart';
import 'package:pilem/models/catalog.dart';

void main() {
  group('Aturan Lanjutkan Menonton (isContinueWatching)', () {
    test('progres >= 30 dtk dan < 90% durasi = sedang ditonton', () {
      expect(
        isContinueWatching(
          completed: false,
          progressSeconds: 30,
          durationSeconds: 3600,
        ),
        isTrue,
      );
      expect(
        isContinueWatching(
          completed: false,
          progressSeconds: 1800,
          durationSeconds: 3600,
        ),
        isTrue,
      );
    });

    test('progres < 30 dtk bukan sedang ditonton', () {
      expect(
        isContinueWatching(
          completed: false,
          progressSeconds: 29,
          durationSeconds: 3600,
        ),
        isFalse,
      );
    });

    test('progres >= 90% durasi bukan sedang ditonton', () {
      expect(
        isContinueWatching(
          completed: false,
          progressSeconds: 3240,
          durationSeconds: 3600,
        ),
        isFalse,
      );
    });

    test('selesai bukan sedang ditonton', () {
      expect(
        isContinueWatching(
          completed: true,
          progressSeconds: 1800,
          durationSeconds: 3600,
        ),
        isFalse,
      );
    });

    test('durasi tidak diketahui / nol bukan sedang ditonton', () {
      expect(
        isContinueWatching(
          completed: false,
          progressSeconds: 1800,
          durationSeconds: null,
        ),
        isFalse,
      );
      expect(
        isContinueWatching(
          completed: false,
          progressSeconds: 1800,
          durationSeconds: 0,
        ),
        isFalse,
      );
    });
  });

  group('Aturan selesai (isWatchedCompleted)', () {
    test('tepat 90% durasi = selesai', () {
      expect(
        isWatchedCompleted(progressSeconds: 3240, durationSeconds: 3600),
        isTrue,
      );
    });

    test('di bawah 90% belum selesai', () {
      expect(
        isWatchedCompleted(progressSeconds: 3239, durationSeconds: 3600),
        isFalse,
      );
    });

    test('durasi tidak diketahui tidak pernah selesai', () {
      expect(
        isWatchedCompleted(progressSeconds: 9999, durationSeconds: null),
        isFalse,
      );
    });
  });

  group('Model katalog', () {
    test('Title sama bila (provider, subjectId) sama', () {
      const a = Title(
        provider: 'moviebox',
        subjectId: 'x1',
        mediaType: MediaType.movie,
        title: 'Judul A',
      );
      const b = Title(
        provider: 'moviebox',
        subjectId: 'x1',
        mediaType: MediaType.movie,
        title: 'Judul B',
      );
      const c = Title(
        provider: 'hdplay4u',
        subjectId: 'x1',
        mediaType: MediaType.movie,
        title: 'Judul A',
      );
      expect(a, equals(b));
      expect(a, isNot(equals(c)));
    });

    test('MediaType: nilai db + label Indonesia', () {
      expect(MediaType.movie.dbValue, 'movie');
      expect(MediaType.series.dbValue, 'series');
      expect(MediaType.movie.label, 'Film');
      expect(MediaType.series.label, 'Serial');
      expect(MediaType.fromDbValue('series'), MediaType.series);
    });

    test('ReleaseQuality: parse nilai db', () {
      expect(ReleaseQuality.fromDbValue('4K'), ReleaseQuality.fourK);
      expect(ReleaseQuality.fromDbValue('1080p'), ReleaseQuality.p1080);
      expect(ReleaseQuality.fromDbValue('720p'), ReleaseQuality.p720);
      expect(ReleaseQuality.fromDbValue('480p'), ReleaseQuality.p480);
      expect(ReleaseQuality.fromDbValue('multi'), ReleaseQuality.multi);
      expect(ReleaseQuality.fromDbValue('tidak-ada'), ReleaseQuality.unknown);
      expect(ReleaseQuality.fromDbValue(null), ReleaseQuality.unknown);
    });

    test('SubtitleFormat: parse dari nama file', () {
      expect(SubtitleFormat.fromFileName('sub.srt'), SubtitleFormat.srt);
      expect(SubtitleFormat.fromFileName('sub.VTT'), SubtitleFormat.vtt);
      expect(SubtitleFormat.fromFileName('sub.ass'), SubtitleFormat.ass);
      expect(SubtitleFormat.fromFileName('sub.xyz'), SubtitleFormat.unknown);
    });

    test('Season 0 berlabel Specials', () {
      const specials = Season(number: 0);
      const first = Season(number: 1);
      expect(specials.label, 'Specials');
      expect(first.label, 'Season 1');
    });

    test('BrowsePreset punya label Indonesia', () {
      for (final preset in BrowsePreset.values) {
        expect(preset.label, isNotEmpty);
      }
      expect(BrowsePreset.trending.label, 'Sedang Tren');
      expect(BrowsePreset.mostWatched.label, 'Paling Banyak Ditonton');
    });

    test('ProviderException: pesan ramah Bahasa Indonesia', () {
      final busy = ProviderException.busy('moviebox');
      expect(busy.providerKey, 'moviebox');
      expect(busy.userMessage, contains('sibuk'));
      expect(
        ProviderException.expiredToken('hdplay4u').userMessage,
        contains('kedaluwarsa'),
      );
      expect(
        ProviderException.notFound('moviebox').userMessage,
        contains('tidak tersedia'),
      );
      expect(
        ProviderException.noConnection('moviebox').userMessage,
        contains('koneksi'),
      );
      // Pesan tidak boleh berisi dump teknis.
      expect(busy.userMessage, isNot(contains('403')));
      expect(busy.userMessage, isNot(contains('Exception')));
    });
  });

  group('FakeCatalogService (tanpa jaringan)', () {
    final service = FakeCatalogService();

    test('seed: 8 judul (5 film + 3 serial)', () {
      expect(service.seedTitles.length, 8);
      expect(
        service.seedTitles
            .where((t) => t.mediaType == MediaType.movie)
            .length,
        5,
      );
      expect(
        service.seedTitles
            .where((t) => t.mediaType == MediaType.series)
            .length,
        3,
      );
    });

    test('searchTitles: cocok sebagian, tanpa peka huruf besar', () async {
      final results = await service.searchTitles('dune');
      expect(results.length, 1);
      expect(results.first.title, 'Dune: Part Two');
      expect(await service.searchTitles('DUNE'), results);
      expect(await service.searchTitles('tidak-ada-judul-ini'), isEmpty);
      expect(await service.searchTitles(''), isEmpty);
      expect(await service.searchTitles('dune', page: 2), isEmpty);
    });

    test('browse: preset mengembalikan subset yang benar', () async {
      final series = await service.browse(BrowsePreset.topRatedSeries);
      expect(series, isNotEmpty);
      expect(
        series.every((t) => t.mediaType == MediaType.series),
        isTrue,
      );
      final trending = await service.browse(BrowsePreset.trending);
      expect(trending.length, 8);
      final topAll = await service.browse(BrowsePreset.topRatedAllTime);
      expect(topAll.first.imdbRating, 9.5); // Breaking Bad tertinggi.
    });

    test('getTitleDetails serial: season + episode + trek audio', () async {
      final details = await service.getTitleDetails(
        'moviebox',
        'mb-series-breaking-bad',
      );
      expect(details.title.title, 'Breaking Bad');
      expect(details.seasons.length, 2);
      expect(details.seasons.first.episodes.length, 3);
      expect(details.seasons.first.episodes.first.number, 1);
      expect(details.audioTracks.length, 2);
      expect(details.audioTracks.first.isDefault, isTrue);
    });

    test('getTitleDetails film: tanpa season', () async {
      final details = await service.getTitleDetails(
        'moviebox',
        'mb-film-dune-2',
      );
      expect(details.seasons, isEmpty);
      expect(details.title.mediaType, MediaType.movie);
    });

    test('getTitleDetails judul tak dikenal melempar ProviderException',
        () async {
      await expectLater(
        service.getTitleDetails('moviebox', 'tidak-ada'),
        throwsA(isA<ProviderException>()),
      );
    });

    test('getStreams: 3 rilis termasuk 4K DASH', () async {
      final streams = await service.getStreams(
        'moviebox',
        'mb-film-dune-2',
      );
      expect(streams.length, 3);
      expect(
        streams.any(
          (r) =>
              r.quality == ReleaseQuality.fourK && r.isDash == true,
        ),
        isTrue,
      );
      expect(streams.every((r) => r.mirrors.isNotEmpty), isTrue);
      expect(
        streams.every((r) => r.resourceId != null),
        isTrue,
      );
    });

    test('getStreams serial per episode', () async {
      final streams = await service.getStreams(
        'moviebox',
        'mb-series-breaking-bad',
        season: 1,
        episode: 2,
      );
      expect(streams.length, 3);
      expect(streams.first.seasonNumber, 1);
      expect(streams.first.episodeNumber, 2);
    });

    test('refreshStreams sama dengan getStreams (fake tanpa cache)',
        () async {
      final a = await service.getStreams('moviebox', 'mb-film-dune-2');
      final b = await service.refreshStreams('moviebox', 'mb-film-dune-2');
      expect(
        b.map((r) => r.filename).toList(),
        a.map((r) => r.filename).toList(),
      );
    });

    test('getSubtitles: Indonesia + Inggris', () async {
      final subtitles = await service.getSubtitles(
        'moviebox',
        'mb-film-dune-2',
        'mb-film-dune-2-res-1080p',
      );
      expect(subtitles.length, 2);
      expect(subtitles.first.language, 'id');
      expect(subtitles.first.format, SubtitleFormat.srt);
    });

    test('resolvePlaybackSource DASH: maxHeight 2160 + header diteruskan',
        () async {
      final streams = await service.getStreams(
        'moviebox',
        'mb-film-dune-2',
      );
      final dash = streams.firstWhere((r) => r.isDash);
      final source = await service.resolvePlaybackSource(dash);
      expect(source.isDash, isTrue);
      expect(source.maxHeight, 2160);
      expect(source.url, isNotEmpty);
      expect(source.headers, isNotEmpty);
      expect(source.subtitles.length, 2);
      expect(source.resumePosition, Duration.zero);
    });

    test('resolvePlaybackSource 1080p: tanpa maxHeight', () async {
      final streams = await service.getStreams(
        'moviebox',
        'mb-film-dune-2',
      );
      final fullHd = streams.firstWhere(
        (r) => r.quality == ReleaseQuality.p1080,
      );
      final source = await service.resolvePlaybackSource(fullHd);
      expect(source.isDash, isFalse);
      expect(source.maxHeight, isNull);
    });
  });
}
