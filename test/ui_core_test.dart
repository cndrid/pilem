import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pilem/data/app_database.dart';
import 'package:pilem/data/fake_catalog_service.dart';
import 'package:pilem/data/repositories.dart';
import 'package:pilem/design/pilem_theme.dart';
import 'package:pilem/models/catalog.dart';
import 'package:pilem/screens/browse_screen.dart';
import 'package:pilem/screens/collection_screen.dart';
import 'package:pilem/screens/detail_screen.dart';
import 'package:pilem/screens/home_screen.dart';
import 'package:pilem/screens/search_screen.dart';
import 'package:pilem/services/provider_helpers.dart';
import 'package:sqlite3/open.dart';

Future<AppDatabase> _openTestDb() async {
  final db = AppDatabase.forTest(NativeDatabase.memory());
  await db.customSelect('SELECT 1').get();
  return db;
}

const _dune = Title(
  provider: 'moviebox',
  subjectId: 'mb-film-dune-2',
  mediaType: MediaType.movie,
  title: 'Dune: Part Two',
  releaseYear: 2024,
  overview:
      'Paul Atreides bersatu dengan kaum Fremen dan memulai perjalanan '
      'balas dendam terhadap para konspirator yang menghancurkan keluarganya.',
  posterUrl: 'https://picsum.photos/seed/pilem-dune2/400/600',
  imdbRating: 8.5,
  durationSeconds: 10020,
  genres: ['Fiksi Ilmiah', 'Petualangan', 'Drama'],
  qualityBadges: ['HDR', 'ATMOS', 'HEVC'],
);

void main() {
  if (Platform.isLinux) {
    open.overrideFor(OperatingSystem.linux, () {
      try {
        return DynamicLibrary.open('libsqlite3.so.0');
      } on ArgumentError {
        return DynamicLibrary.open('libsqlite3.so');
      }
    });
  }

  late AppDatabase db;

  setUp(() async {
    db = await _openTestDb();
  });

  tearDown(() async {
    await db.close();
  });

  Widget pumpWithDb(Widget child) {
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        catalogServiceProvider.overrideWithValue(FakeCatalogService()),
      ],
      child: MaterialApp(theme: pilemTheme, home: Scaffold(body: child)),
    );
  }

  Future<void> seedHomeData() async {
    // Riwayat lanjut-menonton (progres 1800/10020 < 90%, >= 30 dtk).
    await WatchHistoryRepository(db).upsertProgress(
      provider: 'moviebox',
      subjectId: 'mb-film-dune-2',
      title: 'Dune: Part Two',
      coverUrl: _dune.posterUrl,
      mediaType: MediaType.movie,
      releaseYear: 2024,
      progressSeconds: 1800,
      durationSeconds: 10020,
    );
    // Satu favorit.
    await FavoritesRepository(db).toggleFavorite(
      provider: 'moviebox',
      subjectId: 'mb-film-dune-2',
      title: 'Dune: Part Two',
      coverUrl: _dune.posterUrl,
      mediaType: MediaType.movie,
      releaseYear: 2024,
    );
  }

  group('HomeScreen (S01)', () {
    testWidgets('menampilkan Hero, kategori, Lanjut Nonton, Top 10 & tanpa label provider', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await seedHomeData();
      await tester.pumpWidget(
        pumpWithDb(
          HomeScreen(
            onOpenTitle: (_, _, {resumeSeason, resumeEpisode}) {},
            onOpenBrowse: (_) {},
            onCommand: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Bilah kategori cepat.
      for (final chip in ['Semua', 'Film', 'Serial', 'Anime', 'Film Indonesia']) {
        expect(find.text(chip), findsWidgets);
      }
      expect(find.text('Lanjut Nonton'), findsOneWidget);
      expect(find.text('Top 10 Hari Ini'), findsOneWidget);
      expect(find.text('Nonton Sesuai Suasana'), findsOneWidget);
      expect(find.text('Dune: Part Two'), findsWidgets);
      // Zero provider di permukaan: nama sumber tidak pernah tampil.
      expect(find.text('MovieBox'), findsNothing);
      expect(find.text('HDPlay4u'), findsNothing);
      expect(find.text('PusatFilm21'), findsNothing);
      expect(find.text('Samehadaku'), findsNothing);
    });

    testWidgets('deck kosong menyembunyikan Lanjut Nonton & tetap menampilkan kurasi', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        pumpWithDb(
          HomeScreen(
            onOpenTitle: (_, _, {resumeSeason, resumeEpisode}) {},
            onOpenBrowse: (_) {},
            onCommand: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Lanjut Nonton'), findsNothing);
      expect(find.text('Top 10 Hari Ini'), findsOneWidget);
      expect(find.text('Nonton Sesuai Suasana'), findsOneWidget);
    });

    testWidgets('tarik dari atas ke bawah memicu refreshBrowse', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      final spyCatalog = _RefreshSpyCatalogService();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            catalogServiceProvider.overrideWithValue(spyCatalog),
          ],
          child: MaterialApp(
            theme: pilemTheme,
            home: Scaffold(
              body: HomeScreen(
                onOpenTitle: (_, _, {resumeSeason, resumeEpisode}) {},
                onOpenBrowse: (_) {},
                onCommand: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(RefreshIndicator), findsOneWidget);
      expect(spyCatalog.refreshCalls, 0);

      await tester.fling(
        find.byType(SingleChildScrollView).first,
        const Offset(0, 320),
        900,
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(spyCatalog.refreshCalls, greaterThanOrEqualTo(1));
    });

    testWidgets('klik kartu Nonton Sesuai Suasana membuka pencarian mood', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      String? moodQuery;
      await tester.pumpWidget(
        pumpWithDb(
          HomeScreen(
            onOpenTitle: (_, _, {resumeSeason, resumeEpisode}) {},
            onOpenBrowse: (_) {},
            onSearchSubmitted: (q) => moodQuery = q,
            onCommand: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final target = find.text('Santai Malam Ini');
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pump();
      expect(moodQuery, 'Drama');
    });
  });

  group('SearchScreen (S02)', () {
    testWidgets('menampilkan hasil pencarian', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        pumpWithDb(
          SearchScreen(
            initialQuery: 'Dune',
            onOpenTitle: (_, _, {resumeSeason, resumeEpisode}) {},
            onCommand: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Dune: Part Two'), findsWidgets);
      expect(find.textContaining('judul ditemukan'), findsOneWidget);
    });

    testWidgets('state kosong: tidak ada hasil + aksi pemulihan', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        pumpWithDb(
          SearchScreen(
            initialQuery: 'zzzznothing',
            onOpenTitle: (_, _, {resumeSeason, resumeEpisode}) {},
            onCommand: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Belum ketemu untuk "zzzznothing"'),
        findsOneWidget,
      );
      expect(find.text('Reset pencarian'), findsOneWidget);
      expect(find.text('SARAN JUDUL MIRIP'), findsOneWidget);
    });

    testWidgets('klik kartu membuka detail', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      Title? opened;
      await tester.pumpWidget(
        pumpWithDb(
          SearchScreen(
            initialQuery: 'Dune',
            onOpenTitle: (title, _, {resumeSeason, resumeEpisode}) => opened = title,
            onCommand: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Dune: Part Two').first);
      await tester.pump();
      expect(opened?.subjectId, 'mb-film-dune-2');
    });
  });

  group('BrowseScreen (S03)', () {
    testWidgets('menampilkan preset + grid hasil', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        pumpWithDb(
          BrowseScreen(
            initialPreset: BrowsePreset.trending,
            onOpenTitle: (_, _, {resumeSeason, resumeEpisode}) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Sedang Tren'), findsWidgets);
      expect(find.text('Dune: Part Two'), findsOneWidget);
      expect(find.text('Interstellar'), findsOneWidget);
    });
  });

  group('DetailScreen (S04)', () {
    testWidgets('menampilkan info film, baris aksi, tab detail & tanpa nama provider', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        pumpWithDb(
          DetailScreen(title: _dune, onPlay: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Dune: Part Two'), findsWidgets);
      expect(find.textContaining('2024'), findsWidgets);
      expect(find.text('★ 8.5'), findsWidgets);
      expect(find.text('Putar Film'), findsOneWidget);
      expect(find.text('Watchlist'), findsOneWidget);
      expect(find.text('Unduh'), findsOneWidget);
      expect(find.text('Bagikan'), findsOneWidget);
      expect(find.text('Trailer'), findsOneWidget);
      expect(find.text('Detail & Info'), findsOneWidget);
      expect(find.text('Mirip Ini'), findsOneWidget);
      expect(find.text('MovieBox'), findsNothing);
    });

    testWidgets('tab Mirip Ini menampilkan judul rekomendasi', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        pumpWithDb(
          DetailScreen(title: _dune, onPlay: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Mirip Ini'));
      await tester.pumpAndSettle();
      expect(find.text('Interstellar'), findsWidgets);
    });

    testWidgets('toggle Watchlist mengubah daftar favorit', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      final repo = FavoritesRepository(db);
      expect(await repo.isFavorite('moviebox', 'mb-film-dune-2'), isFalse);

      await tester.pumpWidget(
        pumpWithDb(
          DetailScreen(title: _dune, onPlay: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Watchlist'));
      await tester.pumpAndSettle();
      expect(await repo.isFavorite('moviebox', 'mb-film-dune-2'), isTrue);
      expect((await repo.listFavorites()).length, 1);

      await tester.tap(find.text('Watchlist'));
      await tester.pumpAndSettle();
      expect(await repo.isFavorite('moviebox', 'mb-film-dune-2'), isFalse);
      expect(await repo.listFavorites(), isEmpty);
    });

    testWidgets('serial menampilkan tab Episode dengan daftar episode', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      const breakingBad = Title(
        provider: 'moviebox',
        subjectId: 'mb-series-breaking-bad',
        mediaType: MediaType.series,
        title: 'Breaking Bad',
        releaseYear: 2008,
        posterUrl: 'https://picsum.photos/seed/pilem-breakingbad/400/600',
        imdbRating: 9.5,
        durationSeconds: 2940,
        seasonCount: 2,
      );
      await tester.pumpWidget(
        pumpWithDb(
          DetailScreen(title: breakingBad, onPlay: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Breaking Bad'), findsWidgets);
      expect(find.text('Episode'), findsOneWidget);
      expect(find.textContaining('Episode 1'), findsWidgets);
      expect(find.textContaining('Episode 2'), findsWidgets);
    });

    testWidgets('Putar instan: MovieBox default ke 480p dan HDPlay4u otomatis muat subtitle Indo', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final customCatalog = _TestCustomCatalogService();
      PlaybackSource? playedSource;
      const mbTitle = Title(
        provider: 'moviebox',
        subjectId: 'mb-indo-1',
        mediaType: MediaType.movie,
        title: 'Agak Laen',
        releaseYear: 2024,
        country: 'Indonesia',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            catalogServiceProvider.overrideWithValue(customCatalog),
          ],
          child: MaterialApp(
            theme: pilemTheme,
            home: Scaffold(
              body: DetailScreen(
                title: mbTitle,
                onPlay: (src) => playedSource = src,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Ketuk Putar Film langsung memutar 480p (Full Non-VIP) tanpa dialog.
      await tester.tap(find.text('Putar Film'));
      await tester.pumpAndSettle();
      expect(playedSource, isNotNull);
      expect(playedSource!.url, 'https://cdn.local/480.mp4');
      expect(playedSource!.selectedSubtitle?.language, 'id');

      // Uji HDPlay4u: walau resourceId null, tetap otomatis muat subtitle Indo.
      playedSource = null;
      const khTitle = Title(
        provider: 'hdplay4u',
        subjectId: '/movie/inception-2010',
        mediaType: MediaType.movie,
        title: 'Inception',
        releaseYear: 2010,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            catalogServiceProvider.overrideWithValue(customCatalog),
          ],
          child: MaterialApp(
            theme: pilemTheme,
            home: Scaffold(
              body: DetailScreen(
                key: const ValueKey('kh'),
                title: khTitle,
                onPlay: (src) => playedSource = src,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Putar Film'));
      await tester.pumpAndSettle();
      expect(playedSource, isNotNull);
      expect(playedSource!.url, 'https://cdn.local/inception.mkv');
      expect(playedSource!.selectedSubtitle?.name, 'Indonesia — SRT');
    });

    testWidgets('Detail & Info meratakan kolom nilai pada satu garis vertikal rapi', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        pumpWithDb(
          DetailScreen(title: _dune, onPlay: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      final infoCard = find.byKey(const ValueKey('detail-info-card'));
      expect(infoCard, findsOneWidget);

      final jenisValX = tester
          .getTopLeft(find.descendant(of: infoCard, matching: find.text('Film')))
          .dx;
      final genreValX = tester
          .getTopLeft(
            find.descendant(
              of: infoCard,
              matching: find.text('Fiksi Ilmiah, Petualangan, Drama'),
            ),
          )
          .dx;
      final yearValX = tester
          .getTopLeft(find.descendant(of: infoCard, matching: find.text('2024')))
          .dx;
      final qualityValX = tester
          .getTopLeft(
            find.descendant(of: infoCard, matching: find.text('1080p')),
          )
          .dx;
      final sourceValX = tester
          .getTopLeft(
            find.descendant(
              of: infoCard,
              matching: find.text('Dipilih otomatis oleh Pilem'),
            ),
          )
          .dx;

      expect(genreValX, jenisValX);
      expect(yearValX, jenisValX);
      expect(qualityValX, jenisValX);
      expect(sourceValX, jenisValX);
    });
  });

  group('Rekomendasi Mirip Ini (rankSimilarTitles)', () {
    test('film anime fantasi Jepang hanya menyarankan judul serupa & waralaba, bukan live-action acak', () {
      const target = Title(
        provider: 'hdplay4u',
        subjectId: 'tt-naruto-bonds',
        mediaType: MediaType.movie,
        title: 'Naruto Shippuden: Bonds',
        releaseYear: 2008,
        country: 'Japan',
        genres: ['Action', 'Fantasy', 'Animation'],
      );
      const candidates = [
        // Live-action komedi AS tanpa kesamaan genre/negara/domain
        Title(
          provider: 'hdplay4u',
          subjectId: 'tt-me-time',
          mediaType: MediaType.movie,
          title: 'Me Time',
          releaseYear: 2022,
          country: 'USA',
          genres: ['Comedy'],
        ),
        // Waralaba & genre sama persis -> wajib #1
        Title(
          provider: 'hdplay4u',
          subjectId: 'tt-naruto-last',
          mediaType: MediaType.movie,
          title: 'The Last: Naruto the Movie',
          releaseYear: 2014,
          country: 'Japan',
          genres: ['Action', 'Fantasy', 'Animation'],
        ),
        // Anime fantasi Jepang lain -> wajib #2
        Title(
          provider: 'hdplay4u',
          subjectId: 'tt-bleach-2008',
          mediaType: MediaType.movie,
          title: 'Bleach: Fade to Black',
          releaseYear: 2008,
          country: 'Japan',
          genres: ['Action', 'Fantasy', 'Animation'],
        ),
        // Live-action Action AS (penalti domain non-anime -> harus di bawah anime)
        Title(
          provider: 'hdplay4u',
          subjectId: 'tt-action-us',
          mediaType: MediaType.movie,
          title: 'Fast & Furious',
          releaseYear: 2009,
          country: 'USA',
          genres: ['Action'],
        ),
      ];

      final ranked = rankSimilarTitles(target, candidates);
      expect(ranked.map((t) => t.subjectId).toList(), [
        'tt-naruto-last',
        'tt-bleach-2008',
        'tt-action-us',
      ]);
      // Me Time (Komedi AS) tidak boleh masuk sama sekali.
      expect(ranked.any((t) => t.subjectId == 'tt-me-time'), isFalse);
    });

    test('extractFranchiseQuery & normalizeGenreKey lintas bahasa', () {
      expect(extractFranchiseQuery('Dune: Part Two'), 'Dune');
      expect(extractFranchiseQuery('Naruto Shippuden: Bonds'), 'Naruto Shippuden');
      expect(extractFranchiseQuery('John Wick 4'), 'John Wick');
      expect(extractFranchiseQuery('Interstellar'), isNull);
      expect(normalizeGenreKey('Fiksi Ilmiah'), 'sci-fi');
      expect(normalizeGenreKey('Aksi'), 'action');
      expect(normalizeGenreKey('Animasi'), 'animation');
    });
  });

  group('CollectionScreen (Lihat semua katalog penuh)', () {
    testWidgets('menampilkan grid penuh katalog, filter, paginasi Muat lebih banyak & kembali', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final pagedCatalog = _PagedCollectionCatalogService();
      var backCalled = false;
      Title? opened;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            catalogServiceProvider.overrideWithValue(pagedCatalog),
          ],
          child: MaterialApp(
            theme: pilemTheme,
            home: CollectionScreen(
              collection: const CatalogCollection(
                id: 'genre-comedy',
                title: 'Komedi',
                subtitle: 'Tontonan ringan bikin tertawa',
                genre: 'comedy',
              ),
              onOpenTitle: (t, _, {resumeSeason, resumeEpisode}) => opened = t,
              onBack: () => backCalled = true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Komedi'), findsOneWidget);
      expect(find.text('20 judul'), findsOneWidget);
      expect(find.text('Komedi 1'), findsOneWidget);

      // Klik salah satu poster membuka detail.
      await tester.tap(find.text('Komedi 1'));
      await tester.pump();
      expect(opened?.subjectId, 'c-1');

      // Filter Serial hanya menampilkan judul serial (4 item).
      await tester.tap(find.text('Serial'));
      await tester.pumpAndSettle();
      expect(find.text('4 judul'), findsOneWidget);

      // Kembali ke Semua lalu muat halaman 2.
      await tester.tap(find.text('Semua'));
      await tester.pumpAndSettle();
      expect(find.text('20 judul'), findsOneWidget);

      final verticalScrollable = find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      );
      await tester.drag(verticalScrollable, const Offset(0, -1200));
      await tester.pumpAndSettle();
      if (find.text('Muat lebih banyak').evaluate().isNotEmpty) {
        await tester.tap(find.text('Muat lebih banyak'));
        await tester.pumpAndSettle();
      }
      expect(find.text('30 judul'), findsOneWidget);
      expect(pagedCatalog.requestedPages, [1, 2]);

      await tester.tap(find.byTooltip('Kembali'));
      await tester.pump();
      expect(backCalled, isTrue);
    });
  });
}

class _PagedCollectionCatalogService extends FakeCatalogService {
  final List<int> requestedPages = [];

  @override
  Future<List<Title>> fetchCollection(
    CatalogCollection collection, {
    int page = 1,
  }) async {
    requestedPages.add(page);
    if (page == 1) {
      return List.generate(
        20,
        (i) => Title(
          provider: 'hdplay4u',
          subjectId: 'c-${i + 1}',
          mediaType: i % 5 == 0 ? MediaType.series : MediaType.movie,
          title: 'Komedi ${i + 1}',
          releaseYear: 2020 + (i % 6),
          imdbRating: 7.0 + (i % 3) * 0.5,
          genres: const ['Comedy'],
        ),
      );
    }
    if (page == 2) {
      return List.generate(
        10,
        (i) => Title(
          provider: 'hdplay4u',
          subjectId: 'c-${21 + i}',
          mediaType: MediaType.movie,
          title: 'Komedi ${21 + i}',
          releaseYear: 2024,
          genres: const ['Comedy'],
        ),
      );
    }
    return const [];
  }
}

class _RefreshSpyCatalogService extends FakeCatalogService {
  int refreshCalls = 0;

  @override
  Future<List<Title>> refreshBrowse(BrowsePreset preset) async {
    refreshCalls++;
    return super.refreshBrowse(preset);
  }
}

class _TestCustomCatalogService extends FakeCatalogService {
  @override
  Future<TitleDetails> getTitleDetails(
    String provider,
    String subjectId, {
    String? audioId,
  }) async {
    return TitleDetails(
      title: Title(
        provider: provider,
        subjectId: subjectId,
        mediaType: MediaType.movie,
        title: provider == 'moviebox' ? 'Agak Laen' : 'Inception',
        releaseYear: provider == 'moviebox' ? 2024 : 2010,
      ),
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
    if (provider == 'moviebox') {
      return const [
        Release(
          provider: 'moviebox',
          filename: 'Agak Laen 1080p',
          quality: ReleaseQuality.p1080,
          sizeBytes: 1500000000,
          resourceId: 'mb-res',
          mirrors: [
            Mirror(
              label: '1080p',
              resolverUrl: 'https://cdn.local/1080.mp4',
              isDirect: true,
            ),
          ],
        ),
        Release(
          provider: 'moviebox',
          filename: 'Agak Laen 480p',
          quality: ReleaseQuality.p480,
          sizeBytes: 500000000,
          resourceId: 'mb-res',
          mirrors: [
            Mirror(
              label: '480p',
              resolverUrl: 'https://cdn.local/480.mp4',
              isDirect: true,
            ),
          ],
        ),
      ];
    }
    return const [
      Release(
        provider: 'hdplay4u',
        filename: 'Inception.2010.1080p.mkv',
        quality: ReleaseQuality.p1080,
        sizeBytes: 2000000000,
        resourceId: null,
        mirrors: [
          Mirror(
            label: 'Direct',
            resolverUrl: 'https://cdn.local/inception.mkv',
            isDirect: true,
          ),
        ],
      ),
    ];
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
    return const [
      SubtitleTrack(
        name: 'Indonesia — SRT',
        url: 'https://sub.local/id.srt',
        language: 'id',
        format: SubtitleFormat.srt,
      ),
    ];
  }
}
