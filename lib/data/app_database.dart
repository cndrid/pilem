import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:path/path.dart' as p;

import 'tables.dart';

part 'app_database.g.dart';

/// Folder unduhan default: `Documents/Unduhan Pilem` milik pengguna.
///
/// Di Windows diambil dari `%USERPROFILE%\Documents`; di luar Windows
/// fallback ke `$HOME/Documents`. Repository memakai helper ini bila kunci
/// `download_dir` belum ada di tabel settings.
String defaultDownloadDir() {
  final home =
      Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
  if (home == null || home.isEmpty) return 'Unduhan Pilem';
  return p.join(home, 'Documents', 'Unduhan Pilem');
}

/// SQL view `v_continue_watching` — sama persis dengan schema.sql.
///
/// Aturan: completed=0 AND progress>=30 AND duration>0 AND
/// progress < 90% duration, urut last_watched_at DESC.
const String _createContinueWatchingViewSql = '''
CREATE VIEW IF NOT EXISTS v_continue_watching AS
SELECT
    h.id,
    h.provider,
    h.subject_id,
    h.title_id,
    h.episode_id,
    h.title,
    h.cover_url,
    h.media_type,
    h.release_year,
    h.season_number,
    h.episode_number,
    h.progress_seconds,
    h.duration_seconds,
    h.last_stream_filename,
    h.last_watched_at,
    (h.progress_seconds * 1.0 / h.duration_seconds) AS progress_ratio
FROM watch_history AS h
WHERE h.completed = 0
  AND h.progress_seconds >= 30
  AND h.duration_seconds IS NOT NULL
  AND h.duration_seconds > 0
  AND h.progress_seconds < 0.9 * h.duration_seconds
ORDER BY h.last_watched_at DESC
''';

/// Satu baris view `v_continue_watching` (kartu Lanjutkan Menonton).
class ContinueWatchingEntry {
  const ContinueWatchingEntry({
    required this.id,
    required this.provider,
    required this.subjectId,
    this.titleId,
    this.episodeId,
    required this.title,
    this.coverUrl,
    required this.mediaType,
    this.releaseYear,
    required this.seasonNumber,
    required this.episodeNumber,
    required this.progressSeconds,
    required this.durationSeconds,
    this.lastStreamFilename,
    required this.lastWatchedAt,
    required this.progressRatio,
  });

  factory ContinueWatchingEntry.fromRow(QueryRow row) {
    return ContinueWatchingEntry(
      id: row.read<int>('id'),
      provider: row.read<String>('provider'),
      subjectId: row.read<String>('subject_id'),
      titleId: row.read<int?>('title_id'),
      episodeId: row.read<int?>('episode_id'),
      title: row.read<String>('title'),
      coverUrl: row.read<String?>('cover_url'),
      mediaType: row.read<String>('media_type'),
      releaseYear: row.read<int?>('release_year'),
      seasonNumber: row.read<int>('season_number'),
      episodeNumber: row.read<int>('episode_number'),
      progressSeconds: row.read<int>('progress_seconds'),
      durationSeconds: row.read<int>('duration_seconds'),
      lastStreamFilename: row.read<String?>('last_stream_filename'),
      lastWatchedAt: row.read<int>('last_watched_at'),
      progressRatio: row.read<double>('progress_ratio'),
    );
  }

  final int id;
  final String provider;
  final String subjectId;
  final int? titleId;
  final int? episodeId;
  final String title;
  final String? coverUrl;
  final String mediaType;
  final int? releaseYear;
  final int seasonNumber;
  final int episodeNumber;
  final int progressSeconds;
  final int durationSeconds;
  final String? lastStreamFilename;
  final int lastWatchedAt;

  /// progress_seconds / duration_seconds (0.0–1.0).
  final double progressRatio;
}

/// Database lokal Pilem (Drift / SQLite, 19 tabel + 1 view).
///
/// Satu koneksi per proses — semua tulis lewat instance ini. Waktu disimpan
/// sebagai INTEGER epoch MILIDETIK di semua kolom waktu (schema.sql).
@DriftDatabase(
  tables: [
    Providers,
    Titles,
    TmdbMetadata,
    Seasons,
    Episodes,
    AudioTracks,
    Releases,
    Mirrors,
    Subtitles,
    Favorites,
    WatchHistory,
    Downloads,
    Settings,
    CacheEntries,
    Notifications,
    TvPlaylists,
    TvChannels,
    Addons,
    AddonCatalogs,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase() : super(_openConnection());

  /// Konstruktor tes: pakai executor in-memory (`NativeDatabase.memory()`).
  AppDatabase.forTest(super.executor);

  static QueryExecutor _openConnection() {
    return driftDatabase(name: 'pilem.db');
  }

  @override
  int get schemaVersion => 6;

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (Migrator m) async {
        await m.createAll();
        await customStatement(_createContinueWatchingViewSql);
        await _seedDefaults();
      },
      onUpgrade: (Migrator m, int from, int to) async {
        if (from < 3) {
          final idlixRow = await (select(
            providers,
          )..where((t) => t.providerKey.equals('idlix'))).getSingleOrNull();
          final activeRow = await (select(
            settings,
          )..where((t) => t.key.equals('active_provider'))).getSingleOrNull();
          final hadIdlix = idlixRow != null || activeRow?.value == 'idlix';

          await (delete(
            providers,
          )..where((t) => t.providerKey.equals('idlix'))).go();

          final now = DateTime.now().millisecondsSinceEpoch;
          if (hadIdlix) {
            await (update(providers)..where(
                  (t) => t.providerKey.isIn(const ['moviebox', '4khdhub']),
                ))
                .write(
                  ProvidersCompanion(
                    enabled: const Value(true),
                    lastError: const Value(null),
                    updatedAt: Value(now),
                  ),
                );
            await into(settings).insertOnConflictUpdate(
              SettingsCompanion.insert(
                key: 'active_provider',
                value: 'moviebox',
                valueType: const Value('string'),
                updatedAt: now,
              ),
            );
          }

          const expectedOrders = {
            'dramachi': 2,
            'bdix_circleftp': 3,
            'bdix_dhakaflix': 4,
            'addons': 5,
          };
          for (final entry in expectedOrders.entries) {
            await (update(
              providers,
            )..where((t) => t.providerKey.equals(entry.key))).write(
              ProvidersCompanion(sortOrder: Value(entry.value)),
            );
          }

          await customStatement(_createContinueWatchingViewSql);
        }
        if (from < 4) {
          final now = DateTime.now().millisecondsSinceEpoch;
          await into(providers).insert(
            ProvidersCompanion.insert(
              providerKey: 'pusatfilm21',
              displayName: 'PusatFilm21',
              enabled: const Value(true),
              sortOrder: const Value(0),
              createdAt: now,
              updatedAt: now,
            ),
            mode: InsertMode.insertOrIgnore,
          );
          const expectedOrders = {
            'pusatfilm21': 0,
            '4khdhub': 1,
            'moviebox': 2,
            'dramachi': 3,
            'bdix_circleftp': 4,
            'bdix_dhakaflix': 5,
            'addons': 6,
          };
          for (final entry in expectedOrders.entries) {
            await (update(
              providers,
            )..where((t) => t.providerKey.equals(entry.key))).write(
              ProvidersCompanion(sortOrder: Value(entry.value)),
            );
          }
        }
        if (from < 5) {
          final now = DateTime.now().millisecondsSinceEpoch;
          await into(providers).insert(
            ProvidersCompanion.insert(
              providerKey: 'samehadaku',
              displayName: 'Samehadaku',
              enabled: const Value(true),
              sortOrder: const Value(2),
              createdAt: now,
              updatedAt: now,
            ),
            mode: InsertMode.insertOrIgnore,
          );
          const expectedOrders = {
            'pusatfilm21': 0,
            '4khdhub': 1,
            'samehadaku': 2,
            'moviebox': 3,
            'dramachi': 4,
            'bdix_circleftp': 5,
            'bdix_dhakaflix': 6,
            'addons': 7,
          };
          for (final entry in expectedOrders.entries) {
            await (update(
              providers,
            )..where((t) => t.providerKey.equals(entry.key))).write(
              ProvidersCompanion(sortOrder: Value(entry.value)),
            );
          }
        }
        if (from < 6) {
          // 4KHDHub diganti HDPlay4u: ganti baris provider, pertahankan
          // status aktif/nonaktif pilihan pengguna.
          final now = DateTime.now().millisecondsSinceEpoch;
          final oldRow = await (select(
            providers,
          )..where((t) => t.providerKey.equals('4khdhub'))).getSingleOrNull();
          await into(providers).insert(
            ProvidersCompanion.insert(
              providerKey: 'hdplay4u',
              displayName: 'HDPlay4u',
              enabled: Value(oldRow?.enabled ?? true),
              sortOrder: const Value(1),
              createdAt: now,
              updatedAt: now,
            ),
            mode: InsertMode.insertOrIgnore,
          );
          await (delete(
            providers,
          )..where((t) => t.providerKey.equals('4khdhub'))).go();
        }
      },
      beforeOpen: (details) async {
        // WAJIB (schema.sql): agar ON DELETE CASCADE / SET NULL berlaku.
        await customStatement('PRAGMA foreign_keys = ON');
        try {
          await customStatement('PRAGMA journal_mode = WAL');
          await customStatement('PRAGMA synchronous = NORMAL');
          await customStatement('PRAGMA busy_timeout = 5000');
        } catch (_) {}
      },
    );
  }

  Future<void> _seedDefaults() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await batch((b) {
      b.insertAll(providers, [
        ProvidersCompanion.insert(
          providerKey: 'pusatfilm21',
          displayName: 'PusatFilm21',
          enabled: const Value(true),
          sortOrder: const Value(0),
          createdAt: now,
          updatedAt: now,
        ),
        ProvidersCompanion.insert(
          providerKey: 'hdplay4u',
          displayName: 'HDPlay4u',
          enabled: const Value(true),
          sortOrder: const Value(1),
          createdAt: now,
          updatedAt: now,
        ),
        ProvidersCompanion.insert(
          providerKey: 'samehadaku',
          displayName: 'Samehadaku',
          enabled: const Value(true),
          sortOrder: const Value(2),
          createdAt: now,
          updatedAt: now,
        ),
        ProvidersCompanion.insert(
          providerKey: 'moviebox',
          displayName: 'MovieBox',
          enabled: const Value(true),
          sortOrder: const Value(3),
          createdAt: now,
          updatedAt: now,
        ),
        ProvidersCompanion.insert(
          providerKey: 'dramachi',
          displayName: 'Dramachi',
          enabled: const Value(false),
          sortOrder: const Value(4),
          createdAt: now,
          updatedAt: now,
        ),
        ProvidersCompanion.insert(
          providerKey: 'bdix_circleftp',
          displayName: 'CircleFTP (BDIX)',
          enabled: const Value(false),
          sortOrder: const Value(5),
          createdAt: now,
          updatedAt: now,
        ),
        ProvidersCompanion.insert(
          providerKey: 'bdix_dhakaflix',
          displayName: 'DhakaFlix (BDIX)',
          enabled: const Value(false),
          sortOrder: const Value(6),
          createdAt: now,
          updatedAt: now,
        ),
        ProvidersCompanion.insert(
          providerKey: 'addons',
          displayName: 'Addon Stremio',
          enabled: const Value(false),
          sortOrder: const Value(7),
          createdAt: now,
          updatedAt: now,
        ),
      ]);
      b.insertAll(settings, [
        SettingsCompanion.insert(
          key: 'active_provider',
          value: 'moviebox',
          valueType: const Value('string'),
          updatedAt: now,
        ),
        SettingsCompanion.insert(
          key: 'active_theme',
          value: 'pilem',
          valueType: const Value('string'),
          updatedAt: now,
        ),
        SettingsCompanion.insert(
          key: 'auto_update',
          value: 'true',
          valueType: const Value('bool'),
          updatedAt: now,
        ),
        SettingsCompanion.insert(
          key: 'download_dir',
          value: defaultDownloadDir(),
          valueType: const Value('string'),
          updatedAt: now,
        ),
      ]);
    });
  }

  /// Query kustom view `v_continue_watching`: kartu Lanjutkan Menonton,
  /// urut terakhir ditonton dulu.
  Future<List<ContinueWatchingEntry>> selectContinueWatching() async {
    final rows = await customSelect(
      'SELECT * FROM v_continue_watching',
      readsFrom: {watchHistory},
    ).get();
    return rows.map(ContinueWatchingEntry.fromRow).toList();
  }
}
