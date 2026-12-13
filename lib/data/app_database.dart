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
  int get schemaVersion => 2;

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (Migrator m) async {
        await m.createAll();
        await customStatement(_createContinueWatchingViewSql);
        await _seedDefaults();
      },
      onUpgrade: (Migrator m, int from, int to) async {
        if (from < 2) {
          // v2: provider IDLIX (film Indonesia, tanpa server). Geser
          // urutan provider M1 agar IDLIX tampil setelah 4KHDHub.
          final now = DateTime.now().millisecondsSinceEpoch;
          await customStatement(
            'UPDATE providers SET sort_order = sort_order + 1 '
            'WHERE sort_order >= 2',
          );
          await customStatement(
            'INSERT OR IGNORE INTO providers '
            '(provider_key, display_name, enabled, sort_order, '
            'created_at, updated_at) VALUES (?, ?, 1, 2, ?, ?)',
            ['idlix', 'IDLIX', now, now],
          );
        }
      },
      beforeOpen: (details) async {
        // WAJIB (schema.sql): agar ON DELETE CASCADE / SET NULL berlaku.
        await customStatement('PRAGMA foreign_keys = ON');
      },
    );
  }

  Future<void> _seedDefaults() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await batch((b) {
      b.insertAll(providers, [
        ProvidersCompanion.insert(
          providerKey: 'moviebox',
          displayName: 'MovieBox',
          enabled: const Value(true),
          sortOrder: const Value(0),
          createdAt: now,
          updatedAt: now,
        ),
        ProvidersCompanion.insert(
          providerKey: '4khdhub',
          displayName: '4KHDHub',
          enabled: const Value(true),
          sortOrder: const Value(1),
          createdAt: now,
          updatedAt: now,
        ),
        ProvidersCompanion.insert(
          providerKey: 'idlix',
          displayName: 'IDLIX',
          enabled: const Value(true),
          sortOrder: const Value(2),
          createdAt: now,
          updatedAt: now,
        ),
        ProvidersCompanion.insert(
          providerKey: 'dramachi',
          displayName: 'Dramachi',
          enabled: const Value(false),
          sortOrder: const Value(3),
          createdAt: now,
          updatedAt: now,
        ),
        ProvidersCompanion.insert(
          providerKey: 'bdix_circleftp',
          displayName: 'CircleFTP (BDIX)',
          enabled: const Value(false),
          sortOrder: const Value(4),
          createdAt: now,
          updatedAt: now,
        ),
        ProvidersCompanion.insert(
          providerKey: 'bdix_dhakaflix',
          displayName: 'DhakaFlix (BDIX)',
          enabled: const Value(false),
          sortOrder: const Value(5),
          createdAt: now,
          updatedAt: now,
        ),
        ProvidersCompanion.insert(
          providerKey: 'addons',
          displayName: 'Addon Stremio',
          enabled: const Value(false),
          sortOrder: const Value(6),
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
