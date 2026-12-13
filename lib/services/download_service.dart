/// Layanan unduhan M0 Pilem (PRD §5.4, architecture.md).
///
/// Unduh SATU file per tugas, satu aliran, lewat `dart:io` [HttpClient].
/// Tidak ada unduh batch, multi-segmen, atau DASH di M0.
///
/// Cara kerja singkat:
/// * [startDownload] memilih mirror `isDirect` dulu (fallback mirror lain
///   bila gagal), mengecek ruang disk, lalu menulis ke file `.part` +
///   `.part.json` berisi `{etag, lastModified, totalBytes, downloadedBytes,
///   url, headers}`.
/// * [pauseDownload] menghentikan aliran tapi mempertahankan `.part` +
///   `.part.json`; [resumeDownload] lanjut dari byte terakhir dengan header
///   `Range` + `If-None-Match`/`If-Modified-Since`. Bila server jawab 416
///   atau ETag berubah, parsial dibuang dan unduhan mulai ulang dari nol.
///   Bila server menolak Range (403/429), fallback ke aliran tunggal
///   (tanpa Range, timpa `.part` dari nol).
/// * [retryDownload] mencoba ulang otomatis maks. 4x dengan jeda
///   bertingkat (1, 2, 4, 8 detik).
/// * Tugas yang berstatus `downloading`/`paused` saat aplikasi mati TIDAK
///   dilanjutkan diam-diam: [listPendingDownloads] dipakai layar Unduhan
///   untuk menawarkannya ke pengguna.
///
/// Keterbatasan yang diketahui: cek ruang disk memakai `fsutil` (Windows
/// saja); di luar Windows hasilnya tidak diketahui dan unduhan tetap jalan
/// tanpa diblokir. Kolom `attempt`/`etag`/`last_modified` di tabel
/// `downloads` kini ditulis lewat [DownloadsRepository.updateMeta]
/// (ditambahkan saat integrasi M0) setiap kali state resume ditulis dan
/// setiap percobaan ulang dimulai.
library;

// ignore_for_file: prefer_initializing_formals — nama parameter publik
// (`downloads`/`settings`) dipertahankan untuk pemanggil & tes; field
// privat tidak bisa jadi initializing formal bernama sama dari luar.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../data/app_database.dart';
import '../data/repositories.dart';
import '../models/catalog.dart';

/// Provider layanan unduhan tunggal aplikasi.
final downloadServiceProvider = Provider<DownloadService>((ref) {
  final service = DownloadService(
    downloads: ref.watch(downloadsRepositoryProvider),
    settings: ref.watch(settingsRepositoryProvider),
  );
  ref.onDispose(service.dispose);
  return service;
});

/// Daftar tugas unduhan (terbaru dulu). Layar Unduhan me-`invalidate`
/// provider ini berkala + setelah tiap aksi agar progres tampil segar.
final downloadsProvider = FutureProvider<List<Download>>((ref) async {
  return ref.watch(downloadsRepositoryProvider).listDownloads();
});

/// Progres langsung satu tugas unduhan (di-push berkala saat mengunduh).
class DownloadProgress {
  const DownloadProgress({
    required this.id,
    required this.downloadedBytes,
    required this.totalBytes,
    required this.bytesPerSecond,
    required this.eta,
  });

  /// Id baris `downloads`.
  final int id;

  /// Byte yang sudah tertulis ke `.part`.
  final int downloadedBytes;

  /// Total byte bila diketahui (null bila server tidak memberi tahu).
  final int? totalBytes;

  /// Kecepatan saat ini (byte/detik).
  final int bytesPerSecond;

  /// Perkiraan sisa waktu (null bila kecepatan/total tidak diketahui).
  final Duration? eta;

  /// Progres 0.0–1.0 (0 bila total tidak diketahui).
  double get progress {
    if (totalBytes == null || totalBytes! <= 0) return 0;
    return (downloadedBytes / totalBytes!).clamp(0.0, 1.0);
  }
}

/// Format ukuran byte jadi teks ramah, mis. `1,5 MB`.
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final text = value >= 100
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(1);
  return '$text ${units[unit]}';
}

/// Isi file `.part.json` — state resume yang bertahan antar sesi aplikasi.
class _ResumeState {
  const _ResumeState({
    required this.url,
    required this.headers,
    this.etag,
    this.lastModified,
    this.totalBytes,
    required this.downloadedBytes,
  });

  factory _ResumeState.fromJson(Map<String, dynamic> json) {
    final rawHeaders = json['headers'];
    return _ResumeState(
      url: json['url'] as String? ?? '',
      headers: rawHeaders is Map
          ? rawHeaders.map(
              (key, value) => MapEntry(key.toString(), value.toString()),
            )
          : const {},
      etag: json['etag'] as String?,
      lastModified: json['lastModified'] as String?,
      totalBytes: (json['totalBytes'] as num?)?.toInt(),
      downloadedBytes: (json['downloadedBytes'] as num?)?.toInt() ?? 0,
    );
  }

  final String url;
  final Map<String, String> headers;
  final String? etag;
  final String? lastModified;
  final int? totalBytes;
  final int downloadedBytes;

  Map<String, dynamic> toJson() => {
    'etag': etag,
    'lastModified': lastModified,
    'totalBytes': totalBytes,
    'downloadedBytes': downloadedBytes,
    'url': url,
    'headers': headers,
  };
}

enum _MirrorOutcome {
  completed,
  paused,
  cancelled,
  failed,
  rangeRejected,
  restartNeeded,
}

/// Hasil satu percobaan unduh dari satu mirror.
class _MirrorResult {
  const _MirrorResult(this.outcome)
    : errorCode = null,
      errorMessage = null;

  const _MirrorResult.failed(this.errorCode, this.errorMessage)
    : outcome = _MirrorOutcome.failed;

  final _MirrorOutcome outcome;

  /// Kode galat untuk kolom `error_code` (mis. `http_403`, `network`).
  final String? errorCode;

  /// Pesan ramah Bahasa Indonesia untuk pengguna.
  final String? errorMessage;
}

/// Unduhan yang sedang berjalan (dipakai pause/cancel dari luar loop).
class _ActiveDownload {
  HttpClient? client;
  bool pauseRequested = false;
  bool cancelRequested = false;
  bool deleteFileOnCancel = false;
}

/// Info tugas yang hanya ada di memori layanan (URL/mirror tidak disimpan
/// di tabel `downloads`; setelah restart aplikasi info ini dibangun ulang
/// dari `.part.json`).
class _DownloadMeta {
  const _DownloadMeta({
    required this.release,
    required this.title,
    required this.subjectId,
    this.releaseYear,
    this.seasonNumber,
    this.episodeNumber,
  });

  final Release release;
  final String title;
  final String subjectId;
  final int? releaseYear;
  final int? seasonNumber;
  final int? episodeNumber;
}

/// Layanan unduhan M0: satu file per tugas, satu aliran.
class DownloadService {
  DownloadService({
    required DownloadsRepository downloads,
    required SettingsRepository settings,
    this.retryDelays = defaultRetryDelays,
    HttpClient Function()? httpClientFactory,
  }) : _downloads = downloads,
       _settings = settings,
       _httpClientFactory = httpClientFactory ?? HttpClient.new;

  /// Jumlah percobaan ulang otomatis (di luar percobaan pertama).
  static const int maxRetries = 4;

  /// Jeda bertingkat antar percobaan ulang: 1, 2, 4, 8 detik (PRD §5.4).
  static const List<Duration> defaultRetryDelays = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
  ];

  final DownloadsRepository _downloads;
  final SettingsRepository _settings;
  final List<Duration> retryDelays;
  final HttpClient Function() _httpClientFactory;

  final _progressController = StreamController<DownloadProgress>.broadcast();
  final _changesController = StreamController<void>.broadcast();
  final Map<int, _ActiveDownload> _active = {};
  final Map<int, _DownloadMeta> _meta = {};
  final Map<int, int> _attempts = {};
  final Map<int, Completer<void>> _doneCompleters = {};
  bool _disposed = false;

  /// Progres langsung tiap tugas (UI berlangganan untuk kecepatan + ETA).
  Stream<DownloadProgress> get progressStream => _progressController.stream;

  /// Diberi sinyal tiap kali status/progres tugas berubah (untuk refresh UI).
  Stream<void> get changes => _changesController.stream;

  /// Apakah tugas [id] sedang berjalan (termasuk jeda antar percobaan ulang).
  bool isDownloading(int id) => _active.containsKey(id);

  /// Jumlah percobaan yang sudah dipakai tugas [id] (0 = percobaan pertama).
  int attemptCount(int id) => _attempts[id] ?? 0;

  /// Future yang selesai saat tugas [id] mencapai status akhir (selesai,
  /// dijeda, dibatalkan, atau gagal setelah semua percobaan ulang).
  /// Dipakai tes; UI memakai [progressStream] + [downloadsProvider].
  Future<void> waitUntilDone(int id) {
    final completer = _doneCompleters[id];
    if (completer == null) return Future.value();
    return completer.future;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final active in _active.values) {
      active.client?.close(force: true);
    }
    _active.clear();
    _progressController.close();
    _changesController.close();
  }

  // -------------------------------------------------------------------------
  // Nama file
  // -------------------------------------------------------------------------

  /// Sanitasi nama file agar aman di Windows: karakter `<>:"/\|?*` dan
  /// karakter kontrol diganti `-`, spasi ganda dirapikan, titik/spasi di
  /// ujung dibuang.
  static String sanitizeFileName(String name) {
    var out = name.replaceAll(RegExp('[<>:"/\\\\|?*\\x00-\\x1F]'), '-');
    out = out.replaceAll(RegExp(r'\s+'), ' ').trim();
    out = out.replaceAll(RegExp(r'[. ]+$'), '');
    if (out.isEmpty) return 'Tanpa Judul';
    return out;
  }

  /// Nama file rapi: `Judul (Tahun).mp4` untuk film,
  /// `Judul - S01E02.mp4` untuk episode serial.
  static String buildFileName({
    required String title,
    int? releaseYear,
    int? seasonNumber,
    int? episodeNumber,
  }) {
    final clean = sanitizeFileName(title);
    final base = seasonNumber != null && episodeNumber != null
        ? '$clean - S${seasonNumber.toString().padLeft(2, '0')}'
              'E${episodeNumber.toString().padLeft(2, '0')}'
        : releaseYear != null
        ? '$clean ($releaseYear)'
        : clean;
    return '$base.mp4';
  }

  // -------------------------------------------------------------------------
  // Ruang disk (Windows: fsutil; di luar Windows tidak bisa dicek)
  // -------------------------------------------------------------------------

  /// Ruang kosong (byte) di drive folder [path], atau null bila tidak
  /// bisa dicek (bukan Windows / `fsutil` gagal / hasil tak terurai).
  /// null berarti "tidak diketahui" — pemanggil TIDAK boleh memblokir.
  Future<int?> freeDiskSpaceBytes(String path) async {
    if (!Platform.isWindows) return null;
    try {
      final drive = p.rootPrefix(path);
      final target = drive.isEmpty ? path : drive;
      final result = await Process.run('fsutil', [
        'volume',
        'diskfree',
        target,
      ]);
      final output = '${result.stdout}\n${result.stderr}';
      final match =
          RegExp(
            r'Total # of free bytes\s*:\s*([\d.,]+)',
          ).firstMatch(output) ??
          RegExp(
            r'free bytes\s*:\s*([\d.,]+)',
            caseSensitive: false,
          ).firstMatch(output);
      if (match == null) return null;
      final digits = match.group(1)!.replaceAll(RegExp(r'[^0-9]'), '');
      return int.tryParse(digits);
    } catch (_) {
      return null;
    }
  }

  // -------------------------------------------------------------------------
  // Mulai unduh
  // -------------------------------------------------------------------------

  /// Mulai unduh satu [release] dengan judul tampil [title].
  ///
  /// Mengembalikan id tugas di tabel `downloads`; unduhannya sendiri
  /// berjalan di latar (pantau lewat [progressStream]/[downloadsProvider]
  /// atau tunggu dengan [waitUntilDone]).
  ///
  /// Melempar [ProviderException] bila: rilis DASH (belum didukung M0),
  /// tidak ada mirror, atau ruang disk diketahui kurang dari ukuran file.
  Future<int> startDownload(
    Release release,
    String title, {
    String? subjectId,
    int? releaseYear,
    int? seasonNumber,
    int? episodeNumber,
  }) async {
    if (release.isDash) {
      throw ProviderException(
        providerKey: release.provider,
        userMessage:
            'Unduhan stream adaptif (DASH/HLS) belum didukung, '
            'silakan putar saja.',
      );
    }
    final mirrors = _orderedMirrors(release);
    if (mirrors.isEmpty) {
      throw ProviderException(
        providerKey: release.provider,
        userMessage: 'Tidak ada tautan unduhan untuk judul ini.',
      );
    }
    final season = seasonNumber ?? release.seasonNumber;
    final episode = episodeNumber ?? release.episodeNumber;
    final fileName = buildFileName(
      title: title,
      releaseYear: releaseYear,
      seasonNumber: season,
      episodeNumber: episode,
    );
    final dir = await _settings.downloadDir;
    await Directory(dir).create(recursive: true);
    final destination = p.join(dir, fileName);
    final tempPath = '$destination.part';

    final total = release.sizeBytes;
    if (total != null) {
      final free = await freeDiskSpaceBytes(dir);
      if (free != null && free < total) {
        throw ProviderException(
          providerKey: release.provider,
          userMessage:
              'Ruang disk tidak cukup untuk mengunduh "$title" '
              '(butuh ${formatBytes(total)}, tersedia ${formatBytes(free)}). '
              'Kosongkan ruang lalu coba lagi.',
        );
      }
    }

    final id = await _downloads.createTask(
      provider: release.provider,
      subjectId: subjectId ?? release.resourceId ?? '',
      title: title,
      filename: fileName,
      destinationPath: destination,
      tempPath: tempPath,
      totalBytes: total,
    );
    _meta[id] = _DownloadMeta(
      release: release,
      title: title,
      subjectId: subjectId ?? release.resourceId ?? '',
      releaseYear: releaseYear,
      seasonNumber: season,
      episodeNumber: episode,
    );
    _attempts[id] = 0;
    _doneCompleters[id] = Completer<void>();
    _notifyChanges();
    unawaited(_runWithRetries(id));
    return id;
  }

  /// Tugas yang tertunda dari sesi sebelumnya (status `downloading` atau
  /// `paused` saat aplikasi mati). TIDAK dilanjutkan otomatis — layar
  /// Unduhan menawarkannya ke pengguna, yang memilih [resumeDownload].
  Future<List<Download>> listPendingDownloads() async {
    final all = await _downloads.listDownloads();
    return all
        .where(
          (task) =>
              task.status == DownloadStatus.downloading ||
              task.status == DownloadStatus.paused,
        )
        .toList();
  }

  // -------------------------------------------------------------------------
  // Jeda / lanjut / batal / coba lagi / hapus
  // -------------------------------------------------------------------------

  /// Jeda unduhan: hentikan aliran, pertahankan `.part` + `.part.json`,
  /// status jadi `paused`.
  Future<void> pauseDownload(int id) async {
    final active = _active[id];
    if (active != null) {
      active.pauseRequested = true;
      active.client?.close(force: true);
      return;
    }
    final task = await _downloads.getDownload(id);
    if (task != null &&
        (task.status == DownloadStatus.downloading ||
            task.status == DownloadStatus.queued)) {
      await _downloads.updateStatus(id, DownloadStatus.paused);
      _notifyChanges();
    }
  }

  /// Lanjutkan unduhan yang dijeda/gagal/dibatalkan dari byte terakhir.
  /// Bila info mirror sudah tidak ada di memori (aplikasi sempat restart),
  /// URL + header dibangun ulang dari `.part.json`.
  Future<void> resumeDownload(int id) async {
    final task = await _downloads.getDownload(id);
    if (task == null) {
      throw ProviderException(
        providerKey: 'pilem',
        userMessage: 'Unduhan tidak ditemukan.',
      );
    }
    if (task.status == DownloadStatus.completed) return;
    if (_active.containsKey(id)) return;
    if (!_meta.containsKey(id)) {
      final resume = await _readResumeState(task.tempPath);
      if (resume == null || resume.url.isEmpty) {
        throw ProviderException(
          providerKey: task.provider,
          userMessage:
              'File lanjutan tidak ditemukan. Mulai unduhan baru dari '
              'layar Detail.',
        );
      }
      _meta[id] = _DownloadMeta(
        release: Release(
          provider: task.provider,
          filename: task.filename,
          mirrors: [
            Mirror(
              label: 'Lanjutan',
              resolverUrl: resume.url,
              isDirect: true,
              headers: resume.headers,
            ),
          ],
        ),
        title: task.title,
        subjectId: task.subjectId,
      );
    }
    _attempts[id] = 0;
    _doneCompleters[id] = Completer<void>();
    unawaited(_runWithRetries(id));
  }

  /// Batalkan unduhan. `.part` (+ `.part.json`) hanya dihapus bila
  /// [deleteFile] true; bila false, parsial tetap ada dan tugas bisa
  /// dilanjutkan lagi lewat [resumeDownload]. Status jadi `cancelled`.
  Future<void> cancelDownload(int id, {bool deleteFile = false}) async {
    final active = _active[id];
    if (active != null) {
      active.cancelRequested = true;
      active.deleteFileOnCancel = deleteFile;
      active.client?.close(force: true);
      return;
    }
    await _finishCancel(id, deleteFile: deleteFile);
  }

  /// Coba ulang unduhan gagal (atau yang dibatalkan). Jumlah percobaan
  /// di-reset sehingga mendapat jatah 4x lagi.
  Future<void> retryDownload(int id) async {
    final task = await _downloads.getDownload(id);
    if (task == null) {
      throw ProviderException(
        providerKey: 'pilem',
        userMessage: 'Unduhan tidak ditemukan.',
      );
    }
    if (task.status == DownloadStatus.completed) return;
    if (_active.containsKey(id)) return;
    if (!_meta.containsKey(id)) {
      // Bangun ulang info mirror dari .part.json seperti resume.
      await resumeDownload(id);
      return;
    }
    _attempts[id] = 0;
    _doneCompleters[id] = Completer<void>();
    unawaited(_runWithRetries(id));
  }

  /// Hapus tugas unduhan dari daftar. Bila [deleteFiles] true (default),
  /// file `.part`, `.part.json`, dan file final (bila sudah selesai) ikut
  /// dihapus dari disk.
  Future<void> deleteDownload(int id, {bool deleteFiles = true}) async {
    final active = _active[id];
    if (active != null) {
      active.cancelRequested = true;
      active.deleteFileOnCancel = deleteFiles;
      active.client?.close(force: true);
    }
    final task = await _downloads.getDownload(id);
    if (task != null && deleteFiles) {
      await _deleteFileIfExists(task.tempPath);
      await _deleteFileIfExists('${task.tempPath}.json');
      await _deleteFileIfExists(task.destinationPath);
    }
    await _downloads.deleteTask(id);
    _meta.remove(id);
    _attempts.remove(id);
    _notifyChanges();
  }

  // -------------------------------------------------------------------------
  // Mesin unduh (percobaan ulang + failover mirror)
  // -------------------------------------------------------------------------

  Future<void> _runWithRetries(int id) async {
    if (_active.containsKey(id)) return;
    _active[id] = _ActiveDownload();
    try {
      var attempt = 0;
      while (true) {
        _attempts[id] = attempt;
        // Simpan jumlah percobaan ke DB (bukan hanya memori layanan).
        await _downloads.updateMeta(id, attempt: attempt);
        final result = await _runOnce(id);
        if (result.outcome == _MirrorOutcome.completed ||
            result.outcome == _MirrorOutcome.paused ||
            result.outcome == _MirrorOutcome.cancelled) {
          return;
        }
        // Gagal: coba ulang maks. maxRetries kali, jeda bertingkat.
        if (attempt >= maxRetries) {
          await _downloads.updateStatus(
            id,
            DownloadStatus.failed,
            errorCode: result.errorCode ?? 'unknown',
            errorMessage:
                result.errorMessage ?? 'Unduhan gagal. Coba lagi.',
          );
          _notifyChanges();
          return;
        }
        final delay = retryDelays[attempt < retryDelays.length
            ? attempt
            : retryDelays.length - 1];
        await Future<void>.delayed(delay);
        final active = _active[id];
        if (active?.pauseRequested == true) {
          await _markPaused(id);
          return;
        }
        if (active?.cancelRequested == true) {
          await _finishCancel(
            id,
            deleteFile: active?.deleteFileOnCancel ?? false,
          );
          return;
        }
        attempt++;
      }
    } finally {
      _active.remove(id);
      _completeDone(id);
    }
  }

  /// Satu percobaan unduh: coba tiap mirror berurutan sampai satu berhasil.
  /// Gagal di sini TIDAK langsung menandai `failed` di DB — penanda status
  /// gagal hanya dilakukan [_runWithRetries] setelah semua percobaan ulang
  /// habis, supaya layar tidak berkedip "Gagal" di antara percobaan.
  Future<_MirrorResult> _runOnce(int id) async {
    final task = await _downloads.getDownload(id);
    if (task == null) {
      return const _MirrorResult.failed(
        'unknown',
        'Unduhan tidak ditemukan.',
      );
    }
    final active = _active[id];
    if (active?.pauseRequested == true) {
      await _markPaused(id);
      return const _MirrorResult(_MirrorOutcome.paused);
    }
    if (active?.cancelRequested == true) {
      await _finishCancel(
        id,
        deleteFile: active?.deleteFileOnCancel ?? false,
      );
      return const _MirrorResult(_MirrorOutcome.cancelled);
    }
    await _downloads.updateStatus(id, DownloadStatus.downloading);
    _notifyChanges();

    var mirrors = <Mirror>[];
    final meta = _meta[id];
    if (meta != null) {
      mirrors = _orderedMirrors(meta.release);
    } else {
      final resume = await _readResumeState(task.tempPath);
      if (resume != null && resume.url.isNotEmpty) {
        mirrors = [
          Mirror(
            label: 'Lanjutan',
            resolverUrl: resume.url,
            isDirect: true,
            headers: resume.headers,
          ),
        ];
      }
    }
    if (mirrors.isEmpty) {
      return const _MirrorResult.failed(
        'no_mirror',
        'Tidak ada tautan unduhan untuk judul ini.',
      );
    }

    _MirrorResult? lastFailure;
    for (final mirror in mirrors) {
      if (_active[id]?.pauseRequested == true) {
        await _markPaused(id);
        return const _MirrorResult(_MirrorOutcome.paused);
      }
      if (_active[id]?.cancelRequested == true) {
        await _finishCancel(
          id,
          deleteFile: _active[id]?.deleteFileOnCancel ?? false,
        );
        return const _MirrorResult(_MirrorOutcome.cancelled);
      }
      var result = await _downloadFromMirror(
        id,
        task,
        mirror,
        allowRange: true,
      );
      if (result.outcome == _MirrorOutcome.rangeRejected ||
          result.outcome == _MirrorOutcome.restartNeeded) {
        // Server menolak Range / file remote berubah: fallback aliran
        // tunggal tanpa Range, timpa .part dari nol.
        result = await _downloadFromMirror(
          id,
          task,
          mirror,
          allowRange: false,
        );
      }
      switch (result.outcome) {
        case _MirrorOutcome.completed:
          return result;
        case _MirrorOutcome.paused:
          // Status dijeda ditulis di sini (bukan di _downloadFromMirror)
          // supaya waitUntilDone tidak selesai sebelum status tersimpan.
          await _markPaused(id);
          return result;
        case _MirrorOutcome.cancelled:
          await _finishCancel(
            id,
            deleteFile: _active[id]?.deleteFileOnCancel ?? false,
          );
          return result;
        case _MirrorOutcome.failed:
        case _MirrorOutcome.rangeRejected:
        case _MirrorOutcome.restartNeeded:
          lastFailure = result.outcome == _MirrorOutcome.failed
              ? result
              : const _MirrorResult.failed(
                  'network',
                  'Koneksi ke server terputus. Coba lagi.',
                );
      }
    }
    return lastFailure ??
        const _MirrorResult.failed(
          'unknown',
          'Unduhan gagal karena galat tak dikenal. Coba lagi.',
        );
  }

  /// Unduh dari satu mirror. [allowRange] false berarti aliran tunggal
  /// dari nol (fallback bila server menolak Range).
  Future<_MirrorResult> _downloadFromMirror(
    int id,
    Download task,
    Mirror mirror, {
    required bool allowRange,
  }) async {
    final uri = Uri.tryParse(mirror.resolverUrl);
    if (uri == null || !uri.hasScheme) {
      return const _MirrorResult.failed(
        'network',
        'Tautan unduhan tidak valid.',
      );
    }
    final active = _active[id];
    final tempFile = File(task.tempPath);
    final resume = await _readResumeState(task.tempPath);
    var downloaded = 0;
    if (allowRange && await tempFile.exists()) {
      downloaded = await tempFile.length();
    }
    if (!allowRange || downloaded == 0) downloaded = 0;

    final client = _httpClientFactory();
    if (active != null) active.client = client;
    IOSink? sink;
    // Nilai resume terbaru (diperbarui begitu header respons dibaca).
    // Dipakai jalur catch (mis. jeda via client.close) supaya .part.json
    // tidak kehilangan ETag/Last-Modified yang sudah diketahui.
    var currentEtag = resume?.etag;
    var currentLastModified = resume?.lastModified;
    var currentTotal = resume?.totalBytes;
    try {
      final request = await client.getUrl(uri);
      try {
        mirror.headers.forEach(request.headers.set);
      } catch (_) {
        // Header mirror yang tidak valid diabaikan; unduhan tetap jalan.
      }
      if (allowRange && downloaded > 0) {
        request.headers.set('Range', 'bytes=$downloaded-');
        if (resume?.etag != null) {
          request.headers.set('If-None-Match', resume!.etag!);
        }
        if (resume?.lastModified != null) {
          request.headers.set(
            'If-Modified-Since',
            resume!.lastModified!,
          );
        }
      }
      final response = await request.close();
      final status = response.statusCode;

      if (status == 416) {
        // Byte yang diminta sudah di luar file remote: buang parsial.
        await _deletePartial(task);
        return const _MirrorResult(_MirrorOutcome.restartNeeded);
      }
      if ((status == 403 || status == 429) &&
          allowRange &&
          downloaded > 0) {
        // Server menolak Range: pemanggil fallback ke aliran tunggal.
        return const _MirrorResult(_MirrorOutcome.rangeRejected);
      }
      if (status >= 400) {
        final mapped = _mapError(
          HttpException('HTTP $status'),
          statusCode: status,
        );
        return _MirrorResult.failed(mapped.code, mapped.message);
      }
      if (status == 200 && downloaded > 0) {
        // Server mengabaikan Range dan mengirim ulang penuh: mulai dari nol.
        downloaded = 0;
      }
      if (status == 206 && resume?.etag != null) {
        final remoteEtag = response.headers.value('etag');
        if (remoteEtag != null && remoteEtag != resume!.etag) {
          // File remote berubah sejak jeda: buang parsial, mulai ulang.
          await _deletePartial(task);
          return const _MirrorResult(_MirrorOutcome.restartNeeded);
        }
      }

      final contentLength = response.contentLength;
      final int? total;
      if (contentLength >= 0) {
        total = status == 206 ? downloaded + contentLength : contentLength;
      } else {
        total = resume?.totalBytes ?? task.totalBytes;
      }
      final etag = response.headers.value('etag') ?? resume?.etag;
      final lastModified =
          response.headers.value('last-modified') ?? resume?.lastModified;
      currentEtag = etag;
      currentLastModified = lastModified;
      currentTotal = total;

      final fileSink = tempFile.openWrite(
        mode: downloaded > 0 ? FileMode.append : FileMode.write,
      );
      sink = fileSink;
      await _writeResumeState(
        task,
        mirror.resolverUrl,
        mirror.headers,
        etag,
        lastModified,
        total,
        downloaded,
      );

      var bytesPerSecond = 0;
      var windowBytes = 0;
      var windowStart = DateTime.now();
      var lastDbUpdate = DateTime.now();
      await for (final chunk in response) {
        if (active?.pauseRequested == true) {
          await fileSink.close();
          sink = null;
          await _writeResumeState(
            task,
            mirror.resolverUrl,
            mirror.headers,
            etag,
            lastModified,
            total,
            downloaded,
          );
          return const _MirrorResult(_MirrorOutcome.paused);
        }
        if (active?.cancelRequested == true) {
          await fileSink.close();
          sink = null;
          return const _MirrorResult(_MirrorOutcome.cancelled);
        }
        fileSink.add(chunk);
        downloaded += chunk.length;
        windowBytes += chunk.length;
        final now = DateTime.now();
        final windowElapsed = now.difference(windowStart).inMilliseconds;
        if (windowElapsed >= 500) {
          bytesPerSecond = windowElapsed > 0
              ? windowBytes * 1000 ~/ windowElapsed
              : 0;
          final eta = total != null && bytesPerSecond > 0
              ? Duration(seconds: (total - downloaded) ~/ bytesPerSecond)
              : null;
          _emitProgress(id, downloaded, total, bytesPerSecond, eta);
          windowBytes = 0;
          windowStart = now;
        }
        if (now.difference(lastDbUpdate) >=
            const Duration(milliseconds: 500)) {
          await _downloads.updateProgress(
            id,
            progress: total != null && total > 0
                ? downloaded / total
                : 0,
            downloadedBytes: downloaded,
            totalBytes: total,
            bytesPerSecond: bytesPerSecond,
          );
          await _writeResumeState(
            task,
            mirror.resolverUrl,
            mirror.headers,
            etag,
            lastModified,
            total,
            downloaded,
          );
          lastDbUpdate = now;
        }
      }
      if (active?.pauseRequested == true) {
        await _writeResumeState(
          task,
          mirror.resolverUrl,
          mirror.headers,
          etag,
          lastModified,
          total,
          downloaded,
        );
        return const _MirrorResult(_MirrorOutcome.paused);
      }
      if (active?.cancelRequested == true) {
        return const _MirrorResult(_MirrorOutcome.cancelled);
      }
      if (total != null && downloaded < total) {
        return const _MirrorResult.failed(
          'network',
          'Unduhan terputus sebelum selesai. Coba lagi.',
        );
      }

      await fileSink.close();
      sink = null;
      final destination = File(task.destinationPath);
      if (await destination.exists()) await destination.delete();
      await tempFile.rename(task.destinationPath);
      await _deleteResumeState(task);
      await _downloads.updateProgress(
        id,
        progress: 1,
        downloadedBytes: downloaded,
        totalBytes: total ?? downloaded,
        bytesPerSecond: 0,
      );
      await _downloads.updateStatus(id, DownloadStatus.completed);
      _emitProgress(id, downloaded, total ?? downloaded, 0, null);
      _notifyChanges();
      return const _MirrorResult(_MirrorOutcome.completed);
    } on Object catch (error) {
      if (active?.pauseRequested == true) {
        await _writeResumeState(
          task,
          mirror.resolverUrl,
          mirror.headers,
          currentEtag,
          currentLastModified,
          currentTotal,
          downloaded,
        );
        return const _MirrorResult(_MirrorOutcome.paused);
      }
      if (active?.cancelRequested == true) {
        return const _MirrorResult(_MirrorOutcome.cancelled);
      }
      final mapped = _mapError(error);
      return _MirrorResult.failed(mapped.code, mapped.message);
    } finally {
      await sink?.close();
      client.close();
      if (active != null && identical(active.client, client)) {
        active.client = null;
      }
    }
  }

  // -------------------------------------------------------------------------
  // Pembantu internal
  // -------------------------------------------------------------------------

  /// Mirror `isDirect` dulu, baru mirror lain (failover).
  List<Mirror> _orderedMirrors(Release release) {
    final direct = release.mirrors.where((m) => m.isDirect).toList();
    final rest = release.mirrors.where((m) => !m.isDirect).toList();
    return [...direct, ...rest];
  }

  Future<void> _markPaused(int id) async {
    await _downloads.updateStatus(id, DownloadStatus.paused);
    _notifyChanges();
  }

  Future<void> _finishCancel(int id, {required bool deleteFile}) async {
    final task = await _downloads.getDownload(id);
    if (task != null && deleteFile) {
      await _deletePartial(task);
    }
    await _downloads.updateStatus(id, DownloadStatus.cancelled);
    _notifyChanges();
  }

  Future<void> _deletePartial(Download task) async {
    await _deleteFileIfExists(task.tempPath);
    await _deleteResumeState(task);
  }

  Future<void> _deleteResumeState(Download task) async {
    await _deleteFileIfExists('${task.tempPath}.json');
  }

  Future<void> _deleteFileIfExists(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // File sudah tidak ada / terkunci: bukan galat fatal.
    }
  }

  Future<_ResumeState?> _readResumeState(String tempPath) async {
    try {
      final file = File('$tempPath.json');
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return null;
      return _ResumeState.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeResumeState(
    Download task,
    String url,
    Map<String, String> headers,
    String? etag,
    String? lastModified,
    int? totalBytes,
    int downloadedBytes,
  ) async {
    try {
      final state = _ResumeState(
        url: url,
        headers: headers,
        etag: etag,
        lastModified: lastModified,
        totalBytes: totalBytes,
        downloadedBytes: downloadedBytes,
      );
      await File(
        '${task.tempPath}.json',
      ).writeAsString(jsonEncode(state.toJson()));
      // Simpan ETag/Last-Modified ke DB juga (bukan hanya `.part.json`).
      await _downloads.updateMeta(
        task.id,
        etag: etag,
        lastModified: lastModified,
      );
    } catch (_) {
      // Gagal menulis state resume bukan galat fatal; unduhan tetap jalan.
    }
  }

  void _emitProgress(
    int id,
    int downloaded,
    int? total,
    int bytesPerSecond,
    Duration? eta,
  ) {
    if (_progressController.isClosed) return;
    _progressController.add(
      DownloadProgress(
        id: id,
        downloadedBytes: downloaded,
        totalBytes: total,
        bytesPerSecond: bytesPerSecond,
        eta: eta,
      ),
    );
  }

  void _notifyChanges() {
    if (!_changesController.isClosed) _changesController.add(null);
  }

  void _completeDone(int id) {
    final completer = _doneCompleters[id];
    if (completer != null && !completer.isCompleted) completer.complete();
  }

  /// Petakan galat teknis ke kode + pesan ramah Bahasa Indonesia.
  ({String code, String message}) _mapError(
    Object error, {
    int? statusCode,
  }) {
    if (statusCode == 403) {
      return (
        code: 'http_403',
        message:
            'Tautan unduhan kedaluwarsa atau ditolak server. Segarkan daftar '
            'stream lalu coba lagi.',
      );
    }
    if (statusCode == 429) {
      return (
        code: 'http_429',
        message: 'Server sedang sibuk, coba lagi sebentar lagi.',
      );
    }
    if (statusCode != null && statusCode >= 400) {
      return (
        code: 'http_$statusCode',
        message:
            'Server mengembalikan galat $statusCode. Coba lagi sebentar lagi.',
      );
    }
    if (error is SocketException || error is HttpException) {
      return (
        code: 'network',
        message:
            'Tidak ada koneksi internet atau koneksi terputus. Periksa '
            'jaringan lalu coba lagi.',
      );
    }
    if (error is TimeoutException) {
      return (
        code: 'network',
        message: 'Koneksi ke server kehabisan waktu. Coba lagi.',
      );
    }
    if (error is FileSystemException) {
      final message = error.message.toLowerCase();
      if (message.contains('no space') || message.contains('disk full')) {
        return (
          code: 'disk_penuh',
          message: 'Ruang disk penuh. Kosongkan ruang lalu coba lagi.',
        );
      }
      return (
        code: 'file',
        message:
            'Gagal menulis file unduhan. Periksa folder tujuan lalu coba lagi.',
      );
    }
    return (
      code: 'unknown',
      message: 'Unduhan gagal karena galat tak dikenal. Coba lagi.',
    );
  }
}
