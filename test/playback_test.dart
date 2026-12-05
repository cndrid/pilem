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
  final List<mk.SubtitleTrack> subtitleTrackCalls = [];

  void emitPosition(Duration value) => _positionController.add(value);
  void emitDuration(Duration value) => _durationController.add(value);
  void emitPlaying(bool value) => _playingController.add(value);
  void emitCompleted(bool value) => _completedController.add(value);
  void emitError(String message) => _errorController.add(message);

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
  }

  @override
  mk.Player? get player => null;
}

/// Katalog palsu berbasis [FakeCatalogService] yang mencatat berapa kali
/// [refreshStreams] dipanggil dan bisa mengembalikan URL stream segar.
class FakeCatalogServiceForTest extends FakeCatalogService {
  int refreshCalls = 0;
  bool refreshThrows = false;

  /// Bila true, [resolvePlaybackSource] mengembalikan URL stream segar
  /// yang berbeda dari URL awal (untuk membuktikan refresh dipakai).
  bool useRefreshedUrl = false;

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
  });
}
