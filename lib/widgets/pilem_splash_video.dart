import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// Warna latar video splash. Latar video diratakan ke warna aplikasi
/// `#0A0F0D`; nilai ini adalah hasil decode H.264-nya (`#080D0C`) agar
/// letterbox menyatu persis dengan video tanpa garis sambungan.
const pilemSplashBackground = Color(0xFF080D0C);

/// Abstraksi pemutar splash agar bisa dites dengan pemutar palsu.
abstract class SplashVideoPlayer {
  Widget buildVideo();
  Stream<bool> get completed;
  Stream<String> get errors;
  Future<void> start();
  Future<void> dispose();
}

/// Pemutar splash nyata memakai media_kit (stack yang sama dengan pemutar film).
class MediaKitSplashVideoPlayer implements SplashVideoPlayer {
  MediaKitSplashVideoPlayer() {
    _player = Player();
    _controller = VideoController(_player);
  }

  late final Player _player;
  late final VideoController _controller;

  @override
  Widget buildVideo() => Video(
    controller: _controller,
    controls: NoVideoControls,
    fit: BoxFit.contain,
    fill: pilemSplashBackground,
    subtitleViewConfiguration: const SubtitleViewConfiguration(
      visible: false,
    ),
  );

  @override
  Stream<bool> get completed => _player.stream.completed;

  @override
  Stream<String> get errors => _player.stream.error;

  @override
  Future<void> start() async {
    await _player.setVolume(0);
    await _player.open(
      Media('asset:///assets/video/pilem_splash.mp4'),
      play: true,
    );
  }

  @override
  Future<void> dispose() => _player.dispose();
}

/// Splash pembuka video logo Pilem.
///
/// - Latar penuh warna video; video di tengah `BoxFit.contain` sehingga logo
///   tidak pernah terpotong: Android portrait ter-letterbox di latar yang
///   sama, Windows landscape mengisi layar.
/// - Selesai otomatis saat video tamat; ketuk/klik untuk melewati.
/// - Pengaman: timeout 5 detik dan galat pemutar langsung masuk Beranda,
///   tidak pernah macet di splash.
class PilemSplashVideoOverlay extends StatefulWidget {
  const PilemSplashVideoOverlay({
    super.key,
    required this.onFinished,
    this.playerFactory,
    this.timeout = const Duration(seconds: 5),
  });

  final VoidCallback onFinished;

  /// Pabrik pemutar (tes memakai pemutar palsu).
  final SplashVideoPlayer Function()? playerFactory;
  final Duration timeout;

  @override
  State<PilemSplashVideoOverlay> createState() =>
      _PilemSplashVideoOverlayState();
}

class _PilemSplashVideoOverlayState extends State<PilemSplashVideoOverlay> {
  SplashVideoPlayer? _player;
  Timer? _failsafe;
  StreamSubscription<bool>? _completedSub;
  StreamSubscription<String>? _errorSub;
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    _failsafe = Timer(widget.timeout, _finish);
    try {
      final player = (widget.playerFactory ?? MediaKitSplashVideoPlayer.new)();
      _player = player;
      _completedSub = player.completed.listen((done) {
        if (done) _finish();
      });
      _errorSub = player.errors.listen((_) => _finish());
      unawaited(player.start().catchError((_) => _finish()));
    } catch (_) {
      // Pemutar gagal dibuat (mis. libmpv belum siap) — langsung Beranda.
      WidgetsBinding.instance.addPostFrameCallback((_) => _finish());
    }
  }

  void _finish() {
    if (_finished) return;
    _finished = true;
    _failsafe?.cancel();
    if (mounted) widget.onFinished();
  }

  @override
  void dispose() {
    _failsafe?.cancel();
    unawaited(_completedSub?.cancel());
    unawaited(_errorSub?.cancel());
    final player = _player;
    if (player != null) unawaited(player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _finish,
      child: ColoredBox(
        color: pilemSplashBackground,
        child: Center(
          child: AspectRatio(
            aspectRatio: 848 / 478,
            child: _player?.buildVideo() ?? const SizedBox.expand(),
          ),
        ),
      ),
    );
  }
}
