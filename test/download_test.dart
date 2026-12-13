/// Tes unit layanan unduhan M0 (PRD §5.4).
///
/// Semua tes memakai server HTTP lokal (dart:io HttpServer di 127.0.0.1)
/// yang menyajikan byte + dukungan Range — TIDAK ada panggilan jaringan luar.
library;
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pilem/data/app_database.dart';
import 'package:pilem/data/repositories.dart';
import 'package:pilem/models/catalog.dart';
import 'package:pilem/services/download_service.dart';
import 'package:sqlite3/open.dart';

Future<AppDatabase> _openTestDb() async {
  final db = AppDatabase.forTest(NativeDatabase.memory());
  await db.customSelect('SELECT 1').get();
  return db;
}

/// Byte deterministis: pola 0..255 berulang, mudah diverifikasi.
Uint8List _testData(int size) {
  return Uint8List.fromList(List<int>.generate(size, (i) => i % 256));
}

/// Status server lokal yang bisa diubah antar langkah tes (ubah ETag,
/// tolak Range, gagal N kali, dst).
class _ServerState {
  _ServerState(this.data);

  final Uint8List data;
  String etag = 'v1';
  bool rejectRange = false;
  int failTimes = 0;
  int failStatus = 500;
  int hits = 0;
  int bytesServed = 0;
  int rangeRequests = 0;

  /// Berapa kali server menjawab 206 Partial Content.
  int partialResponses = 0;

  /// Berapa kali server menjawab 200 penuh untuk permintaan ber-Range
  /// (tanda file remote berubah / Range diabaikan).
  int fullAfterRange = 0;
  Duration chunkDelay = Duration.zero;

  Future<void> handle(HttpRequest request) async {
    hits++;
    final response = request.response;
    try {
      if (failTimes > 0 && hits <= failTimes) {
        response.statusCode = failStatus;
        await response.close();
        return;
      }
      final rangeHeader = request.headers.value('range');
      final ifNoneMatch = request.headers.value('if-none-match');
      if (rangeHeader != null) rangeRequests++;
      if (rejectRange && rangeHeader != null) {
        response.statusCode = 403;
        await response.close();
        return;
      }
      var start = 0;
      var partial = false;
      if (rangeHeader != null) {
        final match = RegExp(r'bytes=(\d+)-').firstMatch(rangeHeader);
        start = match == null ? 0 : int.parse(match.group(1)!);
        if (start >= data.length) {
          response.statusCode = 416;
          response.headers.set('content-range', 'bytes */${data.length}');
          await response.close();
          return;
        }
        if (ifNoneMatch != null && ifNoneMatch != etag) {
          // File remote berubah sejak jeda: kirim ulang penuh.
          fullAfterRange++;
          start = 0;
        } else {
          partial = true;
        }
      }
      final body = data.sublist(start);
      response.statusCode = partial ? 206 : 200;
      if (partial) partialResponses++;
      response.headers.set('content-length', body.length.toString());
      response.headers.set('etag', etag);
      response.headers.set('accept-ranges', 'bytes');
      if (partial) {
        response.headers.set(
          'content-range',
          'bytes $start-${data.length - 1}/${data.length}',
        );
      }
      const chunkSize = 16384;
      for (var offset = 0; offset < body.length; offset += chunkSize) {
        final end = (offset + chunkSize).clamp(0, body.length);
        final chunk = body.sublist(offset, end);
        response.add(chunk);
        bytesServed += chunk.length;
        await response.flush();
        if (chunkDelay > Duration.zero) {
          await Future<void>.delayed(chunkDelay);
        }
      }
      await response.close();
    } catch (_) {
      // Klien menutup koneksi (mis. jeda di tengah unduh): abaikan.
      try {
        await response.close();
      } catch (_) {}
    }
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
  late ProviderContainer container;
  late DownloadService service;
  late DownloadsRepository downloadsRepo;
  late Directory tmpDir;
  final servers = <HttpServer>[];

  Future<HttpServer> startServer(_ServerState state) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(state.handle);
    servers.add(server);
    return server;
  }

  Release releaseFor(
    HttpServer server, {
    bool isDash = false,
    int? sizeBytes,
  }) {
    return Release(
      provider: 'moviebox',
      filename: 'Film Tes 1080p',
      sizeBytes: sizeBytes,
      isDash: isDash,
      mirrors: [
        Mirror(
          label: 'Langsung',
          resolverUrl:
              'http://127.0.0.1:${server.port}/file.bin',
          isDirect: true,
        ),
      ],
    );
  }

  /// Tunggu sampai file `.part` berisi sebagian data (0 < ukuran < total).
  /// Memantau ukuran file langsung — bukan progres DB yang di-throttle
  /// ~500 ms — supaya jeda selalu sempat dipanggil sebelum unduhan selesai.
  Future<Download> waitForPartialFile(int id, int total) async {
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    while (DateTime.now().isBefore(deadline)) {
      final task = await downloadsRepo.getDownload(id);
      if (task != null) {
        final part = File(task.tempPath);
        if (await part.exists()) {
          final length = await part.length();
          if (length > 0 && length < total) return task;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    throw StateError('Timeout menunggu file parsial $id');
  }

  setUp(() async {
    db = await _openTestDb();
    tmpDir = await Directory.systemTemp.createTemp('pilem_download_test_');
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    service = container.read(downloadServiceProvider);
    downloadsRepo = container.read(downloadsRepositoryProvider);
    await container
        .read(settingsRepositoryProvider)
        .setString('download_dir', tmpDir.path);
  });

  tearDown(() async {
    for (final server in servers) {
      await server.close(force: true);
    }
    servers.clear();
    container.dispose();
    await db.close();
    if (await tmpDir.exists()) {
      await tmpDir.delete(recursive: true);
    }
  });

  test('unduh sampai selesai, file benar', () async {
    final data = _testData(100 * 1024);
    final state = _ServerState(data);
    final server = await startServer(state);

    final id = await service.startDownload(
      releaseFor(server, sizeBytes: data.length),
      'Film Tes',
      releaseYear: 2024,
    );
    await service.waitUntilDone(id).timeout(const Duration(seconds: 15));

    final task = await downloadsRepo.getDownload(id);
    expect(task, isNotNull);
    expect(task!.status, DownloadStatus.completed);
    expect(task.progress, 1.0);
    final file = File(task.destinationPath);
    expect(await file.exists(), isTrue);
    expect(await file.readAsBytes(), data);
    expect(task.destinationPath.endsWith('Film Tes (2024).mp4'), isTrue);
    // File .part dan .part.json dibersihkan setelah selesai.
    expect(await File(task.tempPath).exists(), isFalse);
    expect(await File('${task.tempPath}.json').exists(), isFalse);
  });

  test('pause di tengah lalu resume selesai tanpa ulang dari nol',
      () async {
    final data = _testData(2 * 1024 * 1024);
    final state = _ServerState(data)..chunkDelay = const Duration(
      milliseconds: 20,
    );
    final server = await startServer(state);

    final id = await service.startDownload(
      releaseFor(server, sizeBytes: data.length),
      'Film Tes',
      releaseYear: 2024,
    );
    // Tunggu unduhan berjalan dulu (ada byte, belum selesai).
    final mid = await waitForPartialFile(id, data.length);
    expect(mid.status, DownloadStatus.downloading);

    await service.pauseDownload(id);
    await service.waitUntilDone(id).timeout(const Duration(seconds: 15));
    final paused = await downloadsRepo.getDownload(id);
    expect(paused!.status, DownloadStatus.paused);
    final partSize = await File(paused.tempPath).length();
    // Progres DB di-throttle (~500 ms) dan jeda bisa terjadi sebelum tulis
    // progres pertama, jadi ukuran file .part yang jadi patokan.
    expect(partSize, greaterThan(0));
    expect(partSize, lessThan(data.length));
    expect(await File('${paused.tempPath}.json').exists(), isTrue);
    // .part.json menyimpan ETag + URL untuk resume.
    final resumeJson =
        jsonDecode(
              await File('${paused.tempPath}.json').readAsString(),
            )
            as Map<String, dynamic>;
    expect(resumeJson['etag'], 'v1');
    expect(resumeJson['url'], contains('127.0.0.1'));

    // Tugas tertunda ditawarkan (tidak auto-lanjut).
    final pending = await service.listPendingDownloads();
    expect(pending.map((t) => t.id), contains(id));

    await service.resumeDownload(id);
    await service.waitUntilDone(id).timeout(const Duration(seconds: 15));

    final done = await downloadsRepo.getDownload(id);
    expect(done!.status, DownloadStatus.completed);
    expect(await File(done.destinationPath).readAsBytes(), data);
    // Resume memakai Range (bukan unduh ulang penuh dari nol): server
    // menerima permintaan Range dan menjawab 206 Partial Content.
    expect(state.rangeRequests, greaterThanOrEqualTo(1));
    expect(state.partialResponses, greaterThanOrEqualTo(1));
  });

  test('ETag berubah saat resume: buang parsial, mulai ulang dari nol',
      () async {
    final data = _testData(2 * 1024 * 1024);
    final state = _ServerState(data)..chunkDelay = const Duration(
      milliseconds: 20,
    );
    final server = await startServer(state);

    final id = await service.startDownload(
      releaseFor(server, sizeBytes: data.length),
      'Film Tes',
    );
    await waitForPartialFile(id, data.length);
    await service.pauseDownload(id);
    await service.waitUntilDone(id).timeout(const Duration(seconds: 15));

    // File remote berubah di antara jeda dan lanjut.
    state.etag = 'v2';
    await service.resumeDownload(id);
    await service.waitUntilDone(id).timeout(const Duration(seconds: 15));

    final done = await downloadsRepo.getDownload(id);
    expect(done!.status, DownloadStatus.completed);
    expect(await File(done.destinationPath).readAsBytes(), data);
    // Server menjawab 200 penuh untuk permintaan ber-Range.
    expect(state.fullAfterRange, greaterThanOrEqualTo(1));
  });

  test('server tolak Range: fallback aliran tunggal sampai selesai',
      () async {
    final data = _testData(2 * 1024 * 1024);
    final state = _ServerState(data)..chunkDelay = const Duration(
      milliseconds: 20,
    );
    final server = await startServer(state);

    final id = await service.startDownload(
      releaseFor(server, sizeBytes: data.length),
      'Film Tes',
    );
    await waitForPartialFile(id, data.length);
    await service.pauseDownload(id);
    await service.waitUntilDone(id).timeout(const Duration(seconds: 15));

    // Server kini menolak Range (403).
    state.rejectRange = true;
    await service.resumeDownload(id);
    await service.waitUntilDone(id).timeout(const Duration(seconds: 15));

    final done = await downloadsRepo.getDownload(id);
    expect(done!.status, DownloadStatus.completed);
    expect(await File(done.destinationPath).readAsBytes(), data);
    expect(state.rangeRequests, greaterThanOrEqualTo(1));
  });

  test('retry 4x saat server error, lalu gagal', () async {
    final data = _testData(1024);
    final state = _ServerState(data)..failTimes = 100;
    final server = await startServer(state);

    // Layanan terpisah dengan jeda retry kecil supaya tes cepat.
    final retryService = DownloadService(
      downloads: downloadsRepo,
      settings: container.read(settingsRepositoryProvider),
      retryDelays: const [
        Duration(milliseconds: 10),
        Duration(milliseconds: 20),
        Duration(milliseconds: 40),
        Duration(milliseconds: 80),
      ],
    );
    try {
      final id = await retryService.startDownload(
        releaseFor(server, sizeBytes: data.length),
        'Film Tes',
      );
      await retryService.waitUntilDone(id).timeout(
        const Duration(seconds: 15),
      );
      final task = await downloadsRepo.getDownload(id);
      expect(task!.status, DownloadStatus.failed);
      expect(task.errorCode, 'http_500');
      expect(task.errorMessage, isNotNull);
      // 1 percobaan pertama + 4x coba ulang.
      expect(state.hits, 5);
    } finally {
      retryService.dispose();
    }
  });

  test('DASH ditolak dengan pesan jelas, tanpa tugas dibuat', () async {
    final data = _testData(1024);
    final state = _ServerState(data);
    final server = await startServer(state);

    await expectLater(
      service.startDownload(
        releaseFor(server, isDash: true, sizeBytes: data.length),
        'Film Tes',
      ),
      throwsA(
        isA<ProviderException>().having(
          (e) => e.userMessage,
          'userMessage',
          contains('DASH'),
        ),
      ),
    );
    expect(await downloadsRepo.listDownloads(), isEmpty);
    expect(state.hits, 0);
  });

  test('nama file episode memakai pola S01E02', () {
    expect(
      DownloadService.buildFileName(
        title: 'Serial Tes',
        seasonNumber: 1,
        episodeNumber: 2,
      ),
      'Serial Tes - S01E02.mp4',
    );
    expect(
      DownloadService.sanitizeFileName('A/B:C*D?'),
      'A-B-C-D-',
    );
  });
}
