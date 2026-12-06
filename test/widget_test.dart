import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pilem/app_shell.dart';
import 'package:pilem/data/app_database.dart';
import 'package:pilem/data/repositories.dart';
import 'package:pilem/design/pilem_theme.dart';
import 'package:pilem/screens/browse_screen.dart';
import 'package:pilem/screens/detail_screen.dart';
import 'package:pilem/screens/downloads_screen.dart';
import 'package:pilem/screens/favorites_screen.dart';
import 'package:pilem/screens/history_screen.dart';
import 'package:pilem/screens/search_screen.dart';
import 'package:pilem/screens/settings_screen.dart';
import 'package:pilem/widgets/pilem_motion.dart';
import 'package:sqlite3/open.dart';

Widget _pumpShell(AppDatabase db) {
  return ProviderScope(
    overrides: [appDatabaseProvider.overrideWithValue(db)],
    child: MaterialApp(theme: pilemTheme, home: const AppShell()),
  );
}

/// Pump terbatas (bukan pumpAndSettle): DownloadsScreen punya timer
/// periodik 1 dtk dan layar data bisa menampilkan spinner saat memuat —
/// keduanya membuat pumpAndSettle tidak pernah selesai.
Future<void> _pumpBounded(WidgetTester tester, {int rounds = 8}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  late AppDatabase db;

  setUp(() async {
    if (Platform.isLinux) {
      open.overrideFor(OperatingSystem.linux, () {
        try {
          return DynamicLibrary.open('libsqlite3.so.0');
        } on ArgumentError {
          return DynamicLibrary.open('libsqlite3.so');
        }
      });
    }
    db = AppDatabase.forTest(NativeDatabase.memory());
    await db.customSelect('SELECT 1').get();
  });

  tearDown(() async {
    await db.close();
  });

  testWidgets('Shell: top header menampilkan navigasi utama + Beranda aktif', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(_pumpShell(db));
    await tester.pumpAndSettle();

    // Logo + judul aplikasi di top header.
    expect(find.text('PILEM'), findsWidgets);
    for (final label in ['Beranda', 'Film', 'Serial', 'Lainnya']) {
      expect(find.text(label), findsWidgets);
    }
    // Tanpa pemilih provider di header; ikon cari & pengaturan tampil.
    expect(
      find.byWidgetPredicate(
        (w) => w is Tooltip && (w.message?.startsWith('Provider aktif:') ?? false),
      ),
      findsNothing,
    );
    expect(find.byTooltip('Cari film, serial, dan anime'), findsOneWidget);
    expect(find.byTooltip('Pengaturan'), findsOneWidget);

    // Dropdown Lainnya berisi menu aplikasi.
    await tester.tap(find.text('Lainnya'));
    await tester.pumpAndSettle();
    for (final label in [
      'Unduhan',
      'Jelajah',
      'Riwayat',
      'Favorit',
      'Bantuan',
      'Pengaturan',
    ]) {
      expect(find.text(label), findsWidgets);
    }
  });

  testWidgets('Navigasi: menu Lainnya -> Riwayat menampilkan layar Riwayat', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(_pumpShell(db));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Lainnya'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Riwayat').last);
    await _pumpBounded(tester);
    expect(find.byType(HistoryScreen), findsOneWidget);

    await tester.tap(find.text('Beranda').first);
    await _pumpBounded(tester);
    expect(find.byType(HistoryScreen), findsNothing);
  });

  testWidgets('Navigasi: menu Lainnya -> Unduhan membuka layar Unduhan', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(_pumpShell(db));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Lainnya'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unduhan').last);
    await _pumpBounded(tester);
    expect(find.byType(DownloadsScreen), findsOneWidget);
  });

  testWidgets('Toast: showInfo menampilkan kartu dan bisa ditutup', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          theme: pilemTheme,
          home: Consumer(
            builder: (context, ref, _) {
              container = ProviderScope.containerOf(context);
              return const AppShell();
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    container
        .read(toastProvider.notifier)
        .showInfo('Judul Tes', 'Pesan toast tes.');
    await tester.pump();
    expect(find.text('Judul Tes'), findsOneWidget);
    expect(find.text('Pesan toast tes.'), findsOneWidget);

    await tester.tap(find.byTooltip('Tutup notifikasi'));
    await tester.pump();
    expect(find.text('Judul Tes'), findsNothing);
  });

  testWidgets('Toast: maks 3 kartu, kartu ke-4 menggantikan yang tertua', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          theme: pilemTheme,
          home: Consumer(
            builder: (context, ref, _) {
              container = ProviderScope.containerOf(context);
              return const AppShell();
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final notifier = container.read(toastProvider.notifier);
    notifier.showInfo('Satu', '1');
    notifier.showInfo('Dua', '2');
    notifier.showInfo('Tiga', '3');
    notifier.showInfo('Empat', '4');
    await tester.pump();

    expect(find.text('Satu'), findsNothing);
    expect(find.text('Dua'), findsOneWidget);
    expect(find.text('Tiga'), findsOneWidget);
    expect(find.text('Empat'), findsOneWidget);
  });

  testWidgets(
    'Shell: layar maximize mengisi lebar penuh dan menampilkan kontrol jendela',
    (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(_pumpShell(db));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Minimalkan'), findsOneWidget);
      expect(find.byTooltip('Maksimalkan'), findsOneWidget);
      expect(find.byTooltip('Tutup aplikasi'), findsOneWidget);

      final headerBox = tester.getSize(find.text('PILEM').first);
      expect(headerBox.width, greaterThan(0));
      final shellSize = tester.getSize(find.byType(AppShell));
      expect(shellSize.width, 1920);
      final appBarRect = tester.getRect(find.byTooltip('Tutup aplikasi'));
      expect(appBarRect.right, greaterThan(1850));
    },
  );

  testWidgets(
    'Shell mobile (390x844): tampilkan bottom bar ikon-only dan navigasi tab',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(_pumpShell(db));
      await tester.pumpAndSettle();

      final bottomBar = find.byType(PilemMobileBottomBar);
      expect(bottomBar, findsOneWidget);
      // Ikon-only: tidak ada widget Text di dalam PilemMobileBottomBar.
      expect(
        find.descendant(of: bottomBar, matching: find.byType(Text)),
        findsNothing,
      );
      expect(find.byTooltip('Minimalkan'), findsNothing);
      expect(find.byTooltip('Tutup aplikasi'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Tooltip && (w.message?.startsWith('Provider aktif:') ?? false),
        ),
        findsNothing,
      );

      for (final tip in [
        'Beranda',
        'Jelajah',
        'Unduhan',
        'Favorit',
        'Pengaturan',
      ]) {
        expect(find.byTooltip(tip), findsWidgets);
      }

      await tester.tap(find.byTooltip('Jelajah'));
      await _pumpBounded(tester);
      expect(find.byType(BrowseScreen), findsOneWidget);

      await tester.tap(find.byTooltip('Unduhan'));
      await _pumpBounded(tester);
      expect(find.byType(DownloadsScreen), findsOneWidget);

      await tester.tap(find.byTooltip('Favorit'));
      await _pumpBounded(tester);
      expect(find.byType(FavoritesScreen), findsOneWidget);

      await tester.tap(find.byTooltip('Pengaturan').last);
      await _pumpBounded(tester);
      expect(find.byType(SettingsScreen), findsOneWidget);
    },
  );

  testWidgets(
    'Back Android di AppShell kembali ke slide sebelumnya bukan langsung keluar',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(_pumpShell(db));
      await tester.pumpAndSettle();

      // Beranda -> Jelajah -> Detail judul
      await tester.tap(find.byTooltip('Jelajah'));
      await _pumpBounded(tester);
      expect(find.byType(BrowseScreen), findsOneWidget);

      await tester.tap(find.text('Dune: Part Two').first);
      await _pumpBounded(tester);
      expect(find.byType(DetailScreen), findsOneWidget);

      // Back #1: Detail -> Jelajah (bukan keluar app)
      await tester.binding.handlePopRoute();
      await _pumpBounded(tester);
      expect(find.byType(DetailScreen), findsNothing);
      expect(find.byType(BrowseScreen), findsOneWidget);
      expect(find.byType(AppShell), findsOneWidget);

      // Back #2: Jelajah -> Beranda (bukan keluar app)
      await tester.binding.handlePopRoute();
      await _pumpBounded(tester);
      expect(find.byType(BrowseScreen), findsNothing);
      expect(find.text('Trending Sekarang'), findsOneWidget);
      expect(find.byType(AppShell), findsOneWidget);

      // Buka Cari -> ketik query -> buka Detail -> Back ke Cari -> Back ke Beranda
      await tester.tap(find.byTooltip('Cari film, serial, dan anime'));
      await _pumpBounded(tester);
      expect(find.byType(SearchScreen), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'Dune');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await _pumpBounded(tester);

      await tester.tap(find.text('Dune: Part Two').first);
      await _pumpBounded(tester);
      expect(find.byType(DetailScreen), findsOneWidget);

      await tester.binding.handlePopRoute();
      await _pumpBounded(tester);
      expect(find.byType(DetailScreen), findsNothing);
      expect(find.byType(SearchScreen), findsOneWidget);

      await tester.binding.handlePopRoute();
      await _pumpBounded(tester);
      expect(find.byType(SearchScreen), findsNothing);
      expect(find.text('Trending Sekarang'), findsOneWidget);
    },
  );
}
