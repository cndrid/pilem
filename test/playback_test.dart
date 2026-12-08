import 'dart:async';
import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Title;
import 'package:media_kit/media_kit.dart' as mk;
import 'package:pilem/data/app_database.dart';
import 'package:pilem/data/fake_catalog_service.dart';
import 'package:pilem/data/repositories.dart';
import 'package:pilem/design/pilem_theme.dart';
import 'package:pilem/models/catalog.dart';
import 'package:pilem/models/subtitle_style.dart';
import 'package:pilem/screens/player_screen.dart';
import 'package:pilem/services/playback_service.dart';
import 'package:sqlite3/open.dart';

// ---------------------------------------------------------------------------
// Fake manual (tanpa mocktail, tanpa libmpv)
// ---------------------------------------------------------------------------

/// Engine pemutar palsu: stream dikendalikan manual lewat [StreamController],
/// semua panggilan dicatat. `Player` asli tidak bisa jalan di host Linux.
class FakePlaybackEngine implements PlaybackEngine {
  final _positionController = StreamController<Duration>();
  final _durationController = StreamController<Duration>();
  final _playingController = StreamController<bool>();
  final _completedController = StreamController<bool>();
  final _errorController = StreamController<String>();
  final _volumeController = StreamController<double>();
  final _rateController = StreamController<double>();
  final _videoTracksController = StreamController<List<mk.VideoTrack>>();
  final _videoTrackController = StreamController<mk.VideoTrack>();

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration> get durationStream => _durationController.stream;

  @override
  Stream<bool> get playingStream => _playingController.stream;

  @override
  Stream<bool> get completedStream => _completedController.stream;

  @override
  Stream<String> get errorStream => _errorController.stream;

  @override
  Stream<double> get volumeStream => _volumeController.stream;

  @override
  Stream<double> get rateStream => _rateController.stream;

  @override
  Stream<List<mk.VideoTrack>> get videoTracksStream =>
      _videoTracksController.stream;

  @override
  Stream<mk.VideoTrack> get videoTrackStream => _videoTrackController.stream;

  /// Error yang dilempar [open] sebanyak [openThrowCount] kali.
  Object? openError;
  int openThrowCount = 0;

  /// [setSubtitleTrack] melempar bila true.
  bool setSubtitleTrackThrows = false;

  int openCalls = 0;
  int playCalls = 0;
  int pauseCalls = 0;
  int stopCalls = 0;
  final List<mk.Media> openedMedia = [];
  final List<Duration> seekCalls = [];
  final List<double> volumeCalls = [];
  final List<double> rateCalls = [];
  final List<mk.VideoTrack> videoTrackCalls = [];
  final List<mk.SubtitleTrack> subtitleTrackCalls = [];

  void emitPosition(Duration value) => _positionController.add(value);
  void emitDuration(Duration value) => _durationController.add(value);
  void emitPlaying(bool value) => _playingController.add(value);
  void emitCompleted(bool value) => _completedController.add(value);
  void emitError(String message) => _errorController.add(message);
  void emitVideoTracks(List<mk.VideoTrack> tracks) =>
      _videoTracksController.add(tracks);
  void emitVideoTrack(mk.VideoTrack track) =>
      _videoTrackController.add(track);

  @override
  Future<void> open(mk.Media media) async {
    openCalls++;
    openedMedia.add(media);
    if (openThrowCount > 0) {
      openThrowCount--;
      throw openError ?? Exception('gagal buka media');
    }
  }

  @override
  Future<void> play() async {
    playCalls++;
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
  }

  @override
  Future<void> seek(Duration position) async {
    seekCalls.add(position);
  }

  @override
  Future<void> setVolume(double volume) async {
    volumeCalls.add(volume);
  }

  @override
  Future<void> setRate(double rate) async {
    rateCalls.add(rate);
  }

  @override
  Future<void> setVideoTrack(mk.VideoTrack track) async {
    videoTrackCalls.add(track);
  }

  @override
  Future<void> setSubtitleTrack(mk.SubtitleTrack track) async {
    if (setSubtitleTrackThrows) throw Exception('subtitle rusak');
    subtitleTrackCalls.add(track);
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  @override
  Future<void> dispose() async {
    await _positionController.close();
    await _durationController.close();
    await _playingController.close();
    await _completedController.close();
    await _errorController.close();
    await _volumeController.close();
    await _rateController.close();
    await _videoTracksController.close();
    await _videoTrackController.close();
  }

  @override
  mk.Player? get player => null;
}

/// Katalog palsu berbasis [FakeCatalogService] yang mencatat berapa kali
/// [refreshStreams] dipanggil dan bisa mengembalikan URL stream segar.
class FakeCatalogServiceForTest extends FakeCatalogService {
  int refreshCalls = 0;
  bool refreshThrows = false;
  bool resolveThrows = false;

  /// Bila true, [resolvePlaybackSource] mengembalikan URL stream segar
  /// yang berbeda dari URL awal (untuk membuktikan refresh dipakai).
  bool useRefreshedUrl = false;

  /// Expiry (epoch ms) yang dipakai rilis hasil refresh berikutnya,
  /// satu nilai per panggilan [refreshStreams]. Bila kosong, rilis
  /// memakai expiresAt aslinya.
  final List<int?> refreshExpiries = [];

  @override
  Future<List<Release>> refreshStreams(
    String provider,
    String subjectId, {
    int? season,
    int? episode,
    String? audioId,
  }) async {
    refreshCalls++;
    if (refreshThrows) throw ProviderException.expiredToken(provider);
    final releases = await super.refreshStreams(
      provider,
      subjectId,
      season: season,
      episode: episode,
      audioId: audioId,
    );
    if (refreshExpiries.isEmpty) return releases;
    final expiry = refreshExpiries.removeAt(0);
    return releases.map((r) => _withExpiry(r, expiry)).toList();
  }

  static Release _withExpiry(Release r, int? expiry) {
    return Release(
      provider: r.provider,
      filename: r.filename,
      quality: r.quality,
      codec: r.codec,
      sizeBytes: r.sizeBytes,
      isDash: r.isDash,
      seasonNumber: r.seasonNumber,
      episodeNumber: r.episodeNumber,
      resourceId: r.resourceId,
      expiresAt: expiry,
      mirrors: r.mirrors,
    );
  }

  @override
  Future<PlaybackSource> resolvePlaybackSource(
    Release release, {
    ReleaseQuality? quality,
    SubtitleTrack? subtitle,
  }) async {
    if (resolveThrows) {
      throw ProviderException.busy(release.provider);
    }
    final resolved = await super.resolvePlaybackSource(
      release,
      quality: quality,
      subtitle: subtitle,
    );
    if (!useRefreshedUrl) return resolved;
    return PlaybackSource(
      url: 'https://stream.pilem.local/segar',
      headers: resolved.headers,
      subtitles: resolved.subtitles,
      selectedSubtitle: resolved.selectedSubtitle ?? subtitle,
      maxHeight: resolved.maxHeight,
      isDash: resolved.isDash,
      title: resolved.title,
      seasonNumber: resolved.seasonNumber,
      episodeNumber: resolved.episodeNumber,
    );
  }
}

/// Service palsu untuk tes widget [PlayerScreen]: semua aksi dicatat,
/// state diatur manual. Tidak menyentuh engine/DB sama sekali.
class FakePlaybackService extends PlaybackService {
  FakePlaybackService({this._initialState = const PlaybackState()});

  final PlaybackState _initialState;

  int playCalls = 0;
  int pauseCalls = 0;
  int resumeCalls = 0;
  int stopCalls = 0;
  int retryCalls = 0;
  Duration? lastSeek;
  double? lastVolume;
  double? lastRate;
  SubtitleTrack? lastSelectedSubtitle;
  int selectQualityCalls = 0;
  VideoQualityOption? lastSelectedQuality;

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
  Future<void> pause() async {
    pauseCalls++;
    state = state.copyWith(isPlaying: false);
  }

  @override
  Future<void> resume() async {
    resumeCalls++;
    state = state.copyWith(isPlaying: true);
  }

  @override
  Future<void> seek(Duration position) async {
    lastSeek = position;
    state = state.copyWith(position: position);
  }

  @override
  Future<void> setVolume(double volume) async {
    lastVolume = volume;
    state = state.copyWith(volume: volume);
  }

  @override
  Future<void> setRate(double rate) async {
    lastRate = rate;
    state = state.copyWith(rate: rate);
  }

  @override
  Future<void> selectSubtitle(SubtitleTrack? track) async {
    lastSelectedSubtitle = track;
    state = state.copyWith(
      selectedSubtitle: track,
      subtitlesEnabled: track != null,
    );
  }

  @override
  Future<void> selectQuality(VideoQualityOption option) async {
    selectQualityCalls++;
    lastSelectedQuality = option;
    state = state.copyWith(selectedQuality: option);
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    state = state.copyWith(isPlaying: false);
  }

  @override
  Future<void> retry() async {
    retryCalls++;
  }
}

// ---------------------------------------------------------------------------
// Util tes
// ---------------------------------------------------------------------------

const _movieTitle = Title(
  provider: 'moviebox',
  subjectId: 'mb-film-dune-2',
  mediaType: MediaType.movie,
  title: 'Dune: Part Two',
  releaseYear: 2024,
  durationSeconds: 10020,
);

const _seriesTitle = Title(
  provider: 'moviebox',
  subjectId: 'mb-series-breaking-bad',
  mediaType: MediaType.series,
  title: 'Breaking Bad',
  releaseYear: 2008,
  durationSeconds: 2940,
);

const _subtitleId = SubtitleTrack(
  name: 'Indonesia — SRT',
  url: 'https://sub.pilem.local/id.srt',
  language: 'id',
  format: SubtitleFormat.srt,
);

const _subtitleEn = SubtitleTrack(
  name: 'Inggris — VTT',
  url: 'https://sub.pilem.local/en.vtt',
  language: 'en',
  format: SubtitleFormat.vtt,
);

PlaybackSource _movieSource({
  Duration resume = Duration.zero,
  SubtitleTrack? subtitle,
  List<SubtitleTrack> subtitles = const [_subtitleId, _subtitleEn],
  int? expiresAtMs,
}) {
  return PlaybackSource(
    url: 'https://stream.pilem.local/1080p',
    headers: const {'User-Agent': 'Pilem/0.1.0'},
    subtitles: subtitles,
    selectedSubtitle: subtitle,
    title: _movieTitle,
    resumePosition: resume,
    activeRelease: expiresAtMs == null
        ? null
        : Release(
            provider: 'moviebox',
            filename: 'Dune: Part Two 1080p HEVC',
            quality: ReleaseQuality.p1080,
            codec: 'HEVC',
            sizeBytes: 2400000000,
            expiresAt: expiresAtMs,
            mirrors: const [
              Mirror(
                label: 'Mirror 1',
                resolverUrl: 'https://stream.pilem.local/1080p',
                isDirect: true,
                headers: {'User-Agent': 'Pilem/0.1.0'},
              ),
            ],
          ),
  );
}

PlaybackSource _seriesSource() {
  return const PlaybackSource(
    url: 'https://stream.pilem.local/s1e2',
    subtitles: [_subtitleId, _subtitleEn],
    selectedSubtitle: _subtitleId,
    title: _seriesTitle,
    seasonNumber: 1,
    episodeNumber: 2,
  );
}

/// Beri waktu event stream + tulis DB selesai (tanpa menunggu 10 detik).
Future<void> _flush() async {
  await Future<void>.delayed(const Duration(milliseconds: 50));
}

void main() {
  // Host Linux: arahkan loader sqlite3 ke .so.0 (pola database_test.dart).
  if (Platform.isLinux) {
    open.overrideFor(OperatingSystem.linux, () {
      try {
        return DynamicLibrary.open('libsqlite3.so.0');
      } on ArgumentError {
        return DynamicLibrary.open('libsqlite3.so');
      }
    });
  }

  // -- Tes unit PlaybackService (engine + katalog palsu, DB in-memory) --
  group('PlaybackService (unit)', () {
    late AppDatabase db;
    late FakePlaybackEngine engine;
    late FakeCatalogServiceForTest catalog;
    late ProviderContainer container;
    late PlaybackService service;
    var now = DateTime(2026, 12, 5, 12, 0, 0);

    setUp(() async {
      now = DateTime(2026, 12, 5, 12, 0, 0);
      db = AppDatabase.forTest(NativeDatabase.memory());
      await db.customSelect('SELECT 1').get();
      engine = FakePlaybackEngine();
      catalog = FakeCatalogServiceForTest();
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          playbackEngineProvider.overrideWithValue(engine),
          catalogServiceProvider.overrideWithValue(catalog),
          playbackClockProvider.overrideWithValue(() => now),
        ],
      );
      service = container.read(playbackServiceProvider.notifier);
    });

    tearDown(() async {
      container.dispose();
      await engine.dispose();
      await db.close();
    });

    Future<WatchHistoryEntry?> historyEntry() async {
      final rows = await container
          .read(watchHistoryRepositoryProvider)
          .listHistory();
      return rows.isEmpty ? null : rows.first;
    }

    test('play membuka URL + header dan seek ke resumePosition', () async {
      await service.play(source: _movieSource(resume: const Duration(minutes: 10)));

      expect(engine.openCalls, 1);
      expect(engine.openedMedia.single.uri, 'https://stream.pilem.local/1080p');
      expect(
        engine.openedMedia.single.httpHeaders?['User-Agent'],
        'Pilem/0.1.0',
      );
      expect(engine.seekCalls, [const Duration(minutes: 10)]);
      expect(container.read(playbackServiceProvider).position,
          const Duration(minutes: 10));
      expect(container.read(playbackServiceProvider).isPlaying, isTrue);
      expect(container.read(playbackServiceProvider).isLoading, isFalse);
    });

    test('play tanpa resume tidak seek', () async {
      await service.play(source: _movieSource());

      expect(engine.openCalls, 1);
      expect(engine.seekCalls, isEmpty);
      expect(container.read(playbackServiceProvider).position, Duration.zero);
    });

    group('aturan simpan posisi', () {
      test('perubahan < 2 detik diabaikan, >= 2 detik disimpan', () async {
        await service.play(source: _movieSource());
        engine.emitDuration(const Duration(seconds: 3600));

        engine.emitPosition(const Duration(seconds: 1));
        await _flush();
        expect(await historyEntry(), isNull);

        engine.emitPosition(const Duration(seconds: 3));
        await _flush();
        expect((await historyEntry())?.progressSeconds, 3);

        engine.emitPosition(const Duration(seconds: 4));
        await _flush();
        expect((await historyEntry())?.progressSeconds, 3);
      });

      test('throttle 10 detik: simpan berikut butuh jeda 10 detik', () async {
        await service.play(source: _movieSource());
        engine.emitDuration(const Duration(seconds: 3600));

        engine.emitPosition(const Duration(seconds: 3));
        await _flush();
        expect((await historyEntry())?.progressSeconds, 3);

        // Berubah >= 2 detik tapi belum 10 detik sejak simpan terakhir.
        engine.emitPosition(const Duration(seconds: 5));
        await _flush();
        expect((await historyEntry())?.progressSeconds, 3);

        now = now.add(const Duration(seconds: 10));
        engine.emitPosition(const Duration(seconds: 6));
        await _flush();
        expect((await historyEntry())?.progressSeconds, 6);
      });

      test('pause / seek / stop menyimpan posisi saat itu juga', () async {
        await service.play(source: _movieSource());
        engine.emitDuration(const Duration(seconds: 3600));
        engine.emitPosition(const Duration(seconds: 100));
        await _flush();
        expect((await historyEntry())?.progressSeconds, 100);

        await service.pause();
        expect((await historyEntry())?.progressSeconds, 100);
        expect(engine.pauseCalls, 1);
        expect(
          container.read(playbackServiceProvider).isPlaying,
          isFalse,
        );

        await service.seek(const Duration(seconds: 300));
        expect((await historyEntry())?.progressSeconds, 300);
        expect(engine.seekCalls.last, const Duration(seconds: 300));

        await service.stop();
        expect((await historyEntry())?.progressSeconds, 300);
        expect(engine.stopCalls, 1);
      });

      test('dispose menyimpan posisi terakhir', () async {
        await service.play(source: _movieSource());
        engine.emitDuration(const Duration(seconds: 3600));
        engine.emitPosition(const Duration(seconds: 250));
        await _flush();
        // Simpan berkala sudah mencatat 250; majukan posisi tanpa
        // melewati throttle, lalu dispose harus tetap menyimpannya.
        engine.emitPosition(const Duration(seconds: 251));
        await _flush();
        await service.dispose();
        expect((await historyEntry())?.progressSeconds, 251);
      });
    });

    group('ambang selesai 90%', () {
      test('tepat 90% durasi = selesai', () async {
        await service.play(source: _movieSource());
        engine.emitDuration(const Duration(seconds: 3600));
        engine.emitPosition(const Duration(seconds: 3240));
        await _flush();

        final entry = await historyEntry();
        expect(entry?.progressSeconds, 3240);
        expect(entry?.completed, isTrue);
      });

      test('di bawah 90% belum selesai', () async {
        await service.play(source: _movieSource());
        engine.emitDuration(const Duration(seconds: 3600));
        engine.emitPosition(const Duration(seconds: 3200));
        await _flush();

        final entry = await historyEntry();
        expect(entry?.progressSeconds, 3200);
        expect(entry?.completed, isFalse);
      });

      test('mencapai akhir (EOF) menandai selesai walau < 90%', () async {
        await service.play(source: _movieSource());
        engine.emitDuration(const Duration(seconds: 3600));
        engine.emitPosition(const Duration(seconds: 100));
        await _flush();
        expect((await historyEntry())?.completed, isFalse);

        engine.emitCompleted(true);
        await _flush();
        expect((await historyEntry())?.completed, isTrue);
        expect(container.read(playbackServiceProvider).isPlaying, isFalse);
      });

      test('durasi null/0 tidak crash dan tidak menandai selesai', () async {
        await service.play(source: _movieSource());
        // Durasi tidak pernah dikirim (tetap nol).
        engine.emitPosition(const Duration(seconds: 500));
        await _flush();
        final entry = await historyEntry();
        expect(entry?.progressSeconds, 500);
        expect(entry?.durationSeconds, isNull);
        expect(entry?.completed, isFalse);

        engine.emitCompleted(true);
        await _flush();
        // EOF tetap menandai selesai (akhir video = selesai ditonton).
        expect((await historyEntry())?.completed, isTrue);
      });
    });

    group('refresh token kedaluwarsa', () {
      test('open 403 -> refresh sekali -> putar ulang dengan URL segar',
          () async {
        catalog.useRefreshedUrl = true;
        engine.openError = Exception('HTTP 403 Forbidden');
        engine.openThrowCount = 1;

        await service.play(source: _movieSource());

        expect(catalog.refreshCalls, 1);
        expect(engine.openCalls, 2);
        expect(
          engine.openedMedia.last.uri,
          'https://stream.pilem.local/segar',
        );
        expect(container.read(playbackServiceProvider).isPlaying, isTrue);
        expect(container.read(playbackServiceProvider).hasError, isFalse);
      });

      test('refresh tetap gagal -> ProviderException kedaluwarsa, refresh '
          'tetap 1x', () async {
        engine.openError = Exception('HTTP 410 Gone');
        engine.openThrowCount = 10;

        await expectLater(
          service.play(source: _movieSource()),
          throwsA(
            isA<ProviderException>().having(
              (e) => e.userMessage,
              'userMessage',
              contains('kedaluwarsa'),
            ),
          ),
        );

        expect(catalog.refreshCalls, 1);
        expect(engine.openCalls, 2);
        expect(
          container.read(playbackServiceProvider).error,
          contains('kedaluwarsa'),
        );
      });

      test('error 403 dari stream player -> refresh sekali otomatis',
          () async {
        await service.play(source: _movieSource());
        expect(engine.openCalls, 1);

        engine.emitError('Failed to open stream: HTTP 403 Forbidden');
        await _flush();
        expect(catalog.refreshCalls, 1);
        expect(engine.openCalls, 2);

        // Error 403 kedua setelah refresh: jangan refresh lagi.
        engine.emitError('Failed to open stream: HTTP 403 Forbidden');
        await _flush();
        expect(catalog.refreshCalls, 1);
        expect(engine.openCalls, 2);
        expect(container.read(playbackServiceProvider).hasError, isTrue);
      });

      test('refreshStreams gagal -> ProviderException kedaluwarsa', () async {
        catalog.refreshThrows = true;
        engine.openError = Exception('HTTP 403 Forbidden');
        engine.openThrowCount = 1;

        await expectLater(
          service.play(source: _movieSource()),
          throwsA(
            isA<ProviderException>().having(
              (e) => e.userMessage,
              'userMessage',
              contains('kedaluwarsa'),
            ),
          ),
        );
        expect(catalog.refreshCalls, 1);
      });

      test('error buka non-403 langsung ProviderException tanpa refresh',
          () async {
        engine.openError = Exception('Connection reset by peer');
        engine.openThrowCount = 1;

        await expectLater(
          service.play(source: _movieSource()),
          throwsA(isA<ProviderException>()),
        );
        expect(catalog.refreshCalls, 0);
      });
    });

    group('refresh token proaktif + berulang', () {
      int msFromNow(Duration d) =>
          now.millisecondsSinceEpoch + d.inMilliseconds;

      Future<void> startPlaying({required int expiresAtMs}) async {
        await service.play(source: _movieSource(expiresAtMs: expiresAtMs));
        engine.emitDuration(const Duration(minutes: 112));
        engine.emitPlaying(true);
        await _flush();
      }

      test('belum waktunya -> tidak refresh; 60 dtk sebelum habis -> refresh',
          () async {
        final expiry = msFromNow(const Duration(minutes: 15));
        await startPlaying(expiresAtMs: expiry);
        engine.emitPosition(const Duration(minutes: 13));
        await _flush();
        expect(catalog.refreshCalls, 0);

        // 61 detik sebelum habis: belum waktunya.
        now = now.add(const Duration(minutes: 13, seconds: 59));
        engine.emitPosition(const Duration(minutes: 13, seconds: 59));
        await _flush();
        expect(catalog.refreshCalls, 0);

        // 59 detik sebelum habis: refresh jalan, lanjut di posisi sama.
        now = now.add(const Duration(seconds: 2));
        engine.emitPosition(const Duration(minutes: 14, seconds: 1));
        await _flush();
        expect(catalog.refreshCalls, 1);
        expect(engine.openCalls, 2);
        expect(
          engine.seekCalls.last,
          const Duration(minutes: 14, seconds: 1),
        );
        expect(container.read(playbackServiceProvider).isPlaying, isTrue);
        expect(container.read(playbackServiceProvider).hasError, isFalse);
      });

      test('refresh berulang untuk token generasi kedua', () async {
        final expiry1 = msFromNow(const Duration(minutes: 15));
        final expiry2 = msFromNow(const Duration(minutes: 30));
        final expiry3 = msFromNow(const Duration(minutes: 45));
        catalog.refreshExpiries.addAll([expiry2, expiry3]);
        await startPlaying(expiresAtMs: expiry1);
        engine.emitPosition(const Duration(minutes: 13));
        await _flush();

        now = now.add(const Duration(minutes: 14, seconds: 1));
        engine.emitPosition(const Duration(minutes: 14, seconds: 1));
        await _flush();
        expect(catalog.refreshCalls, 1);
        expect(engine.openCalls, 2);

        now = now.add(const Duration(minutes: 15));
        engine.emitPosition(const Duration(minutes: 29, seconds: 1));
        await _flush();
        expect(catalog.refreshCalls, 2);
        expect(engine.openCalls, 3);
        expect(
          engine.seekCalls.last,
          const Duration(minutes: 29, seconds: 1),
        );
        expect(container.read(playbackServiceProvider).isPlaying, isTrue);
        expect(container.read(playbackServiceProvider).hasError, isFalse);
      });

      test('tidak refresh saat dijeda', () async {
        final expiry = msFromNow(const Duration(minutes: 15));
        await startPlaying(expiresAtMs: expiry);
        engine.emitPosition(const Duration(minutes: 5));
        await _flush();
        await service.pause();
        expect(container.read(playbackServiceProvider).isPlaying, isFalse);

        now = now.add(const Duration(minutes: 20));
        service.checkTokenAndStall();
        await _flush();
        expect(catalog.refreshCalls, 0);
      });

      test('tidak refresh saat sudah dekat akhir', () async {
        final expiry = msFromNow(const Duration(minutes: 15));
        await startPlaying(expiresAtMs: expiry);
        engine.emitPosition(const Duration(minutes: 106));
        await _flush();

        now = now.add(const Duration(minutes: 20));
        service.checkTokenAndStall();
        await _flush();
        expect(catalog.refreshCalls, 0);
      });

      test('posisi macet 30 dtk saat memutar -> refresh', () async {
        final expiry = msFromNow(const Duration(hours: 2));
        await startPlaying(expiresAtMs: expiry);
        engine.emitPosition(const Duration(minutes: 10));
        await _flush();
        expect(catalog.refreshCalls, 0);

        // 29 detik macet: belum.
        now = now.add(const Duration(seconds: 29));
        service.checkTokenAndStall();
        await _flush();
        expect(catalog.refreshCalls, 0);

        // 31 detik macet: refresh jalan, lanjut di posisi macet.
        now = now.add(const Duration(seconds: 2));
        service.checkTokenAndStall();
        await _flush();
        expect(catalog.refreshCalls, 1);
        expect(engine.openCalls, 2);
        expect(engine.seekCalls.last, const Duration(minutes: 10));
        expect(container.read(playbackServiceProvider).isPlaying, isTrue);
      });

      test('selesai prematur saat token habis (15:02 dari 1:52) -> refresh, '
          'bukan selesai', () async {
        final expiry = msFromNow(const Duration(minutes: 15));
        await startPlaying(expiresAtMs: expiry);
        engine.emitPosition(const Duration(minutes: 15, seconds: 2));
        await _flush();

        // Token habis lalu engine mengira video selesai di 15:02.
        now = now.add(const Duration(minutes: 15, seconds: 1));
        engine.emitCompleted(true);
        await _flush();
        expect(catalog.refreshCalls, 1);
        expect(engine.openCalls, 2);
        expect(
          engine.seekCalls.last,
          const Duration(minutes: 15, seconds: 2),
        );
        expect(container.read(playbackServiceProvider).isPlaying, isTrue);
        expect((await historyEntry())?.completed, isFalse);
      });

      test('error 403 berulang setelah jeda 60 dtk -> refresh lagi',
          () async {
        await service.play(source: _movieSource());
        engine.emitError('Failed to open stream: HTTP 403 Forbidden');
        await _flush();
        expect(catalog.refreshCalls, 1);

        now = now.add(const Duration(seconds: 61));
        engine.emitError('Failed to open stream: HTTP 403 Forbidden');
        await _flush();
        expect(catalog.refreshCalls, 2);
        expect(engine.openCalls, 3);
      });

      test('token baru tidak lebih segar 2x -> berhenti mencoba', () async {
        final expiry = msFromNow(const Duration(minutes: 15));
        catalog.refreshExpiries.addAll([expiry, expiry, expiry]);
        await startPlaying(expiresAtMs: expiry);
        engine.emitPosition(const Duration(minutes: 13));
        await _flush();
        expect(catalog.refreshCalls, 0);

        // Percobaan 1: token baru sama tuanya -> gagal, tidak buka ulang.
        now = now.add(const Duration(minutes: 14, seconds: 1));
        engine.emitPosition(const Duration(minutes: 14, seconds: 1));
        await _flush();
        expect(catalog.refreshCalls, 1);
        expect(engine.openCalls, 1);

        // Percobaan 2 (setelah jeda): gagal lagi.
        now = now.add(const Duration(seconds: 61));
        engine.emitPosition(const Duration(minutes: 14, seconds: 2));
        await _flush();
        expect(catalog.refreshCalls, 2);
        expect(engine.openCalls, 1);

        // Percobaan 3: sudah habis jatah -> tidak ada panggilan lagi.
        now = now.add(const Duration(seconds: 61));
        engine.emitPosition(const Duration(minutes: 14, seconds: 3));
        await _flush();
        expect(catalog.refreshCalls, 2);
        expect(engine.openCalls, 1);
      });
    });

    group('subtitle', () {
      test('subtitle gagal dimuat -> lanjut tanpa subtitle', () async {
        engine.setSubtitleTrackThrows = true;
        await service.play(source: _movieSource(subtitle: _subtitleId));

        expect(container.read(playbackServiceProvider).isPlaying, isTrue);
        expect(
          container.read(playbackServiceProvider).subtitlesEnabled,
          isFalse,
        );
        expect(
          container.read(playbackServiceProvider).selectedSubtitle,
          isNull,
        );
      });

      test('subtitle lokal diutamakan bila file ada di disk', () async {
        final tempDir = await Directory.systemTemp.createTemp('pilem-sub-');
        final file = File('${tempDir.path}/id.srt');
        await file.writeAsString('1\n00:00:01,000 --> 00:00:02,000\nHalo\n');
        final track = SubtitleTrack(
          name: 'Indonesia — SRT',
          url: 'https://sub.pilem.local/id.srt',
          language: 'id',
          format: SubtitleFormat.srt,
          localPath: file.path,
        );
        try {
          await service.play(source: _movieSource(subtitle: track));
          expect(engine.subtitleTrackCalls, isNotEmpty);
          expect(
            engine.subtitleTrackCalls.last.id,
            startsWith('file://'),
          );
          expect(
            engine.subtitleTrackCalls.last.id,
            contains('id.srt'),
          );
        } finally {
          await tempDir.delete(recursive: true);
        }
      });

      test('subtitle lokal tak ada di disk -> fallback URL remote', () async {
        final track = SubtitleTrack(
          name: 'Indonesia — SRT',
          url: 'https://sub.pilem.local/id.srt',
          language: 'id',
          format: SubtitleFormat.srt,
          localPath: '/tidak/ada/subtitle.srt',
        );
        await service.play(source: _movieSource(subtitle: track));
        expect(engine.subtitleTrackCalls, isNotEmpty);
        expect(
          engine.subtitleTrackCalls.last.id,
          'https://sub.pilem.local/id.srt',
        );
      });

      test('toggleSubtitles nyala/mati + pilih trek pertama bila belum ada',
          () async {
        await service.play(source: _movieSource());
        expect(
          container.read(playbackServiceProvider).subtitlesEnabled,
          isFalse,
        );

        await service.toggleSubtitles();
        expect(
          container.read(playbackServiceProvider).subtitlesEnabled,
          isTrue,
        );
        expect(
          container.read(playbackServiceProvider).selectedSubtitle,
          _subtitleId,
        );
        expect(engine.subtitleTrackCalls.last.id, _subtitleId.url);

        await service.toggleSubtitles();
        expect(
          container.read(playbackServiceProvider).subtitlesEnabled,
          isFalse,
        );
        expect(engine.subtitleTrackCalls.last.id, 'no');
      });

      test('selectSubtitle(null) mematikan subtitle', () async {
        await service.play(source: _movieSource(subtitle: _subtitleId));
        expect(
          container.read(playbackServiceProvider).subtitlesEnabled,
          isTrue,
        );

        await service.selectSubtitle(null);
        expect(
          container.read(playbackServiceProvider).subtitlesEnabled,
          isFalse,
        );
        expect(
          container.read(playbackServiceProvider).selectedSubtitle,
          isNull,
        );
      });
    });

    group('kontrol lain', () {
      test('volume/kecepatan dijaga dalam batas', () async {
        await service.play(source: _movieSource());

        await service.setVolume(1.5);
        expect(container.read(playbackServiceProvider).volume, 1.0);
        expect(engine.volumeCalls.last, 1.0);

        await service.setVolume(-0.5);
        expect(container.read(playbackServiceProvider).volume, 0.0);

        await service.setRate(3.0);
        expect(container.read(playbackServiceProvider).rate, 2.0);
        expect(engine.rateCalls.last, 2.0);

        await service.setRate(0.1);
        expect(container.read(playbackServiceProvider).rate, 0.5);
      });

      test('resume tidak jalan bila belum ada sumber', () async {
        await service.resume();
        expect(engine.playCalls, 0);
        expect(container.read(playbackServiceProvider).isPlaying, isFalse);
      });

      test('seek dibatasi 0..durasi', () async {
        await service.play(source: _movieSource());
        engine.emitDuration(const Duration(seconds: 3600));
        await _flush();

        await service.seek(const Duration(seconds: 9999));
        expect(engine.seekCalls.last, const Duration(seconds: 3600));

        await service.seek(const Duration(seconds: -5));
        expect(engine.seekCalls.last, Duration.zero);
      });
    });

    group('pemilihan resolusi saat memutar', () {
      test('DASH/HLS mengisi opsi dari trek video dan ganti tanpa open ulang',
          () async {
        final dashSource = PlaybackSource(
          url: 'https://stream.pilem.local/4k/manifest.mpd',
          isDash: true,
          title: _movieTitle,
        );
        await service.play(source: dashSource);
        engine.emitVideoTracks([
          mk.VideoTrack.auto(),
          const mk.VideoTrack('v1080', null, null, w: 1920, h: 1080),
          const mk.VideoTrack('v720', null, null, w: 1280, h: 720),
          const mk.VideoTrack('v480', null, null, w: 854, h: 480),
        ]);
        await _flush();

        final state = container.read(playbackServiceProvider);
        expect(
          state.qualityOptions.map((o) => o.label).toList(),
          ['Otomatis', '1080p', '720p', '480p'],
        );
        expect(state.selectedQuality?.isAuto, isTrue);

        final opt720 =
            state.qualityOptions.firstWhere((o) => o.label == '720p');
        await service.selectQuality(opt720);

        expect(engine.openCalls, 1);
        expect(engine.videoTrackCalls.last.id, 'v720');
        expect(
          container.read(playbackServiceProvider).selectedQuality?.label,
          '720p',
        );
      });

      test('maxHeight awal 720 otomatis memilih trek 720p saat trek DASH masuk',
          () async {
        final dash720 = PlaybackSource(
          url: 'https://stream.pilem.local/manifest.mpd',
          isDash: true,
          maxHeight: 720,
          title: _movieTitle,
        );
        await service.play(source: dash720);
        engine.emitVideoTracks([
          mk.VideoTrack.auto(),
          const mk.VideoTrack('v1080', null, null, w: 1920, h: 1080),
          const mk.VideoTrack('v720', null, null, w: 1280, h: 720),
        ]);
        await _flush();

        expect(engine.videoTrackCalls.last.id, 'v720');
        expect(
          container.read(playbackServiceProvider).selectedQuality?.label,
          '720p',
        );
      });

      test(
          'pindah rilis 1080p ke 720p mempertahankan posisi, kecepatan, dan subtitle',
          () async {
        final rel1080 = Release(
          provider: 'moviebox',
          filename: 'Dune 1080p HEVC',
          quality: ReleaseQuality.p1080,
          codec: 'HEVC',
          sizeBytes: 3500000000,
          mirrors: const [
            Mirror(
              label: 'Mirror 1',
              resolverUrl: 'https://stream.pilem.local/1080p',
              isDirect: true,
            ),
          ],
        );
        final rel720 = Release(
          provider: 'moviebox',
          filename: 'Dune 720p H.264',
          quality: ReleaseQuality.p720,
          codec: 'H.264',
          sizeBytes: 1200000000,
          mirrors: const [
            Mirror(
              label: 'Mirror 1',
              resolverUrl: 'https://stream.pilem.local/720p',
              isDirect: true,
            ),
          ],
        );
        final initial = PlaybackSource(
          url: 'https://stream.pilem.local/1080p',
          subtitles: const [_subtitleId, _subtitleEn],
          selectedSubtitle: _subtitleId,
          title: _movieTitle,
          availableReleases: [rel1080, rel720],
          activeRelease: rel1080,
        );

        await service.play(source: initial);
        engine.emitPlaying(true);
        engine.emitDuration(const Duration(seconds: 3600));
        engine.emitPosition(const Duration(seconds: 420));
        await service.setRate(1.5);
        await _flush();

        final opt720 = container
            .read(playbackServiceProvider)
            .qualityOptions
            .firstWhere((o) => o.label == '720p');
        await service.selectQuality(opt720);

        final updated = container.read(playbackServiceProvider);
        expect(engine.openCalls, 2);
        expect(engine.openedMedia.last.uri, 'https://stream.pilem.local/720p');
        expect(engine.seekCalls.last, const Duration(seconds: 420));
        expect(engine.rateCalls.last, 1.5);
        expect(engine.subtitleTrackCalls.length, 2);
        expect(updated.selectedQuality?.label, '720p');
        expect(updated.isPlaying, isTrue);
        expect(updated.isSwitchingQuality, isFalse);
      });

      test('pindah rilis saat jeda tetap mempertahankan status jeda',
          () async {
        final rel1080 = Release(
          provider: 'moviebox',
          filename: 'Dune 1080p HEVC',
          quality: ReleaseQuality.p1080,
          mirrors: const [
            Mirror(
              label: 'Mirror 1',
              resolverUrl: 'https://stream.pilem.local/1080p',
              isDirect: true,
            ),
          ],
        );
        final rel720 = Release(
          provider: 'moviebox',
          filename: 'Dune 720p H.264',
          quality: ReleaseQuality.p720,
          mirrors: const [
            Mirror(
              label: 'Mirror 1',
              resolverUrl: 'https://stream.pilem.local/720p',
              isDirect: true,
            ),
          ],
        );
        await service.play(
          source: PlaybackSource(
            url: 'https://stream.pilem.local/1080p',
            title: _movieTitle,
            availableReleases: [rel1080, rel720],
            activeRelease: rel1080,
          ),
        );
        engine.emitPosition(const Duration(seconds: 150));
        await service.pause();
        await _flush();

        final pausesBefore = engine.pauseCalls;
        final opt720 = container
            .read(playbackServiceProvider)
            .qualityOptions
            .firstWhere((o) => o.label == '720p');
        await service.selectQuality(opt720);

        expect(engine.pauseCalls, pausesBefore + 1);
        expect(container.read(playbackServiceProvider).isPlaying, isFalse);
      });

      test('gagal resolve rilis baru tidak merusak pemutaran aktif', () async {
        final rel1080 = Release(
          provider: 'moviebox',
          filename: 'Dune 1080p',
          quality: ReleaseQuality.p1080,
          mirrors: const [
            Mirror(
              label: 'Mirror 1',
              resolverUrl: 'https://stream.pilem.local/1080p',
              isDirect: true,
            ),
          ],
        );
        final rel720 = Release(
          provider: 'moviebox',
          filename: 'Dune 720p',
          quality: ReleaseQuality.p720,
          mirrors: const [
            Mirror(
              label: 'Mirror 1',
              resolverUrl: 'https://stream.pilem.local/720p',
              isDirect: true,
            ),
          ],
        );
        await service.play(
          source: PlaybackSource(
            url: 'https://stream.pilem.local/1080p',
            title: _movieTitle,
            availableReleases: [rel1080, rel720],
            activeRelease: rel1080,
          ),
        );
        catalog.resolveThrows = true;

        final opt720 = container
            .read(playbackServiceProvider)
            .qualityOptions
            .firstWhere((o) => o.label == '720p');
        await service.selectQuality(opt720);

        final current = container.read(playbackServiceProvider);
        expect(engine.openCalls, 1);
        expect(current.source?.url, 'https://stream.pilem.local/1080p');
        expect(current.selectedQuality?.label, '1080p');
        expect(current.isSwitchingQuality, isFalse);
        expect(current.isLoading, isFalse);
      });

      test('opsi pratinjau ditandai "Pratinjau ~15 mnt" di pemilih kualitas',
          () async {
        const preview1080 = Release(
          provider: 'moviebox',
          filename: 'Dune 1080p HEVC',
          quality: ReleaseQuality.p1080,
          codec: 'HEVC',
          sizeBytes: 312000000,
          isDash: true,
          durationSeconds: 900,
          isPreview: true,
          mirrors: [
            Mirror(
              label: '1080p HEVC',
              resolverUrl: 'https://stream.pilem.local/1080p.mpd',
              isDirect: true,
            ),
          ],
        );
        const mirror720 = Release(
          provider: 'moviebox',
          filename: 'Dune 720p H.264',
          quality: ReleaseQuality.p720,
          codec: 'H.264',
          sizeBytes: 1200000000,
          mirrors: [
            Mirror(
              label: 'Mirror 1',
              resolverUrl: 'https://stream.pilem.local/720p',
              isDirect: true,
            ),
          ],
        );
        await service.play(
          source: PlaybackSource(
            url: 'https://stream.pilem.local/720p',
            title: _movieTitle,
            availableReleases: [mirror720, preview1080],
            activeRelease: mirror720,
          ),
        );
        await _flush();

        final options = container.read(playbackServiceProvider).qualityOptions;
        final opt1080 = options.firstWhere((o) => o.label == '1080p');
        expect(opt1080.detail, contains('Pratinjau ~15 mnt'));
        final opt720 = options.firstWhere((o) => o.label == '720p');
        expect(opt720.detail, isNot(contains('Pratinjau')));
        expect(
          container.read(playbackServiceProvider).selectedQuality?.label,
          '720p',
        );
      });
    });
  });

  // -- Tes widget PlayerScreen (service palsu, tanpa video nyata) --
  group('PlayerScreen (widget)', () {
    Future<void> pumpPlayer(
      WidgetTester tester, {
      required FakePlaybackService fake,
      required PlaybackSource source,
      bool autoPlay = false,
    }) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [playbackServiceProvider.overrideWith(() => fake)],
          child: MaterialApp(
            theme: pilemTheme,
            home: PlayerScreen(source: source, autoPlay: autoPlay),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('menampilkan judul, info episode, posisi/durasi, kontrol',
        (tester) async {
      final fake = FakePlaybackService(
        initialState: PlaybackState(
          source: _seriesSource(),
          position: const Duration(seconds: 120),
          duration: const Duration(seconds: 3600),
          isPlaying: false,
          selectedSubtitle: _subtitleId,
          subtitlesEnabled: true,
        ),
      );
      await pumpPlayer(tester, fake: fake, source: _seriesSource());

      expect(find.text('Breaking Bad'), findsOneWidget);
      expect(find.text('Serial  •  Season 1 • Episode 2  •  2008'),
          findsOneWidget);
      expect(find.text('2:00'), findsOneWidget);
      expect(find.text('1:00:00'), findsOneWidget);
      expect(find.byTooltip('Putar'), findsOneWidget);
      expect(find.text('1.0x'), findsOneWidget);
      expect(find.text('Indonesia — SRT'), findsOneWidget);
      expect(find.byType(Slider), findsNWidgets(2)); // seek + volume
    });

    testWidgets('ketuk Jeda memanggil pause, ketuk Putar memanggil resume',
        (tester) async {
      final fake = FakePlaybackService(
        initialState: PlaybackState(
          source: _movieSource(),
          position: const Duration(seconds: 60),
          duration: const Duration(seconds: 3600),
          isPlaying: true,
        ),
      );
      await pumpPlayer(tester, fake: fake, source: _movieSource());

      await tester.tap(find.byTooltip('Jeda'));
      await tester.pump();
      expect(fake.pauseCalls, 1);
      expect(find.byTooltip('Putar'), findsOneWidget);

      await tester.tap(find.byTooltip('Putar'));
      await tester.pump();
      expect(fake.resumeCalls, 1);
    });

    testWidgets('tombol tutup memanggil stop', (tester) async {
      final fake = FakePlaybackService(
        initialState: PlaybackState(
          source: _movieSource(),
          position: const Duration(seconds: 60),
          duration: const Duration(seconds: 3600),
          isPlaying: false,
        ),
      );
      await pumpPlayer(tester, fake: fake, source: _movieSource());

      await tester.tap(find.byTooltip('Tutup'));
      await tester.pump();
      expect(fake.stopCalls, 1);
    });

    testWidgets('menu subtitle: pilih trek memanggil selectSubtitle',
        (tester) async {
      final fake = FakePlaybackService(
        initialState: PlaybackState(
          source: _movieSource(),
          position: const Duration(seconds: 60),
          duration: const Duration(seconds: 3600),
          isPlaying: false,
        ),
      );
      await pumpPlayer(tester, fake: fake, source: _movieSource());

      await tester.tap(find.text('Subtitle'));
      await tester.pumpAndSettle();
      expect(find.text('Mati'), findsOneWidget);
      expect(find.text('Indonesia — SRT'), findsOneWidget);
      expect(find.text('Inggris — VTT'), findsOneWidget);

      await tester.tap(find.text('Indonesia — SRT'));
      await tester.pump();
      expect(fake.lastSelectedSubtitle, _subtitleId);
    });

    testWidgets('state error: panel ramah + Coba lagi / Kembali',
        (tester) async {
      final fake = FakePlaybackService(
        initialState: const PlaybackState(
          source: null,
          error: 'Tautan sudah kedaluwarsa, coba lagi.',
        ),
      );
      await pumpPlayer(
        tester,
        fake: fake,
        source: _movieSource(),
        autoPlay: false,
      );
      await tester.pumpAndSettle();

      expect(find.text('Video gagal diputar'), findsOneWidget);
      expect(
        find.text('Tautan sudah kedaluwarsa, coba lagi.'),
        findsOneWidget,
      );
      expect(find.text('Coba lagi'), findsOneWidget);
      expect(find.text('Kembali'), findsOneWidget);

      await tester.tap(find.text('Coba lagi'));
      await tester.pump();
      expect(fake.retryCalls, 1);
    });

    testWidgets('state loading: indikator + teks Memuat video…',
        (tester) async {
      final fake = FakePlaybackService(
        initialState: const PlaybackState(isLoading: true),
      );
      await pumpPlayer(
        tester,
        fake: fake,
        source: _movieSource(),
        autoPlay: false,
      );

      expect(find.text('Memuat video…'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('autoPlay memanggil play sekali saat dibuka', (tester) async {
      final fake = FakePlaybackService();
      await pumpPlayer(
        tester,
        fake: fake,
        source: _movieSource(),
        autoPlay: true,
      );
      await tester.pumpAndSettle();

      expect(fake.playCalls, 1);
    });

    testWidgets('menu resolusi: pilih 720p memanggil selectQuality',
        (tester) async {
      const optAuto = VideoQualityOption(id: 'track:auto', label: 'Otomatis');
      const opt1080 = VideoQualityOption(
        id: 'rel:1080p',
        label: '1080p',
        detail: 'HEVC • 3.5 GB',
      );
      const opt720 = VideoQualityOption(
        id: 'rel:720p',
        label: '720p',
        detail: 'H.264 • 1.2 GB',
      );
      final fake = FakePlaybackService(
        initialState: PlaybackState(
          source: _movieSource(),
          position: const Duration(seconds: 60),
          duration: const Duration(seconds: 3600),
          isPlaying: false,
          qualityOptions: const [optAuto, opt1080, opt720],
          selectedQuality: opt1080,
        ),
      );
      await pumpPlayer(tester, fake: fake, source: _movieSource());

      await tester.tap(find.byTooltip('Resolusi'));
      await tester.pumpAndSettle();
      expect(find.text('Otomatis'), findsOneWidget);
      expect(find.text('1080p'), findsWidgets);
      expect(find.text('720p'), findsOneWidget);

      await tester.tap(find.text('720p'));
      await tester.pump();
      expect(fake.selectQualityCalls, 1);
      expect(fake.lastSelectedQuality?.label, '720p');
    });

    testWidgets('indikator mengganti resolusi tampil saat isSwitchingQuality',
        (tester) async {
      final fake = FakePlaybackService(
        initialState: PlaybackState(
          source: _movieSource(),
          isLoading: true,
          isSwitchingQuality: true,
        ),
      );
      await pumpPlayer(
        tester,
        fake: fake,
        source: _movieSource(),
        autoPlay: false,
      );

      expect(find.text('Mengganti resolusi…'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsWidgets);
    });

    testWidgets(
        'mode kompak/mobile: sembunyikan slider volume dan ketuk video toggle kontrol',
        (tester) async {
      tester.view.physicalSize = const Size(720, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      final fake = FakePlaybackService(
        initialState: PlaybackState(
          source: _movieSource(),
          position: const Duration(seconds: 60),
          duration: const Duration(seconds: 3600),
          isPlaying: true,
        ),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [playbackServiceProvider.overrideWith(() => fake)],
          child: MaterialApp(
            theme: pilemTheme,
            home: PlayerScreen(source: _movieSource(), autoPlay: false),
          ),
        ),
      );
      await tester.pump();

      // Hanya 1 Slider (seek), slider volume desktop disembunyikan.
      expect(find.byType(Slider), findsOneWidget);
      expect(find.byTooltip('Kunci sentuh'), findsOneWidget);

      // Ketuk kunci sentuh menyembunyikan kontrol utama lalu ketuk buka mengembalikan.
      await tester.tap(find.byTooltip('Kunci sentuh'));
      await tester.pump();
      expect(find.text('Sentuh terkunci • Ketuk untuk buka'), findsOneWidget);
      expect(find.byType(Slider), findsNothing);

      await tester.tap(find.text('Sentuh terkunci • Ketuk untuk buka'));
      await tester.pump();
      expect(find.byType(Slider), findsOneWidget);
    });

    testWidgets('menu aspek rasio: pilih Zoom / Penuh mengubah mode dan HUD',
        (tester) async {
      final fake = FakePlaybackService(
        initialState: PlaybackState(
          source: _movieSource(),
          position: const Duration(seconds: 60),
          duration: const Duration(seconds: 3600),
          isPlaying: false,
        ),
      );
      await pumpPlayer(tester, fake: fake, source: _movieSource());

      expect(find.byTooltip('Aspek rasio'), findsOneWidget);
      await tester.tap(find.byTooltip('Aspek rasio'));
      await tester.pumpAndSettle();

      for (final mode in PlayerAspectMode.values) {
        expect(find.text(mode.label), findsOneWidget);
      }

      await tester.tap(find.text('Zoom / Penuh'));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Zoom'), findsOneWidget);
      expect(find.text('Zoom / Penuh'), findsOneWidget);

      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Zoom / Penuh'), findsNothing);
    });

    testWidgets(
        'geser vertikal kanan ubah volume dan kiri ubah kecerahan layar',
        (tester) async {
      tester.view.physicalSize = const Size(720, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      final fake = FakePlaybackService(
        initialState: PlaybackState(
          source: _movieSource(),
          position: const Duration(seconds: 60),
          duration: const Duration(seconds: 3600),
          isPlaying: true,
          volume: 0.4,
        ),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [playbackServiceProvider.overrideWith(() => fake)],
          child: MaterialApp(
            theme: pilemTheme,
            home: PlayerScreen(source: _movieSource(), autoPlay: false),
          ),
        ),
      );
      await tester.pump();

      // Geser naik di bagian kanan (x = 540 dari 720) -> atur volume naik.
      await tester.dragFrom(const Offset(540, 220), const Offset(0, -100));
      await tester.pump();
      expect(fake.lastVolume, isNotNull);
      expect(fake.lastVolume!, greaterThan(0.4));
      expect(find.textContaining('Volume '), findsOneWidget);

      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('Volume '), findsNothing);

      final volumeBeforeLeftSwipe = fake.lastVolume;
      // Geser naik di bagian kiri (x = 180 dari 720) -> atur kecerahan tanpa sentuh volume.
      await tester.dragFrom(const Offset(180, 220), const Offset(0, -100));
      await tester.pump();
      expect(find.textContaining('Kecerahan '), findsOneWidget);
      expect(fake.lastVolume, volumeBeforeLeftSwipe);

      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('Kecerahan '), findsNothing);

      // Saat kunci sentuh aktif, geser vertikal diabaikan.
      await tester.tap(find.byTooltip('Kunci sentuh'));
      await tester.pump();
      await tester.dragFrom(const Offset(540, 220), const Offset(0, -100));
      await tester.pump();
      expect(fake.lastVolume, volumeBeforeLeftSwipe);
      expect(find.textContaining('Volume '), findsNothing);
    });

    testWidgets(
      'menu subtitle: buka pengaturan subtitle dari player dan ubah gaya live',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        late ProviderContainer container;
        final fake = FakePlaybackService(
          initialState: PlaybackState(
            source: _movieSource(),
            position: const Duration(seconds: 60),
            duration: const Duration(seconds: 3600),
            isPlaying: false,
          ),
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [playbackServiceProvider.overrideWith(() => fake)],
            child: MaterialApp(
              theme: pilemTheme,
              home: Consumer(
                builder: (context, ref, _) {
                  container = ProviderScope.containerOf(context);
                  return PlayerScreen(source: _movieSource(), autoPlay: false);
                },
              ),
            ),
          ),
        );
        await tester.pump();

        await tester.tap(find.byTooltip('Subtitle'));
        await tester.pumpAndSettle();
        expect(find.text('Atur tampilan subtitle'), findsOneWidget);

        await tester.tap(find.text('Atur tampilan subtitle'));
        await tester.pumpAndSettle();
        expect(find.text('Pengaturan Subtitle'), findsOneWidget);

        final yellowFinder = find.byKey(const ValueKey('sub-color-yellow'));
        await tester.ensureVisible(yellowFinder);
        await tester.tap(yellowFinder);
        await tester.pump();

        final boldFinder = find.byKey(const ValueKey('sub-bold-switch'));
        await tester.ensureVisible(boldFinder);
        await tester.tap(boldFinder);
        await tester.pump();

        final style = container.read(subtitleStyleProvider);
        expect(style.textColorValue, 0xFFFACC15);
        expect(style.bold, isTrue);

        await tester.tap(find.byTooltip('Tutup pengaturan subtitle'));
        await tester.pumpAndSettle();
        expect(find.text('Pengaturan Subtitle'), findsNothing);
      },
    );
  });
}
