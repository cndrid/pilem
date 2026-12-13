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
import 'package:pilem/screens/detail_screen.dart';
import 'package:pilem/screens/home_screen.dart';
import 'package:pilem/screens/search_screen.dart';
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
    testWidgets('menampilkan deck + Discover', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await seedHomeData();
      await tester.pumpWidget(
        pumpWithDb(
          HomeScreen(
            onOpenTitle: (_, _) {},
            onOpenBrowse: (_) {},
            onCommand: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Jelajahi'), findsOneWidget);
      expect(find.text('Trending Sekarang'), findsOneWidget);
      expect(find.text('Lanjutkan Menonton'), findsOneWidget);
      expect(find.text('Favorit'), findsOneWidget);
      expect(find.text('Dune: Part Two'), findsWidgets);
      expect(find.text('MovieBox'), findsWidgets);
      // Tombol filter Semua/Film/Serial di baris Beranda sudah dihapus.
      expect(
        find.byWidgetPredicate(
          (w) => w.runtimeType.toString().startsWith('PilemFilterChips'),
        ),
        findsNothing,
      );
      expect(find.text('Semua'), findsNothing);
    });

    testWidgets('deck kosong: hanya Discover + teks ajakan', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        pumpWithDb(
          HomeScreen(
            onOpenTitle: (_, _) {},
            onOpenBrowse: (_) {},
            onCommand: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Jelajahi'), findsOneWidget);
      expect(find.text('Lanjutkan Menonton'), findsNothing);
      expect(find.text('Belum ada yang ditonton'), findsOneWidget);
    });

    testWidgets('klik kartu Discover membuka preset', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      BrowsePreset? opened;
      await tester.pumpWidget(
        pumpWithDb(
          HomeScreen(
            onOpenTitle: (_, _) {},
            onOpenBrowse: (preset) => opened = preset,
            onCommand: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final target = find.text('Sedang Tren').last;
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pump();
      expect(opened, BrowsePreset.trending);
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
            onOpenTitle: (_, _) {},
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
            onOpenTitle: (_, _) {},
            onCommand: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Tidak ada hasil untuk "zzzznothing"'),
        findsOneWidget,
      );
      expect(find.text('Muat ulang'), findsOneWidget);
      expect(find.text('Bersihkan'), findsOneWidget);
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
            onOpenTitle: (title, _) => opened = title,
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
            onOpenTitle: (_, _) {},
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
    testWidgets('menampilkan info film + daftar stream', (tester) async {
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
      expect(find.text('8,5 / 10'), findsOneWidget);
      expect(find.text('Putar'), findsWidgets);
      expect(find.text('Unduh'), findsWidgets);
      expect(
        find.text('Dune: Part Two 1080p HEVC'),
        findsOneWidget,
      );
      expect(find.text('Dune: Part Two 720p H.264'), findsOneWidget);
    });

    testWidgets('tombol Selengkapnya membuka dialog sinopsis', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        pumpWithDb(
          DetailScreen(title: _dune, onPlay: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Selengkapnya'));
      await tester.pumpAndSettle();
      // Sinopsis tampil di dialog (dan sudah ada versi terpotong di header).
      expect(find.textContaining('Paul Atreides bersatu'), findsWidgets);
      expect(find.text('Tutup'), findsOneWidget);

      await tester.tap(find.text('Tutup'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Paul Atreides bersatu'), findsOneWidget);
    });

    testWidgets('toggle Favorit mengubah daftar favorit', (tester) async {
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

      await tester.tap(find.text('Tambah Favorit'));
      await tester.pumpAndSettle();
      expect(await repo.isFavorite('moviebox', 'mb-film-dune-2'), isTrue);
      expect((await repo.listFavorites()).length, 1);
      expect(find.text('Favorit'), findsOneWidget);

      await tester.tap(find.text('Favorit'));
      await tester.pumpAndSettle();
      expect(await repo.isFavorite('moviebox', 'mb-film-dune-2'), isFalse);
      expect(await repo.listFavorites(), isEmpty);
    });

    testWidgets('serial menampilkan season + episode', (tester) async {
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
      expect(find.text('Episode 1'), findsOneWidget);
      expect(find.text('Episode 2'), findsOneWidget);
      expect(find.textContaining('1080p'), findsWidgets);
    });

    testWidgets('MovieBox default ke 480p dan 4KHDHub tetap muat subtitle MovieBox', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final customCatalog = _TestCustomCatalogService();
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
              body: DetailScreen(title: mbTitle, onPlay: (_) {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Buka dialog Pilih Kualitas — 480p tampil pertama & bertanda Full (Non-VIP) + centang default.
      await tester.tap(find.text('Putar').first);
      await tester.pumpAndSettle();
      expect(find.text('Pilih Kualitas'), findsOneWidget);
      expect(find.textContaining('Full (Non-VIP)'), findsOneWidget);
      expect(find.textContaining('Preview 15 mnt (Non-VIP)'), findsOneWidget);
      await tester.tap(find.text('Batal'));
      await tester.pumpAndSettle();

      // Uji 4KHDHub: walau resourceId null, tetap panggil getSubtitles dan tampilkan "Dari MovieBox".
      const khTitle = Title(
        provider: '4khdhub',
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
                onPlay: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Putar').first);
      await tester.pumpAndSettle();
      expect(find.text('Pilih Subtitle'), findsOneWidget);
      expect(find.text('Indonesia — SRT'), findsOneWidget);
      expect(find.textContaining('Dari MovieBox'), findsWidgets);
    });
  });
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
        provider: '4khdhub',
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
