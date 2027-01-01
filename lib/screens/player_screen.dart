import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:media_kit_video/media_kit_video.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

import '../data/fake_catalog_service.dart';
import '../data/repositories.dart';
import '../design/pilem_theme.dart';
import '../models/audio_preferences.dart';
import '../models/catalog.dart';
import '../models/subtitle_style.dart';
import '../services/playback_service.dart';
import '../services/provider_helpers.dart';
import '../services/subsource_client.dart';
import '../services/watch_party.dart';
import '../services/watch_party_resolver.dart';
import '../utils/platform_info.dart';
import '../widgets/pilem_glass.dart';
import '../widgets/pilem_motion.dart';
import '../widgets/poster_card.dart';
import '../widgets/subtitle_settings_panel.dart';
import '../widgets/watch_party_widgets.dart';

/// Kecepatan putar yang ditawarkan (PRD §5.3).
const List<double> _playbackRates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

/// Batas pinch-zoom video ala YouTube: boleh sedikit di bawah 1,0 selama
/// jari masih menempel (lalu snap kembali ke 1,0 saat dilepas), maksimum 3x.
const double playerZoomMinScale = 0.85;
const double playerZoomMaxScale = 3.0;

/// Di bawah ambang ini zoom dianggap "tidak zoom" dan di-snap ke 1,0.
const double playerZoomSnapThreshold = 1.05;

double clampPlayerZoomScale(double scale) =>
    scale.clamp(playerZoomMinScale, playerZoomMaxScale);

/// Batasi geseran (pan) supaya tepi video tidak meninggalkan layar
/// berlebihan: pada skala [scale], video selebar viewport membesar
/// `(scale - 1) * viewport` sehingga offset maksimum setengahnya.
/// Skala <= 1 tidak boleh bergeser sama sekali.
Offset clampPlayerZoomOffset({
  required Offset offset,
  required double scale,
  required Size viewport,
}) {
  if (scale <= 1.0 || viewport.isEmpty) return Offset.zero;
  final maxDx = viewport.width * (scale - 1) / 2;
  final maxDy = viewport.height * (scale - 1) / 2;
  return Offset(offset.dx.clamp(-maxDx, maxDx), offset.dy.clamp(-maxDy, maxDy));
}

/// Offset baru saat pinch supaya titik video di bawah titik fokus awal
/// tetap berada di bawah titik fokus saat ini (zoom mengelilingi jari,
/// bukan mengelilingi tengah layar). Transform yang dipakai:
/// `p' = center + offset + scale * (p - center)`.
Offset playerZoomOffsetForFocal({
  required Offset startOffset,
  required double startScale,
  required double newScale,
  required Offset startFocal,
  required Offset currentFocal,
  required Size viewport,
}) {
  final center = Offset(viewport.width / 2, viewport.height / 2);
  final ratio = newScale / startScale;
  final raw =
      (currentFocal - center) -
      Offset(
        (startFocal.dx - center.dx - startOffset.dx) * ratio,
        (startFocal.dy - center.dy - startOffset.dy) * ratio,
      );
  return clampPlayerZoomOffset(
    offset: raw,
    scale: newScale,
    viewport: viewport,
  );
}

/// Rasio aspek PiP Android: dari dimensi video bila diketahui, selain itu
/// 16:9. Android menolak rasio di luar 0,41841..2,39 (mis. video vertikal
/// ekstrem / sinema ultra-lebar), jadi rasio di-clamp ke batas itu.
(int, int) clampedPipAspect(int? width, int? height) {
  if (width == null || height == null || width <= 0 || height <= 0) {
    return (16, 9);
  }
  final ratio = width / height;
  if (ratio > 2.39) return (239, 100);
  if (ratio < 0.41841) return (100, 239);
  final divisor = width.gcd(height);
  return (width ~/ divisor, height ~/ divisor);
}

/// Auto-PiP (tekan Home / geser keluar saat menonton) hanya saat video
/// benar-benar sedang diputar di Android dan pemutar belum ditutup.
bool shouldAutoEnterPip({
  required bool isAndroid,
  required bool isPlaying,
  required bool hasSource,
  required bool hasError,
  required bool isClosing,
}) => isAndroid && isPlaying && hasSource && !hasError && !isClosing;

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
  const PlayerScreen({
    super.key,
    required this.source,
    this.autoPlay = true,
    this.watchParty,
  });

  final PlaybackSource source;
  final bool autoPlay;

  /// Sesi Nonton Bareng aktif (null = nonton sendiri, perilaku lama).
  /// Host mengendalikan play/pause/seek; kontrol peserta untuk itu
  /// dikunci, volume/kecerahan/subtitle/kualitas tetap bebas.
  final WatchPartyController? watchParty;

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen> {
  static const _brightnessChannel = MethodChannel('pilem/brightness');
  static const _volumeChannel = MethodChannel('pilem/volume');
  static const _pipChannel = MethodChannel('pilem/pip');
  static const _filesChannel = MethodChannel('pilem/files');
  static const _mediaControlsChannel = MethodChannel('pilem/media_controls');

  VideoController? _videoController;
  Timer? _hideTimer;
  Timer? _hudTimer;
  Timer? _nextEpisodeTimer;
  int? _nextEpisodeCountdown;
  String? _nextEpisodeDismissedForKey;
  bool _controlsVisible = true;
  double _lastVolume = 0.8;
  bool _isFullScreen = false;
  bool _touchLocked = false;
  bool _settingsMenuOpen = false;
  String? _expandedSettingsSection;
  PlayerAspectMode _aspectMode = PlayerAspectMode.fit;
  double _brightness = 0.5;
  bool _brightnessModified = false;
  double _deviceVolume = 0.8;
  bool _volumeModified = false;
  _PlayerHudState? _hud;
  _SwipeKind? _activeSwipe;
  bool _swipeActivated = false;
  double _swipeStartValue = 0.5;
  double _swipeAccumulatedDy = 0.0;

  // --- Pinch-zoom (di atas mode aspek rasio; kontrol tidak ikut zoom) ---
  double _zoomScale = 1.0;
  Offset _zoomOffset = Offset.zero;
  bool _zoomIndicatorVisible = false;
  Timer? _zoomIndicatorTimer;
  // Baseline gestur scale yang sedang berjalan.
  double _gestureStartScale = 1.0;
  Offset _gestureStartOffset = Offset.zero;
  Offset _gestureStartFocal = Offset.zero;
  int _gesturePointerCount = 0;
  bool _gestureIsPinch = false;
  // Deteksi ketuk dua kali manual (tanpa onDoubleTap supaya ketuk sekali
  // untuk tampil/sembunyi kontrol tidak tertunda menunggu ketukan kedua).
  DateTime? _lastVideoTapAt;
  Offset? _lastVideoTapPosition;
  Offset? _currentVideoTapPosition;
  bool _controlsVisibleBeforeLastTap = true;

  // --- Picture-in-Picture & Media Notification (Android) ---
  bool _isInPip = false;
  String? _lastAutoPipSent;
  String? _lastMediaNotifKey;
  int _lastMediaNotifPositionSec = -1;

  final _localSubPathController = TextEditingController();
  bool _pickingLocalSub = false;
  bool _downloadSubtitleOpen = false;

  // --- Nonton Bareng ---------------------------------------------------
  StreamSubscription<WatchPartyCommand>? _wpCommandSub;
  Timer? _wpDriftTimer;
  Timer? _wpCountdownTimer;
  Timer? _wpBubbleTimer;
  bool _wpChatOpen = false;
  int? _wpCountdownValue;
  double? _wpDriftSec;
  bool _wpRateAdjusted = false;
  bool _wpResolvingMedia = false;
  bool _wpDurationWarned = false;
  String? _wpBubbleText;
  String? _wpLastChatId;

  WatchPartyController? get _wp => widget.watchParty;

  /// Peserta bukan host: play/pause/seek/kecepatan dikunci ke host.
  bool get _wpLocked => _wp != null && !_wp!.isHost;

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
    if (Platform.isAndroid) {
      unawaited(_initDeviceVolume());
      _pipChannel.setMethodCallHandler(_handlePipMethodCall);
      _mediaControlsChannel.setMethodCallHandler(_handleMediaControlCall);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final playback = ref.read(playbackServiceProvider);
        _syncAutoPip(playback);
        _syncMediaNotification(playback);
      });
    }
    final service = ref.read(playbackServiceProvider.notifier);
    final player = service.player;
    if (player != null) {
      _videoController = VideoController(
        player,
        configuration: const VideoControllerConfiguration(
          enableHardwareAcceleration: true,
          hwdec: 'auto-safe',
        ),
      );
    }
    if (widget.autoPlay) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _startPlayback();
      });
    }
    _initWatchParty();
    _scheduleHideControls();
  }

  @override
  void dispose() {
    _wpCommandSub?.cancel();
    _wpDriftTimer?.cancel();
    _wpCountdownTimer?.cancel();
    _wpBubbleTimer?.cancel();
    _wp?.removeListener(_onWatchPartyChanged);
    _wp?.setHeartbeatProvider(null);
    if (_wpChatOpen) _wp?.setChatPanelOpen(false);
    _hideTimer?.cancel();
    _hudTimer?.cancel();
    _zoomIndicatorTimer?.cancel();
    _nextEpisodeTimer?.cancel();
    if (Platform.isAndroid) {
      _pipChannel.setMethodCallHandler(null);
      _mediaControlsChannel.setMethodCallHandler(null);
      unawaited(_setAutoPip(enabled: false, width: 16, height: 9));
      unawaited(_clearMediaNotification());
      if (_volumeModified) {
        _volumeModified = false;
        unawaited(_restoreDeviceVolume());
      }
    }
    unawaited(_setWakelock(false));
    if (isMobilePlatform) {
      if (_brightnessModified) {
        _brightnessModified = false;
        unawaited(_resetBrightness());
      }
      unawaited(_exitMobileImmersive());
    }
    // VideoController tidak punya dispose() di media_kit_video 1.3 —
    // siklus hidupnya mengikuti Player milik PlaybackService.
    _videoController = null;
    _localSubPathController.dispose();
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

  Future<void> _initDeviceVolume() async {
    if (!Platform.isAndroid) return;
    try {
      // Pastikan volume internal libmpv penuh (1.0) supaya level audio
      // 100% mengikuti volume media perangkat tanpa terpotong ganda.
      await ref.read(playbackServiceProvider.notifier).setVolume(1.0);
    } catch (_) {}
    try {
      final level = await _volumeChannel.invokeMethod<double>(
        'captureOriginalVolume',
      );
      if (mounted && level != null) {
        _deviceVolume = level.clamp(0.0, 1.0);
        if (_deviceVolume > 0) _lastVolume = _deviceVolume;
      }
    } catch (_) {}
  }

  Future<void> _refreshDeviceVolume({bool updateSwipeStart = false}) async {
    if (!Platform.isAndroid) return;
    try {
      final level = await _volumeChannel.invokeMethod<double>('getVolume');
      if (!mounted || level == null) return;
      final clamped = level.clamp(0.0, 1.0);
      _deviceVolume = clamped;
      if (updateSwipeStart &&
          _activeSwipe == _SwipeKind.volume &&
          !_swipeActivated) {
        _swipeStartValue = clamped;
      }
    } catch (_) {}
  }

  Future<void> _setDeviceVolume(double level) async {
    if (!Platform.isAndroid) return;
    try {
      await _volumeChannel.invokeMethod<double>(
        'setVolume',
        level.clamp(0.0, 1.0),
      );
    } catch (_) {}
  }

  Future<void> _restoreDeviceVolume() async {
    if (!Platform.isAndroid) return;
    try {
      await _volumeChannel.invokeMethod<void>('restoreOriginalVolume');
    } catch (_) {}
  }

  Future<void> _startPlayback() async {
    if (!mounted) return;
    final service = ref.read(playbackServiceProvider.notifier);
    final current = ref.read(playbackServiceProvider);
    if (current.source != null && current.source!.url == widget.source.url) {
      // Sudah memutar sumber ini — lanjutkan bila sedang jeda.
      if (!current.isPlaying) {
        await service.resume();
      }
      return;
    }
    try {
      await service.play(source: widget.source);
      _showControls();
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
    if (Platform.isAndroid) {
      unawaited(_setAutoPip(enabled: false, width: 16, height: 9));
      await _clearMediaNotification();
      if (_volumeModified) {
        _volumeModified = false;
        await _restoreDeviceVolume();
      }
    }
    _hudTimer?.cancel();
    _nextEpisodeTimer?.cancel();
    unawaited(_setWakelock(false));
    if (isMobilePlatform) {
      if (_brightnessModified) {
        _brightnessModified = false;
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
    setState(() {
      _touchLocked = !_touchLocked;
      if (_touchLocked) _settingsMenuOpen = false;
    });
    _showControls();
  }

  void _toggleSettingsMenu() {
    setState(() {
      _settingsMenuOpen = !_settingsMenuOpen;
      if (_settingsMenuOpen) {
        _expandedSettingsSection = null;
        _hideTimer?.cancel();
      } else {
        _expandedSettingsSection = null;
        _scheduleHideControls();
      }
    });
  }

  void _closeSettingsMenu() {
    if (!_settingsMenuOpen) return;
    setState(() {
      _settingsMenuOpen = false;
      _expandedSettingsSection = null;
    });
    _scheduleHideControls();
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

  // --- Gestur area video -------------------------------------------------
  // Satu jari vertikal = kecerahan (kiri) / volume (kanan), tetap aktif
  // meskipun layar sedang di-zoom (pan saat zoom dilakukan dengan 2 jari).
  // Dua jari = pinch-zoom 0,85-3,0x mengelilingi titik fokus.
  // Kunci sentuh / PiP = semua gestur video mati (ketuk tetap jalan untuk
  // memunculkan tombol buka kunci).
  bool _videoGesturesBlocked(PlaybackState playback) =>
      _touchLocked ||
      _isInPip ||
      playback.hasError ||
      (!playback.hasSource && !playback.isLoading);

  void _handleScaleStart(
    ScaleStartDetails details,
    Size viewport,
    PlaybackState playback,
  ) {
    _gesturePointerCount = details.pointerCount;
    _gestureIsPinch = details.pointerCount >= 2;
    _gestureStartScale = _zoomScale;
    _gestureStartOffset = _zoomOffset;
    _gestureStartFocal = details.localFocalPoint;
    _activeSwipe = null;
    _swipeActivated = false;
    if (_videoGesturesBlocked(playback)) return;
    if (!_gestureIsPinch) {
      _swipeAccumulatedDy = 0.0;
      if (details.localFocalPoint.dx < viewport.width / 2) {
        _activeSwipe = _SwipeKind.brightness;
        _swipeStartValue = _brightness;
      } else {
        _activeSwipe = _SwipeKind.volume;
        _swipeStartValue = Platform.isAndroid ? _deviceVolume : playback.volume;
        if (Platform.isAndroid) {
          unawaited(_refreshDeviceVolume(updateSwipeStart: true));
        }
      }
      _hudTimer?.cancel();
    }
  }

  void _handleScaleUpdate(
    ScaleUpdateDetails details,
    Size viewport,
    PlaybackState playback,
    PlaybackService service,
  ) {
    if (_videoGesturesBlocked(playback)) return;
    // Jari kedua ditambah/dilepas di tengah gestur: baseline ulang supaya
    // skala/offset tidak melompat, lalu tunggu update berikutnya.
    if (details.pointerCount != _gesturePointerCount) {
      _gesturePointerCount = details.pointerCount;
      _gestureIsPinch = details.pointerCount >= 2;
      _gestureStartScale = _zoomScale;
      _gestureStartOffset = _zoomOffset;
      _gestureStartFocal = details.localFocalPoint;
      _swipeAccumulatedDy = 0.0;
      if (_gestureIsPinch) {
        _activeSwipe = null;
        _hudTimer?.cancel();
        if (mounted) setState(() => _hud = null);
      }
      return;
    }
    if (_gestureIsPinch) {
      final newScale = clampPlayerZoomScale(_gestureStartScale * details.scale);
      final newOffset = playerZoomOffsetForFocal(
        startOffset: _gestureStartOffset,
        startScale: _gestureStartScale,
        newScale: newScale,
        startFocal: _gestureStartFocal,
        currentFocal: details.localFocalPoint,
        viewport: viewport,
      );
      setState(() {
        _zoomScale = newScale;
        _zoomOffset = newOffset;
        _zoomIndicatorVisible = true;
      });
      _scheduleZoomIndicatorHide();
      return;
    }
    final kind = _activeSwipe;
    if (kind == null) return;
    if (!_swipeActivated) {
      // Geser harus dominan vertikal dulu (seperti vertical-drag lama),
      // supaya geser horizontal tidak memunculkan HUD volume/kecerahan.
      final move = details.localFocalPoint - _gestureStartFocal;
      if (move.dy.abs() < 10 || move.dy.abs() < move.dx.abs()) return;
      _swipeActivated = true;
    }
    _swipeAccumulatedDy = details.localFocalPoint.dy - _gestureStartFocal.dy;
    final span = (viewport.height * 0.65).clamp(160.0, 360.0);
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
      if (Platform.isAndroid) {
        _deviceVolume = next;
        _volumeModified = true;
        unawaited(_setDeviceVolume(next));
      } else {
        unawaited(service.setVolume(next));
      }
      final icon = next <= 0.001
          ? Icons.volume_off
          : (next < 0.5 ? Icons.volume_down : Icons.volume_up);
      _showHud(icon, 'Volume', progress: next);
    }
  }

  void _handleScaleEnd(ScaleEndDetails details) {
    final wasPinch = _gestureIsPinch;
    final endedKind = _activeSwipe;
    _gestureIsPinch = false;
    _gesturePointerCount = 0;
    if (_activeSwipe != null) {
      _activeSwipe = null;
      if (_swipeActivated) _scheduleHudHide();
      _swipeActivated = false;
    }
    if (endedKind == _SwipeKind.volume && Platform.isAndroid) {
      unawaited(_refreshDeviceVolume());
    }
    if (wasPinch &&
        !_touchLocked &&
        !_isInPip &&
        _zoomScale != 1.0 &&
        _zoomScale < playerZoomSnapThreshold) {
      // Pinch mengecil / hampir 1x: snap kembali penuh.
      setState(() {
        _zoomScale = 1.0;
        _zoomOffset = Offset.zero;
        _zoomIndicatorVisible = true;
      });
      _scheduleZoomIndicatorHide();
    }
  }

  void _scheduleZoomIndicatorHide() {
    _zoomIndicatorTimer?.cancel();
    _zoomIndicatorTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _zoomIndicatorVisible = false);
    });
  }

  void _resetZoom() {
    setState(() {
      _zoomScale = 1.0;
      _zoomOffset = Offset.zero;
      _zoomIndicatorVisible = true;
    });
    _scheduleZoomIndicatorHide();
  }

  /// Ketuk area video. Tidak ada double-tap seek di pemutar ini (seek
  /// ±10 detik lewat tombol tengah), jadi ketuk dua kali saat zoom =
  /// reset zoom; selain itu ketuk = tampil/sembunyi kontrol seperti semula.
  void _handleVideoTapDown(TapDownDetails details) {
    _currentVideoTapPosition = details.localPosition;
  }

  void _handleVideoTap() {
    final now = DateTime.now();
    final lastAt = _lastVideoTapAt;
    final lastPos = _lastVideoTapPosition;
    final currentPos = _currentVideoTapPosition;
    final isDoubleTap =
        lastAt != null &&
        now.difference(lastAt) < const Duration(milliseconds: 350) &&
        (lastPos == null ||
            currentPos == null ||
            (currentPos - lastPos).distance < 120);
    if (isDoubleTap && _zoomScale > 1.01 && !_touchLocked && !_isInPip) {
      _lastVideoTapAt = null;
      _resetZoom();
      // Ketukan pertama tadi sempat men-toggle kontrol; kembalikan supaya
      // double-tap reset tidak ikut mengubah tampil/sembunyi kontrol.
      if (_controlsVisible != _controlsVisibleBeforeLastTap) {
        setState(() => _controlsVisible = _controlsVisibleBeforeLastTap);
        if (_controlsVisible) _scheduleHideControls();
      }
      return;
    }
    _controlsVisibleBeforeLastTap = _controlsVisible;
    _lastVideoTapAt = now;
    _lastVideoTapPosition = _currentVideoTapPosition;
    _toggleControls();
  }

  // --- Picture-in-Picture (Android) --------------------------------------
  // Windows/desktop: tidak ada PiP, tombolnya tidak ditampilkan.
  (int, int) _pipAspect() {
    final playerState = ref
        .read(playbackServiceProvider.notifier)
        .player
        ?.state;
    final fromVideo = clampedPipAspect(playerState?.width, playerState?.height);
    if (playerState?.width != null && playerState?.height != null) {
      return fromVideo;
    }
    final fixed = _aspectMode.fixedRatio;
    if (fixed != null) {
      return clampedPipAspect((fixed * 100).round(), 100);
    }
    return fromVideo;
  }

  Future<void> _setAutoPip({
    required bool enabled,
    required int width,
    required int height,
    bool? isPlaying,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _pipChannel.invokeMethod<void>('setAutoPip', {
        'enabled': enabled,
        'width': width,
        'height': height,
        'isPlaying': isPlaying ?? enabled,
      });
    } catch (_) {
      // Perangkat lama / channel belum ada: auto-PiP saja yang tidak jalan.
    }
  }

  void _syncAutoPip(PlaybackState playback) {
    if (!Platform.isAndroid) return;
    final (width, height) = _pipAspect();
    final enabled = shouldAutoEnterPip(
      isAndroid: true,
      isPlaying: playback.isPlaying,
      hasSource: playback.hasSource,
      hasError: playback.hasError,
      isClosing: _isClosing,
    );
    final key = '$enabled:${playback.isPlaying}:$width:$height';
    if (key == _lastAutoPipSent) return;
    _lastAutoPipSent = key;
    unawaited(
      _setAutoPip(
        enabled: enabled,
        width: width,
        height: height,
        isPlaying: playback.isPlaying,
      ),
    );
  }

  Future<void> _enterPip() async {
    if (!Platform.isAndroid || _isInPip) return;
    final (width, height) = _pipAspect();
    final isPlaying = ref.read(playbackServiceProvider).isPlaying;
    _hideTimer?.cancel();
    setState(() {
      _controlsVisible = false;
      _settingsMenuOpen = false;
      _expandedSettingsSection = null;
    });
    var entered = false;
    try {
      entered =
          await _pipChannel.invokeMethod<bool>('enterPip', {
            'width': width,
            'height': height,
            'isPlaying': isPlaying,
          }) ??
          false;
    } catch (_) {
      entered = false;
    }
    if (!entered && mounted) {
      _showControls();
      _showHud(
        Icons.picture_in_picture,
        'PiP tidak tersedia di perangkat ini',
        autoHideAfter: const Duration(milliseconds: 1600),
      );
    }
  }

  void _syncMediaNotification(PlaybackState playback) {
    if (!Platform.isAndroid || _isClosing) return;
    final source = playback.source ?? widget.source;
    if (playback.hasError) {
      unawaited(_clearMediaNotification());
      return;
    }
    final title = source.title.title;
    final subtitle =
        source.seasonNumber != null && source.episodeNumber != null
        ? 'Season ${source.seasonNumber} • Episode ${source.episodeNumber}'
        : (source.title.releaseYear != null
              ? 'Film • ${source.title.releaseYear}'
              : 'Pilem');
    final posSec = playback.position.inSeconds;
    final durMs = playback.duration.inMilliseconds;
    final stateKey = '$title|$subtitle|${playback.isPlaying}|$durMs';
    final posDelta = (posSec - _lastMediaNotifPositionSec).abs();
    if (stateKey == _lastMediaNotifKey && posDelta < 5) return;
    _lastMediaNotifKey = stateKey;
    _lastMediaNotifPositionSec = posSec;
    unawaited(() async {
      try {
        await _mediaControlsChannel.invokeMethod<void>(
          'updateMediaNotification',
          {
            'title': title,
            'subtitle': subtitle,
            'isPlaying': playback.isPlaying,
            'positionMs': playback.position.inMilliseconds,
            'durationMs': durMs,
          },
        );
      } catch (_) {}
    }());
  }

  Future<void> _clearMediaNotification() async {
    if (!Platform.isAndroid) return;
    _lastMediaNotifKey = null;
    _lastMediaNotifPositionSec = -1;
    try {
      await _mediaControlsChannel.invokeMethod<void>('clearMediaNotification');
    } catch (_) {}
  }

  Future<void> _handleMediaControlCall(MethodCall call) async {
    if (!mounted) return;
    final service = ref.read(playbackServiceProvider.notifier);
    final playback = ref.read(playbackServiceProvider);
    if (call.method == 'onMediaAction') {
      final action = call.arguments as String?;
      switch (action) {
        case 'play':
          if (!_wpLocked && !playback.isPlaying) {
            unawaited(service.resume());
          }
        case 'pause':
          if (!_wpLocked && playback.isPlaying) {
            unawaited(service.pause());
          }
        case 'togglePlay':
          if (!_wpLocked) {
            _togglePlayPause();
          }
        case 'seekBackward':
          if (!_wpLocked) {
            _seekRelative(-10);
          }
        case 'seekForward':
          if (!_wpLocked) {
            _seekRelative(10);
          }
      }
    } else if (call.method == 'onMediaSeekTo') {
      final posMs = (call.arguments as num?)?.toInt();
      if (posMs != null && !_wpLocked) {
        unawaited(service.seek(Duration(milliseconds: posMs)));
      }
    }
  }

  Future<void> _handlePipMethodCall(MethodCall call) async {
    if (call.method != 'onPipModeChanged') return;
    final inPip = call.arguments == true;
    if (!mounted || inPip == _isInPip) return;
    setState(() {
      _isInPip = inPip;
      if (inPip) {
        // Di jendela PiP hanya video (+ subtitle); semua kontrol sembunyi.
        _controlsVisible = false;
        _settingsMenuOpen = false;
        _expandedSettingsSection = null;
        _downloadSubtitleOpen = false;
        _zoomScale = 1.0;
        _zoomOffset = Offset.zero;
        _zoomIndicatorVisible = false;
        _hud = null;
      }
    });
    if (inPip) {
      _hideTimer?.cancel();
      _hudTimer?.cancel();
    } else {
      // Keluar PiP: kembali landscape immersive + kontrol tampil lagi.
      unawaited(_enterMobileImmersive());
      _showControls();
      _syncAutoPip(ref.read(playbackServiceProvider));
    }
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
    // Menu/panel terbuka: kontrol (dan kursor) tetap tampil.
    if (_downloadSubtitleOpen || _settingsMenuOpen) return;
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      if (_downloadSubtitleOpen || _settingsMenuOpen) return;
      final playback = ref.read(playbackServiceProvider);
      if (playback.isPlaying && _controlsVisible) {
        setState(() => _controlsVisible = false);
      } else if (playback.isLoading) {
        // Media masih dimuat (belum playing): coba lagi sebentar lagi
        // supaya kontrol tetap bisa hilang sendiri begitu memutar,
        // tanpa menunggu sentuhan/hover berikutnya.
        _scheduleHideControls();
      }
    });
  }

  void _openDownloadSubtitlePanel() {
    _hideTimer?.cancel();
    setState(() => _downloadSubtitleOpen = true);
  }

  void _closeDownloadSubtitlePanel() {
    if (!mounted) return;
    setState(() => _downloadSubtitleOpen = false);
    _showControls();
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

  Future<void> _openAudioLanguagePreferenceDialog(
    PlaybackService service,
  ) async {
    _hideTimer?.cancel();
    final current = ref.read(preferredAudioLanguageProvider);
    final chosen = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Bahasa Audio Default'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Dipakai otomatis saat membuka video multi-audio (mis. HDPlay4u Dual/Multi-Audio).',
                    style: TextStyle(
                      fontSize: 13,
                      color: PilemColors.textMuted,
                    ),
                  ),
                  const SizedBox(height: 12),
                  for (final opt in audioLanguageOptions)
                    InkWell(
                      key: ValueKey('player-audio-pref-${opt.code}'),
                      borderRadius: BorderRadius.circular(PilemColors.radiusSm),
                      onTap: () => Navigator.of(dialogContext).pop(opt.code),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 10,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (opt.code == current)
                              const Padding(
                                padding: EdgeInsets.only(top: 2),
                                child: Icon(
                                  Icons.check,
                                  size: 18,
                                  color: PilemColors.accent,
                                ),
                              )
                            else
                              const SizedBox(width: 18),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    opt.label,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: opt.code == current
                                          ? FontWeight.w700
                                          : FontWeight.w600,
                                      color: PilemColors.text,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    opt.description,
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
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Tutup'),
            ),
          ],
        );
      },
    );
    if (!mounted) return;
    if (chosen != null) {
      await ref
          .read(preferredAudioLanguageProvider.notifier)
          .setLanguage(chosen, repo: ref.read(settingsRepositoryProvider));
      unawaited(service.applyPreferredAudioLanguage(chosen));
    }
    if (mounted) {
      _showControls();
    }
  }

  Future<void> _openLoadLocalSubtitleDialog() async {
    _hideTimer?.cancel();
    if (Platform.isAndroid) {
      if (_pickingLocalSub) return;
      _pickingLocalSub = true;
      try {
        final picked = await _filesChannel.invokeMethod<String>(
          'pickSubtitleFile',
        );
        if (!mounted) return;
        if (picked != null && picked.trim().isNotEmpty) {
          await ref
              .read(playbackServiceProvider.notifier)
              .loadLocalSubtitleFile(picked);
        }
        if (mounted) _showControls();
        return;
      } catch (_) {
        // Fallback ke dialog manual bila pemilih file sistem tidak tersedia.
      } finally {
        _pickingLocalSub = false;
      }
    }
    if (Platform.isWindows) {
      if (_pickingLocalSub) return;
      _pickingLocalSub = true;
      try {
        final res = await Process.run('powershell', [
          '-NoProfile',
          '-STA',
          '-Command',
          'Add-Type -AssemblyName System.Windows.Forms; '
              '\$d = New-Object System.Windows.Forms.OpenFileDialog; '
              '\$d.Filter = "File Subtitle (*.srt;*.vtt;*.ass;*.ssa;*.sub)|*.srt;*.vtt;*.ass;*.ssa;*.sub|Semua File (*.*)|*.*"; '
              'if (\$d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { Write-Output \$d.FileName }',
        ]);
        final chosen = (res.stdout as String).trim();
        if (!mounted) return;
        if (chosen.isNotEmpty) {
          await ref
              .read(playbackServiceProvider.notifier)
              .loadLocalSubtitleFile(chosen);
        }
        if (mounted) _showControls();
        return;
      } catch (_) {
        // Fallback ke dialog manual.
      } finally {
        _pickingLocalSub = false;
      }
    }
    if (!mounted) return;
    String? errorText;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            Future<void> pickWithWindowsDialog() async {
              if (_pickingLocalSub) return;
              setDialogState(() {
                _pickingLocalSub = true;
                errorText = null;
              });
              try {
                final res = await Process.run('powershell', [
                  '-NoProfile',
                  '-STA',
                  '-Command',
                  'Add-Type -AssemblyName System.Windows.Forms; '
                      '\$d = New-Object System.Windows.Forms.OpenFileDialog; '
                      '\$d.Filter = "File Subtitle (*.srt;*.vtt;*.ass;*.ssa;*.sub)|*.srt;*.vtt;*.ass;*.ssa;*.sub|Semua File (*.*)|*.*"; '
                      'if (\$d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { Write-Output \$d.FileName }',
                ]);
                final chosen = (res.stdout as String).trim();
                if (chosen.isNotEmpty) {
                  _localSubPathController.text = chosen;
                }
              } catch (_) {
                setDialogState(
                  () => errorText =
                      'Tidak bisa membuka pemilih file, masukkan path manual.',
                );
              } finally {
                if (dialogContext.mounted) {
                  setDialogState(() => _pickingLocalSub = false);
                }
              }
            }

            Future<void> submitPath() async {
              var cleaned = _localSubPathController.text.trim();
              if (cleaned.length >= 2 &&
                  ((cleaned.startsWith('"') && cleaned.endsWith('"')) ||
                      (cleaned.startsWith("'") && cleaned.endsWith("'")))) {
                cleaned = cleaned.substring(1, cleaned.length - 1).trim();
              }
              if (cleaned.isEmpty) {
                setDialogState(
                  () => errorText = 'Path file subtitle tidak boleh kosong.',
                );
                return;
              }
              if (!File(cleaned).existsSync()) {
                setDialogState(
                  () => errorText = 'File tidak ditemukan di disk.',
                );
                return;
              }
              if (SubtitleFormat.fromFileName(cleaned) ==
                  SubtitleFormat.unknown) {
                setDialogState(
                  () => errorText =
                      'Format harus .srt, .vtt, .ass, .ssa, atau .sub.',
                );
                return;
              }
              final ok = await ref
                  .read(playbackServiceProvider.notifier)
                  .loadLocalSubtitleFile(cleaned);
              if (!dialogContext.mounted) return;
              if (ok) {
                Navigator.of(dialogContext).pop();
              } else {
                setDialogState(
                  () => errorText = 'Gagal memuat file subtitle tersebut.',
                );
              }
            }

            return AlertDialog(
              title: const Text('Muat File Subtitle Lokal'),
              content: SizedBox(
                width: 480,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Masukkan path file .srt, .vtt, .ass, .ssa, atau .sub.',
                      style: TextStyle(
                        fontSize: 13,
                        color: PilemColors.textMuted,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const ValueKey('local-sub-path-field'),
                      controller: _localSubPathController,
                      autofocus: true,
                      style: const TextStyle(color: PilemColors.text),
                      decoration: InputDecoration(
                        hintText: r'C:\Users\Nama\Downloads\film.srt',
                        errorText: errorText,
                      ),
                      onSubmitted: (_) => unawaited(submitPath()),
                    ),
                    if (Platform.isWindows) ...[
                      const SizedBox(height: 12),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          onPressed: _pickingLocalSub
                              ? null
                              : pickWithWindowsDialog,
                          icon: const Icon(
                            Icons.folder_open_outlined,
                            size: 18,
                          ),
                          label: Text(
                            _pickingLocalSub
                                ? 'Membuka pemilih file...'
                                : 'Pilih File...',
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Batal'),
                ),
                ElevatedButton(
                  key: const ValueKey('local-sub-load-btn'),
                  onPressed: () => unawaited(submitPath()),
                  child: const Text('Muat'),
                ),
              ],
            );
          },
        );
      },
    );
    if (mounted) {
      _showControls();
    }
  }

  // --- Nonton Bareng: sinkronisasi -------------------------------------
  // Host mengirim perintah; peserta menerapkannya + koreksi drift.
  // Event pemutar peserta tidak pernah diteruskan balik (anti-loop):
  // hanya host yang mengirim, dan perintah membawa seq anti-duplikat.

  void _initWatchParty() {
    final wp = _wp;
    if (wp == null) return;
    _wpLastChatId = wp.lastIncomingMessage?.id;
    wp.addListener(_onWatchPartyChanged);
    _wpCommandSub = wp.commands.listen(_applyWatchPartyCommand);
    wp.setHeartbeatProvider(() {
      final playback = ref.read(playbackServiceProvider);
      return (
        positionSec: playback.position.inMilliseconds / 1000.0,
        playing: playback.isPlaying,
        buffering: playback.isBuffering || playback.isLoading,
      );
    });
    _wpDriftTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _correctWatchPartyDrift(),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncToRoomAnchor(initial: true);
    });
  }

  void _onWatchPartyChanged() {
    final wp = _wp;
    if (wp == null || !mounted) return;
    final incoming = wp.lastIncomingMessage;
    if (incoming != null && incoming.id != _wpLastChatId && !_wpChatOpen) {
      _wpLastChatId = incoming.id;
      _wpBubbleTimer?.cancel();
      setState(() => _wpBubbleText = '${incoming.nickname}: ${incoming.text}');
      _wpBubbleTimer = Timer(const Duration(seconds: 4), () {
        if (mounted) setState(() => _wpBubbleText = null);
      });
    }
    setState(() {});
  }

  void _setWatchPartyChatOpen(bool open) {
    setState(() {
      _wpChatOpen = open;
      if (open) _wpBubbleText = null;
    });
    // Membuka panel mengosongkan lencana belum dibaca.
    _wp?.setChatPanelOpen(open);
    if (open) {
      _hideTimer?.cancel();
    } else {
      _scheduleHideControls();
    }
  }

  /// Samakan pemutar dengan jangkar ruangan saat ini (masuk pemutar,
  /// gabung terlambat, atau pulih dari buffering).
  void _syncToRoomAnchor({bool initial = false}) {
    final wp = _wp;
    if (wp == null || !wp.started) return;
    final service = ref.read(playbackServiceProvider.notifier);
    final playback = ref.read(playbackServiceProvider);
    final countdownMs = wp.countdownRemainingMs();
    if (countdownMs != null) {
      unawaited(service.pause());
      unawaited(
        service.seek(
          Duration(milliseconds: (wp.anchor.positionSec * 1000).round()),
        ),
      );
      _scheduleWatchPartyCountdown(countdownMs);
      return;
    }
    final expected = wp.expectedPositionSec();
    final actual = playback.position.inMilliseconds / 1000.0;
    if ((expected - actual).abs() > 1.0) {
      unawaited(
        service.seek(Duration(milliseconds: (expected * 1000).round())),
      );
    }
    if (wp.anchor.playing) {
      unawaited(service.resume());
    } else if (initial || playback.isPlaying) {
      unawaited(service.pause());
    }
  }

  void _scheduleWatchPartyCountdown(int remainingMs) {
    _wpCountdownTimer?.cancel();
    final deadline = DateTime.now().add(Duration(milliseconds: remainingMs));
    void tick() {
      if (!mounted) return;
      final left = deadline.difference(DateTime.now()).inMilliseconds;
      if (left <= 0) {
        _wpCountdownTimer?.cancel();
        setState(() => _wpCountdownValue = null);
        final wp = _wp;
        if (wp != null && wp.anchor.playing) {
          unawaited(ref.read(playbackServiceProvider.notifier).resume());
        }
        return;
      }
      final value = (left / 1000).ceil();
      if (value != _wpCountdownValue) {
        setState(() => _wpCountdownValue = value);
      }
    }

    tick();
    _wpCountdownTimer = Timer.periodic(
      const Duration(milliseconds: 100),
      (_) => tick(),
    );
  }

  void _applyWatchPartyCommand(WatchPartyCommand command) {
    final wp = _wp;
    if (wp == null || !mounted) return;
    final service = ref.read(playbackServiceProvider.notifier);
    final playback = ref.read(playbackServiceProvider);
    final actual = playback.position.inMilliseconds / 1000.0;
    switch (command.type) {
      case WatchPartyCommandType.play:
        if ((command.positionSec - actual).abs() > 0.75) {
          unawaited(
            service.seek(
              Duration(milliseconds: (command.positionSec * 1000).round()),
            ),
          );
        }
        if ((playback.rate - command.rate).abs() > 0.01) {
          unawaited(service.setRate(command.rate));
        }
        _wpRateAdjusted = false;
        unawaited(service.resume());
      case WatchPartyCommandType.pause:
        unawaited(service.pause());
        if ((command.positionSec - actual).abs() > 0.75) {
          unawaited(
            service.seek(
              Duration(milliseconds: (command.positionSec * 1000).round()),
            ),
          );
        }
        if ((playback.rate - command.rate).abs() > 0.01) {
          unawaited(service.setRate(command.rate));
        }
      case WatchPartyCommandType.seek:
        unawaited(
          service.seek(
            Duration(milliseconds: (command.positionSec * 1000).round()),
          ),
        );
        if (command.playing) {
          unawaited(service.resume());
        } else {
          unawaited(service.pause());
        }
      case WatchPartyCommandType.countdown:
        unawaited(service.pause());
        unawaited(
          service.seek(
            Duration(milliseconds: (command.positionSec * 1000).round()),
          ),
        );
        final remaining = wp.countdownRemainingMs();
        if (remaining != null) {
          _scheduleWatchPartyCountdown(remaining);
        } else {
          unawaited(service.resume());
        }
      case WatchPartyCommandType.changeMedia:
        // Host sudah memutar media baru; peserta resolve sendiri.
        if (!wp.isHost && command.media != null) {
          unawaited(_resolveWatchPartyMedia(command.media!));
        }
    }
  }

  Future<void> _resolveWatchPartyMedia(WatchPartyMedia media) async {
    final wp = _wp;
    if (wp == null || _wpResolvingMedia) return;
    _wpResolvingMedia = true;
    _showHud(
      Icons.groups_rounded,
      'Host mengganti ke ${media.label}, menyiapkan…',
      autoHideAfter: const Duration(seconds: 3),
    );
    try {
      final source = await resolveWatchPartySource(
        ref.read(catalogServiceProvider),
        media,
      );
      if (!mounted || source == null) {
        if (mounted) {
          _showHud(
            Icons.error_outline_rounded,
            'Film belum bisa dimuat di perangkat ini',
            autoHideAfter: const Duration(seconds: 4),
          );
        }
        return;
      }
      final expected = wp.expectedPositionSec();
      final atRoom = PlaybackSource(
        url: source.url,
        headers: source.headers,
        subtitles: source.subtitles,
        selectedSubtitle: source.selectedSubtitle,
        maxHeight: source.maxHeight,
        isDash: source.isDash,
        title: source.title,
        seasonNumber: source.seasonNumber,
        episodeNumber: source.episodeNumber,
        resumePosition: expected > 1
            ? Duration(milliseconds: (expected * 1000).round())
            : Duration.zero,
        availableReleases: source.availableReleases,
        activeRelease: source.activeRelease,
      );
      await ref
          .read(playbackServiceProvider.notifier)
          .play(source: atRoom, startPaused: !wp.anchor.playing);
      _wpDurationWarned = false;
    } catch (_) {
      if (mounted) {
        _showHud(
          Icons.error_outline_rounded,
          'Film belum bisa dimuat di perangkat ini',
          autoHideAfter: const Duration(seconds: 4),
        );
      }
    } finally {
      _wpResolvingMedia = false;
    }
  }

  /// Koreksi drift berkala peserta (film tidak pernah menunggu siapa
  /// pun): selisih kecil diabaikan, sedang lewat kecepatan, besar seek.
  void _correctWatchPartyDrift() {
    final wp = _wp;
    if (wp == null || wp.isHost || !wp.started || !mounted) return;
    if (wp.countdownRemainingMs() != null) return;
    final playback = ref.read(playbackServiceProvider);
    if (!playback.hasSource ||
        playback.isLoading ||
        playback.hasError ||
        playback.isBuffering) {
      return;
    }
    final service = ref.read(playbackServiceProvider.notifier);
    final expected = wp.expectedPositionSec();
    final actual = playback.position.inMilliseconds / 1000.0;
    final drift = expected - actual;
    if (_wpDriftSec == null || (drift - _wpDriftSec!).abs() > 0.05) {
      setState(() => _wpDriftSec = drift);
    }
    if (!wp.anchor.playing) {
      if (playback.isPlaying) unawaited(service.pause());
      return;
    }
    if (!playback.isPlaying) {
      // Tertinggal karena jeda lokal/buffering: lompat ke ruangan.
      if (drift.abs() > 1.0) {
        unawaited(
          service.seek(Duration(milliseconds: (expected * 1000).round())),
        );
      }
      unawaited(service.resume());
      return;
    }
    final decision = decideDrift(
      expectedSec: expected,
      actualSec: actual,
      hostRate: wp.anchor.rate,
    );
    switch (decision.action) {
      case DriftAction.seek:
        unawaited(
          service.seek(Duration(milliseconds: (expected * 1000).round())),
        );
        if (_wpRateAdjusted) {
          _wpRateAdjusted = false;
          unawaited(service.setRate(wp.anchor.rate));
        }
      case DriftAction.rateAdjust:
        _wpRateAdjusted = true;
        if ((playback.rate - decision.suggestedRate).abs() > 0.01) {
          unawaited(service.setRate(decision.suggestedRate));
        }
      case DriftAction.none:
        if (_wpRateAdjusted) {
          _wpRateAdjusted = false;
          unawaited(service.setRate(wp.anchor.rate));
        }
    }
  }

  String get _watchPartySyncLabel {
    final wp = _wp!;
    final playback = ref.read(playbackServiceProvider);
    if (wp.reconnecting) return 'Menyambung lagi ke ruangan…';
    if (playback.isBuffering) return 'Buffering · mengejar ketertinggalan';
    if (!wp.started) return 'Menunggu host memulai…';
    if (wp.countdownRemainingMs() != null) return 'Bersiap…';
    if (!wp.anchor.playing) {
      return wp.isHost ? 'Dijeda · kamu host' : 'Dijeda host';
    }
    if (wp.isHost) return 'Sinkron · kamu host';
    final drift = _wpDriftSec?.abs();
    if (drift == null) return 'Sinkron';
    final label = drift.toStringAsFixed(1).replaceAll('.', ',');
    return drift < 1.0
        ? 'Sinkron · selisih $label dtk'
        : 'Mengejar · selisih $label dtk';
  }

  void _togglePlayPause() {
    if (_wpLocked) {
      _showHud(
        Icons.lock_outline_rounded,
        'Hanya host yang bisa play/pause',
        autoHideAfter: const Duration(milliseconds: 1600),
      );
      _showControls();
      return;
    }
    final playback = ref.read(playbackServiceProvider);
    final service = ref.read(playbackServiceProvider.notifier);
    final positionSec = playback.position.inMilliseconds / 1000.0;
    if (playback.isPlaying) {
      unawaited(service.pause());
      _wp?.sendPause(positionSec: positionSec, rate: playback.rate);
    } else {
      unawaited(service.resume());
      _wp?.sendPlay(positionSec: positionSec, rate: playback.rate);
    }
    _showControls();
  }

  void _seekRelative(int deltaSeconds) {
    if (_wpLocked) {
      _showHud(
        Icons.lock_outline_rounded,
        'Hanya host yang bisa geser waktu',
        autoHideAfter: const Duration(milliseconds: 1600),
      );
      _showControls();
      return;
    }
    final playback = ref.read(playbackServiceProvider);
    final service = ref.read(playbackServiceProvider.notifier);
    final target = playback.position + Duration(seconds: deltaSeconds);
    final clamped = target < Duration.zero
        ? Duration.zero
        : (playback.duration > Duration.zero && target > playback.duration
              ? playback.duration
              : target);
    unawaited(service.seek(clamped));
    _wp?.sendSeek(
      positionSec: clamped.inMilliseconds / 1000.0,
      playing: playback.isPlaying,
    );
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

  static String _episodeKeyFor(PlaybackState playback) {
    final s = playback.source;
    if (s == null) return '';
    return '${s.title.subjectId}:${s.seasonNumber ?? ''}:${s.episodeNumber ?? ''}';
  }

  void _startNextEpisodeCountdown(PlaybackService service, String epKey) {
    if (_nextEpisodeTimer != null || _nextEpisodeDismissedForKey == epKey) {
      return;
    }
    setState(() => _nextEpisodeCountdown = 10);
    _nextEpisodeTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        _nextEpisodeTimer = null;
        return;
      }
      final remaining = _nextEpisodeCountdown;
      if (remaining == null || remaining <= 1) {
        timer.cancel();
        _nextEpisodeTimer = null;
        setState(() => _nextEpisodeCountdown = null);
        unawaited(_handlePlayNextEpisode(service));
      } else {
        setState(() => _nextEpisodeCountdown = remaining - 1);
      }
    });
  }

  void _cancelNextEpisodeCountdown({bool dismiss = false, String? epKey}) {
    _nextEpisodeTimer?.cancel();
    _nextEpisodeTimer = null;
    setState(() {
      _nextEpisodeCountdown = null;
      if (dismiss && epKey != null) {
        _nextEpisodeDismissedForKey = epKey;
      }
    });
  }

  Future<void> _handlePlayNextEpisode(PlaybackService service) async {
    _nextEpisodeTimer?.cancel();
    _nextEpisodeTimer = null;
    if (mounted) {
      setState(() => _nextEpisodeCountdown = null);
    }
    unawaited(service.playNextEpisode());
    _showControls();
  }

  bool _shouldShowNextEpisodeCard(PlaybackState playback, String epKey) {
    if (playback.nextEpisode == null ||
        playback.hasError ||
        playback.isLoadingNextEpisode ||
        _downloadSubtitleOpen) {
      return false;
    }
    if (playback.duration >= const Duration(seconds: 60)) {
      final remaining = playback.duration - playback.position;
      if (remaining > const Duration(seconds: 60) &&
          _nextEpisodeDismissedForKey == epKey) {
        _nextEpisodeDismissedForKey = null;
      }
    }
    if (_nextEpisodeDismissedForKey == epKey) return false;
    if (playback.isCompleted) return true;
    if (playback.duration >= const Duration(seconds: 60)) {
      final remaining = playback.duration - playback.position;
      return remaining <= const Duration(seconds: 60) &&
          playback.position < playback.duration;
    }
    return false;
  }

  static String _loadingStatusLabel(PlaybackState playback) {
    if (playback.isReconnecting) {
      return playback.reconnectAttempt > 0
          ? 'Menyambungkan ulang (${playback.reconnectAttempt}/3)…'
          : 'Menyambungkan ulang…';
    }
    if (playback.isLoadingNextEpisode) {
      return 'Memuat episode berikutnya…';
    }
    if (playback.isSwitchingQuality) {
      return 'Mengganti resolusi…';
    }
    if (playback.isBuffering && !playback.isLoading) {
      return 'Buffering…';
    }
    return 'Memuat video…';
  }

  @override
  Widget build(BuildContext context) {
    final playback = ref.watch(playbackServiceProvider);
    final subtitleStyle = ref.watch(subtitleStyleProvider);
    final preferredAudioLang = ref.watch(preferredAudioLanguageProvider);
    final service = ref.read(playbackServiceProvider.notifier);
    final source = playback.source ?? widget.source;
    final compact = isMobilePlatform || MediaQuery.sizeOf(context).width < 760;
    final currentEpKey = _episodeKeyFor(playback);

    // Saat dijeda, kontrol harus muncul kembali; tangani countdown episode berikutnya.
    ref.listen<PlaybackState>(playbackServiceProvider, (previous, next) {
      _syncAutoPip(next);
      _syncMediaNotification(next);
      if (previous?.isPlaying == true && next.isPlaying == false) {
        _showControls();
      }
      final prevKey = previous == null ? '' : _episodeKeyFor(previous);
      final nextKey = _episodeKeyFor(next);
      if (previous != null && prevKey != nextKey) {
        _nextEpisodeTimer?.cancel();
        _nextEpisodeTimer = null;
        if (mounted) {
          setState(() {
            _nextEpisodeCountdown = null;
            _nextEpisodeDismissedForKey = null;
          });
        }
      }
      if (previous?.isCompleted != true &&
          next.isCompleted &&
          next.nextEpisode != null &&
          _nextEpisodeDismissedForKey != nextKey) {
        _startNextEpisodeCountdown(service, nextKey);
      } else if (next.isPlaying && _nextEpisodeTimer != null) {
        _cancelNextEpisodeCountdown();
      }
      // Nonton Bareng: pulih dari buffering -> lompat ke posisi ruangan
      // (film tidak pernah menunggu peserta yang buffering).
      final wp = _wp;
      if (wp != null && !wp.isHost && wp.started) {
        if (previous?.isBuffering == true &&
            !next.isBuffering &&
            !next.isLoading &&
            wp.anchor.playing) {
          final expected = wp.expectedPositionSec();
          final actual = next.position.inMilliseconds / 1000.0;
          if ((expected - actual).abs() > 1.0) {
            unawaited(
              service.seek(Duration(milliseconds: (expected * 1000).round())),
            );
            _showHud(
              Icons.sync_rounded,
              'Mengejar posisi ruangan',
              autoHideAfter: const Duration(milliseconds: 1600),
            );
          }
          if (!next.isPlaying) unawaited(service.resume());
        }
        // Peringatan beda durasi antar provider (sinkron bisa kurang pas).
        final hostDuration = wp.media?.durationSec;
        if (!_wpDurationWarned &&
            hostDuration != null &&
            hostDuration > 0 &&
            next.duration.inSeconds > 0 &&
            (next.duration.inSeconds - hostDuration).abs() > 15) {
          _wpDurationWarned = true;
          _showHud(
            Icons.info_outline_rounded,
            'Durasi sumbermu beda dari host, sinkronisasi mungkin kurang pas',
            autoHideAfter: const Duration(seconds: 4),
          );
        }
      }
      // Host ganti episode -> peserta ikut pindah.
      if (wp != null &&
          wp.isHost &&
          previous != null &&
          prevKey != nextKey &&
          next.source != null) {
        final src = next.source!;
        wp.sendChangeMedia(
          WatchPartyMedia(
            title: src.title.title,
            year: src.title.releaseYear,
            kind: src.title.mediaType == MediaType.series ? 'series' : 'movie',
            season: src.seasonNumber,
            episode: src.episodeNumber,
            posterUrl: src.title.posterUrl,
            providerHint: src.activeRelease?.provider ?? src.title.provider,
            subjectId: src.title.subjectId,
            durationSec: next.duration.inSeconds > 0
                ? next.duration.inSeconds
                : src.title.durationSeconds,
          ),
        );
        wp.sendPlay(positionSec: 0, rate: next.rate);
      }
    });

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF): () =>
            unawaited(_toggleFullScreen()),
        const SingleActivator(LogicalKeyboardKey.keyM): _toggleMute,
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: PopScope(
          canPop: !_downloadSubtitleOpen && !_settingsMenuOpen && !_wpChatOpen,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _wpChatOpen) {
              _setWatchPartyChatOpen(false);
              return;
            }
            if (!didPop && _settingsMenuOpen) {
              _closeSettingsMenu();
              return;
            }
            if (!didPop && _downloadSubtitleOpen) {
              _closeDownloadSubtitlePanel();
              return;
            }
            // Simpan posisi terakhir (tombol kembali sistem / gesture).
            // Dilewati bila pop berasal dari tombol tutup (_close sudah stop).
            if (didPop && !_isClosing) {
              if (Platform.isAndroid) {
                unawaited(_setAutoPip(enabled: false, width: 16, height: 9));
              }
              unawaited(service.stop());
            }
          },
        child: MouseRegion(
          // Kursor panah ikut hilang bersama kontrol saat menonton;
          // gerakan mouse (hover) memunculkan keduanya lagi.
          cursor:
                (_controlsVisible || _settingsMenuOpen || _downloadSubtitleOpen)
              ? SystemMouseCursors.basic
              : SystemMouseCursors.none,
          onHover: (_) => _showControls(),
          child: Stack(
            children: [
              Positioned.fill(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final viewport = Size(
                      constraints.maxWidth,
                      constraints.maxHeight,
                    );
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapDown: _handleVideoTapDown,
                      onTap: _handleVideoTap,
                      onScaleStart: (details) =>
                          _handleScaleStart(details, viewport, playback),
                      onScaleUpdate: (details) => _handleScaleUpdate(
                        details,
                        viewport,
                        playback,
                        service,
                      ),
                      onScaleEnd: _handleScaleEnd,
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
              if (_controlsVisible && _touchLocked && !_isInPip)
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
                              color: PilemColors.surface.withValues(
                                alpha: 0.92,
                              ),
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
              if (_controlsVisible && !_touchLocked && !_isInPip) ...[
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: _buildHeader(source, compact: compact),
                ),
                if (!playback.hasError && !playback.isLoading)
                  Center(
                    child: _buildCenterControls(playback, compact: compact),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _buildControls(
                    playback,
                    service,
                    compact: compact,
                    preferredAudioLanguage: preferredAudioLang,
                  ),
                ),
              ],
              if (_settingsMenuOpen && !_touchLocked && !_isInPip) ...[
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _closeSettingsMenu,
                    child: const ColoredBox(color: Colors.transparent),
                  ),
                ),
                Positioned(
                  left: compact ? 16 : 120,
                  bottom: compact ? 64 : 74,
                  child: SafeArea(
                    top: false,
                    child: _PlayerSettingsMenu(
                      playback: playback,
                      source: source,
                      compact: compact,
                      expandedSection: _expandedSettingsSection,
                      preferredAudioLanguage: preferredAudioLang,
                      onToggleSection: (sec) {
                        setState(() {
                          _expandedSettingsSection =
                              _expandedSettingsSection == sec ? null : sec;
                        });
                      },
                      onSelectRate: (rate) {
                          if (_wpLocked) {
                            _closeSettingsMenu();
                            _showHud(
                              Icons.lock_outline_rounded,
                              'Kecepatan putar diatur host',
                              autoHideAfter: const Duration(milliseconds: 1600),
                            );
                            return;
                          }
                        unawaited(service.setRate(rate));
                          final wp = _wp;
                          if (wp != null && wp.isHost) {
                            final pos =
                                playback.position.inMilliseconds / 1000.0;
                            if (playback.isPlaying) {
                              wp.sendPlay(positionSec: pos, rate: rate);
                            } else {
                              wp.sendPause(positionSec: pos, rate: rate);
                            }
                          }
                        _closeSettingsMenu();
                      },
                      onSelectQuality: (opt) {
                        unawaited(service.selectQuality(opt));
                        _closeSettingsMenu();
                      },
                      onSelectAudio: (track) {
                        unawaited(service.selectAudioTrack(track));
                        _closeSettingsMenu();
                      },
                      onOpenAudioDefault: () {
                        _closeSettingsMenu();
                          unawaited(
                            _openAudioLanguagePreferenceDialog(service),
                          );
                      },
                      onSelectSubtitle: (track) {
                        unawaited(service.selectSubtitle(track));
                        _closeSettingsMenu();
                      },
                      onSelectEmbeddedSubtitle: (track) {
                        unawaited(service.selectEmbeddedSubtitle(track));
                        _closeSettingsMenu();
                      },
                      onDownloadOnlineSubtitle: () {
                        _closeSettingsMenu();
                        _openDownloadSubtitlePanel();
                      },
                      onLoadLocalSubtitle: () {
                        _closeSettingsMenu();
                        unawaited(_openLoadLocalSubtitleDialog());
                      },
                      onCustomizeSubtitle: () {
                        _closeSettingsMenu();
                        unawaited(_openSubtitleSettings(compact: compact));
                      },
                    ),
                  ),
                ),
              ],
              if (_zoomIndicatorVisible && !_isInPip)
                Positioned(
                  top: 16,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    bottom: false,
                    child: Center(
                      child: IgnorePointer(
                        child: Container(
                          key: const ValueKey('player-zoom-indicator'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                                color: PilemColors.accent.withValues(
                                  alpha: 0.7,
                                ),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.zoom_in,
                                size: 15,
                                color: PilemColors.accent,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                'Zoom ${(_zoomScale * 100).round()}%',
                                style: const TextStyle(
                                  color: PilemColors.text,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (_hud != null && !_isInPip)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Center(child: _buildHudOverlay(_hud!)),
                  ),
                ),
              if (!_isInPip &&
                  playback.isLoading &&
                  !playback.isPlaying &&
                  !playback.isSwitchingQuality &&
                  !playback.isReconnecting &&
                  !playback.isLoadingNextEpisode &&
                  !playback.hasError)
                Positioned.fill(
                  child: _PlayerLoadingBackdrop(
                    source: source,
                    initialStatus: _loadingStatusLabel(playback),
                    onCancel: _close,
                  ),
                )
              else if (!_isInPip &&
                  (playback.isLoading ||
                      playback.isReconnecting ||
                      playback.isLoadingNextEpisode ||
                      (playback.isBuffering && playback.isPlaying)) &&
                  !playback.hasError)
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xCC121917),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(
                          color: PilemColors.accent,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _loadingStatusLabel(playback),
                          style: const TextStyle(
                            color: PilemColors.text,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (playback.hasError)
                Positioned.fill(
                  child: _PlayerBlurredBackdropBase(
                    source: source,
                    child: Center(child: _buildErrorPanel(playback, service)),
                  ),
                ),
              if (!playback.hasSource &&
                  !playback.isLoading &&
                  !playback.hasError)
                Center(child: _buildEmptyPanel()),
              if (!_isInPip &&
                    !_wpLocked &&
                  _shouldShowNextEpisodeCard(playback, currentEpKey))
                Positioned(
                  right: 16,
                  bottom: compact ? 88 : 96,
                  child: SafeArea(
                    top: false,
                    child: _NextEpisodeOverlayCard(
                      nextEpisode: playback.nextEpisode!,
                      countdownSeconds: _nextEpisodeCountdown,
                      onPlayNow: () => _handlePlayNextEpisode(service),
                      onCancel: () => _cancelNextEpisodeCountdown(
                        dismiss: true,
                        epKey: currentEpKey,
                      ),
                    ),
                  ),
                ),

                // --- Overlay Nonton Bareng ---
                if (_wp != null && !_isInPip) ...[
                  Positioned.fill(
                    child: WatchPartyReactionOverlay(controller: _wp!),
                  ),
                  Positioned(
                    top: 70,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: WatchPartyNoticePill(controller: _wp!),
                    ),
                  ),
                  if (_controlsVisible && !_touchLocked)
                    Positioned(
                      top: 72,
                      right: 16,
                      child: SafeArea(
                        bottom: false,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            WatchPartySyncChip(
                              label: _watchPartySyncLabel,
                              warning:
                                  playback.isBuffering ||
                                  _wp!.reconnecting ||
                                  (_wpDriftSec?.abs() ?? 0) >= 1.0,
                            ),
                            const SizedBox(height: 8),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final participant in _wp!.participants)
                                  Padding(
                                    padding: const EdgeInsets.only(left: 5),
                                    child: Tooltip(
                                      message: participant.isHost
                                          ? '${participant.nickname} · Host'
                                          : participant.nickname,
                                      child: WatchPartyAvatar(
                                        nickname: participant.nickname,
                                        size: 30,
                                        buffering: participant.buffering,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            Text(
                              'Ruangan ${formatRoomCode(_wp!.code ?? '')} · '
                              '${_wp!.participants.length} orang',
                              style: const TextStyle(
                                color: PilemColors.textMuted,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                shadows: [
                                  Shadow(color: Colors.black, blurRadius: 8),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (_wpCountdownValue != null)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '$_wpCountdownValue',
                                key: const ValueKey('watch-party-countdown'),
                                style: const TextStyle(
                                  color: PilemColors.text,
                                  fontSize: 96,
                                  fontWeight: FontWeight.w900,
                                  shadows: [
                                    Shadow(
                                      color: Colors.black87,
                                      blurRadius: 28,
                                    ),
                                  ],
                                ),
                              ),
                              const Text(
                                'Bersiap… film mulai barengan',
                                style: TextStyle(
                                  color: PilemColors.text,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  shadows: [
                                    Shadow(
                                      color: Colors.black87,
                                      blurRadius: 14,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (!_wpChatOpen && _wpBubbleText != null)
                    Positioned(
                      left: 16,
                      bottom: compact ? 96 : 110,
                      child: IgnorePointer(
                        child: Container(
                          constraints: const BoxConstraints(maxWidth: 300),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 13,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: PilemColors.border),
                          ),
                          child: Text(
                            _wpBubbleText!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: PilemColors.text,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  // Tombol chat melayang saat kontrol sembunyi supaya
                  // lencana belum dibaca tetap terlihat.
                  if (!_controlsVisible && !_wpChatOpen && !_touchLocked)
                    Positioned(
                      right: 16,
                      bottom: 18,
                      child: SafeArea(
                        top: false,
                        child: WatchPartyChatButton(
                          controller: _wp!,
                          compact: compact,
                          onTap: () => _setWatchPartyChatOpen(true),
                        ),
                      ),
                    ),
                  // Panel chat geser dari kanan; film tetap jalan.
                  AnimatedPositioned(
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                    top: 0,
                    bottom: 0,
                    right: _wpChatOpen
                        ? 0
                        : -(MediaQuery.sizeOf(context).width < 760 ? 320.0 : 380.0),
                    width: MediaQuery.sizeOf(context).width < 760 ? 300 : 360,
                    child: _wpChatOpen
                        ? WatchPartyChatPanel(
                            controller: _wp!,
                            onClose: () => _setWatchPartyChatOpen(false),
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              if (_downloadSubtitleOpen && !_isInPip)
                _DownloadSubtitlePanel(
                  initialQuery: subtitleSearchQuery(source.title.title),
                  releaseYear: source.title.releaseYear,
                  seasonNumber:
                        (source.seasonNumber != null &&
                            source.seasonNumber! > 1)
                          ? source.seasonNumber
                          : (extractSeasonFromTitle(source.title.title) ??
                              source.seasonNumber),
                  episodeNumber: source.episodeNumber,
                  compact: compact,
                  activeSubtitleUrl: playback.subtitlesEnabled
                      ? playback.selectedSubtitle?.url
                      : null,
                  onDownloadTrack: service.downloadAndApplySubtitle,
                  onClose: _closeDownloadSubtitlePanel,
                ),
            ],
          ),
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
          // Pinch-zoom diterapkan di atas mode aspek rasio; ClipRect
          // memastikan video yang membesar tidak menutupi kontrol.
          final effectiveOffset = clampPlayerZoomOffset(
            offset: _zoomOffset,
            scale: _zoomScale,
            viewport: Size(maxW, maxH),
          );
          return ClipRect(
            child: Transform.translate(
              key: const ValueKey('player-zoom-transform'),
              offset: effectiveOffset,
              child: Transform.scale(
                key: const ValueKey('player-zoom-scale'),
                scale: _zoomScale,
                child: Center(
                  child: SizedBox(
                    width: targetW,
                    height: targetH,
                    child: mediaChild,
                  ),
                ),
              ),
            ),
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
            IconButton(
              tooltip: 'Kunci sentuh',
              onPressed: _toggleTouchLock,
              icon: const Icon(Icons.lock_outline, color: PilemColors.text),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCenterControls(PlaybackState playback, {required bool compact}) {
    if (_wpLocked) {
      // Peserta: play/pause/seek dikunci ke host; volume, kecerahan,
      // subtitle, dan kualitas tetap bisa diatur sendiri.
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.62),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: PilemColors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.lock_outline_rounded,
              size: 17,
              color: PilemColors.accent,
            ),
            const SizedBox(width: 8),
            Text(
              _wp!.started
                  ? 'Kendali di host · ${_wp!.hostNickname}'
                  : 'Menunggu host memulai…',
              style: const TextStyle(
                color: PilemColors.text,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      );
    }
    final sideSize = compact ? 46.0 : 54.0;
    final mainSize = compact ? 60.0 : 70.0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Tooltip(
          message: 'Mundur 10 detik',
          child: PilemBounceTap(
            onTap: () => _seekRelative(-10),
            child: Container(
              width: sideSize,
              height: sideSize,
              decoration: BoxDecoration(
                color: PilemColors.bg.withValues(
                  alpha: PilemColors.buttonBackgroundOpacity,
                ),
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
              ),
              child: Icon(
                Icons.replay_10_rounded,
                color: PilemColors.text,
                size: compact ? 24 : 26,
              ),
            ),
          ),
        ),
        SizedBox(width: compact ? 26 : 34),
        Tooltip(
          message: playback.isPlaying ? 'Jeda' : 'Putar',
          child: PilemBounceTap(
            onTap: _togglePlayPause,
            child: Container(
              width: mainSize,
              height: mainSize,
              decoration: BoxDecoration(
                color: PilemColors.accent.withValues(
                  alpha: PilemColors.buttonBackgroundOpacity,
                ),
                shape: BoxShape.circle,
                border: Border.all(color: PilemColors.accent),
                boxShadow: [
                  BoxShadow(
                    color: PilemColors.accent.withValues(alpha: 0.42),
                    blurRadius: 24,
                  ),
                ],
              ),
              child: Icon(
                playback.isPlaying
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                color: PilemColors.text,
                size: compact ? 32 : 38,
              ),
            ),
          ),
        ),
        SizedBox(width: compact ? 26 : 34),
        Tooltip(
          message: 'Maju 10 detik',
          child: PilemBounceTap(
            onTap: () => _seekRelative(10),
            child: Container(
              width: sideSize,
              height: sideSize,
              decoration: BoxDecoration(
                color: PilemColors.bg.withValues(
                  alpha: PilemColors.buttonBackgroundOpacity,
                ),
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
              ),
              child: Icon(
                Icons.forward_10_rounded,
                color: PilemColors.text,
                size: compact ? 24 : 26,
              ),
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
    required String preferredAudioLanguage,
  }) {
    final durationSeconds = playback.duration.inSeconds;
    final max = durationSeconds > 0 ? durationSeconds.toDouble() : 1.0;
    final value = playback.position.inSeconds.toDouble().clamp(0.0, max);
    final hasNext = playback.nextEpisode != null;

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Colors.black87, Colors.transparent],
        ),
      ),
      padding: EdgeInsets.fromLTRB(16, compact ? 18 : 28, 16, 12),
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
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Expanded(
                  child: Slider(
                    value: value,
                    min: 0,
                    max: max,
                    activeColor: PilemColors.accent,
                    inactiveColor: Colors.white.withValues(alpha: 0.28),
                    // Peserta bukan host tidak bisa geser waktu.
                    onChanged: _wpLocked
                        ? null
                        : (next) {
                      unawaited(
                        service.seek(Duration(seconds: next.round())),
                      );
                    },
                    onChangeEnd: _wpLocked
                        ? null
                        : (next) {
                            _wp?.sendSeek(
                              positionSec: next,
                              playing: playback.isPlaying,
                            );
                          },
                  ),
                ),
                Text(
                  playback.durationLabel,
                  style: const TextStyle(
                    color: PilemColors.textMuted,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            Row(
              children: [
                // 1. Berikutnya (disembunyikan untuk peserta bukan host)
                if (!_wpLocked)
                InkWell(
                  key: const ValueKey('player-next-episode-btn'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: playback.isLoadingNextEpisode
                      ? null
                      : () {
                          if (hasNext) {
                            unawaited(_handlePlayNextEpisode(service));
                          } else {
                            _showHud(
                              Icons.info_outline_rounded,
                              'Tidak ada episode berikutnya',
                            );
                          }
                        },
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: compact ? 9 : 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0x33262C2E),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: PilemColors.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.skip_next_rounded,
                          size: 16,
                          color: hasNext
                              ? PilemColors.accent
                              : PilemColors.textMuted,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Berikutnya',
                          style: TextStyle(
                            color: hasNext
                                ? PilemColors.text
                                : PilemColors.textMuted,
                            fontSize: compact ? 12 : 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // 2. Pengaturan (tombol gerigi terpadu)
                Tooltip(
                  message: 'Pengaturan putar',
                  child: InkWell(
                    key: const ValueKey('player-settings-btn'),
                    borderRadius: BorderRadius.circular(8),
                    onTap: _toggleSettingsMenu,
                    child: Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: compact ? 9 : 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: _settingsMenuOpen
                            ? PilemColors.accent.withValues(
                                alpha: PilemColors.buttonBackgroundOpacity,
                              )
                            : const Color(0x33262C2E),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: _settingsMenuOpen
                              ? PilemColors.accent
                              : PilemColors.border,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.settings_outlined,
                            size: 15,
                            color: PilemColors.accent,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            'Pengaturan',
                            style: TextStyle(
                              color: PilemColors.text,
                              fontSize: compact ? 12 : 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // 3. Chip rasio aspek (Auto)
                _AspectRatioMenu(
                  mode: _aspectMode,
                  onSelected: _selectAspectMode,
                  onMenuOpened: () => _hideTimer?.cancel(),
                  onMenuClosed: _scheduleHideControls,
                ),
                // 4. PiP (Android saja; Windows tidak mendukung PiP)
                if (Platform.isAndroid) ...[
                  const SizedBox(width: 8),
                  Tooltip(
                    message: 'Picture-in-Picture (PiP)',
                    child: InkWell(
                      key: const ValueKey('player-pip-btn'),
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => unawaited(_enterPip()),
                      child: Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: compact ? 9 : 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0x33262C2E),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: PilemColors.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.picture_in_picture,
                              size: 15,
                              color: PilemColors.accent,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              'PiP',
                              style: TextStyle(
                                color: PilemColors.text,
                                fontSize: compact ? 12 : 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
                if (_wp != null) ...[
                  const SizedBox(width: 8),
                  WatchPartyChatButton(
                    controller: _wp!,
                    compact: compact,
                    onTap: () => _setWatchPartyChatOpen(!_wpChatOpen),
                  ),
                ],
                const Spacer(),
                // 5. Tutup di kanan bawah
                TextButton(
                  onPressed: _close,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 34),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  child: const Text(
                    'Tutup',
                    style: TextStyle(
                      color: PilemColors.text,
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                    ),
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
          const Icon(Icons.error_outline, size: 48, color: PilemColors.danger),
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
              OutlinedButton(onPressed: _close, child: const Text('Kembali')),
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
              OutlinedButton(onPressed: _close, child: const Text('Kembali')),
            ],
          ),
        ],
      ),
    );
  }
}

String _embeddedSubtitleLabel(mk.SubtitleTrack track) {
  final title = track.title?.trim();
  final lang = track.language?.trim();
  if (title != null && title.isNotEmpty) {
    return lang != null && lang.isNotEmpty && title != lang
        ? '$title ($lang)'
        : title;
  }
  if (lang != null && lang.isNotEmpty) {
    return lang.toUpperCase();
  }
  return 'Trek ${track.id}';
}

/// Panel menu gerigi terpadu di pemutar (`design.md`):
/// Kecepatan Putar, Kualitas, Audio, dan Subtitle dalam satu menu lipat.
class _PlayerSettingsMenu extends StatelessWidget {
  const _PlayerSettingsMenu({
    required this.playback,
    required this.source,
    required this.compact,
    required this.expandedSection,
    required this.preferredAudioLanguage,
    required this.onToggleSection,
    required this.onSelectRate,
    required this.onSelectQuality,
    required this.onSelectAudio,
    required this.onOpenAudioDefault,
    required this.onSelectSubtitle,
    required this.onSelectEmbeddedSubtitle,
    required this.onDownloadOnlineSubtitle,
    required this.onLoadLocalSubtitle,
    required this.onCustomizeSubtitle,
  });

  final PlaybackState playback;
  final PlaybackSource source;
  final bool compact;
  final String? expandedSection;
  final String preferredAudioLanguage;
  final ValueChanged<String> onToggleSection;
  final ValueChanged<double> onSelectRate;
  final ValueChanged<VideoQualityOption> onSelectQuality;
  final ValueChanged<mk.AudioTrack> onSelectAudio;
  final VoidCallback onOpenAudioDefault;
  final ValueChanged<SubtitleTrack?> onSelectSubtitle;
  final ValueChanged<mk.SubtitleTrack> onSelectEmbeddedSubtitle;
  final VoidCallback onDownloadOnlineSubtitle;
  final VoidCallback onLoadLocalSubtitle;
  final VoidCallback onCustomizeSubtitle;

  @override
  Widget build(BuildContext context) {
    final activeSubLabel = !playback.subtitlesEnabled
        ? 'Mati'
        : playback.selectedSubtitle != null
        ? playback.selectedSubtitle!.name
        : (playback.selectedEmbeddedSubtitle != null
              ? _embeddedSubtitleLabel(playback.selectedEmbeddedSubtitle!)
              : 'Mati');
    final activeAudioId =
        playback.selectedAudioTrack?.id ?? playback.audioTracks.firstOrNull?.id;

    return Material(
      color: const Color(0xF8181B1C),
      borderRadius: BorderRadius.circular(14),
      elevation: 18,
      child: Container(
        key: const ValueKey('player-settings-menu'),
        width: compact ? 268 : 300,
        constraints: BoxConstraints(maxHeight: compact ? 240 : 380),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: PilemColors.borderStrong),
        ),
        clipBehavior: Clip.antiAlias,
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 1. Kecepatan Putar
              _AccordionHeader(
                title: 'Kecepatan Putar',
                value: '${playback.rate}x',
                expanded: expandedSection == 'speed',
                onTap: () => onToggleSection('speed'),
              ),
              if (expandedSection == 'speed')
                _AccordionBody(
                  children: [
                    for (final option in _playbackRates)
                      _AccordionOption(
                        label: '${option}x',
                        selected: option == playback.rate,
                        onTap: () => onSelectRate(option),
                      ),
                  ],
                ),

              // 2. Kualitas
              _AccordionHeader(
                title: 'Kualitas',
                value: playback.qualityLabel,
                expanded: expandedSection == 'quality',
                onTap: () => onToggleSection('quality'),
              ),
              if (expandedSection == 'quality')
                _AccordionBody(
                  children: playback.qualityOptions.isEmpty
                      ? const [
                          Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 8,
                            ),
                            child: Text(
                              'Hanya 1 kualitas tersedia',
                              style: TextStyle(
                                fontSize: 12,
                                color: PilemColors.textMuted,
                              ),
                            ),
                          ),
                        ]
                      : [
                          for (final opt in playback.qualityOptions)
                            _AccordionOption(
                              label: opt.label,
                              detail: opt.detail,
                              selected: playback.selectedQuality?.id == opt.id,
                              onTap: () => onSelectQuality(opt),
                            ),
                        ],
                ),

              // 3. Audio
              _AccordionHeader(
                title: 'Audio',
                value: playback.audioLabel,
                expanded: expandedSection == 'audio',
                onTap: () => onToggleSection('audio'),
              ),
              if (expandedSection == 'audio')
                _AccordionBody(
                  children: [
                    if (playback.audioTracks.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 8,
                        ),
                        child: Text(
                          'Audio bawaan (1 trek)',
                          style: TextStyle(
                            fontSize: 12,
                            color: PilemColors.textMuted,
                          ),
                        ),
                      )
                    else
                      for (final track in playback.audioTracks)
                        _AccordionOption(
                          label: audioTrackLabel(track),
                          detail: audioTrackDetail(track),
                          selected: activeAudioId == track.id,
                          onTap: () => onSelectAudio(track),
                        ),
                    const Divider(height: 8, color: PilemColors.border),
                    _AccordionAction(
                      icon: Icons.language_rounded,
                      label:
                          'Default: ${audioLanguageOptionLabel(preferredAudioLanguage)}',
                      onTap: onOpenAudioDefault,
                    ),
                  ],
                ),

              // 4. Subtitle
              _AccordionHeader(
                title: 'Subtitle',
                value: activeSubLabel,
                expanded: expandedSection == 'subtitle',
                onTap: () => onToggleSection('subtitle'),
              ),
              if (expandedSection == 'subtitle')
                _AccordionBody(
                  children: [
                    _AccordionOption(
                      label: 'Mati',
                      selected: !playback.subtitlesEnabled,
                      onTap: () => onSelectSubtitle(null),
                    ),
                    for (final track in source.subtitles)
                      _AccordionOption(
                        label: track.name,
                        selected:
                            playback.subtitlesEnabled &&
                            playback.selectedSubtitle?.url == track.url,
                        onTap: () => onSelectSubtitle(track),
                      ),
                    for (final track in playback.embeddedSubtitles)
                      _AccordionOption(
                        label: '${_embeddedSubtitleLabel(track)} (Bawaan)',
                        selected:
                            playback.subtitlesEnabled &&
                            playback.selectedEmbeddedSubtitle?.id == track.id,
                        onTap: () => onSelectEmbeddedSubtitle(track),
                      ),
                    const Divider(height: 8, color: PilemColors.border),
                    _AccordionAction(
                      icon: Icons.download_rounded,
                      label: 'Unduh Subtitle',
                      onTap: onDownloadOnlineSubtitle,
                    ),
                    _AccordionAction(
                      icon: Icons.folder_open_outlined,
                      label: 'Muat file subtitle (.srt / .vtt)...',
                      onTap: onLoadLocalSubtitle,
                    ),
                    _AccordionAction(
                      icon: Icons.tune_rounded,
                      label: 'Atur tampilan subtitle',
                      onTap: onCustomizeSubtitle,
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AccordionHeader extends StatelessWidget {
  const _AccordionHeader({
    required this.title,
    required this.value,
    required this.expanded,
    required this.onTap,
  });

  final String title;
  final String value;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: PilemColors.text,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                value,
                textAlign: TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: PilemColors.textMuted,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              expanded
                  ? Icons.keyboard_arrow_down_rounded
                  : Icons.chevron_right_rounded,
              size: 18,
              color: expanded ? PilemColors.accent : PilemColors.textMuted2,
            ),
          ],
        ),
      ),
    );
  }
}

class _AccordionBody extends StatelessWidget {
  const _AccordionBody({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.28),
        border: const Border.symmetric(
          horizontal: BorderSide(color: PilemColors.border),
        ),
      ),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

class _AccordionOption extends StatelessWidget {
  const _AccordionOption({
    required this.label,
    required this.selected,
    required this.onTap,
    this.detail,
  });

  final String label;
  final String? detail;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        color: selected ? Colors.white.withValues(alpha: 0.08) : null,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            SizedBox(
              width: 18,
              child: selected
                  ? const Icon(
                      Icons.check_rounded,
                      size: 16,
                      color: PilemColors.accent,
                    )
                  : null,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: PilemColors.text,
                ),
              ),
            ),
            if (detail != null && detail!.isNotEmpty) ...[
              const SizedBox(width: 8),
              Text(
                detail!,
                style: const TextStyle(
                  fontSize: 11,
                  color: PilemColors.textMuted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _AccordionAction extends StatelessWidget {
  const _AccordionAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            Icon(icon, size: 16, color: PilemColors.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: PilemColors.text,
                ),
              ),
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
                  const Icon(Icons.check, size: 18, color: PilemColors.accent)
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
            const Icon(Icons.aspect_ratio, size: 16, color: PilemColors.accent),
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

/// Panel overlay sisi kanan di pemutar untuk mencari & mengunduh subtitle
/// langsung dari SubSource per bahasa.
class _DownloadSubtitlePanel extends ConsumerStatefulWidget {
  const _DownloadSubtitlePanel({
    required this.initialQuery,
    required this.releaseYear,
    required this.seasonNumber,
    required this.episodeNumber,
    required this.compact,
    required this.activeSubtitleUrl,
    required this.onDownloadTrack,
    required this.onClose,
  });

  final String initialQuery;
  final int? releaseYear;
  final int? seasonNumber;
  final int? episodeNumber;
  final bool compact;
  final String? activeSubtitleUrl;
  final Future<bool> Function(SubtitleTrack track) onDownloadTrack;
  final VoidCallback onClose;

  @override
  ConsumerState<_DownloadSubtitlePanel> createState() =>
      _DownloadSubtitlePanelState();
}

class _DownloadSubtitlePanelState
    extends ConsumerState<_DownloadSubtitlePanel> {
  static const List<(String key, String label)> _languages = [
    ('indonesian', 'Indonesia'),
    ('english', 'English'),
    ('hindi', 'हिन्दी'),
    ('french', 'Français'),
    ('portuguese', 'Português'),
    ('arabic', 'عربي'),
    ('spanish', 'Español'),
    ('korean', '한국어'),
    ('japanese', '日本語'),
  ];

  late final TextEditingController _queryController;
  String _selectedLang = 'indonesian';
  bool _hasApiKey = true;
  bool _loading = false;
  List<SubtitleTrack> _results = const [];
  String _lastQuery = '';
  String? _downloadingUrl;

  @override
  void initState() {
    super.initState();
    _queryController = TextEditingController(text: widget.initialQuery);
    _queryController.addListener(() {
      if (mounted) setState(() {});
    });
    unawaited(_initAndSearch());
  }

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  String get _selectedLanguageLabel {
    for (final lang in _languages) {
      if (lang.$1 == _selectedLang) return lang.$2;
    }
    return _selectedLang;
  }

  Future<void> _initAndSearch() async {
    final catalog = ref.read(catalogServiceProvider);
    final hasKey = await catalog.hasOnlineSubtitleSearch();
    if (!mounted) return;
    setState(() => _hasApiKey = hasKey);
    await _runSearch();
  }

  Future<void> _runSearch() async {
    final query = _queryController.text.trim();
    if (query.isEmpty) {
      setState(() {
        _results = const [];
        _lastQuery = '';
      });
      return;
    }
    setState(() {
      _loading = true;
      _lastQuery = query;
    });
    final catalog = ref.read(catalogServiceProvider);
    final hasKey = await catalog.hasOnlineSubtitleSearch();
    final found = await catalog.searchOnlineSubtitles(
      query: query,
      language: _selectedLang,
      releaseYear: widget.releaseYear,
      season: widget.seasonNumber,
      episode: widget.episodeNumber,
    );
    if (!mounted) return;
    setState(() {
      _hasApiKey = hasKey;
      _results = found;
      _loading = false;
    });
  }

  Future<void> _handleDownloadTap(SubtitleTrack track) async {
    if (_downloadingUrl != null) return;
    setState(() => _downloadingUrl = track.url);
    await widget.onDownloadTrack(track);
    if (!mounted) return;
    setState(() => _downloadingUrl = null);
  }

  @override
  Widget build(BuildContext context) {
    final screenW = MediaQuery.sizeOf(context).width;
    final panelWidth = widget.compact ? math.min(screenW * 0.85, 380.0) : 420.0;

    return Positioned.fill(
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onClose,
              child: const ColoredBox(color: Color(0x66000000)),
            ),
          ),
          Container(
            width: panelWidth,
            height: double.infinity,
            decoration: const BoxDecoration(
              color: Color(0xEB0E1212),
              border: Border(left: BorderSide(color: PilemColors.border)),
            ),
            child: SafeArea(
              left: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 12, 16, 8),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: 'Tutup Unduh Subtitle',
                          onPressed: widget.onClose,
                          icon: const Icon(
                            Icons.chevron_left,
                            color: PilemColors.text,
                          ),
                        ),
                        const Text(
                          'Unduh Subtitle',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: PilemColors.text,
                          ),
                        ),
                        if (widget.seasonNumber != null &&
                            widget.seasonNumber! > 0 &&
                            widget.episodeNumber != null &&
                            widget.episodeNumber! > 0) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: PilemColors.accentSoft,
                              borderRadius: BorderRadius.circular(
                                PilemColors.radiusSm,
                              ),
                              border: Border.all(
                                color: PilemColors.accent.withValues(
                                  alpha: 0.45,
                                ),
                              ),
                            ),
                            child: Text(
                              'S${widget.seasonNumber.toString().padLeft(2, '0')} '
                              'E${widget.episodeNumber.toString().padLeft(2, '0')}',
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: PilemColors.accent,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const ValueKey('download-sub-query-field'),
                            controller: _queryController,
                            style: const TextStyle(
                              color: PilemColors.text,
                              fontSize: 14,
                            ),
                            decoration: InputDecoration(
                              hintText: 'Cari judul film / serial…',
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              prefixIcon: const Icon(
                                Icons.search,
                                size: 18,
                                color: PilemColors.textMuted,
                              ),
                              suffixIcon: _queryController.text.isNotEmpty
                                  ? IconButton(
                                      tooltip: 'Bersihkan pencarian',
                                      onPressed: _queryController.clear,
                                      icon: const Icon(
                                        Icons.cancel,
                                        size: 16,
                                        color: PilemColors.textMuted,
                                      ),
                                    )
                                  : null,
                            ),
                            onSubmitted: (_) => unawaited(_runSearch()),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          key: const ValueKey('download-sub-search-btn'),
                          onPressed: _loading
                              ? null
                              : () => unawaited(_runSearch()),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: PilemColors.accent,
                            foregroundColor: Colors.black,
                            minimumSize: const Size(76, 40),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                          ),
                          child: const Text(
                            'Cari',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 36,
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      scrollDirection: Axis.horizontal,
                      itemCount: _languages.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (context, index) {
                        final lang = _languages[index];
                        final selected = lang.$1 == _selectedLang;
                        return InkWell(
                          key: ValueKey('download-sub-lang-${lang.$1}'),
                          borderRadius: BorderRadius.circular(
                            PilemColors.radiusSm,
                          ),
                          onTap: () {
                            if (_selectedLang == lang.$1) return;
                            setState(() => _selectedLang = lang.$1);
                            unawaited(_runSearch());
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: selected
                                  ? Colors.white
                                  : PilemColors.surfaceRaised,
                              borderRadius: BorderRadius.circular(
                                PilemColors.radiusSm,
                              ),
                              border: Border.all(
                                color: selected
                                    ? Colors.white
                                    : PilemColors.border,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              lang.$2,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: selected
                                    ? Colors.black
                                    : PilemColors.text,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Divider(height: 1),
                  Expanded(child: _buildResultsBody()),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResultsBody() {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: PilemColors.accent),
      );
    }
    if (!_hasApiKey && _results.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(20),
        child: Center(
          child: Text(
            'SubSource API Key belum diatur.\nBuka Pengaturan → Subtitle untuk mengisinya agar pencarian subtitle online aktif.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              color: PilemColors.textMuted,
            ),
          ),
        ),
      );
    }
    if (_results.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(20),
        child: Center(
          child: Text(
            _lastQuery.isEmpty
                ? 'Ketik judul lalu tekan Cari.'
                : 'Tidak ada subtitle ditemukan untuk "$_lastQuery" ($_selectedLanguageLabel).',
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 13,
              height: 1.5,
              color: PilemColors.textMuted,
            ),
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: _results.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final track = _results[index];
        final isDownloading = _downloadingUrl == track.url;
        final isApplied = widget.activeSubtitleUrl == track.url;
        return InkWell(
          onTap: isDownloading
              ? null
              : () => unawaited(_handleDownloadTap(track)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        track.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: PilemColors.text,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _selectedLanguageLabel,
                        style: const TextStyle(
                          fontSize: 12,
                          color: PilemColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                if (isDownloading)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: PilemColors.accent,
                    ),
                  )
                else if (isApplied)
                  const Icon(
                    Icons.check_circle,
                    size: 20,
                    color: PilemColors.accent,
                  )
                else
                  const Icon(
                    Icons.download,
                    size: 20,
                    color: PilemColors.accent,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Kartu overlay di pojok kanan bawah untuk lanjut ke episode berikutnya.
class _NextEpisodeOverlayCard extends StatelessWidget {
  const _NextEpisodeOverlayCard({
    required this.nextEpisode,
    required this.countdownSeconds,
    required this.onPlayNow,
    required this.onCancel,
  });

  final NextEpisodeInfo nextEpisode;
  final int? countdownSeconds;
  final VoidCallback onPlayNow;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('next-episode-card'),
      constraints: const BoxConstraints(maxWidth: 340),
      width: 330,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xEB101615),
        borderRadius: BorderRadius.circular(PilemColors.radiusLg),
        border: Border.all(color: PilemColors.border),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.5), blurRadius: 18),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'EPISODE BERIKUTNYA',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
              color: PilemColors.accent,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            nextEpisode.displayLabel,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: PilemColors.text,
            ),
          ),
          if (countdownSeconds != null) ...[
            const SizedBox(height: 4),
            Text(
              'Memutar otomatis dalam $countdownSeconds dtk',
              style: const TextStyle(
                fontSize: 12,
                color: PilemColors.textMuted,
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  key: const ValueKey('next-episode-play-now-btn'),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    minimumSize: const Size(0, 38),
                  ),
                  onPressed: onPlayNow,
                  child: const Text(
                    'Putar Sekarang',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                key: const ValueKey('next-episode-cancel-btn'),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  minimumSize: const Size(0, 38),
                ),
                onPressed: onCancel,
                child: const Text('Batal'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Latar backdrop/poster diburamkan penuh layar untuk Layar Muat & Error Pemutar.
class _PlayerBlurredBackdropBase extends StatelessWidget {
  const _PlayerBlurredBackdropBase({required this.source, required this.child});

  final PlaybackSource source;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bgUrl =
        (source.title.backdropUrl != null &&
            source.title.backdropUrl!.isNotEmpty)
        ? source.title.backdropUrl
        : source.title.posterUrl;

    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: PilemColors.bg),
        if (bgUrl != null && bgUrl.isNotEmpty)
          ClipRect(
            child: ImageFiltered(
              imageFilter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
              child: Transform.scale(
                scale: 1.15,
                child: PilemNetworkImage(
                  url: bgUrl,
                  title: source.title.title,
                  provider: source.title.provider,
                  fit: BoxFit.cover,
                  showInitialsFallback: false,
                ),
              ),
            ),
          ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x660A0F0D), Color(0xDC0A0F0D)],
            ),
          ),
        ),
        child,
      ],
    );
  }
}

/// Layar muat pemutar (`design (1).md` §7):
/// backdrop diburamkan + logo Pilem + judul/episode + indikator muat zamrud +
/// status singkat berganti tahap demi tahap + tombol Batal kaca buram.
class _PlayerLoadingBackdrop extends StatefulWidget {
  const _PlayerLoadingBackdrop({
    required this.source,
    required this.initialStatus,
    required this.onCancel,
  });

  final PlaybackSource source;
  final String initialStatus;
  final VoidCallback onCancel;

  @override
  State<_PlayerLoadingBackdrop> createState() => _PlayerLoadingBackdropState();
}

class _PlayerLoadingBackdropState extends State<_PlayerLoadingBackdrop> {
  static const List<String> _extraSteps = [
    'Menyiapkan stream…',
    'Memuat subtitle…',
    'Hampir siap…',
  ];

  Timer? _stepTimer;
  int _stepIndex = -1;

  @override
  void initState() {
    super.initState();
    _stepTimer = Timer.periodic(const Duration(milliseconds: 1800), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_stepIndex < _extraSteps.length - 1) {
        setState(() => _stepIndex++);
      } else {
        timer.cancel();
      }
    });
  }

  @override
  void dispose() {
    _stepTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final statusText = _stepIndex < 0
        ? widget.initialStatus
        : _extraSteps[_stepIndex];
    final subParts = <String>[
      if (widget.source.seasonNumber != null &&
          widget.source.episodeNumber != null)
        'Season ${widget.source.seasonNumber} · Episode ${widget.source.episodeNumber}'
      else if (widget.source.title.releaseYear != null)
        '${widget.source.title.releaseYear}',
    ];

    return _PlayerBlurredBackdropBase(
      source: widget.source,
      child: SafeArea(
        child: Stack(
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(28, 0, 28, 52),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      PilemGlassCard(
                        borderRadius: 19,
                        padding: const EdgeInsets.all(12),
                        color: const Color(0x800A0F0D),
                        child: const PilemBrandLogo(size: 38),
                      ),
                      const SizedBox(height: 18),
                      const Text(
                        'SEDANG DISIAPKAN',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.4,
                          color: PilemColors.accent,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        widget.source.title.title,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.4,
                          color: PilemColors.text,
                          shadows: [
                            Shadow(color: Colors.black54, blurRadius: 18),
                          ],
                        ),
                      ),
                      if (subParts.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Text(
                          subParts.join(' · '),
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFFD7E8DE),
                          ),
                        ),
                      ],
                      const SizedBox(height: 26),
                      const CircularProgressIndicator(
                        color: PilemColors.accent,
                      ),
                      const SizedBox(height: 14),
                      Text(
                        statusText,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFFCFE3D8),
                        ),
                      ),
                      const SizedBox(height: 14),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: SizedBox(
                          width: 190,
                          height: 4,
                          child: LinearProgressIndicator(
                            backgroundColor: Colors.white.withValues(
                              alpha: 0.16,
                            ),
                            valueColor: const AlwaysStoppedAnimation<Color>(
                              PilemColors.accent,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 24,
              child: Center(
                child: Material(
                  color: const Color(0x33141C19),
                  borderRadius: BorderRadius.circular(999),
                  child: InkWell(
                    onTap: widget.onCancel,
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 28,
                        vertical: 11,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.16),
                        ),
                      ),
                      child: const Text(
                        'Batal',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: PilemColors.text,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
