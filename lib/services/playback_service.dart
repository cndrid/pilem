import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart' as mk;

import '../app_shell.dart';
import '../data/fake_catalog_service.dart';
import '../data/repositories.dart';
import '../models/catalog.dart';

/// Pesan ramah bila tautan stream sudah kedaluwarsa (PRD §5.3).
const String _expiredMessage = 'Tautan sudah kedaluwarsa, coba lagi.';

/// Simpan posisi berkala tiap 10 detik (hanya bila posisi berubah).
const Duration _saveInterval = Duration(seconds: 10);

/// Perubahan posisi minimum agar layak disimpan (mengabaikan jitter).
const Duration _minPositionChange = Duration(seconds: 2);

/// Refresh token proaktif: berapa lama sebelum kedaluwarsa token.
/// Token CDN MovieBox berumur pendek (menit); refresh dipicu selagi
/// video masih berjalan supaya pemutaran tidak terputus di tengah film.
const Duration _refreshLead = Duration(seconds: 60);

/// Jeda minimum antar percobaan refresh token (anti badai refresh).
const Duration _minRefreshGap = Duration(seconds: 60);

/// Posisi dianggap macet bila tidak maju selama ini saat sedang memutar.
const Duration _stallThreshold = Duration(seconds: 30);

/// Interval watchdog berkala (cek kedaluwarsa token + posisi macet).
const Duration _watchdogInterval = Duration(seconds: 10);

/// Jumlah kegagalan refresh berturut-turut untuk expiry yang sama
/// sebelum berhenti mencoba dan menampilkan pesan kedaluwarsa.
const int _maxConsecutiveRefreshFailures = 2;

/// Hasil satu percobaan refresh token ([PlaybackService._attemptRefresh]).
enum _RefreshOutcome {
  /// Token baru berhasil di-resolve dan dibuka ulang di posisi yang sama.
  refreshed,

  /// Sudah ada percobaan refresh yang sedang berjalan.
  inFlight,

  /// Percobaan terakhir masih dalam [_minRefreshGap].
  tooSoon,

  /// Sudah [_maxConsecutiveRefreshFailures] kali gagal untuk expiry
  /// yang sama — berhenti mencoba untuk token ini.
  exhausted,

  /// Percobaan dilakukan tapi gagal (resolve gagal / token baru tidak
  /// lebih segar / buka ulang gagal).
  failed,
}

// ---------------------------------------------------------------------------
// Engine pemutar (abstraksi di atas media_kit Player)
// ---------------------------------------------------------------------------

/// Abstraksi tipis di atas media_kit `Player`.
///
/// Semua nilai dinormalisasi: volume 0..1 (media_kit memakai 0..100),
/// posisi/durasi [Duration]. Implementasi nyata ([MediaKitPlaybackEngine])
/// membungkus `Player`; tes memakai fake manual (tanpa libmpv — `Player`
/// asli tidak bisa jalan di host Linux).
abstract class PlaybackEngine {
  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<bool> get playingStream;
  Stream<bool> get completedStream;
  Stream<String> get errorStream;
  Stream<double> get volumeStream;
  Stream<double> get rateStream;
  Stream<List<mk.VideoTrack>> get videoTracksStream;
  Stream<mk.VideoTrack> get videoTrackStream;

  Future<void> open(mk.Media media);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> setVolume(double volume);
  Future<void> setRate(double rate);
  Future<void> setVideoTrack(mk.VideoTrack track);
  Future<void> setSubtitleTrack(mk.SubtitleTrack track);
  Future<void> stop();
  Future<void> dispose();

  /// Player media_kit yang mendasari (untuk widget `Video`), atau null
  /// bila engine ini tidak berbasis media_kit (mis. fake di tes).
  mk.Player? get player;
}

/// Engine nyata: membungkus media_kit `Player` (libmpv internal).
class MediaKitPlaybackEngine implements PlaybackEngine {
  MediaKitPlaybackEngine() : _player = mk.Player();

  final mk.Player _player;
  bool _disposed = false;

  @override
  Stream<Duration> get positionStream => _player.stream.position;

  @override
  Stream<Duration> get durationStream => _player.stream.duration;

  @override
  Stream<bool> get playingStream => _player.stream.playing;

  @override
  Stream<bool> get completedStream => _player.stream.completed;

  @override
  Stream<String> get errorStream => _player.stream.error;

  @override
  Stream<double> get volumeStream =>
      _player.stream.volume.map((v) => (v / 100).clamp(0.0, 1.0));

  @override
  Stream<double> get rateStream => _player.stream.rate;

  @override
  Stream<List<mk.VideoTrack>> get videoTracksStream =>
      _player.stream.tracks.map((tracks) => tracks.video);

  @override
  Stream<mk.VideoTrack> get videoTrackStream =>
      _player.stream.track.map((track) => track.video);

  @override
  Future<void> open(mk.Media media) => _player.open(media);

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setVolume(double volume) =>
      _player.setVolume((volume * 100).clamp(0.0, 100.0));

  @override
  Future<void> setRate(double rate) => _player.setRate(rate);

  @override
  Future<void> setVideoTrack(mk.VideoTrack track) =>
      _player.setVideoTrack(track);

  @override
  Future<void> setSubtitleTrack(mk.SubtitleTrack track) =>
      _player.setSubtitleTrack(track);

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _player.dispose();
  }

  @override
  mk.Player get player => _player;
}

/// Provider engine pemutar (satu instance per proses).
///
/// Tes meng-override provider ini dengan fake manual.
final playbackEngineProvider = Provider<PlaybackEngine>((ref) {
  final engine = MediaKitPlaybackEngine();
  ref.onDispose(() {
    unawaited(engine.dispose());
  });
  return engine;
});

/// Jam yang dipakai [PlaybackService] untuk throttle simpan berkala.
///
/// Default `DateTime.now`; tes meng-override dengan jam yang bisa
/// dimajukan manual supaya throttle 10 detik bisa diuji tanpa menunggu.
final playbackClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

// ---------------------------------------------------------------------------
// State pemutaran (diekspos via Riverpod)
// ---------------------------------------------------------------------------

/// Satu opsi resolusi/kualitas video yang dapat dipilih di layar pemutar.
class VideoQualityOption {
  const VideoQualityOption({
    required this.id,
    required this.label,
    this.detail,
    this.height,
    this.videoTrack,
    this.release,
  });

  /// Identifier unik untuk menyamakan pilihan aktif di menu.
  final String id;

  /// Label singkat tampil di tombol & menu, mis. `'1080p'`, `'720p'`, `'Otomatis'`.
  final String label;

  /// Info tambahan opsional (codec / dimensi / ukuran file).
  final String? detail;

  /// Tinggi piksel jika diketahui (mis. 1080, 720, 2160).
  final int? height;

  /// Trek video engine untuk stream adaptif multi-kualitas (DASH/HLS).
  final mk.VideoTrack? videoTrack;

  /// Rilis alternatif untuk berpindah resolusi lintas URL/stream.
  final Release? release;

  bool get isAuto => videoTrack?.id == 'auto';
}

/// State pemutaran yang dibaca UI ([PlayerScreen] dan pemanggil lain).
class PlaybackState {
  const PlaybackState({
    this.source,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.isPlaying = false,
    this.isLoading = false,
    this.volume = 1.0,
    this.rate = 1.0,
    this.selectedSubtitle,
    this.subtitlesEnabled = false,
    this.qualityOptions = const [],
    this.selectedQuality,
    this.isSwitchingQuality = false,
    this.error,
  });

  /// Sumber yang sedang diputar (null bila belum ada yang diputar).
  final PlaybackSource? source;

  /// Posisi tonton saat ini.
  final Duration position;

  /// Durasi media (nol bila belum diketahui).
  final Duration duration;

  /// true bila sedang memutar (bukan pause/berhenti).
  final bool isPlaying;

  /// true bila sedang membuka media (tampilkan indikator muat).
  final bool isLoading;

  /// Volume 0..1.
  final double volume;

  /// Kecepatan putar (1.0 = normal).
  final double rate;

  /// Subtitle yang dipilih pengguna (null = tanpa subtitle).
  final SubtitleTrack? selectedSubtitle;

  /// true bila subtitle sedang tampil.
  final bool subtitlesEnabled;

  /// Daftar opsi resolusi yang tersedia saat memutar.
  final List<VideoQualityOption> qualityOptions;

  /// Opsi resolusi yang sedang aktif (null bila belum ditentukan).
  final VideoQualityOption? selectedQuality;

  /// true saat sedang mengganti rilis resolusi ke stream lain.
  final bool isSwitchingQuality;

  /// Pesan error ramah terakhir (null bila tidak ada error).
  final String? error;

  bool get hasSource => source != null;
  bool get hasError => error != null;

  /// Label resolusi singkat yang tampil di kontrol pemutar.
  String get qualityLabel {
    if (selectedQuality != null) return selectedQuality!.label;
    final activeQuality = source?.activeRelease?.quality;
    if (activeQuality != null &&
        activeQuality != ReleaseQuality.unknown &&
        activeQuality != ReleaseQuality.multi) {
      return activeQuality.label;
    }
    final maxH = source?.maxHeight;
    if (maxH != null && maxH > 0) {
      return maxH >= 2160 ? '4K' : '${maxH}p';
    }
    return 'Otomatis';
  }

  /// Label posisi tampil, mis. '12:34'.
  String get positionLabel => _formatDuration(position);

  /// Label durasi tampil, mis. '1:40:20' (atau '--:--' bila belum tahu).
  String get durationLabel =>
      duration > Duration.zero ? _formatDuration(duration) : '--:--';

  static const _unset = Object();

  PlaybackState copyWith({
    Object? source = _unset,
    Object? position = _unset,
    Object? duration = _unset,
    Object? isPlaying = _unset,
    Object? isLoading = _unset,
    Object? volume = _unset,
    Object? rate = _unset,
    Object? selectedSubtitle = _unset,
    Object? subtitlesEnabled = _unset,
    Object? qualityOptions = _unset,
    Object? selectedQuality = _unset,
    Object? isSwitchingQuality = _unset,
    Object? error = _unset,
  }) {
    return PlaybackState(
      source: source == _unset ? this.source : source as PlaybackSource?,
      position: position == _unset ? this.position : position as Duration,
      duration: duration == _unset ? this.duration : duration as Duration,
      isPlaying: isPlaying == _unset ? this.isPlaying : isPlaying as bool,
      isLoading: isLoading == _unset ? this.isLoading : isLoading as bool,
      volume: volume == _unset ? this.volume : volume as double,
      rate: rate == _unset ? this.rate : rate as double,
      selectedSubtitle: selectedSubtitle == _unset
          ? this.selectedSubtitle
          : selectedSubtitle as SubtitleTrack?,
      subtitlesEnabled: subtitlesEnabled == _unset
          ? this.subtitlesEnabled
          : subtitlesEnabled as bool,
      qualityOptions: qualityOptions == _unset
          ? this.qualityOptions
          : qualityOptions as List<VideoQualityOption>,
      selectedQuality: selectedQuality == _unset
          ? this.selectedQuality
          : selectedQuality as VideoQualityOption?,
      isSwitchingQuality: isSwitchingQuality == _unset
          ? this.isSwitchingQuality
          : isSwitchingQuality as bool,
      error: error == _unset ? this.error : error as String?,
    );
  }
}

/// Format durasi untuk label: 'm:ss' atau 'h:mm:ss'.
String _formatDuration(Duration duration) {
  final total = duration.inSeconds;
  if (total < 0) return '0:00';
  final hours = total ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  final seconds = total % 60;
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}'
        ':${seconds.toString().padLeft(2, '0')}';
  }
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

// ---------------------------------------------------------------------------
// PlaybackService
// ---------------------------------------------------------------------------

/// Layanan pemutar internal (media_kit / libmpv) — satu instance.
///
/// Tanggung jawab (arsitektur: `playInApp`, `controlPlayback`,
/// `trackPlaybackProgress`, `markCompleted`):
/// - membuka [PlaybackSource] (URL + header CDN + subtitle eksternal),
/// - kontrol pause/resume/seek/volume/kecepatan/subtitle,
/// - melacak posisi tonton ke [WatchHistoryRepository] (berkala tiap 10
///   detik bila posisi berubah >= 2 detik, plus saat pause/seek/stop),
/// - menandai selesai bila progres >= 90% durasi atau mencapai akhir,
/// - refresh token CDN secara proaktif + berulang sebelum kedaluwarsa
///   (berdasarkan `expiresAt` rilis aktif), plus deteksi posisi macet
///   dan selesai prematur sebagai jaring pengaman — token MovieBox
///   berumur pendek (menit), jadi satu kali refresh tidak cukup untuk
///   film panjang.
///
/// Gagal menyimpan posisi atau memuat subtitle TIDAK PERNAH mematikan
/// pemutaran — posisi dicoba lagi di kesempatan berikut, subtitle
/// dilewati dengan toast peringatan.
class PlaybackService extends Notifier<PlaybackState> {
  PlaybackEngine? _engine;
  WatchHistoryRepository? _history;
  CatalogService? _catalog;

  /// Jam untuk throttle simpan — dibaca di [build] (bukan di jalur
  /// dispose) karena `ref.read` dilarang di dalam lifecycle Riverpod.
  DateTime Function()? _clock;
  final List<StreamSubscription<void>> _subscriptions = [];

  /// Cermin field state untuk jalur dispose (state Notifier tidak boleh
  /// dibaca setelah provider di-dispose).
  PlaybackSource? _currentSource;
  Duration _currentPosition = Duration.zero;
  Duration _currentDuration = Duration.zero;

  Duration _lastSavedPosition = Duration.zero;
  DateTime? _lastSavedAt;
  bool _completedMarked = false;

  /// Timer watchdog berkala: cek kedaluwarsa token + posisi macet.
  Timer? _watchdog;

  /// Kapan percobaan refresh token terakhir dimulai (jam
  /// [playbackClockProvider]).
  DateTime? _lastRefreshAttemptAt;

  /// Expiry token yang gagal di-refresh + jumlah kegagalan
  /// berturut-turut untuk expiry tersebut.
  int? _failedRefreshExpiryMs;
  int _consecutiveRefreshFailures = 0;

  /// Apakah sedang ada percobaan refresh token yang berjalan.
  bool _refreshInFlight = false;

  /// Apakah pesan kedaluwarsa sudah ditampilkan untuk sumber ini
  /// (anti spam toast bila watchdog terus menemukan token mati).
  bool _expiredNotified = false;

  /// Kapan posisi terakhir kali maju saat memutar (jam
  /// [playbackClockProvider]).
  DateTime? _lastPositionAdvanceAt;

  /// Apakah posisi sudah pernah maju sejak sumber dibuka (syarat
  /// deteksi macet — video yang belum pernah jalan tidak di-refresh).
  bool _hasPositionAdvanced = false;

  /// Trek video real dari engine untuk stream adaptif (DASH/HLS).
  List<mk.VideoTrack> _engineVideoTracks = const [];
  mk.VideoTrack? _activeEngineVideoTrack;
  bool _userPickedVideoTrack = false;

  bool get _hasRealVideoTracks => _engineVideoTracks.length >= 2;

  DateTime get _now => _clock?.call() ?? DateTime.now();

  /// Player media_kit yang mendasari (untuk widget `Video` di
  /// [PlayerScreen]), atau null bila engine bukan media_kit.
  mk.Player? get player => _engine?.player;

  @override
  PlaybackState build() {
    _engine = ref.watch(playbackEngineProvider);
    _history = ref.watch(watchHistoryRepositoryProvider);
    _catalog = ref.watch(catalogServiceProvider);
    _clock = ref.watch(playbackClockProvider);
    final engine = _engine;
    if (engine != null) {
      unawaited(_cancelSubscriptions());
      _subscriptions.addAll([
        engine.positionStream.listen(_onPosition),
        engine.durationStream.listen(_onDuration),
        engine.playingStream.listen(_onPlaying),
        engine.completedStream.listen(_onCompleted),
        engine.errorStream.listen(_onError),
        engine.volumeStream.listen(_onVolume),
        engine.rateStream.listen(_onRate),
        engine.videoTracksStream.listen(_onVideoTracks),
        engine.videoTrackStream.listen(_onVideoTrack),
      ]);
    }
    ref.onDispose(() {
      unawaited(dispose());
    });
    _armWatchdog();
    return const PlaybackState();
  }

  /// Nyalakan (ulang) timer watchdog berkala. Timer lama selalu
  /// dibatalkan dulu supaya tidak pernah ada dua timer sekaligus
  /// (mis. bila [build] dipanggil ulang).
  void _armWatchdog() {
    _watchdog?.cancel();
    _watchdog = Timer.periodic(
      _watchdogInterval,
      (_) => checkTokenAndStall(),
    );
  }

  /// Reset seluruh pelacakan refresh token + macet untuk sumber baru.
  void _resetRefreshTracking() {
    _lastRefreshAttemptAt = null;
    _failedRefreshExpiryMs = null;
    _consecutiveRefreshFailures = 0;
    _refreshInFlight = false;
    _expiredNotified = false;
    _lastPositionAdvanceAt = null;
    _hasPositionAdvanced = false;
  }

  /// Batas kedaluwarsa token sumber yang sedang diputar (epoch ms),
  /// dibaca dari rilis aktif — null bila tidak diketahui (mis. file
  /// lokal / provider tanpa expiry).
  int? get _currentTokenExpiryMs => _currentSource?.activeRelease?.expiresAt;

  /// Apakah posisi sudah dekat akhir (>= 90% durasi — aturan yang sama
  /// dengan [isWatchedCompleted]). Durasi yang belum diketahui berarti
  /// belum dekat akhir.
  bool _nearEnd() {
    if (_currentDuration <= Duration.zero) return false;
    return _currentPosition.inMilliseconds >=
        (_currentDuration.inMilliseconds * 0.9).round();
  }

  /// Apakah token saat ini sudah waktunya di-refresh (sudah habis atau
  /// di dalam [_refreshLead] sebelum habis). False bila expiry tidak
  /// diketahui — tanpa info expiry, tidak ada alasan mencurigai token.
  bool _tokenRefreshDue() {
    final expiryMs = _currentTokenExpiryMs;
    if (expiryMs == null) return false;
    final expiry = DateTime.fromMillisecondsSinceEpoch(expiryMs);
    return !_now.isBefore(expiry.subtract(_refreshLead));
  }

  /// Apakah sinyal selesai dari engine ini prematur: durasi diketahui,
  /// posisi masih jauh dari akhir, DAN token sudah waktunya di-refresh.
  /// Kombinasi itu menandakan token CDN mati di tengah film dan libmpv
  /// mengira video selesai. Tanpa info expiry (mis. file lokal / klip
  /// pendek yang memang selesai), sinyal selesai dipercaya apa adanya.
  bool _isPrematureCompletion() {
    if (_currentDuration <= Duration.zero) return false;
    if (_nearEnd()) return false;
    return _tokenRefreshDue();
  }

  /// Cek berkala (dipanggil timer watchdog, tiap event posisi, dan
  /// saat resume): refresh token secara proaktif bila hampir habis,
  /// atau refresh bila posisi macet saat sedang memutar.
  ///
  /// Tidak melakukan apa-apa bila belum ada sumber, tidak sedang
  /// memutar, atau sudah dekat akhir. Dijalankan lewat jam
  /// [playbackClockProvider] sehingga tes bisa menggerakkannya.
  @visibleForTesting
  void checkTokenAndStall() {
    final source = _currentSource;
    if (source == null || _refreshInFlight) return;
    if (!state.isPlaying) return;

    // 1. Proaktif: token hampir habis (di dalam [_refreshLead]).
    final expiryMs = _currentTokenExpiryMs;
    if (expiryMs != null && !_nearEnd() && _tokenRefreshDue()) {
      unawaited(_refreshProactively(source));
      return;
    }

    // 2. Macet: posisi tidak maju saat sedang memutar.
    if (_hasPositionAdvanced &&
        _lastPositionAdvanceAt != null &&
        _currentDuration > Duration.zero &&
        !_nearEnd() &&
        _now.difference(_lastPositionAdvanceAt!) >= _stallThreshold) {
      unawaited(_refreshWithFeedback(source));
    }
  }

  Future<void> _cancelSubscriptions() async {
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();
  }

  // -- Pembukaan media ------------------------------------------------------

  /// Putar [source] di pemutar internal, mulai dari
  /// [PlaybackSource.resumePosition] bila > 0.
  ///
  /// Melempar [ProviderException] dengan pesan Indonesia bila media gagal
  /// dibuka (termasuk bila token kedaluwarsa dan refresh sekali gagal).
  Future<void> play({required PlaybackSource source}) async {
    // Simpan posisi sumber lama sebelum berganti.
    await _saveProgress(force: true);
    _currentSource = source;
    _currentPosition = source.resumePosition;
    _currentDuration = Duration.zero;
    _lastSavedPosition = Duration.zero;
    _lastSavedAt = null;
    _completedMarked = false;
    _resetRefreshTracking();
    _engineVideoTracks = const [];
    _activeEngineVideoTrack = null;
    _userPickedVideoTrack = false;

    final initialQualities = _optionsFromReleases(
      source.availableReleases,
      fallbackHeight: source.maxHeight,
    );
    final initialSelected = _initialSelectedQuality(
      initialQualities,
      source: source,
    );

    state = PlaybackState(
      source: source,
      position: source.resumePosition,
      duration: Duration.zero,
      isPlaying: false,
      isLoading: true,
      volume: state.volume,
      rate: state.rate,
      selectedSubtitle: source.selectedSubtitle,
      subtitlesEnabled: source.selectedSubtitle != null,
      qualityOptions: initialQualities,
      selectedQuality: initialSelected,
      isSwitchingQuality: false,
    );

    if (source.availableReleases.isEmpty && source.title.subjectId.isNotEmpty) {
      unawaited(_loadFallbackReleases(source));
    }

    try {
      await _openSource(source);
    } on ProviderException catch (e) {
      state = state.copyWith(isLoading: false, error: e.userMessage);
      _showErrorToast('Tidak bisa memutar', e.userMessage);
      rethrow;
    }
  }

  /// Coba lagi memutar sumber saat ini dari posisi terakhir.
  ///
  /// Dipakai tombol "Coba lagi" di layar pemutar. Memutar ulang lewat
  /// [play] sehingga pelacakan refresh token dimulai dari awal lagi.
  Future<void> retry() async {
    final current = _currentSource;
    if (current == null) return;
    await play(source: _copySource(current, resumePosition: _currentPosition));
  }

  /// Buka satu sumber di engine; refresh token bila kedaluwarsa saat dibuka.
  ///
  /// Bila dibuka ulang dengan token segar berhasil, pemutaran lanjut dari
  /// posisi resume sumber (diatur pemanggil lewat [PlaybackSource]).
  Future<void> _openSource(PlaybackSource source) async {
    final engine = _engine;
    if (engine == null) {
      throw ProviderException(
        providerKey: source.title.provider,
        userMessage: 'Pemutar belum siap, coba lagi sebentar lagi.',
      );
    }
    final media = mk.Media(source.url, httpHeaders: source.headers);
    try {
      await engine.open(media);
    } catch (e) {
      if (_looksExpired(e)) {
        final outcome = await _attemptRefresh(source);
        if (outcome == _RefreshOutcome.refreshed) return;
      }
      throw _wrapOpenError(e, source);
    }
    _lastPositionAdvanceAt = _now;
    _hasPositionAdvanced = false;
    if (source.resumePosition > Duration.zero) {
      try {
        await engine.seek(source.resumePosition);
      } catch (_) {
        // Gagal seek resume bukan fatal — mulai dari awal.
      }
      _currentPosition = source.resumePosition;
      state = state.copyWith(position: source.resumePosition);
    }
    // Subtitle gagal dimuat tidak menggagalkan pemutaran.
    final subtitleOk = await _applySubtitle(source.selectedSubtitle);
    state = state.copyWith(
      isLoading: false,
      isPlaying: true,
      subtitlesEnabled: subtitleOk && source.selectedSubtitle != null,
      selectedSubtitle: subtitleOk ? source.selectedSubtitle : null,
      // Buka ulang (mis. setelah refresh token) membersihkan error lama.
      error: null,
    );
  }

  /// Coba refresh token sekali (lewat [_refreshSource]) lalu buka ulang
  /// sumber segar di posisi saat ini.
  ///
  /// Dijaga [_minRefreshGap] antar percobaan dan berhenti setelah
  /// [_maxConsecutiveRefreshFailures] kegagalan berturut-turut untuk
  /// expiry yang sama — supaya tidak terjadi badai refresh bila server
  /// terus mengembalikan token yang sama/kedaluwarsa. Token baru harus
  /// lebih segar dari token lama (bila keduanya diketahui); bila tidak,
  /// percobaan dihitung gagal.
  Future<_RefreshOutcome> _attemptRefresh(PlaybackSource source) async {
    final oldExpiryMs = _currentTokenExpiryMs;
    if (_refreshInFlight) return _RefreshOutcome.inFlight;
    if (_lastRefreshAttemptAt != null &&
        _now.difference(_lastRefreshAttemptAt!) < _minRefreshGap) {
      return _RefreshOutcome.tooSoon;
    }
    if (_consecutiveRefreshFailures >= _maxConsecutiveRefreshFailures &&
        oldExpiryMs != null &&
        oldExpiryMs == _failedRefreshExpiryMs) {
      return _RefreshOutcome.exhausted;
    }
    _refreshInFlight = true;
    _lastRefreshAttemptAt = _now;
    try {
      final refreshed = await _refreshSource(source);
      final newExpiryMs = refreshed.activeRelease?.expiresAt;
      final improved = newExpiryMs == null ||
          oldExpiryMs == null ||
          newExpiryMs > oldExpiryMs;
      if (!improved) {
        _noteRefreshFailure(oldExpiryMs);
        return _RefreshOutcome.failed;
      }
      _consecutiveRefreshFailures = 0;
      _failedRefreshExpiryMs = null;
      _expiredNotified = false;
      _currentSource = refreshed;
      state = state.copyWith(source: refreshed);
      await _openSource(refreshed);
      return _RefreshOutcome.refreshed;
    } catch (_) {
      _noteRefreshFailure(oldExpiryMs);
      return _RefreshOutcome.failed;
    } finally {
      _refreshInFlight = false;
    }
  }

  void _noteRefreshFailure(int? expiryMs) {
    if (expiryMs != null && expiryMs == _failedRefreshExpiryMs) {
      _consecutiveRefreshFailures++;
    } else {
      _failedRefreshExpiryMs = expiryMs;
      _consecutiveRefreshFailures = 1;
    }
  }

  /// Refresh token proaktif (token hampir habis, video masih berjalan):
  /// coba diam-diam; bila gagal, jangan beri tahu pengguna dulu — token
  /// lama masih berlaku dan watchdog akan mencoba lagi.
  Future<void> _refreshProactively(PlaybackSource source) async {
    await _attemptRefresh(source);
  }

  /// Refresh token karena video macet / error / selesai prematur: bila
  /// gagal, tampilkan pesan kedaluwarsa (sekali per sumber). Bila
  /// percobaan terlalu cepat setelah refresh sebelumnya
  /// ([_RefreshOutcome.tooSoon]), diam saja kecuali [surfaceWhenTooSoon]
  /// (error eksplisit 403 dari engine sesaat setelah refresh berarti
  /// token baru pun bermasalah, jadi pengguna perlu tahu).
  Future<void> _refreshWithFeedback(
    PlaybackSource source, {
    bool surfaceWhenTooSoon = false,
  }) async {
    final outcome = await _attemptRefresh(source);
    switch (outcome) {
      case _RefreshOutcome.refreshed:
      case _RefreshOutcome.inFlight:
        return;
      case _RefreshOutcome.tooSoon:
        if (!surfaceWhenTooSoon) return;
      case _RefreshOutcome.exhausted:
      case _RefreshOutcome.failed:
        break;
    }
    _showExpiredError();
  }

  /// Tampilkan pesan kedaluwarsa di state + toast (sekali per sumber).
  void _showExpiredError() {
    if (_expiredNotified) return;
    _expiredNotified = true;
    state = state.copyWith(isLoading: false, error: _expiredMessage);
    _showErrorToast('Tidak bisa memutar', _expiredMessage);
  }

  /// Ambil stream segar (token CDN baru) lalu resolve ulang sumber putar.
  ///
  /// Melempar [ProviderException] bila refresh gagal — pemanggil mengubahnya
  /// menjadi pesan kedaluwarsa yang ramah.
  Future<PlaybackSource> _refreshSource(PlaybackSource source) async {
    final catalog = _catalog;
    final title = source.title;
    if (catalog == null) {
      throw ProviderException(
        providerKey: title.provider,
        userMessage: _expiredMessage,
      );
    }
    try {
      final releases = await catalog.refreshStreams(
        title.provider,
        title.subjectId,
        season: source.seasonNumber,
        episode: source.episodeNumber,
      );
      if (releases.isEmpty) {
        throw ProviderException(
          providerKey: title.provider,
          userMessage: _expiredMessage,
        );
      }
      final release = _pickRelease(releases, source) ?? releases.first;
      final resolved = await catalog.resolvePlaybackSource(
        release,
        subtitle: state.selectedSubtitle ?? source.selectedSubtitle,
      );
      return _copySource(
        resolved,
        title: resolved.title.subjectId.isNotEmpty
            ? resolved.title
            : source.title,
        resumePosition: _currentPosition,
        selectedSubtitle:
            resolved.selectedSubtitle ?? source.selectedSubtitle,
        availableReleases: releases.isNotEmpty
            ? releases
            : source.availableReleases,
        activeRelease: release,
      );
    } on ProviderException {
      rethrow;
    } catch (e) {
      throw ProviderException(
        providerKey: title.provider,
        userMessage: _expiredMessage,
        cause: e,
      );
    }
  }

  /// Pilih rilis pengganti yang paling mirip sumber lama: jenis stream
  /// (DASH/MP4) sama dulu, lalu tinggi video sama bila diketahui.
  Release? _pickRelease(List<Release> releases, PlaybackSource source) {
    final sameKind = releases
        .where((r) => r.isDash == source.isDash)
        .toList();
    final candidates = sameKind.isEmpty ? releases : sameKind;
    if (source.maxHeight != null) {
      for (final release in candidates) {
        if (_qualityHeight(release.quality) == source.maxHeight) {
          return release;
        }
      }
    }
    return candidates.firstOrNull;
  }

  static int? _qualityHeight(ReleaseQuality quality) {
    return switch (quality) {
      ReleaseQuality.fourK => 2160,
      ReleaseQuality.p1080 => 1080,
      ReleaseQuality.p720 => 720,
      ReleaseQuality.p480 => 480,
      ReleaseQuality.multi || ReleaseQuality.unknown => null,
    };
  }

  ProviderException _wrapOpenError(Object error, PlaybackSource source) {
    if (_looksExpired(error)) {
      return ProviderException(
        providerKey: source.title.provider,
        userMessage: _expiredMessage,
        cause: error,
      );
    }
    return ProviderException(
      providerKey: source.title.provider,
      userMessage:
          'Tidak bisa memutar video ini. Periksa koneksi internet lalu coba lagi.',
      cause: error,
    );
  }

  /// Apakah error ini menandakan token/stream kedaluwarsa (HTTP 403/410).
  static bool _looksExpired(Object error) {
    final text = error.toString().toLowerCase();
    return text.contains('403') ||
        text.contains('410') ||
        text.contains('forbidden') ||
        text.contains('kedaluwarsa');
  }

  // -- Kontrol pemutaran ----------------------------------------------------

  /// Jeda + simpan posisi tonton.
  Future<void> pause() async {
    if (_currentSource == null) return;
    try {
      await _engine?.pause();
    } catch (_) {}
    state = state.copyWith(isPlaying: false);
    await _saveProgress(force: true);
  }

  /// Lanjutkan pemutaran yang dijeda.
  Future<void> resume() async {
    if (_currentSource == null || state.isPlaying) return;
    try {
      await _engine?.play();
    } catch (_) {
      return;
    }
    state = state.copyWith(isPlaying: true, error: null);
    _lastPositionAdvanceAt = _now;
    // Token bisa saja habis selama dijeda — cek segera, jangan tunggu
    // watchdog berikutnya.
    checkTokenAndStall();
  }

  /// Lompat ke [position] (dibatasi 0..durasi) + simpan posisi tonton.
  Future<void> seek(Duration position) async {
    if (_currentSource == null) return;
    var target = position;
    if (target.isNegative) target = Duration.zero;
    if (_currentDuration > Duration.zero && target > _currentDuration) {
      target = _currentDuration;
    }
    try {
      await _engine?.seek(target);
    } catch (_) {}
    _currentPosition = target;
    _lastPositionAdvanceAt = _now;
    state = state.copyWith(position: target);
    await _saveProgress(force: true);
  }

  /// Atur volume 0..1.
  Future<void> setVolume(double volume) async {
    final value = volume.clamp(0.0, 1.0);
    try {
      await _engine?.setVolume(value);
    } catch (_) {}
    state = state.copyWith(volume: value);
  }

  /// Atur kecepatan putar (dibatasi 0.5–2x sesuai pilihan UI).
  Future<void> setRate(double rate) async {
    final value = rate.clamp(0.5, 2.0);
    try {
      await _engine?.setRate(value);
    } catch (_) {}
    state = state.copyWith(rate: value);
  }

  /// Nyalakan/matikan subtitle. Bila dinyalakan tanpa pilihan, pakai trek
  /// yang sudah dipilih atau trek pertama yang tersedia.
  Future<void> toggleSubtitles() async {
    final source = _currentSource;
    if (source == null) return;
    if (state.subtitlesEnabled) {
      await _setEngineSubtitle(null);
      state = state.copyWith(subtitlesEnabled: false);
      return;
    }
    final track =
        state.selectedSubtitle ??
        (source.subtitles.isNotEmpty ? source.subtitles.first : null);
    if (track == null) {
      ref
          .read(toastProvider.notifier)
          .showInfo('Subtitle', 'Tidak ada subtitle untuk video ini.');
      return;
    }
    final ok = await _applySubtitle(track);
    if (ok) {
      state = state.copyWith(subtitlesEnabled: true, selectedSubtitle: track);
    } else {
      state = state.copyWith(subtitlesEnabled: false, selectedSubtitle: null);
    }
  }

  /// Pilih satu trek subtitle ([track] null = matikan subtitle).
  Future<void> selectSubtitle(SubtitleTrack? track) async {
    if (_currentSource == null) return;
    if (track == null) {
      await _setEngineSubtitle(null);
      state = state.copyWith(subtitlesEnabled: false, selectedSubtitle: null);
      return;
    }
    final ok = await _applySubtitle(track);
    if (ok) {
      state = state.copyWith(subtitlesEnabled: true, selectedSubtitle: track);
    } else {
      state = state.copyWith(subtitlesEnabled: false, selectedSubtitle: null);
    }
  }

  /// Ganti resolusi video saat pemutaran berlangsung (trek DASH/HLS atau rilis).
  Future<void> selectQuality(VideoQualityOption option) async {
    final currentSource = _currentSource;
    if (currentSource == null || state.isSwitchingQuality) return;
    if (option.id == state.selectedQuality?.id) return;

    // 1. Pindah trek langsung pada stream adaptif (tanpa membuka ulang media).
    final track = option.videoTrack;
    if (track != null) {
      _userPickedVideoTrack = true;
      try {
        await _engine?.setVideoTrack(track);
      } catch (_) {
        _showErrorToast(
          'Gagal mengganti resolusi',
          'Trek resolusi tidak dapat diterapkan.',
        );
        return;
      }
      state = state.copyWith(selectedQuality: option);
      _showInfoToast('Resolusi diubah', 'Kualitas video: ${option.label}.');
      return;
    }

    // 2. Pindah ke rilis lain.
    final targetRelease = option.release;
    if (targetRelease == null) return;

    // Jika rilis DASH memakai URL manifest yang sama dan trek video adaptif
    // sudah dimuat oleh engine, pilih trek terdekat tanpa memuat ulang.
    final firstMirrorUrl = targetRelease.mirrors.isNotEmpty
        ? targetRelease.mirrors.first.resolverUrl
        : null;
    if (targetRelease.isDash &&
        firstMirrorUrl == currentSource.url &&
        _hasRealVideoTracks) {
      final wantedHeight = _qualityHeight(targetRelease.quality);
      final trackOpt = _matchingTrackOptionForHeight(
        state.qualityOptions,
        wantedHeight,
      );
      if (trackOpt != null && trackOpt.videoTrack != null) {
        _userPickedVideoTrack = true;
        try {
          await _engine?.setVideoTrack(trackOpt.videoTrack!);
          state = state.copyWith(
            selectedQuality: option,
            source: _copySource(currentSource, activeRelease: targetRelease),
          );
          _showInfoToast(
            'Resolusi diubah',
            'Kualitas video: ${option.label}.',
          );
          return;
        } catch (_) {}
      }
    }

    final catalog = _catalog;
    if (catalog == null) {
      _showErrorToast(
        'Gagal mengganti resolusi',
        'Katalog belum siap, coba lagi sebentar lagi.',
      );
      return;
    }

    final resumeAt = _currentPosition;
    final wasPlaying = state.isPlaying;
    final currentRate = state.rate;
    final currentVolume = state.volume;
    final currentSub = state.subtitlesEnabled ? state.selectedSubtitle : null;

    await _saveProgress(force: true);
    state = state.copyWith(
      isSwitchingQuality: true,
      isLoading: true,
      error: null,
    );

    final PlaybackSource resolved;
    try {
      resolved = await catalog.resolvePlaybackSource(
        targetRelease,
        quality: targetRelease.quality,
        subtitle: currentSub,
      );
    } on ProviderException catch (e) {
      state = state.copyWith(isSwitchingQuality: false, isLoading: false);
      _showErrorToast('Gagal mengganti resolusi', e.userMessage);
      return;
    } catch (_) {
      state = state.copyWith(isSwitchingQuality: false, isLoading: false);
      _showErrorToast(
        'Gagal mengganti resolusi',
        'Resolusi tidak bisa dimuat. Coba lagi.',
      );
      return;
    }

    final nextSource = PlaybackSource(
      url: resolved.url,
      headers: resolved.headers,
      subtitles: resolved.subtitles.isNotEmpty
          ? resolved.subtitles
          : currentSource.subtitles,
      selectedSubtitle: currentSub,
      maxHeight: resolved.maxHeight,
      isDash: resolved.isDash,
      title: resolved.title.subjectId.isNotEmpty
          ? resolved.title
          : currentSource.title,
      seasonNumber: resolved.seasonNumber ?? currentSource.seasonNumber,
      episodeNumber: resolved.episodeNumber ?? currentSource.episodeNumber,
      resumePosition: resumeAt,
      availableReleases: currentSource.availableReleases,
      activeRelease: targetRelease,
    );

    _resetRefreshTracking();
    _userPickedVideoTrack = false;
    _engineVideoTracks = const [];
    _activeEngineVideoTrack = null;
    _currentSource = nextSource;

    try {
      await _openSource(nextSource);
      if (currentRate != 1.0) {
        await setRate(currentRate);
      }
      await setVolume(currentVolume);
      if (!wasPlaying) {
        try {
          await _engine?.pause();
        } catch (_) {}
      }
      state = state.copyWith(
        source: nextSource,
        selectedQuality: option,
        isSwitchingQuality: false,
        isLoading: false,
        isPlaying: wasPlaying,
        error: null,
      );
      _showInfoToast('Resolusi diubah', 'Memutar kualitas ${option.label}.');
    } on ProviderException catch (e) {
      state = state.copyWith(
        isSwitchingQuality: false,
        isLoading: false,
        error: e.userMessage,
      );
      _showErrorToast('Gagal mengganti resolusi', e.userMessage);
    } catch (_) {
      const msg = 'Gagal memutar resolusi yang dipilih.';
      state = state.copyWith(
        isSwitchingQuality: false,
        isLoading: false,
        error: msg,
      );
      _showErrorToast('Gagal mengganti resolusi', msg);
    }
  }

  /// Berhenti + simpan posisi tonton. Dipakai saat menutup layar pemutar.
  Future<void> stop() async {
    await _saveProgress(force: true);
    try {
      await _engine?.stop();
    } catch (_) {}
    state = state.copyWith(isPlaying: false, isLoading: false);
  }

  /// Hentikan player + simpan posisi terakhir. Dipanggil saat provider
  /// di-dispose (mis. aplikasi ditutup).
  Future<void> dispose() async {
    _watchdog?.cancel();
    _watchdog = null;
    await _saveProgress(force: true);
    await _cancelSubscriptions();
    try {
      await _engine?.stop();
    } catch (_) {}
  }

  // -- Subtitle -------------------------------------------------------------

  /// Pasang subtitle eksternal ke player. File lokal diutamakan bila sudah
  /// diunduh dan ada di disk; bila tidak, pakai URL remote.
  ///
  /// Mengembalikan false bila subtitle gagal dipasang — pemutaran tetap
  /// lanjut tanpa subtitle + toast peringatan (PRD §5.3).
  Future<bool> _applySubtitle(SubtitleTrack? track) async {
    if (track == null) {
      await _setEngineSubtitle(null);
      return true;
    }
    try {
      final uri = _subtitleUri(track);
      final ok = await _setEngineSubtitle(
        mk.SubtitleTrack.uri(uri, title: track.name, language: track.language),
      );
      if (!ok) throw StateError('gagal pasang subtitle');
      return true;
    } catch (_) {
      await _setEngineSubtitle(null);
      ref
          .read(toastProvider.notifier)
          .showWarning(
            'Subtitle',
            'Subtitle gagal dimuat, lanjut tanpa subtitle.',
          );
      return false;
    }
  }

  /// Pasang trek subtitle media_kit ke engine (null = matikan subtitle).
  /// Mengembalikan false bila engine menolak.
  Future<bool> _setEngineSubtitle(mk.SubtitleTrack? track) async {
    try {
      await _engine?.setSubtitleTrack(track ?? mk.SubtitleTrack.no());
      return true;
    } catch (_) {
      return false;
    }
  }

  String _subtitleUri(SubtitleTrack track) {
    final local = track.localPath;
    if (local != null && local.isNotEmpty) {
      try {
        if (File(local).existsSync()) return Uri.file(local).toString();
      } catch (_) {}
    }
    return track.url;
  }

  // -- Pelacakan posisi + selesai -------------------------------------------

  void _onPosition(Duration position) {
    final value = position.isNegative ? Duration.zero : position;
    if (value > _currentPosition) {
      _lastPositionAdvanceAt = _now;
      _hasPositionAdvanced = true;
    }
    _currentPosition = value;
    if (state.position != value) {
      state = state.copyWith(position: value);
    }
    unawaited(_saveProgress());
    // Tiap event posisi adalah kesempatan cek token (murah: hanya
    // perbandingan jam) — refresh proaktif jadi tepat waktu.
    checkTokenAndStall();
  }

  void _onDuration(Duration duration) {
    final value = duration.isNegative ? Duration.zero : duration;
    _currentDuration = value;
    if (state.duration != value) {
      state = state.copyWith(duration: value);
    }
  }

  void _onPlaying(bool playing) {
    if (state.isPlaying != playing) {
      state = state.copyWith(isPlaying: playing);
    }
  }

  void _onVolume(double volume) {
    final value = volume.clamp(0.0, 1.0);
    if (state.volume != value) {
      state = state.copyWith(volume: value);
    }
  }

  void _onRate(double rate) {
    if (state.rate != rate) {
      state = state.copyWith(rate: rate);
    }
  }

  void _onVideoTracks(List<mk.VideoTrack> tracks) {
    final realTracks = tracks
        .where(
          (t) =>
              t.id != 'auto' &&
              t.id != 'no' &&
              t.image != true &&
              t.albumart != true,
        )
        .toList();
    _engineVideoTracks = realTracks;
    if (realTracks.length < 2) return;

    final sorted = List<mk.VideoTrack>.from(realTracks)
      ..sort((a, b) => (b.h ?? 0).compareTo(a.h ?? 0));

    final options = <VideoQualityOption>[
      VideoQualityOption(
        id: 'track:auto',
        label: 'Otomatis',
        detail: 'Adaptif',
        videoTrack: mk.VideoTrack.auto(),
      ),
      for (final track in sorted)
        VideoQualityOption(
          id: 'track:${track.id}',
          label: _trackLabel(track),
          detail: _trackDetail(track),
          height: track.h,
          videoTrack: track,
        ),
    ];

    VideoQualityOption? nextSelected;
    final maxHeight = _currentSource?.maxHeight;
    if (!_userPickedVideoTrack && maxHeight != null && maxHeight > 0) {
      final matched = _matchingTrackOptionForHeight(options, maxHeight);
      if (matched != null && matched.videoTrack != null) {
        _userPickedVideoTrack = true;
        unawaited(_engine?.setVideoTrack(matched.videoTrack!));
        nextSelected = matched;
      }
    }

    nextSelected ??= _matchActiveTrackOption(options, _activeEngineVideoTrack);
    state = state.copyWith(
      qualityOptions: options,
      selectedQuality: nextSelected,
    );
  }

  void _onVideoTrack(mk.VideoTrack track) {
    _activeEngineVideoTrack = track;
    if (!state.qualityOptions.any((o) => o.videoTrack != null)) return;
    final matched = _matchActiveTrackOption(state.qualityOptions, track);
    if (matched != null && matched.id != state.selectedQuality?.id) {
      state = state.copyWith(selectedQuality: matched);
    }
  }

  Future<void> _loadFallbackReleases(PlaybackSource source) async {
    final catalog = _catalog;
    if (catalog == null) return;
    try {
      final releases = await catalog.getStreams(
        source.title.provider,
        source.title.subjectId,
        season: source.seasonNumber,
        episode: source.episodeNumber,
      );
      if (_currentSource != source || _hasRealVideoTracks || releases.isEmpty) {
        return;
      }
      final updatedSource = _copySource(source, availableReleases: releases);
      _currentSource = updatedSource;
      final options = _optionsFromReleases(
        releases,
        fallbackHeight: source.maxHeight,
      );
      final selected =
          state.selectedQuality ??
          _initialSelectedQuality(options, source: updatedSource);
      state = state.copyWith(
        source: updatedSource,
        qualityOptions: options,
        selectedQuality: selected,
      );
    } catch (_) {
      // Best-effort: kegagalan memuat daftar rilis cadangan tidak memengaruhi video.
    }
  }

  static List<VideoQualityOption> _optionsFromReleases(
    List<Release> releases, {
    int? fallbackHeight,
  }) {
    if (releases.isEmpty) return const [];
    final seen = <String>{};
    final unique = <Release>[];
    for (final r in releases) {
      final mirrorUrl = r.mirrors.isNotEmpty ? r.mirrors.first.resolverUrl : '';
      final key = '${r.quality.dbValue}|$mirrorUrl';
      if (seen.add(key)) {
        unique.add(r);
      }
    }
    unique.sort((a, b) {
      final ah = _qualityHeight(a.quality) ?? 0;
      final bh = _qualityHeight(b.quality) ?? 0;
      return bh.compareTo(ah);
    });

    return unique.map((r) {
      final h = _qualityHeight(r.quality) ?? fallbackHeight;
      final label = r.quality == ReleaseQuality.unknown ||
              r.quality == ReleaseQuality.multi
          ? (h != null && h > 0 ? '${h}p' : 'Otomatis')
          : r.quality.label;
      final parts = <String>[
        if (r.codec != null && r.codec!.isNotEmpty) r.codec!,
        if (r.sizeBytes != null && r.sizeBytes! > 0) _formatSize(r.sizeBytes!),
        // Pratinjau (stream resmi 15 menit non-VIP) ditandai jelas supaya
        // tidak dikira film utuh di pemilih kualitas.
        if (r.isPreview)
          r.durationSeconds != null && r.durationSeconds! > 0
              ? 'Pratinjau ~${(r.durationSeconds! / 60).round()} mnt'
              : 'Pratinjau',
      ];
      final mirrorUrl = r.mirrors.isNotEmpty ? r.mirrors.first.resolverUrl : '';
      return VideoQualityOption(
        id: 'rel:${r.quality.dbValue}:$mirrorUrl',
        label: label,
        detail: parts.isEmpty ? null : parts.join(' • '),
        height: h,
        release: r,
      );
    }).toList();
  }

  static VideoQualityOption? _initialSelectedQuality(
    List<VideoQualityOption> options, {
    required PlaybackSource source,
  }) {
    if (options.isEmpty) return null;
    final active = source.activeRelease;
    if (active != null) {
      final activeUrl = active.mirrors.isNotEmpty
          ? active.mirrors.first.resolverUrl
          : '';
      for (final opt in options) {
        final optUrl = opt.release != null && opt.release!.mirrors.isNotEmpty
            ? opt.release!.mirrors.first.resolverUrl
            : '';
        if (opt.release?.quality == active.quality && optUrl == activeUrl) {
          return opt;
        }
      }
      for (final opt in options) {
        if (opt.release?.quality == active.quality) return opt;
      }
    }
    if (source.maxHeight != null) {
      for (final opt in options) {
        if (opt.height == source.maxHeight) return opt;
      }
    }
    return options.first;
  }

  static VideoQualityOption? _matchingTrackOptionForHeight(
    List<VideoQualityOption> options,
    int? maxHeight,
  ) {
    final tracks = options
        .where((o) => o.videoTrack != null && !o.isAuto)
        .toList();
    if (tracks.isEmpty) return options.firstOrNull;
    if (maxHeight == null || maxHeight <= 0) return tracks.first;
    final underOrEqual =
        tracks.where((o) => o.height != null && o.height! <= maxHeight).toList()
          ..sort((a, b) => (b.height ?? 0).compareTo(a.height ?? 0));
    if (underOrEqual.isNotEmpty) return underOrEqual.first;
    final lowest = List<VideoQualityOption>.from(tracks)
      ..sort((a, b) => (a.height ?? 0).compareTo(b.height ?? 0));
    return lowest.first;
  }

  static VideoQualityOption? _matchActiveTrackOption(
    List<VideoQualityOption> options,
    mk.VideoTrack? active,
  ) {
    if (options.isEmpty) return null;
    if (active != null) {
      if (active.id == 'auto') {
        return options.firstWhere(
          (o) => o.isAuto,
          orElse: () => options.first,
        );
      }
      for (final opt in options) {
        if (opt.videoTrack?.id == active.id) return opt;
      }
    }
    return options.firstWhere(
      (o) => o.isAuto,
      orElse: () => options.first,
    );
  }

  static String _trackLabel(mk.VideoTrack track) {
    final h = track.h;
    if (h != null && h > 0) {
      return h >= 2160 ? '4K' : '${h}p';
    }
    final title = track.title?.trim();
    if (title != null && title.isNotEmpty) return title;
    return 'Trek ${track.id}';
  }

  static String? _trackDetail(mk.VideoTrack track) {
    final parts = <String>[
      if (track.w != null && track.h != null && track.w! > 0 && track.h! > 0)
        '${track.w}×${track.h}',
      if (track.codec != null && track.codec!.isNotEmpty) track.codec!,
      if (track.bitrate != null && track.bitrate! > 0)
        '${(track.bitrate! / 1000000).toStringAsFixed(1)} Mbps',
    ];
    return parts.isEmpty ? null : parts.join(' • ');
  }

  static String _formatSize(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  /// Player mencapai akhir (EOF): simpan posisi + tandai selesai.
  ///
  /// Bila selesai prematur (posisi masih jauh dari akhir) kemungkinan
  /// token CDN mati di tengah film dan libmpv mengira video selesai —
  /// coba refresh token dan lanjut di posisi yang sama, jangan tandai
  /// selesai. Bila refresh tidak bisa dilakukan lagi, tampilkan pesan
  /// kedaluwarsa (tanpa menandai selesai).
  Future<void> _onCompleted(bool completed) async {
    if (!completed) return;
    final source = _currentSource;
    if (source != null && _isPrematureCompletion()) {
      await _saveProgress(force: true);
      final outcome = await _attemptRefresh(source);
      if (outcome == _RefreshOutcome.refreshed ||
          outcome == _RefreshOutcome.inFlight) {
        return;
      }
      state = state.copyWith(isPlaying: false, isLoading: false);
      _showExpiredError();
      return;
    }
    state = state.copyWith(isPlaying: false);
    await _saveProgress(force: true);
    await _markCompleted();
  }

  /// Error dari player: token kedaluwarsa -> refresh (berulang, dijaga
  /// jeda minimum + batas kegagalan); selain itu tampilkan pesan ramah
  /// di state + toast.
  void _onError(String message) {
    if (message.isEmpty) return;
    final source = _currentSource;
    if (source == null) return;
    if (_looksExpired(message)) {
      unawaited(
        _refreshWithFeedback(source, surfaceWhenTooSoon: true),
      );
      return;
    }
    const userMessage =
        'Video gagal diputar. Periksa koneksi lalu coba lagi.';
    state = state.copyWith(
      error: userMessage,
      isPlaying: false,
      isLoading: false,
    );
    _showErrorToast('Video gagal diputar', 'Periksa koneksi lalu coba lagi.');
  }

  /// Simpan posisi tonton ke riwayat.
  ///
  /// Berkala: hanya bila posisi berubah >= 2 detik DAN sudah >= 10 detik
  /// sejak simpan terakhir. Paksa (`force`): saat pause/seek/stop/dispose
  /// — simpan bila ada perubahan posisi (dan lewati bila posisi masih nol
  /// dan belum pernah disimpan).
  Future<void> _saveProgress({bool force = false}) async {
    final history = _history;
    final source = _currentSource;
    if (history == null || source == null) return;
    final position = _currentPosition;
    final duration = _currentDuration;
    final now = _now;
    if (!force) {
      if ((position - _lastSavedPosition).abs() < _minPositionChange) return;
      if (_lastSavedAt != null &&
          now.difference(_lastSavedAt!) < _saveInterval) {
        return;
      }
    } else {
      if (position == _lastSavedPosition && _lastSavedAt != null) return;
      if (position == Duration.zero && _lastSavedAt == null) return;
    }
    _lastSavedPosition = position;
    _lastSavedAt = now;
    final durationSeconds = duration > Duration.zero
        ? duration.inSeconds
        : null;
    try {
      await history.upsertProgress(
        provider: source.title.provider,
        subjectId: source.title.subjectId,
        title: source.title.title,
        coverUrl: source.title.posterUrl,
        mediaType: source.title.mediaType,
        releaseYear: source.title.releaseYear,
        seasonNumber: source.seasonNumber ?? 0,
        episodeNumber: source.episodeNumber ?? 0,
        progressSeconds: position.inSeconds,
        durationSeconds: durationSeconds,
      );
    } catch (_) {
      // Gagal simpan tidak boleh mematikan pemutaran.
      return;
    }
    if (isWatchedCompleted(
      progressSeconds: position.inSeconds,
      durationSeconds: durationSeconds,
    )) {
      await _markCompleted();
    }
  }

  /// Tandai selesai di riwayat (sekali per sesi putar).
  Future<void> _markCompleted() async {
    final history = _history;
    final source = _currentSource;
    if (history == null || source == null || _completedMarked) return;
    _completedMarked = true;
    try {
      await history.markCompleted(
        source.title.provider,
        source.title.subjectId,
        seasonNumber: source.seasonNumber ?? 0,
        episodeNumber: source.episodeNumber ?? 0,
      );
    } catch (_) {}
  }

  void _showErrorToast(String title, String message) {
    try {
      ref.read(toastProvider.notifier).showError(title, message);
    } catch (_) {}
  }

  void _showInfoToast(String title, String message) {
    try {
      ref.read(toastProvider.notifier).showInfo(title, message);
    } catch (_) {}
  }

  static PlaybackSource _copySource(
    PlaybackSource source, {
    Title? title,
    Duration? resumePosition,
    SubtitleTrack? selectedSubtitle,
    List<Release>? availableReleases,
    Release? activeRelease,
  }) {
    return PlaybackSource(
      url: source.url,
      headers: source.headers,
      subtitles: source.subtitles,
      selectedSubtitle: selectedSubtitle ?? source.selectedSubtitle,
      maxHeight: source.maxHeight,
      isDash: source.isDash,
      title: title ?? source.title,
      seasonNumber: source.seasonNumber,
      episodeNumber: source.episodeNumber,
      resumePosition: resumePosition ?? source.resumePosition,
      availableReleases: availableReleases ?? source.availableReleases,
      activeRelease: activeRelease ?? source.activeRelease,
    );
  }
}

/// Provider layanan pemutar (satu instance, state [PlaybackState]).
final playbackServiceProvider =
    NotifierProvider<PlaybackService, PlaybackState>(PlaybackService.new);
