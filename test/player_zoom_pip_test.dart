import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Title;
import 'package:media_kit/media_kit.dart' as mk;
import 'package:pilem/design/pilem_theme.dart';
import 'package:pilem/models/catalog.dart';
import 'package:pilem/screens/player_screen.dart';
import 'package:pilem/services/playback_service.dart';

class _FakePlaybackService extends PlaybackService {
  _FakePlaybackService(this._initialState);

  final PlaybackState _initialState;

  @override
  PlaybackState build() => _initialState;

  @override
  mk.Player? get player => null;

  @override
  Future<void> setVolume(double volume) async {
    state = state.copyWith(volume: volume);
  }

  @override
  Future<void> stop() async {
    state = state.copyWith(isPlaying: false);
  }
}

const _title = Title(
  provider: 'moviebox',
  subjectId: 'mb-film-zoom',
  mediaType: MediaType.movie,
  title: 'Film Zoom',
  releaseYear: 2024,
);

PlaybackSource _source() => const PlaybackSource(
  url: 'https://stream.pilem.local/1080p',
  title: _title,
);

void main() {
  group('pinch-zoom helper', () {
    test('skala di-clamp 0,85..3,0', () {
      expect(clampPlayerZoomScale(0.5), playerZoomMinScale);
      expect(clampPlayerZoomScale(1.5), 1.5);
      expect(clampPlayerZoomScale(9), playerZoomMaxScale);
    });

    test('offset pan di-clamp, skala <= 1 tidak boleh bergeser', () {
      const viewport = Size(800, 400);
      expect(
        clampPlayerZoomOffset(
          offset: const Offset(999, -999),
          scale: 2,
          viewport: viewport,
        ),
        const Offset(400, -200),
      );
      expect(
        clampPlayerZoomOffset(
          offset: const Offset(50, 50),
          scale: 1,
          viewport: viewport,
        ),
        Offset.zero,
      );
    });

    test('zoom mengelilingi titik fokus, bukan tengah layar', () {
      const viewport = Size(800, 400);
      // Fokus di kanan-tengah, zoom 1x -> 2x tanpa fokus bergerak:
      // offset harus bergeser ke kiri supaya titik di bawah jari diam.
      final offset = playerZoomOffsetForFocal(
        startOffset: Offset.zero,
        startScale: 1,
        newScale: 2,
        startFocal: const Offset(600, 200),
        currentFocal: const Offset(600, 200),
        viewport: viewport,
      );
      expect(offset, const Offset(-200, 0));
    });
  });

  group('PiP helper', () {
    test('rasio aspek dari dimensi video, fallback 16:9', () {
      expect(clampedPipAspect(1920, 1080), (16, 9));
      expect(clampedPipAspect(1280, 720), (16, 9));
      expect(clampedPipAspect(null, null), (16, 9));
      expect(clampedPipAspect(0, 0), (16, 9));
    });

    test('rasio ekstrem di-clamp ke batas Android 0,41841..2,39', () {
      expect(clampedPipAspect(3840, 800), (239, 100));
      expect(clampedPipAspect(720, 1920), (100, 239));
    });

    test('auto-PiP hanya Android + sedang diputar + belum ditutup', () {
      bool check({
        bool isAndroid = true,
        bool isPlaying = true,
        bool hasSource = true,
        bool hasError = false,
        bool isClosing = false,
      }) => shouldAutoEnterPip(
        isAndroid: isAndroid,
        isPlaying: isPlaying,
        hasSource: hasSource,
        hasError: hasError,
        isClosing: isClosing,
      );
      expect(check(), isTrue);
      expect(check(isAndroid: false), isFalse);
      expect(check(isPlaying: false), isFalse);
      expect(check(hasError: true), isFalse);
      expect(check(isClosing: true), isFalse);
    });
  });

  group('PlayerScreen pinch-zoom (widget)', () {
    Future<void> pumpPlayer(WidgetTester tester) async {
      tester.view.physicalSize = const Size(720, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      final fake = _FakePlaybackService(
        PlaybackState(
          source: _source(),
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
            home: PlayerScreen(source: _source(), autoPlay: false),
          ),
        ),
      );
      await tester.pump();
    }

    double zoomScaleOf(WidgetTester tester) {
      final t = tester.widget<Transform>(
        find.byKey(const ValueKey('player-zoom-scale')),
      );
      return t.transform.storage[0];
    }

    Future<void> pinchOut(WidgetTester tester) async {
      final g1 = await tester.createGesture();
      final g2 = await tester.createGesture();
      await g1.down(const Offset(300, 130));
      await g2.down(const Offset(420, 130));
      await tester.pump();
      await g1.moveTo(const Offset(240, 130));
      await g2.moveTo(const Offset(480, 130));
      await tester.pump();
      await g1.moveTo(const Offset(200, 130));
      await g2.moveTo(const Offset(520, 130));
      await tester.pump();
      await g1.up();
      await g2.up();
      await tester.pump();
    }

    testWidgets('pinch memperbesar video + indikator %, ketuk 2x reset',
        (tester) async {
      await pumpPlayer(tester);
      // Host tes bukan Android: tombol PiP memang tidak ditampilkan
      // (Windows/desktop tidak mendukung PiP).
      expect(find.byKey(const ValueKey('player-pip-btn')), findsNothing);

      await pinchOut(tester);
      expect(zoomScaleOf(tester), greaterThan(1.5));
      expect(find.byKey(const ValueKey('player-zoom-indicator')),
          findsOneWidget);
      expect(find.textContaining('Zoom '), findsOneWidget);

      // Ketuk dua kali di area video: zoom reset ke 100%.
      await tester.tapAt(const Offset(200, 130));
      await tester.pump();
      await tester.tapAt(const Offset(200, 130));
      await tester.pump();
      expect(zoomScaleOf(tester), 1.0);
      expect(find.text('Zoom 100%'), findsOneWidget);

      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('kunci sentuh: pinch tidak mengubah zoom', (tester) async {
      await pumpPlayer(tester);
      await tester.tap(find.byTooltip('Kunci sentuh'));
      await tester.pump();
      expect(find.text('Sentuh terkunci • Ketuk untuk buka'), findsOneWidget);

      await pinchOut(tester);
      expect(zoomScaleOf(tester), 1.0);
      expect(find.byKey(const ValueKey('player-zoom-indicator')),
          findsNothing);

      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets(
        'setelah pinch-zoom, geser 1 jari vertikal tetap atur volume & '
        'kecerahan tanpa menggeser video', (tester) async {
      await pumpPlayer(tester);
      await pinchOut(tester);
      final scaleBefore = zoomScaleOf(tester);
      expect(scaleBefore, greaterThan(1.5));

      Future<void> swipeUpAt(double x) async {
        final g = await tester.startGesture(Offset(x, 220));
        await tester.pump();
        await g.moveTo(Offset(x, 180));
        await tester.pump();
        await g.moveTo(Offset(x, 120));
        await tester.pump();
        await g.up();
        await tester.pump();
      }

      // Geser 1 jari vertikal ke atas di sisi kanan (x = 560) -> Volume.
      await swipeUpAt(560);
      expect(find.textContaining('Volume '), findsOneWidget);
      expect(zoomScaleOf(tester), closeTo(scaleBefore, 0.001));

      // Geser 1 jari vertikal ke atas di sisi kiri (x = 160) -> Kecerahan.
      await swipeUpAt(160);
      expect(find.textContaining('Kecerahan '), findsOneWidget);
      expect(zoomScaleOf(tester), closeTo(scaleBefore, 0.001));

      await tester.pump(const Duration(seconds: 2));
    });
  });
}
