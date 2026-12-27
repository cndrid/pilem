import 'dart:ffi';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pilem/data/app_database.dart';
import 'package:pilem/data/repositories.dart';
import 'package:pilem/models/catalog.dart';
import 'package:sqlite3/open.dart';

Future<AppDatabase> _openTestDb() async {
  final db = AppDatabase.forTest(NativeDatabase.memory());
  // Picu migrasi onCreate (tabel + view + seed) sebelum dipakai.
  await db.customSelect('SELECT 1').get();
  return db;
}

void main() {
  // Host Linux dev/test: paket sqlite3 membuka 'libsqlite3.so', tapi di
  // mesin ini hanya ada 'libsqlite3.so.0' (tanpa symlink dev). Arahkan
  // loader ke .so.0. Produksi Windows tidak terpengaruh: di sana sqlite3
  // ter-bundel lewat sqlite3_flutter_libs.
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

  group('Skema (nama tabel/kolom sama dengan schema.sql)', () {
    test('19 tabel ada', () async {
      final rows = await db
          .customSelect(
            "SELECT name FROM sqlite_master "
            "WHERE type = 'table' AND name NOT LIKE 'sqlite_%' "
            "ORDER BY name",
          )
          .get();
      final names = rows.map((r) => r.read<String>('name')).toSet();
      expect(
        names,
        {
          'providers',
          'titles',
          'tmdb_metadata',
          'seasons',
          'episodes',
          'audio_tracks',
          'releases',
          'mirrors',
          'subtitles',
          'favorites',
          'watch_history',
          'downloads',
          'settings',
          'cache_entries',
          'notifications',
          'tv_playlists',
          'tv_channels',
          'addons',
          'addon_catalogs',
        },
      );
    });

    test('view v_continue_watching ada', () async {
      final rows = await db
          .customSelect(
            "SELECT name FROM sqlite_master "
            "WHERE type = 'view' AND name = 'v_continue_watching'",
          )
          .get();
      expect(rows.length, 1);
    });

    test('kolom watch_history sesuai schema.sql', () async {
      final rows = await db
          .customSelect('PRAGMA table_info(watch_history)')
          .get();
      final columns = rows.map((r) => r.read<String>('name')).toSet();
      expect(
        columns,
        containsAll([
          'id',
          'provider',
          'subject_id',
          'title_id',
          'episode_id',
          'title',
          'cover_url',
          'media_type',
          'release_year',
          'season_number',
          'episode_number',
          'progress_seconds',
          'duration_seconds',
          'completed',
          'last_stream_filename',
          'last_watched_at',
          'created_at',
          'updated_at',
        ]),
      );
    });

    test('foreign key seasons.title_id -> titles.id (ON DELETE CASCADE)',
        () async {
      final rows = await db
          .customSelect('PRAGMA foreign_key_list(seasons)')
          .get();
      expect(rows.length, 1);
      expect(rows.first.read<String>('table'), 'titles');
      expect(rows.first.read<String>('from'), 'title_id');
      expect(rows.first.read<String>('on_delete'), 'CASCADE');
    });

    test('foreign_keys pragma aktif', () async {
      final rows = await db
          .customSelect('PRAGMA foreign_keys')
          .get();
      expect(rows.first.read<int>('foreign_keys'), 1);
    });
  });

  group('Seed onCreate', () {
    test('8 provider dengan status aktif benar', () async {
      final rows = await (db.select(
        db.providers,
      )..orderBy([(t) => OrderingTerm.asc(t.sortOrder)])).get();
      expect(rows.length, 8);
      expect(rows[0].providerKey, 'pusatfilm21');
      expect(rows[0].enabled, isTrue);
      expect(rows[1].providerKey, 'hdplay4u');
      expect(rows[1].enabled, isTrue);
      expect(rows[2].providerKey, 'samehadaku');
      expect(rows[2].enabled, isTrue);
      expect(rows[3].providerKey, 'moviebox');
      expect(rows[3].enabled, isTrue);
      for (final row in rows.sublist(4)) {
        expect(row.enabled, isFalse, reason: row.providerKey);
      }
    });

    test('settings default ter-seed', () async {
      final settings = SettingsRepository(db);
      expect(await settings.activeProvider, 'moviebox');
      expect(await settings.activeTheme, 'pilem');
      expect(
        await settings.getBool('auto_update', defaultValue: false),
        isTrue,
      );
      expect(await settings.downloadDir, contains('Unduhan Pilem'));
    });
  });

  group('WatchHistoryRepository + view Lanjutkan Menonton', () {
    late WatchHistoryRepository repo;

    setUp(() {
      repo = WatchHistoryRepository(db);
    });

    Future<void> watch({
      required String subjectId,
      required int progress,
      int? duration,
      int episode = 0,
      int lastWatchedOffsetMs = 0,
    }) async {
      // upsertProgress memakai waktu sekarang; untuk urutan deterministik
      // cukup panggil berurutan (last_watched_at naik tiap panggilan).
      await repo.upsertProgress(
        provider: 'moviebox',
        subjectId: subjectId,
        title: 'Judul $subjectId',
        mediaType: MediaType.movie,
        episodeNumber: episode,
        progressSeconds: progress,
        durationSeconds: duration,
      );
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }

    test('aturan view: hanya progres 30 dtk–<90% yang tampil', () async {
      await watch(subjectId: 'lanjut', progress: 1800, duration: 3600);
      await watch(subjectId: 'terlalu-awal', progress: 10, duration: 3600);
      await watch(subjectId: 'hampir-selesai', progress: 3500, duration: 3600);
      await watch(subjectId: 'tanpa-durasi', progress: 1800, duration: null);

      final items = await repo.listContinueWatching();
      expect(items.map((e) => e.subjectId).toList(), ['lanjut']);
      expect(items.first.progressRatio, closeTo(0.5, 0.001));
    });

    test('markCompleted menghilangkan item dari deck', () async {
      await watch(subjectId: 'film-a', progress: 1800, duration: 3600);
      expect((await repo.listContinueWatching()).length, 1);
      await repo.markCompleted('moviebox', 'film-a');
      expect(await repo.listContinueWatching(), isEmpty);
      // Tetap ada di riwayat lengkap.
      expect((await repo.listHistory()).length, 1);
      expect((await repo.listHistory()).first.completed, isTrue);
    });

    test('upsert yang sama menimpa progres (bukan duplikat)', () async {
      await watch(subjectId: 'film-b', progress: 100, duration: 3600);
      await watch(subjectId: 'film-b', progress: 200, duration: 3600);
      final history = await repo.listHistory();
      expect(history.length, 1);
      expect(history.first.progressSeconds, 200);
    });

    test('deleteEntry + clearHistory', () async {
      await watch(subjectId: 'film-c', progress: 100, duration: 3600);
      await watch(subjectId: 'film-d', progress: 100, duration: 3600);
      final history = await repo.listHistory();
      expect(history.length, 2);
      await repo.deleteEntry(history.first.id);
      expect((await repo.listHistory()).length, 1);
      await repo.clearHistory();
      expect(await repo.listHistory(), isEmpty);
    });

    test('maks 100 item: paling lama dibuang', () async {
      for (var i = 0; i < 102; i++) {
        await repo.upsertProgress(
          provider: 'moviebox',
          subjectId: 'film-$i',
          title: 'Film $i',
          mediaType: MediaType.movie,
          progressSeconds: 100,
          durationSeconds: 3600,
        );
      }
      final history = await repo.listHistory();
      expect(history.length, WatchHistoryRepository.maxItems);
      final subjects = history.map((e) => e.subjectId).toSet();
      expect(subjects.contains('film-0'), isFalse);
      expect(subjects.contains('film-1'), isFalse);
      expect(subjects.contains('film-101'), isTrue);
    });
  });

  group('FavoritesRepository', () {
    late FavoritesRepository repo;

    setUp(() {
      repo = FavoritesRepository(db);
    });

    test('toggle: tambah lalu batal, list terbaru dulu', () async {
      expect(
        await repo.toggleFavorite(
          provider: 'moviebox',
          subjectId: 'f1',
          title: 'Film Satu',
          mediaType: MediaType.movie,
          releaseYear: 2024,
        ),
        isTrue,
      );
      expect(await repo.isFavorite('moviebox', 'f1'), isTrue);
      expect(
        await repo.toggleFavorite(
          provider: 'moviebox',
          subjectId: 'f1',
          title: 'Film Satu',
          mediaType: MediaType.movie,
        ),
        isFalse,
      );
      expect(await repo.isFavorite('moviebox', 'f1'), isFalse);
      expect(await repo.listFavorites(), isEmpty);

      await repo.toggleFavorite(
        provider: 'moviebox',
        subjectId: 'f2',
        title: 'Film Dua',
        mediaType: MediaType.movie,
      );
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await repo.toggleFavorite(
        provider: 'hdplay4u',
        subjectId: 's1',
        title: 'Serial Satu',
        mediaType: MediaType.series,
      );
      final list = await repo.listFavorites();
      expect(list.length, 2);
      expect(list.first.subjectId, 's1'); // Terbaru dulu.
      final filtered = await repo.listFavorites(filter: 'Dua');
      expect(filtered.length, 1);
      expect(filtered.first.title, 'Film Dua');

      await repo.removeFavorite('moviebox', 'f2');
      expect((await repo.listFavorites()).length, 1);
    });
  });

  group('SettingsRepository', () {
    test('get/set string, bool, int', () async {
      final settings = SettingsRepository(db);
      await settings.setString('subtitle_language', 'id');
      expect(
        await settings.getString('subtitle_language'),
        'id',
      );
      await settings.setBool('auto_update', false);
      expect(
        await settings.getBool('auto_update', defaultValue: true),
        isFalse,
      );
      await settings.setInt('last_update_check', 12345);
      expect(
        await settings.getInt('last_update_check', defaultValue: 0),
        12345,
      );
      expect(
        await settings.getString('kunci-tidak-ada'),
        isNull,
      );
      expect(
        await settings.getBool('kunci-tidak-ada', defaultValue: true),
        isTrue,
      );
    });
  });

  group('DownloadsRepository', () {
    late DownloadsRepository repo;

    setUp(() {
      repo = DownloadsRepository(db);
    });

    test('CRUD tugas unduh + progres + status', () async {
      final id = await repo.createTask(
        provider: 'moviebox',
        subjectId: 'f1',
        title: 'Film Satu',
        filename: 'Film Satu 1080p.mp4',
        destinationPath: '/tmp/Film Satu 1080p.mp4',
        tempPath: '/tmp/Film Satu 1080p.mp4.part',
        totalBytes: 1000,
      );
      expect(id, greaterThan(0));

      var task = await repo.getDownload(id);
      expect(task, isNotNull);
      expect(task!.status, DownloadStatus.queued);
      expect(task.progress, 0.0);

      await repo.updateProgress(
        id,
        progress: 0.5,
        downloadedBytes: 500,
        bytesPerSecond: 1024,
      );
      task = await repo.getDownload(id);
      expect(task!.progress, 0.5);
      expect(task.downloadedBytes, 500);

      await repo.updateStatus(id, DownloadStatus.completed);
      task = await repo.getDownload(id);
      expect(task!.status, DownloadStatus.completed);
      expect(task.completedAt, isNotNull);

      expect((await repo.listDownloads()).length, 1);
      expect(
        await repo.listDownloads(status: DownloadStatus.completed),
        hasLength(1),
      );
      expect(
        await repo.listDownloads(status: DownloadStatus.failed),
        isEmpty,
      );

      await repo.deleteTask(id);
      expect(await repo.getDownload(id), isNull);
    });
  });

  group('CacheRepository', () {
    late CacheRepository repo;

    setUp(() {
      repo = CacheRepository(db);
    });

    test('put/get per namespace + TTL', () async {
      await repo.put(
        'search',
        'dune',
        '{"hasil":1}',
        ttl: const Duration(hours: 24),
      );
      expect(await repo.get('search', 'dune'), '{"hasil":1}');
      expect(await repo.get('search', 'lain'), isNull);
      expect(await repo.get('details', 'dune'), isNull);
    });

    test('entri kedaluwarsa tidak dikembalikan + purgeExpired', () async {
      await repo.put(
        'streams',
        'basi',
        'x',
        ttl: const Duration(milliseconds: -1),
      );
      expect(await repo.get('streams', 'basi'), isNull);
      expect(await repo.purgeExpired(), 1);
      await repo.put(
        'streams',
        'segar',
        'y',
        ttl: const Duration(hours: 1),
      );
      expect(await repo.purgeExpired(), 0);
    });

    test('purgeNamespace + purgeAll', () async {
      await repo.put(
        'search',
        'a',
        '1',
        ttl: const Duration(hours: 1),
      );
      await repo.put(
        'details',
        'a',
        '2',
        ttl: const Duration(hours: 1),
      );
      expect(await repo.purgeNamespace('search'), 1);
      expect(await repo.get('search', 'a'), isNull);
      expect(await repo.get('details', 'a'), '2');
      expect(await repo.purgeAll(), 1);
    });
  });

  group('Migrasi database', () {
    test(
      'upgrade dari user_version 2 (sisa provider idlix) membersihkan idlix & memulihkan moviebox',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('pilem_mig_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final dbFile = File('${tempDir.path}/pilem_test.sqlite');

        final initial = AppDatabase.forTest(NativeDatabase(dbFile));
        await initial.customSelect('SELECT 1').get();

        final now = DateTime.now().millisecondsSinceEpoch;
        await initial.into(initial.providers).insert(
          ProvidersCompanion.insert(
            providerKey: 'idlix',
            displayName: 'IDLIX',
            enabled: const Value(true),
            sortOrder: const Value(2),
            createdAt: now,
            updatedAt: now,
          ),
        );
        await (initial.update(
          initial.providers,
        )..where((t) => t.providerKey.equals('moviebox'))).write(
          const ProvidersCompanion(
            enabled: Value(false),
            lastError: Value('Error lama'),
          ),
        );
        await initial.into(initial.settings).insertOnConflictUpdate(
          SettingsCompanion.insert(
            key: 'active_provider',
            value: 'idlix',
            valueType: const Value('string'),
            updatedAt: now,
          ),
        );
        await initial.into(initial.settings).insertOnConflictUpdate(
          SettingsCompanion.insert(
            key: 'subtitle_style',
            value: '{"fontSize":24.0}',
            valueType: const Value('string'),
            updatedAt: now,
          ),
        );
        await initial.customStatement('PRAGMA user_version = 2');
        await initial.close();

        final migrated = AppDatabase.forTest(NativeDatabase(dbFile));
        addTearDown(migrated.close);

        final versionRows = await migrated
            .customSelect('PRAGMA user_version')
            .get();
        expect(versionRows.single.read<int>('user_version'), 6);

        final providerRows = await (migrated.select(
          migrated.providers,
        )..orderBy([(t) => OrderingTerm.asc(t.sortOrder)])).get();
        expect(providerRows.any((r) => r.providerKey == 'idlix'), isFalse);

        final pusatFilm = providerRows.firstWhere(
          (r) => r.providerKey == 'pusatfilm21',
        );
        final samehadaku = providerRows.firstWhere(
          (r) => r.providerKey == 'samehadaku',
        );
        final moviebox = providerRows.firstWhere(
          (r) => r.providerKey == 'moviebox',
        );
        final fourK = providerRows.firstWhere(
          (r) => r.providerKey == 'hdplay4u',
        );
        expect(pusatFilm.enabled, isTrue);
        expect(pusatFilm.sortOrder, 0);
        expect(fourK.sortOrder, 1);
        expect(samehadaku.enabled, isTrue);
        expect(samehadaku.sortOrder, 2);
        expect(moviebox.sortOrder, 3);
        expect(moviebox.enabled, isTrue);
        expect(moviebox.lastError, isNull);
        expect(fourK.enabled, isTrue);

        final settingsRepo = SettingsRepository(migrated);
        expect(await settingsRepo.activeProvider, 'moviebox');
        expect(
          await settingsRepo.getString('subtitle_style'),
          '{"fontSize":24.0}',
        );
      },
    );

    test(
      'upgrade dari user_version 3 menambahkan pusatfilm21 & samehadaku tanpa menghapus riwayat',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('pilem_mig3_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final dbFile = File('${tempDir.path}/pilem_v3.sqlite');

        final initial = AppDatabase.forTest(NativeDatabase(dbFile));
        await initial.customSelect('SELECT 1').get();
        await (initial.delete(
          initial.providers,
        )..where((t) => t.providerKey.isIn(const ['pusatfilm21', 'samehadaku']))).go();
        await initial.customStatement('PRAGMA user_version = 3');
        await initial.close();

        final migrated = AppDatabase.forTest(NativeDatabase(dbFile));
        addTearDown(migrated.close);

        final versionRows = await migrated
            .customSelect('PRAGMA user_version')
            .get();
        expect(versionRows.single.read<int>('user_version'), 6);

        final providerRows = await migrated.select(migrated.providers).get();
        final pf = providerRows.firstWhere((r) => r.providerKey == 'pusatfilm21');
        final sh = providerRows.firstWhere((r) => r.providerKey == 'samehadaku');
        expect(pf.displayName, 'PusatFilm21');
        expect(pf.enabled, isTrue);
        expect(pf.sortOrder, 0);
        expect(sh.displayName, 'Samehadaku');
        expect(sh.enabled, isTrue);
        expect(sh.sortOrder, 2);
      },
    );

    test(
      'upgrade dari user_version 4 menambahkan samehadaku tanpa menghapus pengaturan',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('pilem_mig4_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final dbFile = File('${tempDir.path}/pilem_v4.sqlite');

        final initial = AppDatabase.forTest(NativeDatabase(dbFile));
        await initial.customSelect('SELECT 1').get();
        await (initial.delete(
          initial.providers,
        )..where((t) => t.providerKey.equals('samehadaku'))).go();
        await initial.customStatement('PRAGMA user_version = 4');
        await initial.close();

        final migrated = AppDatabase.forTest(NativeDatabase(dbFile));
        addTearDown(migrated.close);

        final versionRows = await migrated
            .customSelect('PRAGMA user_version')
            .get();
        expect(versionRows.single.read<int>('user_version'), 6);

        final providerRows = await migrated.select(migrated.providers).get();
        final sh = providerRows.firstWhere((r) => r.providerKey == 'samehadaku');
        expect(sh.displayName, 'Samehadaku');
        expect(sh.enabled, isTrue);
        expect(sh.sortOrder, 2);
      },
    );
  });
}
