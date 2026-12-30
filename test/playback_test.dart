import 'dart:async';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Title;
import 'package:media_kit/media_kit.dart' as mk;
import 'package:pilem/data/app_database.dart';
import 'package:pilem/data/fake_catalog_service.dart';
import 'package:pilem/data/repositories.dart';
import 'package:pilem/design/pilem_theme.dart';
import 'package:pilem/models/audio_preferences.dart';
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
  final _bufferingController = StreamController<bool>();
  final _completedController = StreamController<bool>();
  final _errorController = StreamController<String>();
  final _volumeController = StreamController<double>();
  final _rateController = StreamController<double>();
  final _videoTracksController = StreamController<List<mk.VideoTrack>>();
  final _videoTrackController = StreamController<mk.VideoTrack>();
  final _audioTracksController = StreamController<List<mk.AudioTrack>>();
  final _audioTrackController = StreamController<mk.AudioTrack>();
  final _subtitleTracksController = StreamController<List<mk.SubtitleTrack>>();

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration> get durationStream => _durationController.stream;

  @override
  Stream<bool> get playingStream => _playingController.stream;

  @override
  Stream<bool> get bufferingStream => _bufferingController.stream;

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

  @override
  Stream<List<mk.AudioTrack>> get audioTracksStream =>
      _audioTracksController.stream;

  @override
  Stream<mk.AudioTrack> get audioTrackStream => _audioTrackController.stream;

  @override
  Stream<List<mk.SubtitleTrack>> get subtitleTracksStream =>
      _subtitleTracksController.stream;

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
  final List<mk.AudioTrack> audioTrackCalls = [];
  final List<mk.SubtitleTrack> subtitleTrackCalls = [];

  void emitPosition(Duration value) => _positionController.add(value);
  void emitDuration(Duration value) => _durationController.add(value);
  void emitPlaying(bool value) => _playingController.add(value);
  void emitBuffering(bool value) => _bufferingController.add(value);
  void emitCompleted(bool value) => _completedController.add(value);
  void emitError(String message) => _errorController.add(message);
  void emitVideoTracks(List<mk.VideoTrack> tracks) =>
      _videoTracksController.add(tracks);
  void emitVideoTrack(mk.VideoTrack track) =>
      _videoTrackController.add(track);
  void emitAudioTracks(List<mk.AudioTrack> tracks) =>
      _audioTracksController.add(tracks);
  void emitAudioTrack(mk.AudioTrack track) =>
      _audioTrackController.add(track);
  void emitSubtitleTracks(List<mk.SubtitleTrack> tracks) =>
      _subtitleTracksController.add(tracks);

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
  Future<void> setAudioTrack(mk.AudioTrack track) async {
    audioTrackCalls.add(track);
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
    await _bufferingController.close();
    await _completedController.close();
    await _errorController.close();
    await _volumeController.close();
    await _rateController.close();
    await _videoTracksController.close();
    await _videoTrackController.close();
    await _audioTracksController.close();
    await _audioTrackController.close();
    await _subtitleTracksController.close();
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

  String? lastOnlineSearchQuery;
  String? lastOnlineSearchLanguage;
  String? preparedSrtPath;

  @override
  Future<bool> hasOnlineSubtitleSearch() async => true;

  @override
  Future<List<SubtitleTrack>> searchOnlineSubtitles({
    required String query,
    String language = 'indonesian',
    int? releaseYear,
    int? season,
    int? episode,
  }) async {
    lastOnlineSearchQuery = query;
    lastOnlineSearchLanguage = language;
    if (language == 'indonesian') {
      return const [
        SubtitleTrack(
          name: 'Tantara.S01E01.WEB.H264-9Minus5in.id',
          url: 'subsource://9001',
          language: 'id',
          format: SubtitleFormat.srt,
        ),
      ];
    }
    if (language == 'english') {
      return const [
        SubtitleTrack(
          name: 'Tantara.S01E01.WEB.H264.en',
          url: 'subsource://9002',
          language: 'en',
          format: SubtitleFormat.srt,
        ),
      ];
    }
    return const [];
  }

  @override
  Future<SubtitleTrack> prepareSubtitle(
    SubtitleTrack track, {
    int? season,
    int? episode,
  }) async {
    if (track.url.startsWith('subsource://') && preparedSrtPath != null) {
      return SubtitleTrack(
        name: track.name,
        url: track.url,
        language: track.language,
        format: SubtitleFormat.srt,
        localPath: preparedSrtPath,
      );
    }
    return track;
  }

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
    return super.refreshStreams(
      provider,
      subjectId,
      season: season,
      episode: episode,
      audioId: audioId,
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
  mk.SubtitleTrack? lastSelectedEmbeddedSubtitle;
  String? lastLoadedLocalSubtitlePath;
  int selectQualityCalls = 0;
  VideoQualityOption? lastSelectedQuality;
  int playNextEpisodeCalls = 0;

  @override
  PlaybackState build() => _initialState;

  @override
  Future<bool> playNextEpisode() async {
    playNextEpisodeCalls++;
    return true;
  }

  @override
  mk.Player? get player => null;

  @override
  Future<void> play({required PlaybackSource source, bool startPaused = false}) async {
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
}) {
  return PlaybackSource(
    url: 'https://stream.pilem.local/1080p',
    headers: const {'User-Agent': 'Pilem/0.1.0'},
    subtitles: subtitles,
    selectedSubtitle: subtitle,
    title: _movieTitle,
    resumePosition: resume,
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
          playbackDelayProvider.overrideWithValue((_) async {}),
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

    test('play membuka URL + header + Media.start di resumePosition',
        () async {
      await service.play(source: _movieSource(resume: const Duration(minutes: 10)));

      expect(engine.openCalls, 1);
      expect(engine.openedMedia.single.uri, 'https://stream.pilem.local/1080p');
      expect(
        engine.openedMedia.single.httpHeaders?['User-Agent'],
        'Pilem/0.1.0',
      );
      // Posisi awal lewat Media.start, bukan seek tepat setelah open
      // (seek saat media belum siap bisa diabaikan mpv).
      expect(engine.openedMedia.single.start, const Duration(minutes: 10));
      expect(engine.seekCalls, isEmpty);
      expect(container.read(playbackServiceProvider).position,
          const Duration(minutes: 10));
      expect(container.read(playbackServiceProvider).isPlaying, isTrue);
      expect(container.read(playbackServiceProvider).isLoading, isFalse);
    });

    test('fallback resume: engine mulai dari awal, seek sekali setelah '
        'durasi diketahui', () async {
      await service.play(source: _movieSource(resume: const Duration(minutes: 10)));

      // Engine mengabaikan start: posisi jalan dari awal, durasi belum tahu.
      engine.emitPosition(const Duration(seconds: 1));
      await _flush();
      expect(engine.seekCalls, isEmpty);
      // Posisi awal tidak menimpa posisi resume di state.
      expect(container.read(playbackServiceProvider).position,
          const Duration(minutes: 10));

      engine.emitDuration(const Duration(seconds: 3600));
      // Posisi berikutnya membuktikan engine benar-benar dari awal.
      engine.emitPosition(const Duration(seconds: 2));
      await _flush();
      expect(engine.seekCalls, [const Duration(minutes: 10)]);

      // Sekali saja: event berikutnya tidak seek lagi.
      engine.emitPosition(const Duration(seconds: 2));
      engine.emitDuration(const Duration(seconds: 3600));
      await _flush();
      expect(engine.seekCalls, [const Duration(minutes: 10)]);
    });

    test('fallback resume tidak seek bila Media.start bekerja', () async {
      await service.play(source: _movieSource(resume: const Duration(minutes: 10)));

      engine.emitDuration(const Duration(seconds: 3600));
      engine.emitPosition(const Duration(minutes: 10, seconds: 1));
      await _flush();
      expect(engine.seekCalls, isEmpty);
      expect(container.read(playbackServiceProvider).position,
          const Duration(minutes: 10, seconds: 1));
    });

    test('seek manual pengguna membatalkan fallback resume', () async {
      await service.play(source: _movieSource(resume: const Duration(minutes: 10)));
      engine.emitPosition(const Duration(seconds: 1));
      await service.seek(const Duration(seconds: 30));
      engine.emitDuration(const Duration(seconds: 3600));
      engine.emitPosition(const Duration(seconds: 31));
      await _flush();
      expect(engine.seekCalls, [const Duration(seconds: 30)]);
    });

    test('fallback resume kedaluwarsa setelah jendela waktu', () async {
      await service.play(source: _movieSource(resume: const Duration(minutes: 10)));
      now = now.add(const Duration(seconds: 16));
      engine.emitDuration(const Duration(seconds: 3600));
      engine.emitPosition(const Duration(seconds: 3));
      await _flush();
      expect(engine.seekCalls, isEmpty);
      expect(container.read(playbackServiceProvider).position,
          const Duration(seconds: 3));
    });

    test('play tanpa resume tidak seek', () async {
      await service.play(source: _movieSource());

      expect(engine.openCalls, 1);
      expect(engine.openedMedia.single.start, isNull);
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

    group('refresh token kedaluwarsa (maks 1x)', () {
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
        expect(engine.openedMedia.last.start, const Duration(seconds: 420));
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
    });

    group('pemilihan trek audio & preferensi bahasa', () {
      test(
        'otomatis memilih audio English daripada dub Hindi default (kode bahasa & title)',
        () async {
          await service.play(source: _movieSource());

          engine.emitAudioTracks([
            mk.AudioTrack.auto(),
            mk.AudioTrack.no(),
            const mk.AudioTrack('1', 'Hindi', 'hin', isDefault: true, codec: 'aac'),
            const mk.AudioTrack('2', 'English', 'eng', codec: 'eac3'),
          ]);
          await Future<void>.delayed(Duration.zero);

          final state1 = container.read(playbackServiceProvider);
          expect(state1.audioTracks.map((t) => t.id).toList(), ['1', '2']);
          expect(state1.selectedAudioTrack?.id, '2');
          expect(state1.audioLabel, 'English');
          expect(engine.audioTrackCalls.single.id, '2');

          // Kasus language 'und' (deteksi dari title).
          await service.play(source: _movieSource());
          engine.emitAudioTracks([
            mk.AudioTrack.auto(),
            const mk.AudioTrack('10', 'Hindi DD+ 5.1', 'und', isDefault: true),
            const mk.AudioTrack('11', 'English AAC 2.0', 'und'),
          ]);
          await Future<void>.delayed(Duration.zero);

          final state2 = container.read(playbackServiceProvider);
          expect(state2.selectedAudioTrack?.id, '11');
          expect(engine.audioTrackCalls.last.id, '11');
        },
      );

      test(
        'menghormati preferensi non_hindi dan auto dari SettingsRepository',
        () async {
          final settings = container.read(settingsRepositoryProvider);
          await settings.setString(
            preferredAudioLanguageSettingKey,
            'non_hindi',
          );

          await service.play(source: _movieSource());
          engine.emitAudioTracks([
            const mk.AudioTrack('1', 'Hindi Dub', 'hi', isDefault: true),
            const mk.AudioTrack('2', 'Korean Original', 'ko'),
          ]);
          await Future<void>.delayed(Duration.zero);

          expect(
            container.read(playbackServiceProvider).selectedAudioTrack?.id,
            '2',
          );
          expect(engine.audioTrackCalls.single.id, '2');

          // Mode auto mengikuti bawaan file tanpa memanggil setAudioTrack.
          engine.audioTrackCalls.clear();
          await settings.setString(preferredAudioLanguageSettingKey, 'auto');
          await service.play(source: _movieSource());
          engine.emitAudioTracks([
            const mk.AudioTrack('1', 'Hindi Dub', 'hi', isDefault: true),
            const mk.AudioTrack('2', 'English', 'en'),
          ]);
          await Future<void>.delayed(Duration.zero);

          expect(
            container.read(playbackServiceProvider).selectedAudioTrack?.id,
            '1',
          );
          expect(engine.audioTrackCalls, isEmpty);
        },
      );

      test(
        'selectAudioTrack manual bertahan saat daftar trek dikirim ulang',
        () async {
          await service.play(source: _movieSource());
          const hindi = mk.AudioTrack('1', 'Hindi', 'hi', isDefault: true);
          const english = mk.AudioTrack('2', 'English', 'en');
          engine.emitAudioTracks([hindi, english]);
          await Future<void>.delayed(Duration.zero);

          await service.selectAudioTrack(hindi);
          expect(
            container.read(playbackServiceProvider).selectedAudioTrack?.id,
            '1',
          );
          expect(
            container.read(playbackServiceProvider).audioLabel,
            'Hindi',
          );

          // Emisi ulang daftar trek tidak boleh menimpa pilihan manual user.
          engine.emitAudioTracks([hindi, english]);
          await Future<void>.delayed(Duration.zero);
          expect(
            container.read(playbackServiceProvider).selectedAudioTrack?.id,
            '1',
          );
        },
      );
    });

    group('reconnect otomatis, buffering & episode berikutnya', () {
      test(
        'koneksi putus sebentar saat memutar -> reconnect otomatis dari posisi terakhir tanpa error',
        () async {
          await service.play(source: _movieSource());
          engine.emitPosition(const Duration(minutes: 5));
          await _flush();

          // Coba reconnect ke-1 gagal, coba ke-2 berhasil.
          engine.openError = Exception('Connection reset');
          engine.openThrowCount = 1;
          engine.emitError('Connection timed out');
          await _flush();

          final state = container.read(playbackServiceProvider);
          expect(engine.openCalls, 3);
          expect(engine.openedMedia.last.start, const Duration(minutes: 5));
          expect(catalog.refreshCalls, 0);
          expect(state.hasError, isFalse);
          expect(state.isReconnecting, isFalse);
          expect(state.reconnectAttempt, 0);
          expect(state.isPlaying, isTrue);
        },
      );

      test(
        'reconnect gagal 3x -> coba refresh stream sekali sebelum tampilkan error',
        () async {
          catalog.useRefreshedUrl = true;
          await service.play(source: _movieSource());

          engine.openError = Exception('Socket timeout');
          engine.openThrowCount = 3;
          engine.emitError('Read timed out');
          await _flush();

          final state = container.read(playbackServiceProvider);
          expect(engine.openCalls, 5);
          expect(catalog.refreshCalls, 1);
          expect(
            engine.openedMedia.last.uri,
            'https://stream.pilem.local/segar',
          );
          expect(state.hasError, isFalse);
          expect(state.isReconnecting, isFalse);
        },
      );

      test('error fatal (format tidak didukung) tidak memicu reconnect', () async {
        await service.play(source: _movieSource());

        engine.emitError('Unrecognized file format');
        await _flush();

        final state = container.read(playbackServiceProvider);
        expect(engine.openCalls, 1);
        expect(catalog.refreshCalls, 0);
        expect(state.hasError, isTrue);
        expect(state.isReconnecting, isFalse);
      });

      test('bufferingStream memperbarui PlaybackState.isBuffering', () async {
        await service.play(source: _movieSource());
        expect(container.read(playbackServiceProvider).isBuffering, isFalse);

        engine.emitBuffering(true);
        await _flush();
        expect(container.read(playbackServiceProvider).isBuffering, isTrue);

        engine.emitBuffering(false);
        await _flush();
        expect(container.read(playbackServiceProvider).isBuffering, isFalse);
      });

      test(
        'nextEpisode otomatis terdeteksi & playNextEpisode memutar episode lanjutan (termasuk pindah season)',
        () async {
          await service.play(source: _seriesSource());
          await _flush();

          var state = container.read(playbackServiceProvider);
          expect(state.nextEpisode?.shortLabel, 'S01E03');

          final okNextEp = await service.playNextEpisode();
          await _flush();
          expect(okNextEp, isTrue);

          state = container.read(playbackServiceProvider);
          expect(state.source?.seasonNumber, 1);
          expect(state.source?.episodeNumber, 3);
          expect(state.nextEpisode?.shortLabel, 'S02E01');

          // Pindah dari S01E03 ke S02E01.
          final okNextSeason = await service.playNextEpisode();
          await _flush();
          expect(okNextSeason, isTrue);

          state = container.read(playbackServiceProvider);
          expect(state.source?.seasonNumber, 2);
          expect(state.source?.episodeNumber, 1);

          // Episode terakhir (S02E03) tidak punya episode lanjutan.
          await service.play(
            source: const PlaybackSource(
              url: 'https://stream.pilem.local/s2e3',
              title: _seriesTitle,
              seasonNumber: 2,
              episodeNumber: 3,
            ),
          );
          await _flush();
          expect(container.read(playbackServiceProvider).nextEpisode, isNull);
        },
      );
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

    testWidgets('menampilkan judul, info episode, posisi/durasi, kontrol terpadu',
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
      expect(find.byKey(const ValueKey('player-settings-btn')), findsOneWidget);
      expect(find.byTooltip('Aspek rasio'), findsOneWidget);
      expect(find.byTooltip('Tutup'), findsOneWidget);
      expect(find.byType(Slider), findsOneWidget);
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

    testWidgets('kursor hilang bersama kontrol saat memutar, muncul lagi '
        'saat hover', (tester) async {
      final fake = FakePlaybackService(
        initialState: PlaybackState(
          source: _movieSource(),
          position: const Duration(seconds: 60),
          duration: const Duration(seconds: 3600),
          isPlaying: true,
        ),
      );
      await pumpPlayer(tester, fake: fake, source: _movieSource());

      MouseCursor? playerCursor() {
        for (final region
            in tester.widgetList<MouseRegion>(find.byType(MouseRegion))) {
          if (region.onHover != null) return region.cursor;
        }
        return null;
      }

      expect(playerCursor(), SystemMouseCursors.basic);

      // Kontrol auto-hide setelah 3 detik memutar -> kursor ikut hilang.
      await tester.pump(const Duration(seconds: 3, milliseconds: 100));
      expect(playerCursor(), SystemMouseCursors.none);

      // Gerakan mouse memunculkan kontrol + kursor lagi.
      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await gesture.addPointer(location: const Offset(640, 400));
      await gesture.moveTo(const Offset(641, 400));
      await tester.pump();
      expect(playerCursor(), SystemMouseCursors.basic);
      await gesture.removePointer();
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

      await tester.tap(find.byKey(const ValueKey('player-settings-btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Subtitle'));
      await tester.pumpAndSettle();
      expect(find.text('Mati'), findsWidgets);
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

      await tester.tap(find.byKey(const ValueKey('player-settings-btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kualitas'));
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

        await tester.tap(find.byKey(const ValueKey('player-settings-btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Subtitle'));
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

    test('trek subtitle bawaan video & muat file subtitle lokal', () async {
      final engine = FakePlaybackEngine();
      final db = await _openDb();
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          playbackEngineProvider.overrideWithValue(engine),
          catalogServiceProvider.overrideWithValue(FakeCatalogServiceForTest()),
        ],
      );
      addTearDown(container.dispose);

      final service = container.read(playbackServiceProvider.notifier);
      await service.play(source: _movieSource());

      // Emit trek bawaan + trek eksternal (harus disaring agar hanya bawaan).
      engine.emitSubtitleTracks([
        mk.SubtitleTrack.auto(),
        mk.SubtitleTrack.no(),
        mk.SubtitleTrack.uri('https://ext.local/id.srt', title: 'Ext'),
        const mk.SubtitleTrack('1', 'Indonesian', 'id'),
        const mk.SubtitleTrack('2', 'English', 'en'),
      ]);
      await Future<void>.delayed(Duration.zero);

      final withEmbedded = container.read(playbackServiceProvider);
      expect(withEmbedded.embeddedSubtitles.map((t) => t.id).toList(), [
        '1',
        '2',
      ]);

      await service.selectEmbeddedSubtitle(withEmbedded.embeddedSubtitles.first);
      final afterSelectEmbedded = container.read(playbackServiceProvider);
      expect(afterSelectEmbedded.subtitlesEnabled, isTrue);
      expect(afterSelectEmbedded.selectedEmbeddedSubtitle?.id, '1');
      expect(afterSelectEmbedded.selectedSubtitle, isNull);
      expect(engine.subtitleTrackCalls.last.id, '1');

      // Uji muat file lokal (.srt) dengan tanda kutip di luar.
      final tempDir = Directory.systemTemp.createTempSync('pilem_sub_test_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final srtFile = File('${tempDir.path}/movie.id.srt')
        ..writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\nHalo\n');

      final loaded = await service.loadLocalSubtitleFile('"${srtFile.path}"');
      expect(loaded, isTrue);
      final afterLocal = container.read(playbackServiceProvider);
      expect(afterLocal.subtitlesEnabled, isTrue);
      expect(afterLocal.selectedEmbeddedSubtitle, isNull);
      expect(afterLocal.selectedSubtitle?.localPath, srtFile.path);
      expect(
        afterLocal.source?.subtitles.any((s) => s.localPath == srtFile.path),
        isTrue,
      );
      expect(engine.subtitleTrackCalls.last.id, Uri.file(srtFile.path).toString());

      // Tolak file yang tidak ada atau ekstensi tidak didukung.
      expect(
        await service.loadLocalSubtitleFile('${tempDir.path}/missing.srt'),
        isFalse,
      );
      final badFile = File('${tempDir.path}/notes.txt')..writeAsStringSync('x');
      expect(await service.loadLocalSubtitleFile(badFile.path), isFalse);
    });

    testWidgets(
      'menu subtitle: tampilkan trek bawaan dan dialog muat file lokal',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        final tempDir = Directory.systemTemp.createTempSync('pilem_ui_sub_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final srtFile = File('${tempDir.path}/film.srt')
          ..writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\nTes\n');

        final engine = FakePlaybackEngine();
        final db = await _openDb();
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            playbackEngineProvider.overrideWithValue(engine),
            catalogServiceProvider.overrideWithValue(
              FakeCatalogServiceForTest(),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: pilemTheme,
              home: PlayerScreen(source: _movieSource(), autoPlay: false),
            ),
          ),
        );
        await container.read(playbackServiceProvider.notifier).play(
          source: _movieSource(),
        );
        engine.emitSubtitleTracks([
          const mk.SubtitleTrack('1', 'Indonesian', 'id'),
        ]);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('player-settings-btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Subtitle'));
        await tester.pumpAndSettle();
        expect(find.text('Indonesian (id) (Bawaan)'), findsOneWidget);
        expect(
          find.text('Muat file subtitle (.srt / .vtt)...'),
          findsOneWidget,
        );

        await tester.tap(find.text('Muat file subtitle (.srt / .vtt)...'));
        await tester.pumpAndSettle();
        expect(find.text('Muat File Subtitle Lokal'), findsOneWidget);

        await tester.enterText(
          find.byKey(const ValueKey('local-sub-path-field')),
          srtFile.path,
        );
        await tester.tap(find.byKey(const ValueKey('local-sub-load-btn')));
        await tester.pumpAndSettle();

        final state = container.read(playbackServiceProvider);
        expect(state.subtitlesEnabled, isTrue);
        expect(state.selectedSubtitle?.localPath, srtFile.path);
      },
    );

    testWidgets(
      'menu subtitle: buka panel Unduh Subtitle, pilih bahasa, unduh dan terapkan',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        final tempDir = Directory.systemTemp.createTempSync('pilem_dl_sub_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final srtFile = File('${tempDir.path}/subsource_9001.srt')
          ..writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\nSub Indo\n');

        final engine = FakePlaybackEngine();
        final db = await _openDb();
        addTearDown(db.close);
        final catalog = FakeCatalogServiceForTest()
          ..preparedSrtPath = srtFile.path;
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            playbackEngineProvider.overrideWithValue(engine),
            catalogServiceProvider.overrideWithValue(catalog),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: pilemTheme,
              home: PlayerScreen(source: _movieSource(), autoPlay: false),
            ),
          ),
        );
        await container.read(playbackServiceProvider.notifier).play(
          source: _movieSource(),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('player-settings-btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Subtitle'));
        await tester.pumpAndSettle();
        expect(find.text('Unduh Subtitle'), findsOneWidget);

        await tester.tap(find.text('Unduh Subtitle'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('download-sub-query-field')),
          findsOneWidget,
        );
        expect(catalog.lastOnlineSearchQuery, 'Dune: Part Two');
        expect(catalog.lastOnlineSearchLanguage, 'indonesian');
        expect(
          find.text('Tantara.S01E01.WEB.H264-9Minus5in.id'),
          findsOneWidget,
        );

        // Pindah ke chip English memicu pencarian bahasa English.
        await tester.tap(find.byKey(const ValueKey('download-sub-lang-english')));
        await tester.pumpAndSettle();
        expect(catalog.lastOnlineSearchLanguage, 'english');
        expect(find.text('Tantara.S01E01.WEB.H264.en'), findsOneWidget);

        // Kembali ke Indonesia lalu ketuk hasil untuk mengunduh & menerapkan.
        await tester.tap(
          find.byKey(const ValueKey('download-sub-lang-indonesian')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Tantara.S01E01.WEB.H264-9Minus5in.id'));
        await tester.pumpAndSettle();

        final state = container.read(playbackServiceProvider);
        expect(state.subtitlesEnabled, isTrue);
        expect(state.selectedSubtitle?.url, 'subsource://9001');
        expect(state.selectedSubtitle?.localPath, srtFile.path);
        expect(
          engine.subtitleTrackCalls.last.id,
          Uri.file(srtFile.path).toString(),
        );
      },
    );

    testWidgets(
      'menu audio: ganti trek audio manual dan ubah bahasa audio default',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        final engine = FakePlaybackEngine();
        final db = await _openDb();
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            playbackEngineProvider.overrideWithValue(engine),
            catalogServiceProvider.overrideWithValue(
              FakeCatalogServiceForTest(),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: pilemTheme,
              home: PlayerScreen(source: _movieSource(), autoPlay: false),
            ),
          ),
        );
        await container
            .read(playbackServiceProvider.notifier)
            .play(source: _movieSource());
        engine.emitAudioTracks([
          const mk.AudioTrack('1', 'Hindi', 'hin', isDefault: true, codec: 'aac'),
          const mk.AudioTrack('2', 'English', 'eng', codec: 'eac3'),
        ]);
        await tester.pumpAndSettle();

        // Awalnya otomatis memilih English sesuai default 'en'.
        expect(
          container.read(playbackServiceProvider).selectedAudioTrack?.id,
          '2',
        );

        await tester.tap(find.byKey(const ValueKey('player-settings-btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Audio'));
        await tester.pumpAndSettle();
        expect(find.text('Hindi'), findsOneWidget);
        expect(find.text('English'), findsWidgets);

        await tester.tap(find.text('Hindi'));
        await tester.pumpAndSettle();

        expect(
          container.read(playbackServiceProvider).selectedAudioTrack?.id,
          '1',
        );
        expect(engine.audioTrackCalls.last.id, '1');

        // Buka lagi menu Pengaturan -> Audio dan ubah Bahasa Audio Default ke Jepang.
        await tester.tap(find.byKey(const ValueKey('player-settings-btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Audio'));
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('Default:'));
        await tester.pumpAndSettle();

        expect(find.text('Bahasa Audio Default'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('player-audio-pref-ja')));
        await tester.pumpAndSettle();

        expect(
          await container
              .read(settingsRepositoryProvider)
              .getString(preferredAudioLanguageSettingKey),
          'ja',
        );
        expect(container.read(preferredAudioLanguageProvider), 'ja');
      },
    );

    testWidgets(
      'tombol Episode Berikutnya muncul untuk serial dan memanggil playNextEpisode',
      (tester) async {
        final fake = FakePlaybackService(
          initialState: PlaybackState(
            source: _seriesSource(),
            isPlaying: true,
            duration: const Duration(minutes: 40),
            position: const Duration(minutes: 10),
            nextEpisode: const NextEpisodeInfo(
              seasonNumber: 1,
              episodeNumber: 3,
              episodeTitle: 'Episode 3',
            ),
          ),
        );
        await pumpPlayer(tester, fake: fake, source: _seriesSource());

        final nextBtn = find.byKey(const ValueKey('player-next-episode-btn'));
        expect(nextBtn, findsOneWidget);

        await tester.tap(nextBtn);
        await tester.pump();
        expect(fake.playNextEpisodeCalls, 1);
      },
    );

    testWidgets(
      'kartu auto-play episode berikutnya muncul saat selesai, hitung mundur, dan bisa dibatalkan',
      (tester) async {
        final fake = FakePlaybackService(
          initialState: PlaybackState(
            source: _seriesSource(),
            isPlaying: false,
            isCompleted: false,
            duration: const Duration(minutes: 40),
            position: const Duration(minutes: 40),
            nextEpisode: const NextEpisodeInfo(
              seasonNumber: 1,
              episodeNumber: 3,
              episodeTitle: 'Episode 3',
            ),
          ),
        );
        await pumpPlayer(tester, fake: fake, source: _seriesSource());

        // Simulasikan akhir episode agar listener memicu countdown 10 detik.
        fake.state = fake.state.copyWith(isCompleted: true);
        await tester.pump();

        expect(find.byKey(const ValueKey('next-episode-card')), findsOneWidget);
        expect(find.text('EPISODE BERIKUTNYA'), findsOneWidget);
        expect(
          find.text('Memutar otomatis dalam 10 dtk'),
          findsOneWidget,
        );

        await tester.pump(const Duration(seconds: 2));
        expect(
          find.text('Memutar otomatis dalam 8 dtk'),
          findsOneWidget,
        );

        // Batalkan auto-play -> kartu hilang dan countdown tidak memicu playNextEpisode.
        await tester.tap(
          find.byKey(const ValueKey('next-episode-cancel-btn')),
        );
        await tester.pump();
        expect(find.byKey(const ValueKey('next-episode-card')), findsNothing);

        await tester.pump(const Duration(seconds: 10));
        expect(fake.playNextEpisodeCalls, 0);
      },
    );

    testWidgets(
      'indikator Menyambungkan ulang tampil saat isReconnecting == true',
      (tester) async {
        final fake = FakePlaybackService(
          initialState: PlaybackState(
            source: _movieSource(),
            isLoading: true,
            isReconnecting: true,
            reconnectAttempt: 2,
          ),
        );
        await pumpPlayer(tester, fake: fake, source: _movieSource());

        expect(find.text('Menyambungkan ulang (2/3)…'), findsOneWidget);
      },
    );
  });
}

Future<AppDatabase> _openDb() async {
  final db = AppDatabase.forTest(NativeDatabase.memory());
  await db.customSelect('SELECT 1').get();
  return db;
}
