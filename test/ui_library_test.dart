import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pilem/app_shell.dart';
import 'package:pilem/data/app_database.dart';
import 'package:pilem/data/repositories.dart';
import 'package:pilem/design/pilem_theme.dart';
import 'package:pilem/models/catalog.dart';
import 'package:pilem/screens/favorites_screen.dart';
import 'package:pilem/screens/history_screen.dart';
import 'package:pilem/screens/library_screen.dart';
import 'package:pilem/screens/settings_screen.dart';
import 'package:pilem/services/pusatfilm_client.dart';
import 'package:pilem/services/samehadaku_client.dart';
import 'package:pilem/services/subsource_client.dart';
import 'package:pilem/widgets/command_palette.dart';
import 'package:sqlite3/open.dart';

Future<AppDatabase> _openTestDb() async {
  final db = AppDatabase.forTest(NativeDatabase.memory());
  // Picu migrasi onCreate (tabel + view + seed) sebelum dipakai.
  await db.customSelect('SELECT 1').get();
  return db;
}

void main() {
  // Host Linux dev/test: paket sqlite3 membuka 'libsqlite3.so', tapi di
  // mesin ini hanya ada 'libsqlite3.so.0' (tanpa symlink dev).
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
  late WatchHistoryRepository historyRepo;
  late FavoritesRepository favoritesRepo;
  late SettingsRepository settingsRepo;
  late CacheRepository cacheRepo;

  setUp(() async {
    db = await _openTestDb();
    historyRepo = WatchHistoryRepository(db);
    favoritesRepo = FavoritesRepository(db);
    settingsRepo = SettingsRepository(db);
    cacheRepo = CacheRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  void setScreenSize(WidgetTester tester) {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
  }

  /// Pump layar dengan ProviderScope yang memakai DB in-memory, sekaligus
  /// mengembalikan container (untuk membaca state toast).
  Future<ProviderContainer> pumpScreen(
    WidgetTester tester,
    Widget screen,
  ) async {
    setScreenSize(tester);
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          theme: pilemTheme,
          home: Consumer(
            builder: (context, ref, _) {
              container = ProviderScope.containerOf(context);
              return screen;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  /// Pump tanpa menunggu animasi tak berujung: TextField yang terfokus
  /// (mis. dialog folder unduhan, palet perintah) punya kursor berkedip
  /// yang terus menjadwalkan frame, sehingga `pumpAndSettle` tidak
  /// pernah kembali. Satu frame + maju 500ms cukup untuk animasi dialog
  /// dan FutureBuilder selesai.
  Future<void> pumpCalm(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> seedHistory() async {
    await historyRepo.upsertProgress(
      provider: 'moviebox',
      subjectId: 'film-lanjut',
      title: 'Film Lanjut',
      mediaType: MediaType.movie,
      releaseYear: 2024,
      progressSeconds: 1800,
      durationSeconds: 3600,
    );
    await historyRepo.upsertProgress(
      provider: 'moviebox',
      subjectId: 'film-selesai',
      title: 'Film Selesai',
      mediaType: MediaType.movie,
      releaseYear: 2023,
      progressSeconds: 3500,
      durationSeconds: 3600,
    );
  }

  Future<void> seedFavorites() async {
    // Tanpa Future.delayed: di testWidgets, Future.delayed memakai jam
    // palsu yang hanya maju saat tester.pump — await di sini akan
    // menggantung selamanya. Urutan "terbaru dulu" sudah diuji di
    // database_test.dart; di sini tap memakai key per item, bukan urutan.
    await favoritesRepo.toggleFavorite(
      provider: 'moviebox',
      subjectId: 'fav-1',
      title: 'Favorit Satu',
      mediaType: MediaType.movie,
      releaseYear: 2024,
    );
    await favoritesRepo.toggleFavorite(
      provider: 'hdplay4u',
      subjectId: 'fav-2',
      title: 'Favorit Dua',
      mediaType: MediaType.series,
      releaseYear: 2025,
    );
  }

  group('Riwayat (HistoryScreen)', () {
    testWidgets('menampilkan item + progres + persentase + Selesai', (
      tester,
    ) async {
      await seedHistory();
      await pumpScreen(tester, const HistoryScreen());

      expect(find.text('Film Lanjut'), findsOneWidget);
      expect(find.text('Film Selesai'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);
      expect(find.text('Selesai'), findsOneWidget);
      // Timestamp relatif tampil ("Terakhir ditonton ...").
      expect(find.textContaining('Terakhir ditonton'), findsNWidgets(2));
    });

    testWidgets('hapus entri langsung + toast, item hilang dari daftar', (
      tester,
    ) async {
      await seedHistory();
      final container = await pumpScreen(tester, const HistoryScreen());

      // Daftar urut terakhir ditonton dulu: 'Film Selesai' baris pertama,
      // 'Film Lanjut' baris kedua — tombol Hapus terakhir miliknya.
      await tester.tap(find.text('Hapus').last);
      await tester.pumpAndSettle();

      expect(find.text('Film Lanjut'), findsNothing);
      expect(find.text('Film Selesai'), findsOneWidget);
      expect((await historyRepo.listHistory()).length, 1);
      final toasts = container.read(toastProvider);
      expect(toasts, isNotEmpty);
      expect(toasts.last.title, 'Riwayat dihapus');
    });

    testWidgets('filter teks menyaring daftar', (tester) async {
      await seedHistory();
      await pumpScreen(tester, const HistoryScreen());

      await tester.enterText(
        find.widgetWithText(TextField, 'Filter riwayat…'),
        'Lanjut',
      );
      await tester.pumpAndSettle();

      expect(find.text('Film Lanjut'), findsOneWidget);
      expect(find.text('Film Selesai'), findsNothing);
    });

    testWidgets('state kosong: "Belum ada riwayat tontonan"', (
      tester,
    ) async {
      await pumpScreen(tester, const HistoryScreen());

      expect(find.text('Belum ada riwayat tontonan'), findsOneWidget);
      expect(
        find.text('Judul yang kamu tonton akan muncul di sini.'),
        findsOneWidget,
      );
    });
  });

  group('Favorit (FavoritesScreen)', () {
    testWidgets('menampilkan item + toggle hapus', (tester) async {
      await seedFavorites();
      final container = await pumpScreen(tester, const FavoritesScreen());

      expect(find.text('Favorit Satu'), findsOneWidget);
      expect(find.text('Favorit Dua'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('remove-favorite-fav-2')));
      await tester.pumpAndSettle();

      expect(find.text('Favorit Dua'), findsNothing);
      expect(find.text('Favorit Satu'), findsOneWidget);
      expect((await favoritesRepo.listFavorites()).length, 1);
      expect(container.read(toastProvider).last.title, 'Favorit dihapus');
    });

    testWidgets('state kosong: "Belum ada favorit"', (tester) async {
      await pumpScreen(tester, const FavoritesScreen());

      expect(find.text('Belum ada favorit'), findsOneWidget);
    });

    testWidgets('sumber tidak ditemukan: toast error, item tetap tampil', (
      tester,
    ) async {
      await seedFavorites();
      final container = await pumpScreen(
        tester,
        FavoritesScreen(checkAvailable: (_) async => false),
      );

      await tester.tap(find.widgetWithText(ElevatedButton, 'Buka').first);
      await tester.pumpAndSettle();

      // Tidak crash, item tetap di daftar, toast jelas.
      expect(find.text('Favorit Dua'), findsOneWidget);
      final toasts = container.read(toastProvider);
      expect(toasts, isNotEmpty);
      expect(toasts.last.title, 'Sumber tidak ditemukan');
      expect(toasts.last.kind, ToastKind.error);
    });

    testWidgets('onOpenFavorite yang melempar notFound → toast error', (
      tester,
    ) async {
      await seedFavorites();
      final container = await pumpScreen(
        tester,
        FavoritesScreen(
          onOpenFavorite: (_) {
            throw ProviderException.notFound('moviebox');
          },
        ),
      );

      await tester.tap(find.widgetWithText(ElevatedButton, 'Buka').first);
      await tester.pumpAndSettle();

      expect(find.text('Favorit Dua'), findsOneWidget);
      expect(
        container.read(toastProvider).last.title,
        'Sumber tidak ditemukan',
      );
    });
  });

  group('Perpustakaan (LibraryScreen)', () {
    testWidgets('menampilkan kapsul Lanjut Nonton, Watchlist & Unduhan serta keadaan kosong', (
      tester,
    ) async {
      await seedHistory();
      await seedFavorites();
      await pumpScreen(
        tester,
        LibraryScreen(
          onOpenFavorite: (_) {},
          onResumeHistory: (_) {},
          onPlayOffline: (_) {},
          onOpenSearch: () {},
        ),
      );

      expect(find.text('Perpustakaan'), findsOneWidget);
      expect(find.text('Lanjut Nonton'), findsOneWidget);
      expect(find.text('Watchlist'), findsOneWidget);
      expect(find.text('Unduhan'), findsOneWidget);
      expect(find.text('Film Lanjut'), findsWidgets);
      expect(find.text('Film Selesai'), findsWidgets);

      await tester.tap(find.text('Watchlist'));
      await tester.pumpAndSettle();
      expect(find.text('Favorit Satu'), findsOneWidget);

      await tester.tap(find.text('Unduhan'));
      await tester.pumpAndSettle();
      expect(find.text('Fitur Dalam Pengembangan'), findsOneWidget);
      expect(find.text('Mengerti'), findsOneWidget);
      await tester.tap(find.text('Mengerti'));
      await tester.pumpAndSettle();
    });
  });

  group('Pengaturan (SettingsScreen)', () {
    // Pemeriksa pembaruan stub: gagal keras bila terpanggil — tes di grup
    // ini tidak boleh menyentuh jaringan nyata.
    Future<UpdateCheckResult> neverCalled() async {
      throw StateError('cek pembaruan tidak boleh dipanggil di tes ini');
    }

    Future<void> unlockAdvanced(WidgetTester tester) async {
      final aboutTile = find.byKey(const ValueKey('about-pilem-tile'));
      await tester.ensureVisible(aboutTile);
      for (var i = 0; i < 7; i++) {
        await tester.tap(aboutTile);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await pumpCalm(tester);
    }

    testWidgets('permukaan bersih: tanpa profil, tanpa nama provider, tanpa teks ketuk 7x', (
      tester,
    ) async {
      await pumpScreen(tester, SettingsScreen(checkForUpdates: neverCalled));

      expect(find.byKey(const ValueKey('about-pilem-tile')), findsOneWidget);
      expect(find.text('Pilem'), findsOneWidget);
      expect(
        find.textContaining('Versi $pilemCurrentVersion'),
        findsOneWidget,
      );
      expect(find.text('UNDUHAN'), findsOneWidget);
      expect(find.text('TAMPILAN & LAINNYA'), findsOneWidget);
      // Revisi pengguna: sembunyikan petunjuk "ketuk 7x untuk pengaturan lanjutan".
      expect(find.textContaining('ketuk 7x'), findsNothing);
      expect(find.text('PENGATURAN LANJUTAN'), findsNothing);
      expect(find.text('Profil'), findsNothing);
      expect(find.text('PusatFilm21'), findsNothing);
      expect(find.text('Samehadaku'), findsNothing);
      expect(find.text('MovieBox'), findsNothing);
      expect(find.text('HDPlay4u'), findsNothing);
    });

    testWidgets('ketuk Tentang Pilem tampilkan Pilem by cndr.id & 7x buka Pengaturan Lanjutan', (
      tester,
    ) async {
      final container = await pumpScreen(
        tester,
        SettingsScreen(checkForUpdates: neverCalled),
      );

      final aboutTile = find.byKey(const ValueKey('about-pilem-tile'));
      await tester.ensureVisible(aboutTile);

      await tester.tap(aboutTile);
      await tester.pump();
      expect(container.read(toastProvider).last.title, 'Tentang Pilem');
      expect(container.read(toastProvider).last.message, 'Pilem by cndr.id');
      expect(find.text('PENGATURAN LANJUTAN'), findsNothing);

      // 6 ketukan lagi (total 7) membuka Pengaturan Lanjutan.
      for (var i = 0; i < 6; i++) {
        await tester.tap(aboutTile);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await pumpCalm(tester);

      expect(find.text('PENGATURAN LANJUTAN'), findsOneWidget);
      expect(container.read(toastProvider).last.title, 'Pengaturan Lanjutan');
      expect(
        container.read(toastProvider).last.message,
        'Pengaturan Lanjutan terbuka.',
      );
    });

    testWidgets('mengubah folder unduhan (path valid tersimpan)', (
      tester,
    ) async {
      final tempDir = Directory.systemTemp.createTempSync('pilem-test-');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final container = await pumpScreen(
        tester,
        SettingsScreen(checkForUpdates: neverCalled),
      );

      await tester.tap(find.text('Folder unduhan'));
      await pumpCalm(tester);

      expect(find.text('Folder Unduhan'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('download-dir-field')),
        tempDir.path,
      );
      await tester.tap(find.widgetWithText(ElevatedButton, 'Simpan'));
      await pumpCalm(tester);

      expect(await settingsRepo.downloadDir, tempDir.path);
      expect(
        container.read(toastProvider).last.title,
        'Folder unduhan diperbarui',
      );
    });

    testWidgets('path folder tidak valid ditolak, dialog tetap terbuka', (
      tester,
    ) async {
      final before = await settingsRepo.downloadDir;
      await pumpScreen(tester, SettingsScreen(checkForUpdates: neverCalled));

      await tester.tap(find.text('Folder unduhan'));
      await pumpCalm(tester);

      await tester.enterText(
        find.byKey(const ValueKey('download-dir-field')),
        '/tidak/ada/jalur/ini',
      );
      await tester.tap(find.widgetWithText(ElevatedButton, 'Simpan'));
      await tester.pump();

      expect(find.text('Folder tidak ditemukan di disk.'), findsOneWidget);
      expect(find.text('Folder Unduhan'), findsOneWidget);
      expect(await settingsRepo.downloadDir, before);
    });

    testWidgets('ukuran poster & toggle unduh Wi-Fi tersimpan ke SettingsRepository', (
      tester,
    ) async {
      final container = await pumpScreen(
        tester,
        SettingsScreen(checkForUpdates: neverCalled),
      );

      await tester.tap(find.byType(Switch).first);
      await pumpCalm(tester);
      expect(
        await settingsRepo.getBool('download_wifi_only', defaultValue: true),
        isFalse,
      );

      await tester.tap(find.text('Besar'));
      await pumpCalm(tester);
      expect(await settingsRepo.getString('poster_size'), 'Besar');
      expect(container.read(posterSizeProvider), 'Besar');
    });

    testWidgets('Pengaturan Lanjutan: mode Manual toggle provider HDPlay4u tersimpan', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        SettingsScreen(checkForUpdates: neverCalled),
      );
      await unlockAdvanced(tester);

      final manualChip = find.text('Manual');
      await tester.ensureVisible(manualChip);
      await tester.tap(manualChip);
      await pumpCalm(tester);

      final khSwitch = find.byKey(const ValueKey('provider-switch-hdplay4u'));
      await tester.ensureVisible(khSwitch);
      await tester.tap(khSwitch);
      await pumpCalm(tester);

      final row = await (db.select(
        db.providers,
      )..where((t) => t.providerKey.equals('hdplay4u'))).getSingle();
      expect(row.enabled, isFalse);
    });

    testWidgets(
      'Pengaturan Lanjutan: atur domain PusatFilm21, Samehadaku & SubSource API Key',
      (tester) async {
        final container = await pumpScreen(
          tester,
          SettingsScreen(checkForUpdates: neverCalled),
        );
        await unlockAdvanced(tester);

        final pfField = find.byKey(const ValueKey('pusatfilm-domain-field'));
        await tester.ensureVisible(pfField);
        await tester.enterText(pfField, 'new3.pusatfilm21info.com/');
        await tester.tap(find.byKey(const ValueKey('pusatfilm-domain-save-btn')));
        await pumpCalm(tester);
        expect(
          await settingsRepo.getString(pusatFilmBaseUrlSettingKey),
          'https://new3.pusatfilm21info.com',
        );
        expect(
          container.read(toastProvider).last.title,
          'Alamat server disimpan',
        );

        final shField = find.byKey(const ValueKey('samehadaku-domain-field'));
        await tester.ensureVisible(shField);
        await tester.enterText(shField, 'samehadaku.care/');
        await tester.tap(
          find.byKey(const ValueKey('samehadaku-domain-save-btn')),
        );
        await pumpCalm(tester);
        expect(
          await settingsRepo.getString(samehadakuBaseUrlSettingKey),
          'https://samehadaku.care',
        );

        final subField = find.byKey(const ValueKey('subsource-key-field'));
        await tester.ensureVisible(subField);
        await tester.enterText(subField, 'my-subsource-key');
        await tester.tap(find.byKey(const ValueKey('subsource-key-save-btn')));
        await pumpCalm(tester);
        expect(
          await settingsRepo.getString(subSourceApiKeySettingKey),
          'my-subsource-key',
        );
      },
    );

    testWidgets('Pengaturan Lanjutan: periksa pembaruan (mock) → dialog info', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        SettingsScreen(
          checkForUpdates: () async => const UpdateCheckResult(
            latestVersion: '9.9.9',
            currentVersion: '1.0.0',
            releaseNotes: 'Catatan rilis tes.',
          ),
        ),
      );
      await unlockAdvanced(tester);

      final btn = find.text('Periksa Pembaruan');
      await tester.ensureVisible(btn);
      await tester.tap(btn);
      await pumpCalm(tester);

      expect(find.text('Pembaruan tersedia: v9.9.9'), findsOneWidget);
      expect(find.text('Catatan rilis tes.'), findsOneWidget);
      expect(find.textContaining('tanpa self-update'), findsOneWidget);

      await tester.tap(find.text('Tutup'));
      await pumpCalm(tester);
      expect(find.text('Pembaruan tersedia: v9.9.9'), findsNothing);
    });

    testWidgets('Pengaturan Lanjutan: bersihkan cache + bersihkan riwayat', (
      tester,
    ) async {
      await seedHistory();
      await cacheRepo.put(
        'search',
        'dune',
        '{"hasil":1}',
        ttl: const Duration(hours: 1),
      );
      final container = await pumpScreen(
        tester,
        SettingsScreen(checkForUpdates: neverCalled),
      );
      await unlockAdvanced(tester);

      final clearCacheBtn = find.text('Bersihkan Cache');
      await tester.ensureVisible(clearCacheBtn);
      await tester.tap(clearCacheBtn);
      await pumpCalm(tester);
      expect(await cacheRepo.get('search', 'dune'), isNull);
      expect(
        container.read(toastProvider).last.title,
        'Cache dibersihkan',
      );

      final clearHistoryBtn = find.text('Bersihkan Riwayat');
      await tester.ensureVisible(clearHistoryBtn);
      await tester.tap(clearHistoryBtn);
      await pumpCalm(tester);
      expect(
        find.text('Hapus seluruh riwayat tontonan dan daftar Lanjut Nonton?'),
        findsOneWidget,
      );

      await tester.tap(find.widgetWithText(ElevatedButton, 'Hapus'));
      await pumpCalm(tester);
      expect(await historyRepo.listHistory(), isEmpty);
      expect(
        container.read(toastProvider).last.title,
        'Riwayat dibersihkan',
      );
    });
  });

  group('Palet perintah (CommandPalette)', () {
    testWidgets('memfilter aksi mengikuti ketikan + onSelect id aksi', (
      tester,
    ) async {
      setScreenSize(tester);
      String? selected;
      await tester.pumpWidget(
        MaterialApp(
          theme: pilemTheme,
          home: Scaffold(
            body: CommandPalette(
              onSelect: (actionId) => selected = actionId,
            ),
          ),
        ),
      );
      await pumpCalm(tester);

      expect(find.text('Buka Beranda'), findsOneWidget);
      // 'Buka Riwayat' muncul 2x: judul aksi navigasi + deskripsi '/history'.
      expect(find.text('Buka Riwayat'), findsNWidgets(2));

      await tester.enterText(
        find.widgetWithText(TextField, 'Ketik perintah atau cari…'),
        'riwayat',
      );
      await tester.pump();

      // 'Buka Riwayat' muncul 2x setelah filter: judul aksi navigasi +
      // deskripsi perintah '/history'.
      expect(find.text('Buka Riwayat'), findsNWidgets(2));
      expect(find.text('/history'), findsOneWidget);
      expect(find.text('Buka Beranda'), findsNothing);
      expect(find.text('Buka Favorit'), findsNothing);

      await tester.tap(find.text('Buka Riwayat').first);
      await tester.pump();
      expect(selected, 'history');
    });

    testWidgets('Esc menutup dialog palet', (tester) async {
      setScreenSize(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: pilemTheme,
          home: Scaffold(
            body: Builder(
              builder: (context) {
                return Center(
                  child: ElevatedButton(
                    onPressed: () => CommandPalette.show(context),
                    child: const Text('Buka Palet'),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Buka Palet'));
      await pumpCalm(tester);
      expect(
        find.widgetWithText(TextField, 'Ketik perintah atau cari…'),
        findsOneWidget,
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await pumpCalm(tester);
      expect(
        find.widgetWithText(TextField, 'Ketik perintah atau cari…'),
        findsNothing,
      );
    });

    testWidgets('filter tanpa hasil menampilkan empty state', (tester) async {
      setScreenSize(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: pilemTheme,
          home: Scaffold(
            body: CommandPalette(onSelect: (_) {}),
          ),
        ),
      );
      await pumpCalm(tester);

      await tester.enterText(
        find.widgetWithText(TextField, 'Ketik perintah atau cari…'),
        'zzz-tidak-ada',
      );
      await tester.pump();

      expect(find.textContaining('Tidak ada perintah yang cocok'), findsOneWidget);
      expect(find.text('Tekan Esc untuk menutup.'), findsOneWidget);
    });

    testWidgets('SearchSuggestions maks 6 + onSelect', (tester) async {
      setScreenSize(tester);
      SearchSuggestion? selected;
      final suggestions = List.generate(
        8,
        (i) => SearchSuggestion(
          label: 'Saran ${i + 1}',
          value: 's${i + 1}',
          subtitle: '202${i % 10}',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: pilemTheme,
          home: Scaffold(
            body: SearchSuggestions(
              suggestions: suggestions,
              onSelect: (suggestion) => selected = suggestion,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Saran 6'), findsOneWidget);
      expect(find.text('Saran 7'), findsNothing);
      expect(find.text('Saran 8'), findsNothing);

      await tester.tap(find.text('Saran 2'));
      await tester.pump();
      expect(selected?.value, 's2');
    });
  });

  group('compareVersions', () {
    test('membandingkan versi semver', () {
      expect(compareVersions('1.2.3', '1.2.2'), greaterThan(0));
      expect(compareVersions('1.2.3', '1.2.3'), 0);
      expect(compareVersions('0.1.0', '0.2.0'), lessThan(0));
      expect(compareVersions('v2.0.0', '1.9.9'), greaterThan(0));
      expect(
        const UpdateCheckResult(
          latestVersion: '0.2.0',
          currentVersion: '0.1.0',
        ).hasUpdate,
        isTrue,
      );
      expect(
        const UpdateCheckResult(
          latestVersion: '0.1.0',
          currentVersion: '0.1.0',
        ).hasUpdate,
        isFalse,
      );
    });
  });
}
