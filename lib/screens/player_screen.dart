import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../models/subtitle_style.dart';
import '../services/playback_service.dart';
import '../utils/platform_info.dart';
import '../widgets/pilem_motion.dart';
import '../widgets/subtitle_settings_panel.dart';

/// Kecepatan putar yang ditawarkan (PRD §5.3).
const List<double> _playbackRates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

/// Mode aspek rasio layar pemutar.
enum PlayerAspectMode {
  fit,
  fill,
  stretch,
  ratio16x9,
  ratio21x9,
  ratio4x3;

  String get label => switch (this) {
    PlayerAspectMode.fit => 'Sesuaikan',
    PlayerAspectMode.fill => 'Zoom / Penuh',
    PlayerAspectMode.stretch => 'Regangkan',
    PlayerAspectMode.ratio16x9 => '16:9',
    PlayerAspectMode.ratio21x9 => '21:9 Sinema',
    PlayerAspectMode.ratio4x3 => '4:3',
  };

  String get shortLabel => switch (this) {
    PlayerAspectMode.fit => 'Auto',
    PlayerAspectMode.fill => 'Zoom',
    PlayerAspectMode.stretch => 'Penuh',
    PlayerAspectMode.ratio16x9 => '16:9',
    PlayerAspectMode.ratio21x9 => '21:9',
    PlayerAspectMode.ratio4x3 => '4:3',
  };

  BoxFit get boxFit => switch (this) {
    PlayerAspectMode.fit => BoxFit.contain,
    PlayerAspectMode.fill => BoxFit.cover,
    PlayerAspectMode.stretch => BoxFit.fill,
    PlayerAspectMode.ratio16x9 => BoxFit.fill,
    PlayerAspectMode.ratio21x9 => BoxFit.fill,
    PlayerAspectMode.ratio4x3 => BoxFit.fill,
  };

  double? get fixedRatio => switch (this) {
    PlayerAspectMode.ratio16x9 => 16 / 9,
    PlayerAspectMode.ratio21x9 => 21 / 9,
    PlayerAspectMode.ratio4x3 => 4 / 3,
    _ => null,
  };
}

enum _SwipeKind { brightness, volume }

class _PlayerHudState {
  const _PlayerHudState({
    required this.icon,
    required this.label,
    this.progress,
  });

  final IconData icon;
  final String label;
  final double? progress;
}

/// Layar pemutar internal: video diputar DI DALAM jendela Pilem
/// (media_kit_video `Video`), bukan jendela terpisah.
///
/// [source] adalah sumber putar final dari `resolvePlaybackSource`.
/// Bila [autoPlay] true (default), layar langsung memutar sumber ini saat
/// dibuka; bila pemutar sudah memutar sumber yang sama (mis. dibuka dari
/// layar detail yang sudah memanggil `play`), pemutaran dilanjutkan.
///
/// Kontrol (play/pause, seek, volume, kecepatan, subtitle, tutup)
/// tampil saat mouse bergerak dan sembunyi otomatis setelah 3 detik diam
/// selama video berjalan; kontrol selalu tampil saat pause/error/loading.
/// State kosong/error tidak pernah layar blank: selalu ada pesan ramah +
/// tombol "Coba lagi" / "Kembali".
class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({super.key, required this.source, this.autoPlay = true});

  final PlaybackSource source;
  final bool autoPlay;

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen> {
  static const _brightnessChannel = MethodChannel('pilem/brightness');

  VideoController? _videoController;
  Timer? _hideTimer;
  Timer? _hudTimer;
  bool _controlsVisible = true;
  double _lastVolume = 0.8;
  bool _isFullScreen = false;
  bool _touchLocked = false;
  PlayerAspectMode _aspectMode = PlayerAspectMode.fit;
  double _brightness = 0.5;
  bool _brightnessModified = false;
  _PlayerHudState? _hud;
  _SwipeKind? _activeSwipe;
  double _swipeStartValue = 0.5;
  double _swipeAccumulatedDy = 0.0;

  /// True sejak tombol tutup ditekan — supaya [PopScope] tidak memanggil
  /// `stop()` kedua kalinya saat route benar-benar ter-pop.
  bool _isClosing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_setWakelock(true));
    if (isMobilePlatform) {
      unawaited(_enterMobileImmersive());
      unawaited(_initBrightness());
    }
    final service = ref.read(playbackServiceProvider.notifier);
    final player = service.player;
    if (player != null) {
      _videoController = VideoController(player);
    }
    if (widget.autoPlay) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _startPlayback();
      });
    }
    _scheduleHideControls();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _hudTimer?.cancel();
    unawaited(_setWakelock(false));
    if (isMobilePlatform) {
      if (_brightnessModified) {
        unawaited(_resetBrightness());
      }
      unawaited(_exitMobileImmersive());
    }
    // VideoController tidak punya dispose() di media_kit_video 1.3 —
    // siklus hidupnya mengikuti Player milik PlaybackService.
    _videoController = null;
    super.dispose();
  }

  Future<void> _setWakelock(bool enable) async {
    try {
      if (enable) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (_) {}
  }

  Future<void> _enterMobileImmersive() async {
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } catch (_) {}
  }

  Future<void> _exitMobileImmersive() async {
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      await SystemChrome.setPreferredOrientations(const []);
    } catch (_) {}
  }

  Future<void> _initBrightness() async {
    try {
      final level = await _brightnessChannel.invokeMethod<double>(
        'getBrightness',
      );
      if (mounted && level != null) {
        setState(() => _brightness = level.clamp(0.01, 1.0));
      }
    } catch (_) {}
  }

  Future<void> _setSystemBrightness(double level) async {
    try {
      await _brightnessChannel.invokeMethod<void>(
        'setBrightness',
        level.clamp(0.01, 1.0),
      );
    } catch (_) {}
  }

  Future<void> _resetBrightness() async {
    try {
      await _brightnessChannel.invokeMethod<void>('resetBrightness');
    } catch (_) {}
  }

  Future<void> _startPlayback() async {
    if (!mounted) return;
    final service = ref.read(playbackServiceProvider.notifier);
    final current = ref.read(playbackServiceProvider);
    if (current.source != null &&
        current.source!.url == widget.source.url) {
      // Sudah memutar sumber ini — lanjutkan bila sedang jeda.
      if (!current.isPlaying) {
        await service.resume();
      }
      return;
    }
    try {
      await service.play(source: widget.source);
    } on ProviderException {
      // Error sudah masuk state + toast lewat service; panel error
      // di build() yang menampilkannya.
    } catch (_) {
      // Sama: service sudah mencatat error ramah di state.
    }
  }

  Future<void> _close() async {
    if (_isClosing) return;
    _isClosing = true;
    _hudTimer?.cancel();
    unawaited(_setWakelock(false));
    if (isMobilePlatform) {
      if (_brightnessModified) {
        await _resetBrightness();
      }
      await _exitMobileImmersive();
    }
    if (isDesktopPlatform && _isFullScreen) {
      try {
        await windowManager.setFullScreen(false);
      } catch (_) {}
    }
    await ref.read(playbackServiceProvider.notifier).stop();
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _toggleFullScreen() async {
    if (!isDesktopPlatform) return;
    final next = !_isFullScreen;
    try {
      await windowManager.setFullScreen(next);
    } catch (_) {}
    if (mounted) setState(() => _isFullScreen = next);
    _showControls();
  }

  Future<void> _startWindowDrag() async {
    if (!isDesktopPlatform) return;
    try {
      await windowManager.startDragging();
    } catch (_) {}
  }

  Future<void> _toggleWindowMaximize() async {
    if (!isDesktopPlatform) return;
    try {
      if (await windowManager.isMaximized()) {
        await windowManager.unmaximize();
      } else {
        await windowManager.maximize();
      }
    } catch (_) {}
  }

  void _toggleControls() {
    if (!mounted) return;
    if (_controlsVisible) {
      _hideTimer?.cancel();
      setState(() => _controlsVisible = false);
    } else {
      _showControls();
    }
  }

  void _toggleTouchLock() {
    setState(() => _touchLocked = !_touchLocked);
    _showControls();
  }

  void _showHud(
    IconData icon,
    String label, {
    double? progress,
    Duration? autoHideAfter,
  }) {
    _hudTimer?.cancel();
    setState(() {
      _hud = _PlayerHudState(icon: icon, label: label, progress: progress);
    });
    if (autoHideAfter != null) {
      _hudTimer = Timer(autoHideAfter, () {
        if (mounted) setState(() => _hud = null);
      });
    }
  }

  void _scheduleHudHide() {
    _hudTimer?.cancel();
    _hudTimer = Timer(const Duration(milliseconds: 750), () {
      if (mounted) setState(() => _hud = null);
    });
  }

  void _selectAspectMode(PlayerAspectMode mode) {
    setState(() => _aspectMode = mode);
    _showHud(
      Icons.aspect_ratio,
      mode.label,
      autoHideAfter: const Duration(milliseconds: 1200),
    );
    _showControls();
  }

  void _handleVerticalDragStart(
    DragStartDetails details,
    double viewportWidth,
    PlaybackState playback,
    bool compact,
  ) {
    if ((compact && _touchLocked) ||
        playback.hasError ||
        (!playback.hasSource && !playback.isLoading)) {
      _activeSwipe = null;
      return;
    }
    _swipeAccumulatedDy = 0.0;
    if (details.localPosition.dx < viewportWidth / 2) {
      _activeSwipe = _SwipeKind.brightness;
      _swipeStartValue = _brightness;
    } else {
      _activeSwipe = _SwipeKind.volume;
      _swipeStartValue = playback.volume;
    }
    _hudTimer?.cancel();
  }

  void _handleVerticalDragUpdate(
    DragUpdateDetails details,
    double viewportHeight,
    PlaybackService service,
  ) {
    final kind = _activeSwipe;
    if (kind == null) return;
    _swipeAccumulatedDy += details.delta.dy;
    final span = (viewportHeight * 0.65).clamp(160.0, 360.0);
    final delta = -_swipeAccumulatedDy / span;
    if (kind == _SwipeKind.brightness) {
      final next = (_swipeStartValue + delta).clamp(0.01, 1.0);
      _brightness = next;
      _brightnessModified = true;
      if (isMobilePlatform) {
        unawaited(_setSystemBrightness(next));
      }
      final icon = next < 0.33
          ? Icons.brightness_low
          : (next < 0.66 ? Icons.brightness_medium : Icons.brightness_high);
      _showHud(icon, 'Kecerahan', progress: next);
    } else {
      final next = (_swipeStartValue + delta).clamp(0.0, 1.0);
      if (next > 0) _lastVolume = next;
      unawaited(service.setVolume(next));
      final icon = next <= 0.001
          ? Icons.volume_off
          : (next < 0.5 ? Icons.volume_down : Icons.volume_up);
      _showHud(icon, 'Volume', progress: next);
    }
  }

  void _handleVerticalDragEnd() {
    if (_activeSwipe == null) return;
    _activeSwipe = null;
    _scheduleHudHide();
  }

  void _showControls() {
    if (!mounted) return;
    _hideTimer?.cancel();
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _scheduleHideControls();
  }

  void _scheduleHideControls() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      final playing = ref.read(playbackServiceProvider).isPlaying;
      if (playing && _controlsVisible) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  Future<void> _openSubtitleSettings({required bool compact}) async {
    _hideTimer?.cancel();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final screenSize = MediaQuery.sizeOf(sheetContext);
        final maxH = screenSize.height * (compact ? 0.82 : 0.78);
        return Align(
          alignment: Alignment.bottomCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 520, maxHeight: maxH),
            child: Material(
              color: PilemColors.surface,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(PilemColors.radiusLg),
              ),
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.subtitles_outlined,
                            size: 20,
                            color: PilemColors.accent,
                          ),
                          const SizedBox(width: 10),
                          const Expanded(
                            child: Text(
                              'Pengaturan Subtitle',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: PilemColors.text,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Tutup pengaturan subtitle',
                            onPressed: () => Navigator.of(sheetContext).pop(),
                            icon: const Icon(
                              Icons.close,
                              color: PilemColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: SubtitleSettingsPanel(
                        compact: compact,
                        showPreview: true,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
    if (mounted) {
      _showControls();
    }
  }

  void _togglePlayPause() {
    final playback = ref.read(playbackServiceProvider);
    final service = ref.read(playbackServiceProvider.notifier);
    if (playback.isPlaying) {
      unawaited(service.pause());
    } else {
      unawaited(service.resume());
    }
    _showControls();
  }

  void _seekRelative(int deltaSeconds) {
    final playback = ref.read(playbackServiceProvider);
    final service = ref.read(playbackServiceProvider.notifier);
    final target = playback.position + Duration(seconds: deltaSeconds);
    final clamped = target < Duration.zero
        ? Duration.zero
        : (playback.duration > Duration.zero && target > playback.duration
              ? playback.duration
              : target);
    unawaited(service.seek(clamped));
    _showControls();
  }

  void _toggleMute() {
    final playback = ref.read(playbackServiceProvider);
    final service = ref.read(playbackServiceProvider.notifier);
    if (playback.volume > 0) {
      _lastVolume = playback.volume;
      unawaited(service.setVolume(0));
    } else {
      unawaited(service.setVolume(_lastVolume > 0 ? _lastVolume : 0.8));
    }
    _showControls();
  }

  @override
  Widget build(BuildContext context) {
    final playback = ref.watch(playbackServiceProvider);
    final subtitleStyle = ref.watch(subtitleStyleProvider);
    final service = ref.read(playbackServiceProvider.notifier);
    final source = playback.source ?? widget.source;
    final compact = isMobilePlatform || MediaQuery.sizeOf(context).width < 760;

    // Saat dijeda, kontrol harus muncul kembali.
    ref.listen<PlaybackState>(playbackServiceProvider, (previous, next) {
      if (previous?.isPlaying == true && next.isPlaying == false) {
        _showControls();
      }
    });

    return Scaffold(
      backgroundColor: Colors.black,
      body: PopScope(
        canPop: true,
        onPopInvokedWithResult: (didPop, _) {
          // Simpan posisi terakhir (tombol kembali sistem / gesture).
          // Dilewati bila pop berasal dari tombol tutup (_close sudah stop).
          if (didPop && !_isClosing) {
            unawaited(service.stop());
          }
        },
        child: MouseRegion(
          onHover: (_) => _showControls(),
          child: Stack(
            children: [
              Positioned.fill(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _toggleControls,
                      onVerticalDragStart: (details) =>
                          _handleVerticalDragStart(
                            details,
                            constraints.maxWidth,
                            playback,
                            compact,
                          ),
                      onVerticalDragUpdate: (details) =>
                          _handleVerticalDragUpdate(
                            details,
                            constraints.maxHeight,
                            service,
                          ),
                      onVerticalDragEnd: (_) => _handleVerticalDragEnd(),
                      onVerticalDragCancel: _handleVerticalDragEnd,
                      child: _buildVideoArea(),
                    );
                  },
                ),
              ),
              Positioned.fill(
                child: IgnorePointer(
                  child: _PilemSubtitleOverlay(
                    controller: _videoController,
                    visible: playback.subtitlesEnabled && !playback.hasError,
                    compact: compact,
                    style: subtitleStyle,
                  ),
                ),
              ),
              if (_controlsVisible && compact && _touchLocked)
                Positioned(
                  top: 16,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    child: Center(
                      child: PilemBounceTap(
                        onTap: _toggleTouchLock,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: PilemColors.surface.withValues(alpha: 0.92),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: PilemColors.accent),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.lock_open,
                                size: 16,
                                color: PilemColors.accent,
                              ),
                              SizedBox(width: 6),
                              Text(
                                'Sentuh terkunci • Ketuk untuk buka',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: PilemColors.text,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (_controlsVisible && !(compact && _touchLocked)) ...[
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: _buildHeader(source, compact: compact),
                ),
                if (compact && !playback.hasError)
                  Center(
                    child: _buildMobileCenterControls(playback),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _buildControls(playback, service, compact: compact),
                ),
              ],
              if (_hud != null)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Center(child: _buildHudOverlay(_hud!)),
                  ),
                ),
              if (playback.isLoading && !playback.hasError)
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(
                        color: PilemColors.accent,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        playback.isSwitchingQuality
                            ? 'Mengganti resolusi…'
                            : 'Memuat video…',
                        style: const TextStyle(color: PilemColors.text),
                      ),
                    ],
                  ),
                ),
              if (playback.hasError)
                Center(child: _buildErrorPanel(playback, service)),
              if (!playback.hasSource &&
                  !playback.isLoading &&
                  !playback.hasError)
                Center(child: _buildEmptyPanel()),
            ],
          ),
        ),
      ),
    );
  }

  /// Area video: widget `Video` media_kit bila ada Player nyata,
  /// placeholder gelap bila tidak ada (mis. di tes widget).
  ///
  /// Selalu memakai `controls: NoVideoControls` agar kontrol bawaan media_kit
  /// tidak menumpuk di bawah kontrol kustom Pilem.
  Widget _buildVideoArea() {
    final controller = _videoController;
    final fixedRatio = _aspectMode.fixedRatio;
    final fit = fixedRatio != null ? BoxFit.fill : _aspectMode.boxFit;

    final Widget mediaChild = controller != null
        ? Video(
            controller: controller,
            controls: NoVideoControls,
            fit: fit,
            subtitleViewConfiguration: const SubtitleViewConfiguration(
              visible: false,
            ),
          )
        : Container(
            color: Colors.black,
            alignment: Alignment.center,
            child: const Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.movie_outlined,
                  size: 64,
                  color: PilemColors.textMuted,
                ),
                SizedBox(height: 12),
                Text(
                  'Video',
                  style: TextStyle(color: PilemColors.textMuted, fontSize: 14),
                ),
              ],
            ),
          );

    return ColoredBox(
      color: Colors.black,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxW = constraints.maxWidth;
          final maxH = constraints.maxHeight;
          double targetW = maxW;
          double targetH = maxH;
          if (fixedRatio != null && maxW > 0 && maxH > 0) {
            if (maxW / maxH > fixedRatio) {
              targetH = maxH;
              targetW = maxH * fixedRatio;
            } else {
              targetW = maxW;
              targetH = maxW / fixedRatio;
            }
          }
          return Center(
            child: SizedBox(width: targetW, height: targetH, child: mediaChild),
          );
        },
      ),
    );
  }

  Widget _buildHudOverlay(_PlayerHudState hud) {
    final progress = hud.progress;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.76),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(hud.icon, color: PilemColors.accent, size: 28),
          const SizedBox(height: 8),
          Text(
            progress != null
                ? '${hud.label} ${(progress * 100).round()}%'
                : hud.label,
            style: const TextStyle(
              color: PilemColors.text,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (progress != null) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: SizedBox(
                width: 132,
                height: 5,
                child: LinearProgressIndicator(
                  value: progress.clamp(0.0, 1.0),
                  backgroundColor: Colors.white24,
                  color: PilemColors.accent,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildHeader(PlaybackSource source, {required bool compact}) {
    final infoParts = <String>[source.title.mediaType.label];
    if (source.seasonNumber != null && source.episodeNumber != null) {
      infoParts.add(
        'Season ${source.seasonNumber} • Episode ${source.episodeNumber}',
      );
    }
    if (source.title.releaseYear != null) {
      infoParts.add('${source.title.releaseYear}');
    }
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.black87, Colors.transparent],
        ),
      ),
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 32),
      child: SafeArea(
        bottom: false,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IconButton(
              tooltip: 'Tutup',
              onPressed: _close,
              icon: Icon(
                compact ? Icons.arrow_back : Icons.close,
                color: PilemColors.text,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) => unawaited(_startWindowDrag()),
                onDoubleTap: () => unawaited(_toggleWindowMaximize()),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      source.title.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: PilemColors.text,
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      infoParts.join('  •  '),
                      style: const TextStyle(
                        color: PilemColors.textMuted,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (compact)
              IconButton(
                tooltip: 'Kunci sentuh',
                onPressed: _toggleTouchLock,
                icon: const Icon(
                  Icons.lock_outline,
                  color: PilemColors.text,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildMobileCenterControls(PlaybackState playback) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        PilemBounceTap(
          onTap: () => _seekRelative(-10),
          child: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
            ),
            child: const Icon(
              Icons.replay_10,
              color: PilemColors.text,
              size: 24,
            ),
          ),
        ),
        const SizedBox(width: 28),
        PilemBounceTap(
          onTap: _togglePlayPause,
          child: Container(
            width: 60,
            height: 60,
            decoration: BoxDecoration(
              color: PilemColors.accent.withValues(alpha: 0.92),
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.45),
                  blurRadius: 18,
                ),
              ],
            ),
            child: Icon(
              playback.isPlaying ? Icons.pause : Icons.play_arrow,
              color: PilemColors.onAccent,
              size: 32,
            ),
          ),
        ),
        const SizedBox(width: 28),
        PilemBounceTap(
          onTap: () => _seekRelative(10),
          child: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
            ),
            child: const Icon(
              Icons.forward_10,
              color: PilemColors.text,
              size: 24,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildControls(
    PlaybackState playback,
    PlaybackService service, {
    required bool compact,
  }) {
    final durationSeconds = playback.duration.inSeconds;
    final max = durationSeconds > 0 ? durationSeconds.toDouble() : 1.0;
    final value = playback.position.inSeconds.toDouble().clamp(0.0, max);
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Colors.black87, Colors.transparent],
        ),
      ),
      padding: EdgeInsets.fromLTRB(16, compact ? 18 : 32, 16, 12),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(
                  playback.positionLabel,
                  style: const TextStyle(
                    color: PilemColors.text,
                    fontSize: 13,
                  ),
                ),
                Expanded(
                  child: Slider(
                    value: value,
                    min: 0,
                    max: max,
                    activeColor: PilemColors.accent,
                    inactiveColor: PilemColors.border,
                    onChanged: (next) {
                      unawaited(
                        service.seek(Duration(seconds: next.round())),
                      );
                    },
                  ),
                ),
                Text(
                  playback.durationLabel,
                  style: const TextStyle(
                    color: PilemColors.textMuted,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
            if (compact)
              Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _RateMenu(
                            rate: playback.rate,
                            onSelected: service.setRate,
                          ),
                          const SizedBox(width: 8),
                          _QualityMenu(
                            label: playback.qualityLabel,
                            options: playback.qualityOptions,
                            selected: playback.selectedQuality,
                            switching: playback.isSwitchingQuality,
                            onSelected: (option) {
                              unawaited(service.selectQuality(option));
                              _showControls();
                            },
                            onMenuOpened: () => _hideTimer?.cancel(),
                            onMenuClosed: _scheduleHideControls,
                          ),
                          const SizedBox(width: 8),
                          _SubtitleMenu(
                            source: playback.source ?? widget.source,
                            selected: playback.selectedSubtitle,
                            enabled: playback.subtitlesEnabled,
                            onSelected: service.selectSubtitle,
                            onCustomize: () =>
                                unawaited(_openSubtitleSettings(compact: compact)),
                            onMenuOpened: () => _hideTimer?.cancel(),
                            onMenuClosed: _scheduleHideControls,
                          ),
                          const SizedBox(width: 8),
                          _AspectRatioMenu(
                            mode: _aspectMode,
                            onSelected: _selectAspectMode,
                            onMenuOpened: () => _hideTimer?.cancel(),
                            onMenuClosed: _scheduleHideControls,
                          ),
                        ],
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _close,
                    child: const Text(
                      'Tutup',
                      style: TextStyle(color: PilemColors.text),
                    ),
                  ),
                ],
              )
            else
              Row(
                children: [
                  IconButton(
                    tooltip: playback.isPlaying ? 'Jeda' : 'Putar',
                    onPressed: _togglePlayPause,
                    icon: Icon(
                      playback.isPlaying
                          ? Icons.pause_circle_filled
                          : Icons.play_circle_filled,
                      color: PilemColors.accent,
                      size: 36,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Mundur 10 detik',
                    onPressed: () => _seekRelative(-10),
                    icon: const Icon(
                      Icons.replay_10,
                      color: PilemColors.text,
                      size: 24,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Maju 10 detik',
                    onPressed: () => _seekRelative(10),
                    icon: const Icon(
                      Icons.forward_10,
                      color: PilemColors.text,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: playback.volume == 0 ? 'Bunyikan' : 'Bisukan',
                    onPressed: _toggleMute,
                    icon: Icon(
                      playback.volume == 0
                          ? Icons.volume_off_outlined
                          : Icons.volume_up_outlined,
                      color: PilemColors.text,
                      size: 20,
                    ),
                  ),
                  SizedBox(
                    width: 120,
                    child: Slider(
                      value: playback.volume,
                      min: 0,
                      max: 1,
                      activeColor: PilemColors.accent,
                      inactiveColor: PilemColors.border,
                      onChanged: (next) {
                        if (next > 0) _lastVolume = next;
                        unawaited(service.setVolume(next));
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  _RateMenu(rate: playback.rate, onSelected: service.setRate),
                  const SizedBox(width: 8),
                  _QualityMenu(
                    label: playback.qualityLabel,
                    options: playback.qualityOptions,
                    selected: playback.selectedQuality,
                    switching: playback.isSwitchingQuality,
                    onSelected: (option) {
                      unawaited(service.selectQuality(option));
                      _showControls();
                    },
                    onMenuOpened: () => _hideTimer?.cancel(),
                    onMenuClosed: _scheduleHideControls,
                  ),
                  const SizedBox(width: 8),
                  _SubtitleMenu(
                    source: playback.source ?? widget.source,
                    selected: playback.selectedSubtitle,
                    enabled: playback.subtitlesEnabled,
                    onSelected: service.selectSubtitle,
                    onCustomize: () =>
                        unawaited(_openSubtitleSettings(compact: compact)),
                    onMenuOpened: () => _hideTimer?.cancel(),
                    onMenuClosed: _scheduleHideControls,
                  ),
                  const SizedBox(width: 8),
                  _AspectRatioMenu(
                    mode: _aspectMode,
                    onSelected: _selectAspectMode,
                    onMenuOpened: () => _hideTimer?.cancel(),
                    onMenuClosed: _scheduleHideControls,
                  ),
                  const Spacer(),
                  if (isDesktopPlatform) ...[
                    IconButton(
                      tooltip: _isFullScreen
                          ? 'Keluar layar penuh'
                          : 'Layar penuh',
                      onPressed: _toggleFullScreen,
                      icon: Icon(
                        _isFullScreen
                            ? Icons.fullscreen_exit
                            : Icons.fullscreen,
                        color: PilemColors.text,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                  TextButton(
                    onPressed: _close,
                    child: const Text(
                      'Tutup',
                      style: TextStyle(color: PilemColors.text),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorPanel(PlaybackState playback, PlaybackService service) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 480),
      margin: const EdgeInsets.all(24),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: PilemColors.surface,
        borderRadius: BorderRadius.circular(PilemColors.radiusLg),
        border: Border.all(color: PilemColors.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.error_outline,
            size: 48,
            color: PilemColors.danger,
          ),
          const SizedBox(height: 16),
          const Text(
            'Video gagal diputar',
            style: TextStyle(
              color: PilemColors.text,
              fontSize: 20,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            playback.error ?? 'Terjadi kesalahan saat memutar video.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: PilemColors.textMuted, fontSize: 14),
          ),
          const SizedBox(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              ElevatedButton(
                onPressed: () {
                  unawaited(service.retry());
                },
                child: const Text('Coba lagi'),
              ),
              const SizedBox(width: 12),
              OutlinedButton(
                onPressed: _close,
                child: const Text('Kembali'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyPanel() {
    return Container(
      constraints: const BoxConstraints(maxWidth: 480),
      margin: const EdgeInsets.all(24),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: PilemColors.surface,
        borderRadius: BorderRadius.circular(PilemColors.radiusLg),
        border: Border.all(color: PilemColors.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.play_circle_outline,
            size: 48,
            color: PilemColors.textMuted,
          ),
          const SizedBox(height: 16),
          Text(
            widget.source.title.title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: PilemColors.text,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Video belum dimulai.',
            textAlign: TextAlign.center,
            style: TextStyle(color: PilemColors.textMuted, fontSize: 14),
          ),
          const SizedBox(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              ElevatedButton(
                onPressed: _startPlayback,
                child: const Text('Mulai memutar'),
              ),
              const SizedBox(width: 12),
              OutlinedButton(
                onPressed: _close,
                child: const Text('Kembali'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Menu pemilih kecepatan putar (0.5x–2x).
class _RateMenu extends StatelessWidget {
  const _RateMenu({required this.rate, required this.onSelected});

  final double rate;
  final ValueChanged<double> onSelected;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<double>(
      tooltip: 'Kecepatan',
      initialValue: rate,
      onSelected: onSelected,
      itemBuilder: (context) {
        return _playbackRates.map((option) {
          final label = '${option}x';
          return PopupMenuItem<double>(
            value: option,
            child: Row(
              children: [
                if (option == rate)
                  const Icon(
                    Icons.check,
                    size: 18,
                    color: PilemColors.accent,
                  )
                else
                  const SizedBox(width: 18),
                const SizedBox(width: 8),
                Text(label),
              ],
            ),
          );
        }).toList();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: PilemColors.surfaceRaised,
          borderRadius: BorderRadius.circular(PilemColors.radiusSm),
          border: Border.all(color: PilemColors.border),
        ),
        child: Text(
          '${rate}x',
          style: const TextStyle(color: PilemColors.text, fontSize: 13),
        ),
      ),
    );
  }
}

enum _SubtitleChoiceKind { off, track, customize }

class _SubtitleMenuChoice {
  const _SubtitleMenuChoice.off()
    : kind = _SubtitleChoiceKind.off,
      track = null;
  const _SubtitleMenuChoice.track(this.track)
    : kind = _SubtitleChoiceKind.track;
  const _SubtitleMenuChoice.customize()
    : kind = _SubtitleChoiceKind.customize,
      track = null;

  final _SubtitleChoiceKind kind;
  final SubtitleTrack? track;
}

/// Menu pemilih subtitle: 'Mati', tiap trek sumber putar, & atur tampilan.
class _SubtitleMenu extends StatelessWidget {
  const _SubtitleMenu({
    required this.source,
    required this.selected,
    required this.enabled,
    required this.onSelected,
    required this.onCustomize,
    this.onMenuOpened,
    this.onMenuClosed,
  });

  final PlaybackSource source;
  final SubtitleTrack? selected;
  final bool enabled;
  final ValueChanged<SubtitleTrack?> onSelected;
  final VoidCallback onCustomize;
  final VoidCallback? onMenuOpened;
  final VoidCallback? onMenuClosed;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<_SubtitleMenuChoice>(
      tooltip: 'Subtitle',
      onOpened: onMenuOpened,
      onCanceled: onMenuClosed,
      onSelected: (choice) {
        switch (choice.kind) {
          case _SubtitleChoiceKind.off:
            onSelected(null);
          case _SubtitleChoiceKind.track:
            onSelected(choice.track);
          case _SubtitleChoiceKind.customize:
            onCustomize();
        }
      },
      itemBuilder: (context) {
        final items = <PopupMenuEntry<_SubtitleMenuChoice>>[
          PopupMenuItem<_SubtitleMenuChoice>(
            value: const _SubtitleMenuChoice.off(),
            child: Row(
              children: [
                if (!enabled)
                  const Icon(
                    Icons.check,
                    size: 18,
                    color: PilemColors.accent,
                  )
                else
                  const SizedBox(width: 18),
                const SizedBox(width: 8),
                const Text('Mati'),
              ],
            ),
          ),
        ];
        for (final track in source.subtitles) {
          final active = enabled && selected?.url == track.url;
          items.add(
            PopupMenuItem<_SubtitleMenuChoice>(
              value: _SubtitleMenuChoice.track(track),
              child: Row(
                children: [
                  if (active)
                    const Icon(
                      Icons.check,
                      size: 18,
                      color: PilemColors.accent,
                    )
                  else
                    const SizedBox(width: 18),
                  const SizedBox(width: 8),
                  Flexible(child: Text(track.name)),
                ],
              ),
            ),
          );
        }
        items.add(const PopupMenuDivider());
        items.add(
          const PopupMenuItem<_SubtitleMenuChoice>(
            value: _SubtitleMenuChoice.customize(),
            child: Row(
              children: [
                Icon(Icons.tune, size: 18, color: PilemColors.accent),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Atur tampilan subtitle',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        );
        return items;
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: PilemColors.surfaceRaised,
          borderRadius: BorderRadius.circular(PilemColors.radiusSm),
          border: Border.all(color: PilemColors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.subtitles_outlined,
              size: 18,
              color: enabled ? PilemColors.accent : PilemColors.text,
            ),
            const SizedBox(width: 6),
            Text(
              enabled && selected != null ? selected!.name : 'Subtitle',
              style: const TextStyle(color: PilemColors.text, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}

/// Renderer subtitle kustom yang mengikuti [SubtitleStyleSettings].
class _PilemSubtitleOverlay extends StatefulWidget {
  const _PilemSubtitleOverlay({
    required this.controller,
    required this.visible,
    required this.compact,
    required this.style,
  });

  final VideoController? controller;
  final bool visible;
  final bool compact;
  final SubtitleStyleSettings style;

  @override
  State<_PilemSubtitleOverlay> createState() => _PilemSubtitleOverlayState();
}

class _PilemSubtitleOverlayState extends State<_PilemSubtitleOverlay> {
  StreamSubscription<List<String>>? _sub;
  List<String> _lines = const [];

  @override
  void initState() {
    super.initState();
    _attachController();
  }

  @override
  void didUpdateWidget(covariant _PilemSubtitleOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _sub?.cancel();
      _attachController();
    }
  }

  void _attachController() {
    final controller = widget.controller;
    if (controller == null) {
      _lines = const [];
      return;
    }
    _lines = controller.player.state.subtitle;
    _sub = controller.player.stream.subtitle.listen((lines) {
      if (mounted) setState(() => _lines = lines);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible) return const SizedBox.shrink();
    final joined = _lines
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .join('\n');
    if (joined.isEmpty) return const SizedBox.shrink();

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, widget.style.bottomMargin),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: PilemSubtitleText(
            text: joined,
            style: widget.style,
            scale: widget.compact ? 0.85 : 1.0,
          ),
        ),
      ),
    );
  }
}

/// Menu pemilih resolusi/kualitas video saat video sedang diputar.
class _QualityMenu extends StatelessWidget {
  const _QualityMenu({
    required this.label,
    required this.options,
    required this.selected,
    required this.switching,
    required this.onSelected,
    this.onMenuOpened,
    this.onMenuClosed,
  });

  final String label;
  final List<VideoQualityOption> options;
  final VideoQualityOption? selected;
  final bool switching;
  final ValueChanged<VideoQualityOption> onSelected;
  final VoidCallback? onMenuOpened;
  final VoidCallback? onMenuClosed;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<VideoQualityOption>(
      tooltip: 'Resolusi',
      enabled: !switching,
      onOpened: onMenuOpened,
      onCanceled: onMenuClosed,
      onSelected: onSelected,
      itemBuilder: (context) {
        if (options.isEmpty) {
          return const [
            PopupMenuItem<VideoQualityOption>(
              enabled: false,
              child: Text('Hanya 1 resolusi tersedia'),
            ),
          ];
        }
        return options.map((option) {
          final active = selected?.id == option.id;
          return PopupMenuItem<VideoQualityOption>(
            value: option,
            child: Row(
              children: [
                if (active)
                  const Icon(
                    Icons.check,
                    size: 18,
                    color: PilemColors.accent,
                  )
                else
                  const SizedBox(width: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        option.label,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          color: PilemColors.text,
                        ),
                      ),
                      if (option.detail != null)
                        Text(
                          option.detail!,
                          style: const TextStyle(
                            fontSize: 12,
                            color: PilemColors.textMuted,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }).toList();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: PilemColors.surfaceRaised,
          borderRadius: BorderRadius.circular(PilemColors.radiusSm),
          border: Border.all(color: PilemColors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (switching)
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: PilemColors.accent,
                ),
              )
            else
              const Icon(
                Icons.tune,
                size: 15,
                color: PilemColors.accent,
              ),
            const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(color: PilemColors.text, fontSize: 13),
              ),
            ],
          ),
        ),
      );
  }
}

/// Menu pemilih aspek rasio video.
class _AspectRatioMenu extends StatelessWidget {
  const _AspectRatioMenu({
    required this.mode,
    required this.onSelected,
    this.onMenuOpened,
    this.onMenuClosed,
  });

  final PlayerAspectMode mode;
  final ValueChanged<PlayerAspectMode> onSelected;
  final VoidCallback? onMenuOpened;
  final VoidCallback? onMenuClosed;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<PlayerAspectMode>(
      tooltip: 'Aspek rasio',
      initialValue: mode,
      onOpened: onMenuOpened,
      onCanceled: onMenuClosed,
      onSelected: onSelected,
      itemBuilder: (context) {
        return PlayerAspectMode.values.map((option) {
          final active = option == mode;
          return PopupMenuItem<PlayerAspectMode>(
            value: option,
            child: Row(
              children: [
                if (active)
                  const Icon(
                    Icons.check,
                    size: 18,
                    color: PilemColors.accent,
                  )
                else
                  const SizedBox(width: 18),
                const SizedBox(width: 8),
                Text(option.label),
              ],
            ),
          );
        }).toList();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: PilemColors.surfaceRaised,
          borderRadius: BorderRadius.circular(PilemColors.radiusSm),
          border: Border.all(color: PilemColors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.aspect_ratio,
              size: 16,
              color: PilemColors.accent,
            ),
            const SizedBox(width: 6),
            Text(
              mode.shortLabel,
              style: const TextStyle(color: PilemColors.text, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}
