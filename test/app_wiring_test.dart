/// Tes integrasi wiring M0 (AppShell): vertical slice cari → detail →
/// putar internal → unduh satu file, palet perintah, dan toggle favorit.
///
/// Semua tes memakai [FakeCatalogService] + [FakePlaybackService] + DB
/// in-memory + server HTTP lokal untuk unduhan. TIDAK ada jaringan nyata:
/// tidak ada panggilan ke MovieBox/HDPlay4u/TMDB/GitHub.
library;

import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Title;
import 'package:media_kit/media_kit.dart' as mk;
import 'package:pilem/app_shell.dart';
import 'package:pilem/data/app_database.dart';
import 'package:pilem/data/fake_catalog_service.dart';
import 'package:pilem/data/repositories.dart';
import 'package:pilem/design/pilem_theme.dart';
import 'package:pilem/models/catalog.dart';
import 'package:pilem/screens/detail_screen.dart';
import 'package:pilem/screens/history_screen.dart';
import 'package:pilem/screens/library_screen.dart';
import 'package:pilem/screens/player_screen.dart';
import 'package:pilem/screens/search_screen.dart';
import 'package:pilem/services/playback_service.dart';
import 'package:pilem/widgets/command_palette.dart';
import 'package:sqlite3/open.dart';

/// Service pemutar palsu (pola test/playback_test.dart): semua aksi
/// dicatat, state diatur manual, tidak menyentuh engine/DB.
class FakePlaybackService extends PlaybackService {
  FakePlaybackService({this._initialState = const PlaybackState()});

  final PlaybackState _initialState;

  int playCalls = 0;
  int stopCalls = 0;

  @override
  PlaybackState build() => _initialState;

  @override
  mk.Player? get player => null;

  @override
  Future<void> play({required PlaybackSource source, bool startPaused = false}) async {
    playCalls++;
    state = state.copyWith(
      source: source,
      isPlaying: true,
      isLoading: false,
      duration: const Duration(seconds: 3600),
      selectedSubtitle: source.selectedSubtitle,
      subtitlesEnabled: source.selectedSubtitle != null,
    );
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    state = state.copyWith(isPlaying: false);
  }
}

/// Katalog palsu yang stream-nya menunjuk ke server HTTP lokal (untuk
/// tes unduh): satu rilis 1080p langsung, tanpa dialog pilih kualitas.
class LocalServerCatalog extends FakeCatalogService {
  LocalServerCatalog(this.server, this.data);

  final HttpServer server;
  final Uint8List data;

  @override
  Future<List<Release>> getStreams(
    String provider,
    String subjectId, {
    int? season,
    int? episode,
    String? audioId,
  }) async {
    return [
      Release(
        provider: provider,
        filename: 'Dune: Part Two 1080p HEVC',
        quality: ReleaseQuality.p1080,
        codec: 'HEVC',
        sizeBytes: data.length,
        resourceId: 'mb-film-dune-2-res-1080p',
        mirrors: [
          Mirror(
            label: 'Lokal',
            resolverUrl: 'http://127.0.0.1:${server.port}/file.bin',
            isDirect: true,
          ),
        ],
      ),
    ];
  }
}

/// Override HttpClient NYATA untuk tes unduh widget.
///
/// flutter_test memasang mock HttpClient (selalu 400) untuk semua request
/// di testWidgets; `HttpOverrides.runZoned` dengan override ini mengambil
/// alih mock tersebut supaya unduhan ke server HTTP lokal benar-benar
/// terjadi. `super.createHttpClient` membuat klien dart:io asli.
class RealHttpOverrides extends HttpOverrides {
  @override
  // Override ini sengaja: memanggil implementasi dasar (klien dart:io
  // asli) lewat zona runZoned, supaya mock 400 milik flutter_test
  // tidak dipakai.
  // ignore: unnecessary_overrides
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(context);
  }
}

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
  late Directory tmpDir;

  setUp(() async {
    db = AppDatabase.forTest(NativeDatabase.memory());
    await db.customSelect('SELECT 1').get();
    tmpDir = await Directory.systemTemp.createTemp('pilem_wiring_test_');
    await SettingsRepository(
      db,
    ).setString('download_dir', tmpDir.path);
  });

  tearDown(() async {
    await db.close();
    if (await tmpDir.exists()) {
      await tmpDir.delete(recursive: true);
    }
  });

  Future<void> pumpApp(
    WidgetTester tester, {
    CatalogService? catalog,
    FakePlaybackService? playback,
  }) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          catalogServiceProvider.overrideWithValue(
            catalog ?? FakeCatalogService(),
          ),
          if (playback != null)
            playbackServiceProvider.overrideWith(() => playback),
        ],
        child: MaterialApp(theme: pilemTheme, home: const AppShell()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Beranda'), findsWidgets);
  }

  /// Submit pencarian lewat tab Cari di kapsul header → SearchScreen.
  Future<void> searchFromHeader(WidgetTester tester, String query) async {
    await tester.tap(find.text('Cari').first);
    await tester.pumpAndSettle();
    expect(find.byType(SearchScreen), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, query);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
  }

  /// Buka detail hasil pertama.
  Future<void> openFirstResult(WidgetTester tester) async {
    expect(find.text('Dune: Part Two'), findsWidgets);
    await tester.tap(find.text('Dune: Part Two').first);
    await tester.pumpAndSettle();
    expect(find.byType(DetailScreen), findsOneWidget);
  }

  testWidgets('vertical slice: cari → detail → putar → Pemutar tampil',
      (tester) async {
    final playback = FakePlaybackService();
    await pumpApp(tester, playback: playback);

    await searchFromHeader(tester, 'Dune');
    await openFirstResult(tester);

    // Putar instan (maksimal dua ketukan): langsung memutar sumber terbaik
    // tanpa dialog kualitas/subtitle yang memblokir.
    expect(find.text('Putar Film'), findsOneWidget);
    await tester.tap(find.text('Putar Film'));
    await tester.pumpAndSettle();

    expect(playback.playCalls, 1);
    expect(find.byType(PlayerScreen), findsOneWidget);
    expect(find.text('Dune: Part Two'), findsOneWidget);

    // Tutup pemutar → kembali ke Detail.
    await tester.tap(find.byTooltip('Tutup'));
    await tester.pumpAndSettle();
    expect(find.byType(PlayerScreen), findsNothing);
    expect(playback.stopCalls, 1);
    expect(find.byType(DetailScreen), findsOneWidget);
  });

  testWidgets('tombol Unduh di Detail menampilkan popup dalam pengembangan',
      (tester) async {
    await pumpApp(tester);

    await searchFromHeader(tester, 'Dune');
    await openFirstResult(tester);

    expect(find.text('Unduh'), findsWidgets);
    await tester.tap(find.text('Unduh').first);
    await tester.pumpAndSettle();

    expect(find.text('Fitur Dalam Pengembangan'), findsOneWidget);
    expect(find.text('Mengerti'), findsOneWidget);
    await tester.tap(find.text('Mengerti'));
    await tester.pumpAndSettle();
    expect(find.text('Fitur Dalam Pengembangan'), findsNothing);
  });

  testWidgets('palet perintah Ctrl+K → pilih Riwayat → layar Riwayat',
      (tester) async {
    await pumpApp(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(CommandPalette), findsOneWidget);

    // 'Buka Riwayat' muncul dua kali di palet (aksi navigasi + perintah
    // '/history'); aksi navigasi adalah yang pertama.
    await tester.tap(find.text('Buka Riwayat').first);
    await tester.pumpAndSettle();
    expect(find.byType(HistoryScreen), findsOneWidget);
    expect(find.text('Belum ada riwayat tontonan'), findsOneWidget);
  });

  testWidgets('toggle Watchlist di Detail → muncul di layar Perpustakaan',
      (tester) async {
    await pumpApp(tester);

    await searchFromHeader(tester, 'Dune');
    await openFirstResult(tester);

    await tester.tap(find.text('Watchlist').first);
    await tester.pumpAndSettle();
    expect(find.text('Masuk Watchlist'), findsOneWidget);
    expect(
      await FavoritesRepository(
        db,
      ).isFavorite('moviebox', 'mb-film-dune-2'),
      isTrue,
    );

    // Buka Perpustakaan lewat tab kapsul di top header lalu pilih tab Watchlist.
    await tester.tap(find.text('Perpustakaan').first);
    await tester.pumpAndSettle();
    expect(find.byType(LibraryScreen), findsOneWidget);
    await tester.tap(find.text('Watchlist').first);
    await tester.pumpAndSettle();
    expect(find.text('Dune: Part Two'), findsWidgets);
  });
}
