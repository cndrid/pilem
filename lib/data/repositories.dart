import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/catalog.dart';
import 'app_database.dart';

/// Provider database tunggal aplikasi (satu koneksi per proses).
///
/// Tes meng-override provider ini dengan `AppDatabase.forTest(...)`.
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(() => db.close());
  return db;
});

final favoritesRepositoryProvider = Provider<FavoritesRepository>((ref) {
  return FavoritesRepository(ref.watch(appDatabaseProvider));
});

class WatchHistoryVersionNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state = state + 1;
}

/// Counter versi riwayat tontonan — naik tiap kali progres disimpan/dihapus
/// sehingga Beranda (Lanjut Nonton) dan Detail otomatis menyegarkan.
final watchHistoryVersionProvider =
    NotifierProvider<WatchHistoryVersionNotifier, int>(
  WatchHistoryVersionNotifier.new,
);

final watchHistoryRepositoryProvider = Provider<WatchHistoryRepository>((ref) {
  return WatchHistoryRepository(
    ref.watch(appDatabaseProvider),
    onChanged: () {
      try {
        ref.read(watchHistoryVersionProvider.notifier).bump();
      } catch (_) {}
    },
  );
});

final downloadsRepositoryProvider = Provider<DownloadsRepository>((ref) {
  return DownloadsRepository(ref.watch(appDatabaseProvider));
});

final settingsRepositoryProvider = Provider<SettingsRepository>((ref) {
  return SettingsRepository(ref.watch(appDatabaseProvider));
});

final cacheRepositoryProvider = Provider<CacheRepository>((ref) {
  return CacheRepository(ref.watch(appDatabaseProvider));
});

int _nowMs() => DateTime.now().millisecondsSinceEpoch;

// ---------------------------------------------------------------------------
// Favorites
// ---------------------------------------------------------------------------

/// Favorit lokal (tanpa akun). Identitas = (provider, subject_id).
class FavoritesRepository {
  FavoritesRepository(this._db);

  final AppDatabase _db;

  /// Toggle favorit. Mengembalikan true bila kini menjadi favorit,
  /// false bila batal ditandai.
  Future<bool> toggleFavorite({
    required String provider,
    required String subjectId,
    required String title,
    String? coverUrl,
    required MediaType mediaType,
    int? releaseYear,
  }) async {
    final existing =
        await (_db.select(_db.favorites)..where(
              (t) =>
                  t.provider.equals(provider) & t.subjectId.equals(subjectId),
            ))
            .getSingleOrNull();
    if (existing != null) {
      await (_db.delete(
        _db.favorites,
      )..where((t) => t.id.equals(existing.id))).go();
      return false;
    }
    await _db
        .into(_db.favorites)
        .insert(
          FavoritesCompanion.insert(
            provider: provider,
            subjectId: subjectId,
            title: title,
            coverUrl: Value(coverUrl),
            mediaType: mediaType.dbValue,
            releaseYear: Value(releaseYear),
            addedAt: _nowMs(),
          ),
        );
    return true;
  }

  /// Apakah judul ini sudah difavoritkan.
  Future<bool> isFavorite(String provider, String subjectId) async {
    final row =
        await (_db.select(_db.favorites)..where(
              (t) =>
                  t.provider.equals(provider) & t.subjectId.equals(subjectId),
            ))
            .getSingleOrNull();
    return row != null;
  }

  /// Daftar favorit, terbaru dulu. [filter] menyaring judul secara lokal.
  Future<List<Favorite>> listFavorites({String? filter}) async {
    final query = _db.select(_db.favorites)
      ..orderBy([(t) => OrderingTerm.desc(t.addedAt)]);
    if (filter != null && filter.trim().isNotEmpty) {
      query.where((t) => t.title.like('%${filter.trim()}%'));
    }
    return query.get();
  }

  /// Hapus satu favorit (langsung, tanpa konfirmasi — toast memberi tahu).
  Future<void> removeFavorite(String provider, String subjectId) async {
    await (_db.delete(_db.favorites)..where(
          (t) => t.provider.equals(provider) & t.subjectId.equals(subjectId),
        ))
        .go();
  }
}

// ---------------------------------------------------------------------------
// Watch history
// ---------------------------------------------------------------------------

/// Riwayat tontonan + posisi lanjut-menonton (maks. 100 item).
class WatchHistoryRepository {
  WatchHistoryRepository(this._db, {this.onChanged});

  final AppDatabase _db;
  final void Function()? onChanged;

  /// Batas riwayat (PRD §5.5): paling lama dibuang.
  static const int maxItems = 100;

  /// Simpan/perbarui posisi tonton. Satu baris per
  /// (provider, subject_id, season, episode); [completed] dihitung dari
  /// aturan 90% ([isWatchedCompleted]).
  Future<void> upsertProgress({
    required String provider,
    required String subjectId,
    required String title,
    String? coverUrl,
    required MediaType mediaType,
    int? releaseYear,
    int seasonNumber = 0,
    int episodeNumber = 0,
    required int progressSeconds,
    int? durationSeconds,
    String? lastStreamFilename,
  }) async {
    final now = _nowMs();
    final completed = isWatchedCompleted(
      progressSeconds: progressSeconds,
      durationSeconds: durationSeconds,
    );
    final insertCompanion = WatchHistoryCompanion.insert(
      provider: provider,
      subjectId: subjectId,
      title: title,
      coverUrl: Value(coverUrl),
      mediaType: mediaType.dbValue,
      releaseYear: Value(releaseYear),
      seasonNumber: Value(seasonNumber),
      episodeNumber: Value(episodeNumber),
      progressSeconds: Value(progressSeconds),
      durationSeconds: Value(durationSeconds),
      completed: Value(completed),
      lastStreamFilename: Value(lastStreamFilename),
      lastWatchedAt: now,
      createdAt: now,
      updatedAt: now,
    );
    // Upsert pada kunci unik (provider, subject_id, season, episode) —
    // BUKAN pada PK id (perilaku default insertOnConflictUpdate).
    await _db
        .into(_db.watchHistory)
        .insert(
          insertCompanion,
          onConflict: DoUpdate(
            (_) => WatchHistoryCompanion(
              title: Value(title),
              coverUrl: Value(coverUrl),
              mediaType: Value(mediaType.dbValue),
              releaseYear: Value(releaseYear),
              progressSeconds: Value(progressSeconds),
              durationSeconds: Value(durationSeconds),
              completed: Value(completed),
              lastStreamFilename: Value(lastStreamFilename),
              lastWatchedAt: Value(now),
              updatedAt: Value(now),
            ),
            target: [
              _db.watchHistory.provider,
              _db.watchHistory.subjectId,
              _db.watchHistory.seasonNumber,
              _db.watchHistory.episodeNumber,
            ],
          ),
        );
    await _trimToMaxItems();
    onChanged?.call();
  }

  /// Daftar riwayat lengkap, terakhir ditonton dulu.
  /// [filter] menyaring judul secara lokal.
  Future<List<WatchHistoryEntry>> listHistory({String? filter}) async {
    final query = _db.select(_db.watchHistory)
      ..orderBy([(t) => OrderingTerm.desc(t.lastWatchedAt)]);
    if (filter != null && filter.trim().isNotEmpty) {
      query.where((t) => t.title.like('%${filter.trim()}%'));
    }
    return query.get();
  }

  /// Deck Lanjutkan Menonton dari view `v_continue_watching`
  /// (aturan: belum selesai + progres >= 30 dtk + durasi > 0 +
  /// progres < 90% durasi).
  Future<List<ContinueWatchingEntry>> listContinueWatching() {
    return _db.selectContinueWatching();
  }

  /// Hapus satu entri riwayat (langsung, tanpa konfirmasi).
  Future<void> deleteEntry(int id) async {
    await (_db.delete(_db.watchHistory)..where((t) => t.id.equals(id))).go();
    onChanged?.call();
  }

  /// Bersihkan seluruh riwayat (dipanggil setelah konfirmasi di UI).
  Future<void> clearHistory() async {
    await _db.delete(_db.watchHistory).go();
    onChanged?.call();
  }

  /// Tandai selesai (progres >= 90% atau EOF): item hilang dari deck
  /// Lanjutkan Menonton tapi tetap ada di layar Riwayat.
  Future<void> markCompleted(
    String provider,
    String subjectId, {
    int seasonNumber = 0,
    int episodeNumber = 0,
  }) async {
    await (_db.update(_db.watchHistory)..where(
          (t) =>
              t.provider.equals(provider) &
              t.subjectId.equals(subjectId) &
              t.seasonNumber.equals(seasonNumber) &
              t.episodeNumber.equals(episodeNumber),
        ))
        .write(
          WatchHistoryCompanion(
            completed: const Value(true),
            updatedAt: Value(_nowMs()),
          ),
        );
    onChanged?.call();
  }

  Future<void> _trimToMaxItems() async {
    final count = await _db
        .customSelect('SELECT COUNT(*) AS c FROM watch_history')
        .map((row) => row.read<int>('c'))
        .getSingle();
    final excess = count - maxItems;
    if (excess <= 0) return;
    final oldest =
        await (_db.select(_db.watchHistory)
              ..orderBy([(t) => OrderingTerm.asc(t.lastWatchedAt)])
              ..limit(excess))
            .get();
    for (final row in oldest) {
      await (_db.delete(
        _db.watchHistory,
      )..where((t) => t.id.equals(row.id))).go();
    }
  }
}

// ---------------------------------------------------------------------------
// Downloads
// ---------------------------------------------------------------------------

/// Nilai kolom `status` tabel downloads (schema.sql).
abstract final class DownloadStatus {
  static const String queued = 'queued';
  static const String downloading = 'downloading';
  static const String paused = 'paused';
  static const String completed = 'completed';
  static const String failed = 'failed';
  static const String cancelled = 'cancelled';

  static const List<String> values = [
    queued,
    downloading,
    paused,
    completed,
    failed,
    cancelled,
  ];
}

/// Tugas unduh sederhana M0: satu film / satu episode, satu aliran.
class DownloadsRepository {
  DownloadsRepository(this._db);

  final AppDatabase _db;

  /// Buat tugas unduh baru (status awal `queued`). Mengembalikan id baris.
  Future<int> createTask({
    required String provider,
    required String subjectId,
    required String title,
    required String filename,
    required String destinationPath,
    required String tempPath,
    int? totalBytes,
    String? batchId,
    int? titleId,
    int? episodeId,
    int? releaseId,
  }) async {
    final now = _nowMs();
    return _db
        .into(_db.downloads)
        .insert(
          DownloadsCompanion.insert(
            provider: provider,
            subjectId: subjectId,
            title: title,
            filename: filename,
            destinationPath: destinationPath,
            tempPath: tempPath,
            titleId: Value(titleId),
            episodeId: Value(episodeId),
            releaseId: Value(releaseId),
            batchId: Value(batchId),
            totalBytes: Value(totalBytes),
            createdAt: now,
            updatedAt: now,
          ),
        );
  }

  /// Daftar tugas unduh, terbaru dulu. [status] menyaring per status.
  Future<List<Download>> listDownloads({String? status}) async {
    final query = _db.select(_db.downloads)
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]);
    if (status != null) {
      query.where((t) => t.status.equals(status));
    }
    return query.get();
  }

  /// Satu tugas berdasarkan id (null bila tidak ada).
  Future<Download?> getDownload(int id) async {
    return (_db.select(
      _db.downloads,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  /// Perbarui progres unduhan (dipanggil berkala saat mengunduh).
  Future<void> updateProgress(
    int id, {
    required double progress,
    required int downloadedBytes,
    int? totalBytes,
    int? bytesPerSecond,
  }) async {
    await (_db.update(_db.downloads)..where((t) => t.id.equals(id))).write(
      DownloadsCompanion(
        progress: Value(progress.clamp(0.0, 1.0)),
        downloadedBytes: Value(downloadedBytes),
        totalBytes: totalBytes == null
            ? const Value.absent()
            : Value(totalBytes),
        bytesPerSecond: bytesPerSecond == null
            ? const Value.absent()
            : Value(bytesPerSecond),
        updatedAt: Value(_nowMs()),
      ),
    );
  }

  /// Ubah status tugas (pause/resume/batal/selesai/gagal).
  Future<void> updateStatus(
    int id,
    String status, {
    String? errorCode,
    String? errorMessage,
  }) async {
    await (_db.update(_db.downloads)..where((t) => t.id.equals(id))).write(
      DownloadsCompanion(
        status: Value(status),
        errorCode: errorCode == null ? const Value.absent() : Value(errorCode),
        errorMessage: errorMessage == null
            ? const Value.absent()
            : Value(errorMessage),
        completedAt: status == DownloadStatus.completed
            ? Value(_nowMs())
            : const Value.absent(),
        updatedAt: Value(_nowMs()),
      ),
    );
  }

  /// Perbarui metadata resume/percobaan unduhan (temuan integrasi W5):
  /// jumlah percobaan (`attempt`) serta ETag/Last-Modified terakhir dari
  /// server. Dipakai [DownloadService] setiap kali state resume ditulis,
  /// supaya nilai ini tersimpan di DB — bukan hanya di `.part.json` dan
  /// memori layanan. Parameter null = kolom dibiarkan apa adanya.
  Future<void> updateMeta(
    int id, {
    int? attempt,
    String? etag,
    String? lastModified,
  }) async {
    await (_db.update(_db.downloads)..where((t) => t.id.equals(id))).write(
      DownloadsCompanion(
        attempt: attempt == null ? const Value.absent() : Value(attempt),
        etag: etag == null ? const Value.absent() : Value(etag),
        lastModified: lastModified == null
            ? const Value.absent()
            : Value(lastModified),
        updatedAt: Value(_nowMs()),
      ),
    );
  }

  /// Hapus tugas unduh (file `.part`/final dihapus pemanggil bila dipilih).
  Future<void> deleteTask(int id) async {
    await (_db.delete(_db.downloads)..where((t) => t.id.equals(id))).go();
  }
}

// ---------------------------------------------------------------------------
// Settings
// ---------------------------------------------------------------------------

/// Pengaturan aplikasi (key-value). Kunci yang dikenal (schema.sql):
/// `active_provider`, `active_theme`, `auto_update`, `download_dir`,
/// `subtitle_language`, `last_update_check`.
class SettingsRepository {
  SettingsRepository(this._db);

  final AppDatabase _db;

  Future<String?> getString(String key) async {
    final row = await (_db.select(
      _db.settings,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  Future<bool> getBool(String key, {required bool defaultValue}) async {
    final raw = await getString(key);
    if (raw == null) return defaultValue;
    return raw.toLowerCase() == 'true';
  }

  Future<int> getInt(String key, {required int defaultValue}) async {
    final raw = await getString(key);
    if (raw == null) return defaultValue;
    return int.tryParse(raw) ?? defaultValue;
  }

  Future<double> getDouble(String key, {required double defaultValue}) async {
    final raw = await getString(key);
    if (raw == null) return defaultValue;
    return double.tryParse(raw) ?? defaultValue;
  }

  Future<void> setString(String key, String value) async {
    await _db
        .into(_db.settings)
        .insertOnConflictUpdate(
          SettingsCompanion.insert(
            key: key,
            value: value,
            valueType: const Value('string'),
            updatedAt: _nowMs(),
          ),
        );
  }

  Future<void> setBool(String key, bool value) async {
    await _db
        .into(_db.settings)
        .insertOnConflictUpdate(
          SettingsCompanion.insert(
            key: key,
            value: value.toString(),
            valueType: const Value('bool'),
            updatedAt: _nowMs(),
          ),
        );
  }

  Future<void> setInt(String key, int value) async {
    await _db
        .into(_db.settings)
        .insertOnConflictUpdate(
          SettingsCompanion.insert(
            key: key,
            value: value.toString(),
            valueType: const Value('int'),
            updatedAt: _nowMs(),
          ),
        );
  }

  /// Provider aktif saat ini ('moviebox' bila belum diatur).
  Future<String> get activeProvider async {
    return (await getString('active_provider')) ?? 'moviebox';
  }

  /// Folder unduhan saat ini:
  /// - Desktop: nilai `download_dir` tersimpan atau `Documents/Unduhan Pilem`.
  /// - Android: nilai tersimpan bila absolut, atau folder privat aplikasi
  ///   (`Android/data/id.cndr.pilem/files/Downloads`) agar tidak terblokir
  ///   Scoped Storage Android 11–15.
  Future<String> get downloadDir async {
    final saved = await getString('download_dir');
    if (Platform.isAndroid) {
      if (saved != null && saved.isNotEmpty && p.isAbsolute(saved)) {
        return saved;
      }
      final baseDir =
          (await getExternalStorageDirectory()) ??
          await getApplicationDocumentsDirectory();
      return p.join(baseDir.path, 'Downloads');
    }
    return saved ?? defaultDownloadDir();
  }

  /// Tema aktif saat ini ('pilem' bila belum diatur).
  Future<String> get activeTheme async {
    return (await getString('active_theme')) ?? 'pilem';
  }
}

// ---------------------------------------------------------------------------
// Cache
// ---------------------------------------------------------------------------

/// Cache generik per namespace dengan TTL dinamis (schema.sql:
/// search 24 jam, detail 1–24 jam, stream 1 mnt–2 jam, caption 24 jam,
/// homepage 1 jam, poster 30 hari).
class CacheRepository {
  CacheRepository(this._db);

  final AppDatabase _db;

  /// Ambil payload cache (null bila tidak ada atau sudah kedaluwarsa).
  Future<String?> get(String namespace, String cacheKey) async {
    final row =
        await (_db.select(_db.cacheEntries)..where(
              (t) =>
                  t.namespace.equals(namespace) & t.cacheKey.equals(cacheKey),
            ))
            .getSingleOrNull();
    if (row == null) return null;
    if (row.expiresAt <= _nowMs()) return null;
    return row.payload;
  }

  /// Simpan payload dengan TTL. Menimpa entri (namespace, cacheKey) lama.
  Future<void> put(
    String namespace,
    String cacheKey,
    String payload, {
    required Duration ttl,
  }) async {
    final now = _nowMs();
    // Upsert pada kunci unik (namespace, cache_key) — bukan pada PK id.
    await _db
        .into(_db.cacheEntries)
        .insert(
          CacheEntriesCompanion.insert(
            namespace: namespace,
            cacheKey: cacheKey,
            payload: payload,
            createdAt: now,
            expiresAt: now + ttl.inMilliseconds,
          ),
          onConflict: DoUpdate(
            (_) => CacheEntriesCompanion(
              payload: Value(payload),
              createdAt: Value(now),
              expiresAt: Value(now + ttl.inMilliseconds),
            ),
            target: [_db.cacheEntries.namespace, _db.cacheEntries.cacheKey],
          ),
        );
  }

  /// Hapus semua entri kedaluwarsa.
  Future<int> purgeExpired() async {
    return (_db.delete(
      _db.cacheEntries,
    )..where((t) => t.expiresAt.isSmallerThanValue(_nowMs()))).go();
  }

  /// Hapus semua entri dalam satu namespace.
  Future<int> purgeNamespace(String namespace) async {
    return (_db.delete(
      _db.cacheEntries,
    )..where((t) => t.namespace.equals(namespace))).go();
  }

  /// Hapus paksa entri berumur > 7 hari (aturan purge otomatis, PRD §8).
  Future<int> purgeOlderThan7Days() async {
    final cutoff = _nowMs() - const Duration(days: 7).inMilliseconds;
    return (_db.delete(
      _db.cacheEntries,
    )..where((t) => t.createdAt.isSmallerThanValue(cutoff))).go();
  }

  /// Bersihkan seluruh cache.
  Future<int> purgeAll() async {
    return _db.delete(_db.cacheEntries).go();
  }
}
