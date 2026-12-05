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
import 'package:pilem/screens/downloads_screen.dart';
import 'package:pilem/screens/history_screen.dart';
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

  testWidgets('Shell: sidebar menampilkan 7 menu + Beranda aktif', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(_pumpShell(db));
    await tester.pumpAndSettle();

    for (final label in [
      'Beranda',
      'Jelajah',
      'Riwayat',
      'Favorit',
      'Unduhan',
      'Pengaturan',
      'Bantuan',
    ]) {
      expect(find.text(label), findsWidgets);
    }
    // Logo + nama aplikasi di sidebar.
    expect(find.text('Pilem'), findsWidgets);
    // Kolom pencarian: satu di header, satu lagi di layar Beranda.
    expect(
      find.widgetWithText(TextField, 'Cari film, serial, atau anime…'),
      findsWidgets,
    );
    // Badge provider aktif (header + layar Beranda).
    expect(find.text('MovieBox'), findsWidgets);
    // Status bar.
    expect(find.text('Siap'), findsOneWidget);
  });

  testWidgets('Navigasi: ketuk Riwayat menampilkan layar Riwayat', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(_pumpShell(db));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Riwayat').first);
    await _pumpBounded(tester);
    expect(find.byType(HistoryScreen), findsOneWidget);

    await tester.tap(find.text('Beranda').first);
    await _pumpBounded(tester);
    expect(find.byType(HistoryScreen), findsNothing);
  });

  testWidgets('Navigasi: tombol unduhan di header membuka layar Unduhan', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(_pumpShell(db));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Buka Unduhan'));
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
}
