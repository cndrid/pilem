/// Tes integrasi wiring M0 (AppShell): vertical slice cari → detail →
/// putar internal → unduh satu file, palet perintah, dan toggle favorit.
///
/// Semua tes memakai [FakeCatalogService] + [FakePlaybackService] + DB
/// in-memory + server HTTP lokal untuk unduhan. TIDAK ada jaringan nyata:
/// tidak ada panggilan ke MovieBox/4KHDHub/TMDB/GitHub.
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
import 'package:pilem/screens/downloads_screen.dart';
import 'package:pilem/screens/favorites_screen.dart';
import 'package:pilem/screens/history_screen.dart';
import 'package:pilem/screens/player_screen.dart';
import 'package:pilem/screens/search_screen.dart';
import 'package:pilem/services/playback_service.dart';
import 'package:pilem/widgets/command_palette.dart';
import 'package:pilem/widgets/poster_card.dart';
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
  Future<void> play({required PlaybackSource source}) async {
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

Uint8List _testData(int size) {
  return Uint8List.fromList(List<int>.generate(size, (i) => i % 256));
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
  HttpServer? server;

  setUp(() async {
    db = AppDatabase.forTest(NativeDatabase.memory());
    await db.customSelect('SELECT 1').get();
    tmpDir = await Directory.systemTemp.createTemp('pilem_wiring_test_');
    await SettingsRepository(
      db,
    ).setString('download_dir', tmpDir.path);
  });

  tearDown(() async {
    await server?.close(force: true);
    server = null;
    await db.close();
    if (await tmpDir.exists()) {
      await tmpDir.delete(recursive: true);
    }
  });

  Future<HttpServer> startServer(Uint8List data) async {
    final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    srv.listen((request) async {
      final response = request.response;
      response.headers.set('etag', 'v1');
      final range = request.headers.value('range');
      if (range != null) {
        final match = RegExp(r'bytes=(\d+)-').firstMatch(range);
        final start = match == null ? 0 : int.parse(match.group(1)!);
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          'content-range',
          'bytes $start-${data.length - 1}/${data.length}',
        );
        response.headers.set('content-length', '${data.length - start}');
        response.add(data.sublist(start));
      } else {
        response.headers.set('content-length', '${data.length}');
        response.add(data);
      }
      await response.close();
    });
    server = srv;
    return srv;
  }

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

  /// Submit pencarian lewat ikon cari di top header → SearchScreen.
  Future<void> searchFromHeader(WidgetTester tester, String query) async {
    await tester.tap(find.byTooltip('Cari film, serial, dan anime'));
    await tester.pumpAndSettle();
    expect(find.byType(SearchScreen), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, query);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
  }

  /// Buka detail hasil pertama.
  Future<void> openFirstResult(WidgetTester tester) async {
    expect(find.text('Dune: Part Two'), findsWidgets);
    await tester.tap(find.byType(PosterCard).first);
    await tester.pumpAndSettle();
    expect(find.byType(DetailScreen), findsOneWidget);
  }

  testWidgets('vertical slice: cari → detail → putar → Pemutar tampil',
      (tester) async {
    final playback = FakePlaybackService();
    await pumpApp(tester, playback: playback);

    await searchFromHeader(tester, 'Dune');
    await openFirstResult(tester);

    // Putar: dialog kualitas → dialog subtitle → Pemutar.
    // (Tombol 'Putar' utama adalah yang pertama; baris stream di bawah
    // juga punya tombol Putar per rilis.)
    expect(find.text('Putar'), findsWidgets);
    await tester.tap(find.text('Putar').first);
    await tester.pumpAndSettle();
    expect(find.text('Pilih Kualitas'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('1080p'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Pilih Subtitle'), findsOneWidget);
    await tester.tap(
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Tanpa Subtitle'),
          )
          .first,
    );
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

  testWidgets('unduh via server lokal → layar Unduhan menampilkan tugas',
      (tester) async {
    // Seluruh bodi berjalan di zona HttpOverrides nyata (lihat
    // [RealHttpOverrides]): klien unduhan harus klien dart:io asli,
    // bukan mock 400 milik flutter_test.
    await HttpOverrides.runZoned(() async {
      final data = _testData(200 * 1024);
      final srv = await startServer(data);
      await pumpApp(tester, catalog: LocalServerCatalog(srv, data));

      await searchFromHeader(tester, 'Dune');
      await openFirstResult(tester);

      // Tombol 'Unduh' utama (baris stream di bawah juga punya tombol
      // Unduh per rilis, tapi yang utama yang dipakai di sini).
      expect(find.text('Unduh'), findsWidgets);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Unduh').first);
      // I/O nyata (Directory.create + HttpClient) tidak jalan di zona
      // FakeAsync testWidgets — beri waktu lewat runAsync (zona async
      // nyata) supaya startDownload bisa membuat tugas.
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(seconds: 1));
      });
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      // Tunggu navigasi ke Unduhan (bukan pumpAndSettle — DownloadsScreen
      // punya timer periodik 1 dtk yang tidak pernah settle).
      var navigated = false;
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pump(const Duration(milliseconds: 100));
        if (find.byType(DownloadsScreen).evaluate().isNotEmpty) {
          navigated = true;
          break;
        }
      }
      expect(navigated, isTrue);
      expect(find.byType(DownloadsScreen), findsOneWidget);
      expect(find.text('Unduhan dimulai'), findsOneWidget);

      // Tunggu unduhan selesai (transfer HTTP juga butuh async nyata).
      Download? done;
      String lastStatus = '-';
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        });
        await tester.pump(const Duration(milliseconds: 500));
        final tasks = await DownloadsRepository(db).listDownloads();
        if (tasks.isNotEmpty) {
          lastStatus = tasks.first.status;
          if (lastStatus == DownloadStatus.completed) {
            done = tasks.first;
            break;
          }
        }
      }
      expect(done, isNotNull, reason: 'status terakhir: $lastStatus');
      final completed = done!;
      // Baca file WAJIB lewat runAsync: I/O file nyata yang di-await
      // langsung di zona FakeAsync testWidgets tidak pernah selesai.
      final bytes = await tester.runAsync(
        () => File(completed.destinationPath).readAsBytes(),
      );
      expect(bytes, isNotNull);
      expect(bytes, data);
      // Metadata resume kini tersimpan di DB (updateMeta integrasi M0).
      expect(completed.attempt, 0);
      expect(completed.etag, 'v1');
      expect(find.textContaining('Dune: Part Two'), findsWidgets);
      // Bersihkan timer internal dart:io sebelum tes berakhir: flutter_test
      // gagal di postTest bila ada Timer tertunda. Server WAJIB ditutup di
      // badan tes (bukan tearDown) karena timer idle-nya periodik 2 menit;
      // koneksi HTTP yang kembali ke pool membawa timer idle 15 detik yang
      // harus dibiarkan habis lewat pump.
      await tester.runAsync(() async {
        await server?.close(force: true);
      });
      server = null;
      await tester.pump(const Duration(seconds: 16));
    },
      createHttpClient: (context) =>
          RealHttpOverrides().createHttpClient(context),
    );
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

  testWidgets('toggle Favorit di Detail → muncul di layar Favorit',
      (tester) async {
    await pumpApp(tester);

    await searchFromHeader(tester, 'Dune');
    await openFirstResult(tester);

    await tester.tap(find.text('Tambah Favorit'));
    await tester.pumpAndSettle();
    expect(find.text('Ditambahkan ke Favorit'), findsOneWidget);
    expect(
      await FavoritesRepository(
        db,
      ).isFavorite('moviebox', 'mb-film-dune-2'),
      isTrue,
    );

    // Buka Favorit lewat dropdown Lainnya di top header.
    await tester.tap(find.text('Lainnya'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Favorit').last);
    await tester.pumpAndSettle();
    expect(find.byType(FavoritesScreen), findsOneWidget);
    expect(find.text('Dune: Part Two'), findsWidgets);
  });
}
