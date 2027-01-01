import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:path/path.dart' as p;

import '../app_shell.dart';
import '../data/fake_catalog_service.dart';
import '../data/repositories.dart';
import '../models/audio_preferences.dart';
import '../models/catalog.dart';
import '../utils/platform_info.dart';
import 'provider_helpers.dart';
import 'subsource_client.dart';

/// Pesan ramah bila tautan stream sudah kedaluwarsa (PRD §5.3).
const String _expiredMessage = 'Tautan sudah kedaluwarsa, coba lagi.';

/// Simpan posisi berkala tiap 10 detik (hanya bila posisi berubah).
const Duration _saveInterval = Duration(seconds: 10);

/// Perubahan posisi minimum agar layak disimpan (mengabaikan jitter).
const Duration _minPositionChange = Duration(seconds: 2);

/// Jendela waktu fallback resume: seek ulang hanya dalam rentang ini
/// setelah media dibuka, supaya tidak melawan seek pengguna.
const Duration _pendingResumeWindow = Duration(seconds: 15);

/// Selisih posisi dari target resume yang masih dianggap "sudah sampai".
const Duration _pendingResumeTolerance = Duration(seconds: 5);

/// Jeda minimum antar percobaan seek fallback resume agar tidak spam engine
/// bila seek pertama diabaikan saat buffering/demuxer belum siap.
const Duration _pendingResumeRetryInterval = Duration(milliseconds: 900);

/// Batas maksimum percobaan seek fallback resume dalam satu sesi buka media.
const int _pendingResumeMaxAttempts = 4;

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
  Stream<bool> get bufferingStream;
  Stream<bool> get completedStream;
  Stream<String> get errorStream;
  Stream<double> get volumeStream;
  Stream<double> get rateStream;
  Stream<List<mk.VideoTrack>> get videoTracksStream;
  Stream<mk.VideoTrack> get videoTrackStream;
  Stream<List<mk.AudioTrack>> get audioTracksStream;
  Stream<mk.AudioTrack> get audioTrackStream;
  Stream<List<mk.SubtitleTrack>> get subtitleTracksStream;

  Future<void> open(mk.Media media);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> setVolume(double volume);
  Future<void> setRate(double rate);
  Future<void> setVideoTrack(mk.VideoTrack track);
  Future<void> setAudioTrack(mk.AudioTrack track);
  Future<void> setSubtitleTrack(mk.SubtitleTrack track);
  Future<void> stop();
  Future<void> dispose();

  /// Player media_kit yang mendasari (untuk widget `Video`), atau null
  /// bila engine ini tidak berbasis media_kit (mis. fake di tes).
  mk.Player? get player;
}

/// Engine nyata: membungkus media_kit `Player` (libmpv internal).
class MediaKitPlaybackEngine implements PlaybackEngine {
  MediaKitPlaybackEngine() {
    late final mk.Player created;
    created = mk.Player(
      configuration: mk.PlayerConfiguration(
        bufferSize: isMobilePlatform ? 32 * 1024 * 1024 : 64 * 1024 * 1024,
        ready: () => _applyStreamingProperties(created),
      ),
    );
    _player = created;
  }

  late final mk.Player _player;
  bool _disposed = false;

  static void _applyStreamingProperties(mk.Player player) {
    final platform = player.platform;
    if (platform is! mk.NativePlayer) return;
    final props = <String, String>{
      'network-timeout': '15',
      'cache': 'yes',
      'cache-on-disk': 'no',
      'demuxer-readahead-secs': isMobilePlatform ? '20' : '30',
      'demuxer-max-back-bytes': isMobilePlatform
          ? '${12 * 1024 * 1024}'
          : '${24 * 1024 * 1024}',
      'cache-pause-initial': 'yes',
      'cache-pause-wait': '1',
      // Mulai stream HLS adaptif di sekitar 720p (~2 Mbps) agar tidak sempat
      // mengunduh segmen 1080p/4K dulu lalu buang buffer saat _onVideoTracks
      // menurunkan ke maxHeight. Pengguna tetap bisa naik ke 1080p manual.
      'hls-bitrate': '2000000',
      // JANGAN pasang `reconnect_at_eof=1`: pada stream HLS (HDPlay4u)
      // setiap playlist varian dan segmen berakhir dengan EOF normal;
      // reconnect_at_eof=1 memaksa FFmpeg retry 0s/1s/3s di tiap file
      // sehingga pemutaran macet buffering.
      'stream-lavf-o': 'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5',
    };
    for (final entry in props.entries) {
      unawaited(
        platform
            .setProperty(entry.key, entry.value, waitForInitialization: false)
            .catchError((_) {}),
      );
    }
  }

  @override
  Stream<Duration> get positionStream => _player.stream.position;

  @override
  Stream<Duration> get durationStream => _player.stream.duration;

  @override
  Stream<bool> get playingStream => _player.stream.playing;

  @override
  Stream<bool> get bufferingStream => _player.stream.buffering;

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
  Stream<List<mk.AudioTrack>> get audioTracksStream =>
      _player.stream.tracks.map((tracks) => tracks.audio);

  @override
  Stream<mk.AudioTrack> get audioTrackStream =>
      _player.stream.track.map((track) => track.audio);

  @override
  Stream<List<mk.SubtitleTrack>> get subtitleTracksStream =>
      _player.stream.tracks.map((tracks) => tracks.subtitle);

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
  Future<void> setAudioTrack(mk.AudioTrack track) =>
      _player.setAudioTrack(track);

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

/// Fungsi tunda untuk backoff reconnect otomatis (tes dapat meng-override
/// dengan `(_) async {}` supaya cepat).
final playbackDelayProvider = Provider<Future<void> Function(Duration)>(
  (ref) => Future<void>.delayed,
);

/// Informasi episode lanjutan untuk serial yang sedang diputar.
class NextEpisodeInfo {
  const NextEpisodeInfo({
    required this.seasonNumber,
    required this.episodeNumber,
    this.episodeTitle,
  });

  final int seasonNumber;
  final int episodeNumber;
  final String? episodeTitle;

  String get shortLabel =>
      'S${seasonNumber.toString().padLeft(2, '0')}E${episodeNumber.toString().padLeft(2, '0')}';

  String get displayLabel {
    final title = episodeTitle?.trim();
    if (title != null && title.isNotEmpty) {
      return '$shortLabel • $title';
    }
    return 'Season $seasonNumber • Episode $episodeNumber';
  }
}

/// Cari episode berikutnya dari daftar season (mendukung pindah season).
NextEpisodeInfo? findNextEpisode(
  List<Season> seasons, {
  required int seasonNumber,
  required int episodeNumber,
}) {
  if (seasons.isEmpty) return null;
  final sortedSeasons =
      seasons.where((s) => s.number > 0 || seasonNumber == 0).toList()
        ..sort((a, b) => a.number.compareTo(b.number));

  for (final season in sortedSeasons) {
    if (season.number == seasonNumber) {
      final sortedEps = List<Episode>.from(season.episodes)
        ..sort((a, b) => a.number.compareTo(b.number));
      for (final ep in sortedEps) {
        if (ep.number > episodeNumber) {
          return NextEpisodeInfo(
            seasonNumber: season.number,
            episodeNumber: ep.number,
            episodeTitle: ep.title,
          );
        }
      }
    } else if (season.number > seasonNumber && season.episodes.isNotEmpty) {
      final sortedEps = List<Episode>.from(season.episodes)
        ..sort((a, b) => a.number.compareTo(b.number));
      final firstEp = sortedEps.first;
      return NextEpisodeInfo(
        seasonNumber: season.number,
        episodeNumber: firstEp.number,
        episodeTitle: firstEp.title,
      );
    }
  }
  return null;
}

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
    this.isBuffering = false,
    this.isReconnecting = false,
    this.reconnectAttempt = 0,
    this.isCompleted = false,
    this.volume = 1.0,
    this.rate = 1.0,
    this.selectedSubtitle,
    this.subtitlesEnabled = false,
    this.embeddedSubtitles = const [],
    this.selectedEmbeddedSubtitle,
    this.audioTracks = const [],
    this.selectedAudioTrack,
    this.qualityOptions = const [],
    this.selectedQuality,
    this.isSwitchingQuality = false,
    this.nextEpisode,
    this.isLoadingNextEpisode = false,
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

  /// true bila player sedang mengisi buffer di tengah pemutaran.
  final bool isBuffering;

  /// true bila sedang menyambungkan ulang koneksi yang terputus.
  final bool isReconnecting;

  /// Percobaan sambung ulang saat ini (1..3, 0 bila tidak reconnect).
  final int reconnectAttempt;

  /// true bila pemutaran mencapai akhir episode/film (EOF).
  final bool isCompleted;

  /// Volume 0..1.
  final double volume;

  /// Kecepatan putar (1.0 = normal).
  final double rate;

  /// Subtitle yang dipilih pengguna (null = tanpa subtitle).
  final SubtitleTrack? selectedSubtitle;

  /// true bila subtitle sedang tampil.
  final bool subtitlesEnabled;

  /// Trek subtitle internal bawaan file video (mis. dari kontainer MKV/MP4).
  final List<mk.SubtitleTrack> embeddedSubtitles;

  /// Trek subtitle internal yang sedang aktif (null = memakai eksternal/mati).
  final mk.SubtitleTrack? selectedEmbeddedSubtitle;

  /// Daftar trek audio internal bawaan file/stream video.
  final List<mk.AudioTrack> audioTracks;

  /// Trek audio yang sedang aktif (null bila belum terdeteksi engine).
  final mk.AudioTrack? selectedAudioTrack;

  /// Daftar opsi resolusi yang tersedia saat memutar.
  final List<VideoQualityOption> qualityOptions;

  /// Opsi resolusi yang sedang aktif (null bila belum ditentukan).
  final VideoQualityOption? selectedQuality;

  /// true saat sedang mengganti rilis resolusi ke stream lain.
  final bool isSwitchingQuality;

  /// Episode berikutnya bila sedang memutar serial dan masih ada lanjutan.
  final NextEpisodeInfo? nextEpisode;

  /// true saat sedang memuat stream episode berikutnya.
  final bool isLoadingNextEpisode;

  /// Pesan error ramah terakhir (null bila tidak ada error).
  final String? error;

  bool get hasSource => source != null;
  bool get hasError => error != null;

  /// Label trek audio singkat yang tampil di kontrol pemutar.
  String get audioLabel {
    if (selectedAudioTrack != null) {
      return audioTrackShortLabel(selectedAudioTrack!);
    }
    if (audioTracks.isNotEmpty) {
      return audioTrackShortLabel(audioTracks.first);
    }
    return 'Audio';
  }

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
    Object? isBuffering = _unset,
    Object? isReconnecting = _unset,
    Object? reconnectAttempt = _unset,
    Object? isCompleted = _unset,
    Object? volume = _unset,
    Object? rate = _unset,
    Object? selectedSubtitle = _unset,
    Object? subtitlesEnabled = _unset,
    Object? embeddedSubtitles = _unset,
    Object? selectedEmbeddedSubtitle = _unset,
    Object? audioTracks = _unset,
    Object? selectedAudioTrack = _unset,
    Object? qualityOptions = _unset,
    Object? selectedQuality = _unset,
    Object? isSwitchingQuality = _unset,
    Object? nextEpisode = _unset,
    Object? isLoadingNextEpisode = _unset,
    Object? error = _unset,
  }) {
    return PlaybackState(
      source: source == _unset ? this.source : source as PlaybackSource?,
      position: position == _unset ? this.position : position as Duration,
      duration: duration == _unset ? this.duration : duration as Duration,
      isPlaying: isPlaying == _unset ? this.isPlaying : isPlaying as bool,
      isLoading: isLoading == _unset ? this.isLoading : isLoading as bool,
      isBuffering: isBuffering == _unset
          ? this.isBuffering
          : isBuffering as bool,
      isReconnecting: isReconnecting == _unset
          ? this.isReconnecting
          : isReconnecting as bool,
      reconnectAttempt: reconnectAttempt == _unset
          ? this.reconnectAttempt
          : reconnectAttempt as int,
      isCompleted: isCompleted == _unset
          ? this.isCompleted
          : isCompleted as bool,
      volume: volume == _unset ? this.volume : volume as double,
      rate: rate == _unset ? this.rate : rate as double,
      selectedSubtitle: selectedSubtitle == _unset
          ? this.selectedSubtitle
          : selectedSubtitle as SubtitleTrack?,
      subtitlesEnabled: subtitlesEnabled == _unset
          ? this.subtitlesEnabled
          : subtitlesEnabled as bool,
      embeddedSubtitles: embeddedSubtitles == _unset
          ? this.embeddedSubtitles
          : embeddedSubtitles as List<mk.SubtitleTrack>,
      selectedEmbeddedSubtitle: selectedEmbeddedSubtitle == _unset
          ? this.selectedEmbeddedSubtitle
          : selectedEmbeddedSubtitle as mk.SubtitleTrack?,
      audioTracks: audioTracks == _unset
          ? this.audioTracks
          : audioTracks as List<mk.AudioTrack>,
      selectedAudioTrack: selectedAudioTrack == _unset
          ? this.selectedAudioTrack
          : selectedAudioTrack as mk.AudioTrack?,
      qualityOptions: qualityOptions == _unset
          ? this.qualityOptions
          : qualityOptions as List<VideoQualityOption>,
      selectedQuality: selectedQuality == _unset
          ? this.selectedQuality
          : selectedQuality as VideoQualityOption?,
      isSwitchingQuality: isSwitchingQuality == _unset
          ? this.isSwitchingQuality
          : isSwitchingQuality as bool,
      nextEpisode: nextEpisode == _unset
          ? this.nextEpisode
          : nextEpisode as NextEpisodeInfo?,
      isLoadingNextEpisode: isLoadingNextEpisode == _unset
          ? this.isLoadingNextEpisode
          : isLoadingNextEpisode as bool,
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
/// - refresh token CDN sekali bila stream kedaluwarsa (403/410).
///
/// Gagal menyimpan posisi atau memuat subtitle TIDAK PERNAH mematikan
/// pemutaran — posisi dicoba lagi di kesempatan berikut, subtitle
/// dilewati dengan toast peringatan.
class PlaybackService extends Notifier<PlaybackState> {
  PlaybackEngine? _engine;
  WatchHistoryRepository? _history;
  CatalogService? _catalog;
  SettingsRepository? _settings;

  /// Jam untuk throttle simpan — dibaca di [build] (bukan di jalur
  /// dispose) karena `ref.read` dilarang di dalam lifecycle Riverpod.
  DateTime Function()? _clock;
  Future<void> Function(Duration)? _delay;
  final List<StreamSubscription<void>> _subscriptions = [];

  int _sessionId = 0;
  bool _reconnecting = false;

  /// Cermin field state untuk jalur dispose (state Notifier tidak boleh
  /// dibaca setelah provider di-dispose).
  PlaybackSource? _currentSource;
  Duration _currentPosition = Duration.zero;
  Duration _currentDuration = Duration.zero;

  /// Target resume yang belum terbukti tercapai di engine. Seek yang
  /// dikirim sebelum media/durasi siap bisa diabaikan mpv, jadi posisi
  /// ini dijaga sampai engine melaporkan posisi dekat target, atau
  /// fallback seek sekali dikirim setelah durasi diketahui.
  Duration? _pendingResumePosition;
  DateTime? _pendingResumeDeadline;
  bool _pendingResumeDurationKnown = false;
  bool _pendingResumePositionKnown = false;
  int _pendingResumeAttempts = 0;
  DateTime? _lastPendingResumeSeekAt;
  Duration _lastEnginePosition = Duration.zero;

  Duration _lastSavedPosition = Duration.zero;
  DateTime? _lastSavedAt;
  bool _completedMarked = false;

  /// Apakah token sudah di-refresh sekali untuk sumber yang sedang diputar.
  bool _didRefresh = false;

  /// Trek video real dari engine untuk stream adaptif (DASH/HLS).
  List<mk.VideoTrack> _engineVideoTracks = const [];
  mk.VideoTrack? _activeEngineVideoTrack;
  bool _userPickedVideoTrack = false;

  /// Trek audio aktif & apakah pengguna sudah memilih manual di sesi ini.
  mk.AudioTrack? _activeEngineAudioTrack;
  bool _userPickedAudioTrack = false;
  String _preferredAudioLangForSession = defaultPreferredAudioLanguage;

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
    _settings = ref.watch(settingsRepositoryProvider);
    _clock = ref.watch(playbackClockProvider);
    _delay = ref.watch(playbackDelayProvider);
    final engine = _engine;
    if (engine != null) {
      unawaited(_cancelSubscriptions());
      _subscriptions.addAll([
        engine.positionStream.listen(_onPosition),
        engine.durationStream.listen(_onDuration),
        engine.playingStream.listen(_onPlaying),
        engine.bufferingStream.listen(_onBuffering),
        engine.completedStream.listen(_onCompleted),
        engine.errorStream.listen(_onError),
        engine.volumeStream.listen(_onVolume),
        engine.rateStream.listen(_onRate),
        engine.videoTracksStream.listen(_onVideoTracks),
        engine.videoTrackStream.listen(_onVideoTrack),
        engine.audioTracksStream.listen(_onAudioTracks),
        engine.audioTrackStream.listen(_onAudioTrack),
        engine.subtitleTracksStream.listen(_onSubtitleTracks),
      ]);
    }
    ref.onDispose(() {
      unawaited(dispose());
    });
    return const PlaybackState();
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
  /// [startPaused] membuka media lalu langsung menjeda (Nonton Bareng:
  /// perangkat bersiap di posisi ruangan sebelum countdown/play host).
  ///
  /// Melempar [ProviderException] dengan pesan Indonesia bila media gagal
  /// dibuka (termasuk bila token kedaluwarsa dan refresh sekali gagal).
  Future<void> play({
    required PlaybackSource source,
    bool startPaused = false,
  }) async {
    final session = ++_sessionId;
    _reconnecting = false;
    _clearPendingResume();
    // Simpan posisi sumber lama sebelum berganti.
    await _saveProgress(force: true);
    if (session != _sessionId) return;
    _currentSource = source;
    _currentPosition = source.resumePosition;
    _currentDuration = Duration.zero;
    _lastSavedPosition = Duration.zero;
    _lastSavedAt = null;
    _completedMarked = false;
    _didRefresh = false;
    _engineVideoTracks = const [];
    _activeEngineVideoTrack = null;
    _userPickedVideoTrack = false;
    _activeEngineAudioTrack = null;
    _userPickedAudioTrack = false;
    _preferredAudioLangForSession = await _resolvePreferredAudioLanguage();
    if (session != _sessionId) return;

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
      isBuffering: false,
      isReconnecting: false,
      reconnectAttempt: 0,
      isCompleted: false,
      volume: state.volume,
      rate: state.rate,
      selectedSubtitle: source.selectedSubtitle,
      subtitlesEnabled: source.selectedSubtitle != null,
      embeddedSubtitles: const [],
      selectedEmbeddedSubtitle: null,
      audioTracks: const [],
      selectedAudioTrack: null,
      qualityOptions: initialQualities,
      selectedQuality: initialSelected,
      isSwitchingQuality: false,
      nextEpisode: null,
      isLoadingNextEpisode: false,
    );

    if (source.availableReleases.isEmpty && source.title.subjectId.isNotEmpty) {
      unawaited(_loadFallbackReleases(source));
    }
    if (source.seasonNumber != null &&
        source.episodeNumber != null &&
        source.title.subjectId.isNotEmpty) {
      unawaited(_loadNextEpisode(source, session));
    }

    try {
      await _openSource(source);
      if (startPaused && session == _sessionId) {
        try {
          await _engine?.pause();
        } catch (_) {}
        state = state.copyWith(isPlaying: false);
      }
    } on ProviderException catch (e) {
      state = state.copyWith(isLoading: false, error: e.userMessage);
      _showErrorToast('Tidak bisa memutar', e.userMessage);
      rethrow;
    }
  }

  /// Coba lagi memutar sumber saat ini dari posisi terakhir.
  ///
  /// Dipakai tombol "Coba lagi" di layar pemutar. Mengizinkan satu kali
  /// refresh token lagi (sesi coba-ulang yang baru).
  Future<void> retry() async {
    final current = _currentSource;
    if (current == null) return;
    await play(source: _copySource(current, resumePosition: _currentPosition));
  }

  /// Buka satu sumber di engine; refresh token sekali bila kedaluwarsa.
  Future<void> _openSource(
    PlaybackSource source, {
    bool allowRefreshOnExpired = true,
  }) async {
    final engine = _engine;
    if (engine == null) {
      throw ProviderException(
        providerKey: source.title.provider,
        userMessage: 'Pemutar belum siap, coba lagi sebentar lagi.',
      );
    }
    // Posisi awal diteruskan ke mpv lewat Media.start (diterapkan saat
    // file dibuka), plus fallback seek sekali bila ternyata engine
    // tetap mulai dari awal — seek manual tepat setelah open() sering
    // diabaikan karena media/durasi belum siap.
    _armPendingResume(source.resumePosition);
    final media = mk.Media(
      source.url,
      httpHeaders: source.headers,
      start: source.resumePosition > Duration.zero
          ? source.resumePosition
          : null,
    );
    try {
      await engine.open(media);
    } catch (e) {
      if (allowRefreshOnExpired && _looksExpired(e) && !_didRefresh) {
        _didRefresh = true;
        final refreshed = await _refreshSource(source);
        _currentSource = refreshed;
        state = state.copyWith(source: refreshed);
        await _openSource(refreshed, allowRefreshOnExpired: false);
        return;
      }
      throw _wrapOpenError(e, source);
    }
    if (source.resumePosition > Duration.zero) {
      _currentPosition = source.resumePosition;
      state = state.copyWith(position: source.resumePosition);
      // Durasi mungkin sudah diketahui dari sesi sebelumnya (ganti
      // kualitas/reconnect): coba fallback sekarang juga.
      _maybeApplyPendingResume();
    }
    final selectedSub = source.selectedSubtitle;
    if (selectedSub != null &&
        selectedSub.url.startsWith('subsource://') &&
        (selectedSub.localPath == null || selectedSub.localPath!.isEmpty)) {
      final session = _sessionId;
      await _setEngineSubtitle(null);
      state = state.copyWith(
        isLoading: false,
        isPlaying: true,
        subtitlesEnabled: false,
        selectedSubtitle: null,
      );
      unawaited(_applySubSourceSubtitleAsync(selectedSub, session));
      return;
    }
    // Subtitle gagal dimuat tidak menggagalkan pemutaran.
    final subtitleOk = await _applySubtitle(selectedSub);
    state = state.copyWith(
      isLoading: false,
      isPlaying: true,
      subtitlesEnabled: subtitleOk && selectedSub != null,
      selectedSubtitle: subtitleOk ? selectedSub : null,
    );
  }

  Future<void> _applySubSourceSubtitleAsync(
    SubtitleTrack track,
    int session,
  ) async {
    final ok = await _applySubtitle(track);
    if (session != _sessionId || _currentSource == null) return;
    if (ok && !state.subtitlesEnabled && state.selectedSubtitle == null) {
      state = state.copyWith(
        subtitlesEnabled: true,
        selectedSubtitle: track,
        selectedEmbeddedSubtitle: null,
      );
    }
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
        title: source.title.subjectId.isNotEmpty
            ? source.title
            : resolved.title,
        resumePosition: _currentPosition,
        selectedSubtitle: resolved.selectedSubtitle ?? source.selectedSubtitle,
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
    final sameKind = releases.where((r) => r.isDash == source.isDash).toList();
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
      userMessage: 'Tidak bisa memutar video ini. Periksa koneksi internet lalu coba lagi.',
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
  }

  /// Lompat ke [position] (dibatasi 0..durasi) + simpan posisi tonton.
  Future<void> seek(Duration position) async {
    if (_currentSource == null) return;
    // Seek manual pengguna menang atas fallback resume.
    _clearPendingResume();
    var target = position;
    if (target.isNegative) target = Duration.zero;
    if (_currentDuration > Duration.zero && target > _currentDuration) {
      target = _currentDuration;
    }
    try {
      await _engine?.seek(target);
    } catch (_) {}
    _currentPosition = target;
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
  /// yang sudah dipilih, trek eksternal pertama, atau trek bawaan video.
  Future<void> toggleSubtitles() async {
    final source = _currentSource;
    if (source == null) return;
    if (state.subtitlesEnabled) {
      await _setEngineSubtitle(null);
      state = state.copyWith(
        subtitlesEnabled: false,
        selectedEmbeddedSubtitle: null,
      );
      return;
    }
    final track =
        state.selectedSubtitle ??
        (source.subtitles.isNotEmpty ? source.subtitles.first : null);
    if (track == null) {
      if (state.embeddedSubtitles.isNotEmpty) {
        await selectEmbeddedSubtitle(state.embeddedSubtitles.first);
        return;
      }
      ref
          .read(toastProvider.notifier)
          .showInfo('Subtitle', 'Tidak ada subtitle untuk video ini.');
      return;
    }
    final ok = await _applySubtitle(track);
    if (ok) {
      state = state.copyWith(
        subtitlesEnabled: true,
        selectedSubtitle: track,
        selectedEmbeddedSubtitle: null,
      );
    } else {
      state = state.copyWith(
        subtitlesEnabled: false,
        selectedSubtitle: null,
        selectedEmbeddedSubtitle: null,
      );
    }
  }

  /// Pilih satu trek subtitle ([track] null = matikan subtitle).
  Future<void> selectSubtitle(SubtitleTrack? track) async {
    if (_currentSource == null) return;
    if (track == null) {
      await _setEngineSubtitle(null);
      state = state.copyWith(
        subtitlesEnabled: false,
        selectedSubtitle: null,
        selectedEmbeddedSubtitle: null,
      );
      return;
    }
    final ok = await _applySubtitle(track);
    if (ok) {
      state = state.copyWith(
        subtitlesEnabled: true,
        selectedSubtitle: track,
        selectedEmbeddedSubtitle: null,
      );
    } else {
      state = state.copyWith(
        subtitlesEnabled: false,
        selectedSubtitle: null,
        selectedEmbeddedSubtitle: null,
      );
    }
  }

  /// Pilih trek subtitle internal bawaan video (kontainer MKV/MP4).
  Future<void> selectEmbeddedSubtitle(mk.SubtitleTrack track) async {
    if (_currentSource == null) return;
    final ok = await _setEngineSubtitle(track);
    if (ok) {
      state = state.copyWith(
        subtitlesEnabled: true,
        selectedSubtitle: null,
        selectedEmbeddedSubtitle: track,
      );
    } else {
      ref
          .read(toastProvider.notifier)
          .showWarning(
            'Subtitle',
            'Subtitle gagal dimuat, lanjut tanpa subtitle.',
          );
      state = state.copyWith(
        subtitlesEnabled: false,
        selectedEmbeddedSubtitle: null,
      );
    }
  }

  /// Muat file subtitle lokal (`.srt`, `.vtt`, `.ass`, `.ssa`, `.sub`) dari
  /// path di disk, pasang ke engine, dan tambahkan ke daftar subtitle sesi ini.
  Future<bool> loadLocalSubtitleFile(String rawPath) async {
    final source = _currentSource;
    if (source == null) return false;
    var cleaned = rawPath.trim();
    if (cleaned.length >= 2 &&
        ((cleaned.startsWith('"') && cleaned.endsWith('"')) ||
            (cleaned.startsWith("'") && cleaned.endsWith("'")))) {
      cleaned = cleaned.substring(1, cleaned.length - 1).trim();
    }
    if (cleaned.isEmpty || !File(cleaned).existsSync()) {
      _showErrorToast(
        'File subtitle tidak ditemukan',
        'Periksa kembali lokasi file subtitle yang dipilih.',
      );
      return false;
    }
    final format = SubtitleFormat.fromFileName(cleaned);
    if (format == SubtitleFormat.unknown) {
      _showErrorToast(
        'Format subtitle tidak didukung',
        'Pilih file dengan ekstensi .srt, .vtt, .ass, .ssa, atau .sub.',
      );
      return false;
    }
    final baseName = p.basename(cleaned);
    final track = SubtitleTrack(
      name: '$baseName (Lokal)',
      url: Uri.file(cleaned).toString(),
      format: format,
      localPath: cleaned,
    );
    final ok = await _applySubtitle(track);
    if (!ok) return false;

    final updatedSubtitles = <SubtitleTrack>[
      for (final existing in source.subtitles)
        if (existing.url != track.url) existing,
      track,
    ];
    final updatedSource = _copySource(source, subtitles: updatedSubtitles);
    _currentSource = updatedSource;
    state = state.copyWith(
      source: updatedSource,
      subtitlesEnabled: true,
      selectedSubtitle: track,
      selectedEmbeddedSubtitle: null,
    );
    _showInfoToast('Subtitle dimuat', baseName);
    return true;
  }

  int? _effectiveSubtitleSeason(PlaybackSource? source) {
    if (source == null) return null;
    if (source.seasonNumber != null && source.seasonNumber! > 1) {
      return source.seasonNumber;
    }
    return extractSeasonFromTitle(source.title.title) ?? source.seasonNumber;
  }

  /// Unduh/siapkan subtitle online (mis. SubSource) lalu langsung terapkan
  /// ke pemutar dan simpan ke daftar subtitle sesi ini.
  Future<bool> downloadAndApplySubtitle(SubtitleTrack track) async {
    final source = _currentSource;
    if (source == null) return false;
    final prepared =
        await (_catalog?.prepareSubtitle(
              track,
              season: _effectiveSubtitleSeason(source),
              episode: source.episodeNumber,
            ) ??
            Future.value(track));
    if (prepared.url.startsWith('subsource://') &&
        (prepared.localPath == null || prepared.localPath!.isEmpty)) {
      _showErrorToast(
        'Gagal mengunduh subtitle',
        'Tidak bisa mengunduh subtitle dari SubSource.',
      );
      return false;
    }
    final ok = await _applySubtitle(prepared);
    if (!ok) return false;

    final current = _currentSource ?? source;
    final updatedSubtitles = <SubtitleTrack>[
      for (final existing in current.subtitles)
        if (existing.url != prepared.url) existing,
      prepared,
    ];
    final updatedSource = _copySource(current, subtitles: updatedSubtitles);
    _currentSource = updatedSource;
    state = state.copyWith(
      source: updatedSource,
      subtitlesEnabled: true,
      selectedSubtitle: prepared,
      selectedEmbeddedSubtitle: null,
    );
    _showInfoToast('Subtitle diterapkan', prepared.name);
    return true;
  }

  /// Pilih trek audio secara manual untuk pemutaran aktif.
  Future<void> selectAudioTrack(mk.AudioTrack track) async {
    if (_currentSource == null) return;
    if (track.id == state.selectedAudioTrack?.id) return;
    _userPickedAudioTrack = true;
    try {
      await _engine?.setAudioTrack(track);
    } catch (_) {
      _showErrorToast(
        'Gagal mengganti audio',
        'Trek audio tidak dapat diterapkan.',
      );
      return;
    }
    _activeEngineAudioTrack = track;
    final detectedLang = detectAudioLanguageCode(track);
    if (detectedLang != null) {
      _preferredAudioLangForSession = detectedLang;
    }
    state = state.copyWith(selectedAudioTrack: track);
    _showInfoToast('Audio diubah', audioTrackLabel(track));
  }

  /// Terapkan preferensi bahasa audio default baru pada video yang sedang diputar.
  Future<void> applyPreferredAudioLanguage(String languageCode) async {
    _preferredAudioLangForSession = languageCode;
    if (state.audioTracks.length < 2) return;
    final matched = pickPreferredAudioTrack(state.audioTracks, languageCode);
    if (matched != null && matched.id != state.selectedAudioTrack?.id) {
      await selectAudioTrack(matched);
    }
  }

  Future<String> _resolvePreferredAudioLanguage() async {
    try {
      final saved = await _settings?.getString(
        preferredAudioLanguageSettingKey,
      );
      final trimmed = saved?.trim();
      if (trimmed != null &&
          trimmed.isNotEmpty &&
          isValidAudioLanguagePreference(trimmed)) {
        return trimmed;
      }
    } catch (_) {}
    var fallback = defaultPreferredAudioLanguage;
    try {
      fallback = ref.read(preferredAudioLanguageProvider);
    } catch (_) {}
    return fallback;
  }

  /// Ganti resolusi video saat pemutaran berlangsung (trek DASH/HLS atau rilis).
  Future<void> selectQuality(VideoQualityOption option) async {
    final currentSource = _currentSource;
    if (currentSource == null || state.isSwitchingQuality) return;
    if (option.id == state.selectedQuality?.id) return;

    // 1. Pindah trek langsung pada stream adaptif (tanpa membuka ulang media).
    final track = option.videoTrack;
    if (track != null) {
      final resumeAt = _currentPosition;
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
      if (resumeAt > const Duration(seconds: 3)) {
        _armPendingResume(
          resumeAt,
          durationAlreadyKnown: _currentDuration > Duration.zero,
        );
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
        final resumeAt = _currentPosition;
        _userPickedVideoTrack = true;
        try {
          await _engine?.setVideoTrack(trackOpt.videoTrack!);
          if (resumeAt > const Duration(seconds: 3)) {
            _armPendingResume(
              resumeAt,
              durationAlreadyKnown: _currentDuration > Duration.zero,
            );
          }
          state = state.copyWith(
            selectedQuality: option,
            source: _copySource(currentSource, activeRelease: targetRelease),
          );
          _showInfoToast('Resolusi diubah', 'Kualitas video: ${option.label}.');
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

    _sessionId++;
    _reconnecting = false;
    _didRefresh = false;
    _userPickedVideoTrack = false;
    _engineVideoTracks = const [];
    _activeEngineVideoTrack = null;
    _activeEngineAudioTrack = null;
    _userPickedAudioTrack = false;
    _currentSource = nextSource;
    state = state.copyWith(
      audioTracks: const <mk.AudioTrack>[],
      selectedAudioTrack: null,
    );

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

  /// Muat dan putar episode berikutnya untuk serial yang sedang ditonton.
  Future<bool> playNextEpisode() async {
    final source = _currentSource;
    final next = state.nextEpisode;
    final catalog = _catalog;
    if (source == null ||
        next == null ||
        catalog == null ||
        state.isLoadingNextEpisode) {
      return false;
    }

    final session = _sessionId;
    final currentRate = state.rate;
    final currentVolume = state.volume;
    final wantedQuality =
        source.activeRelease?.quality ??
        state.selectedQuality?.release?.quality;
    final hadSubtitles =
        state.subtitlesEnabled || state.selectedSubtitle != null;

    state = state.copyWith(isLoadingNextEpisode: true, error: null);
    try {
      final releases = await catalog.getStreams(
        source.title.provider,
        source.title.subjectId,
        season: next.seasonNumber,
        episode: next.episodeNumber,
      );
      if (session != _sessionId) return false;
      if (releases.isEmpty) {
        throw const ProviderException(
          providerKey: 'playback',
          userMessage: 'Stream episode berikutnya belum tersedia.',
        );
      }

      Release? picked;
      if (wantedQuality != null &&
          wantedQuality != ReleaseQuality.unknown &&
          wantedQuality != ReleaseQuality.multi) {
        for (final r in releases) {
          if (r.quality == wantedQuality) {
            picked = r;
            break;
          }
        }
      }
      picked ??= pickPreferredRelease(releases) ?? releases.first;

      List<SubtitleTrack> subtitles = const [];
      try {
        subtitles = sortSubtitlesPreferIndonesian(
          await catalog.getSubtitles(
            picked.provider,
            source.title.subjectId,
            picked.resourceId ?? '',
            title: source.title.title,
            releaseYear: source.title.releaseYear,
            season: next.seasonNumber,
            episode: next.episodeNumber,
          ),
        );
      } catch (_) {}
      final pickedSub = hadSubtitles && subtitles.isNotEmpty
          ? subtitles.first
          : null;

      final resolved = await catalog.resolvePlaybackSource(
        picked,
        quality: picked.quality,
        subtitle: pickedSub,
      );
      if (session != _sessionId) return false;

      final nextSource = PlaybackSource(
        url: resolved.url,
        headers: resolved.headers,
        subtitles: subtitles.isNotEmpty ? subtitles : resolved.subtitles,
        selectedSubtitle: resolved.selectedSubtitle ?? pickedSub,
        maxHeight: resolved.maxHeight,
        isDash: resolved.isDash,
        title: source.title.subjectId.isNotEmpty
            ? source.title
            : resolved.title,
        seasonNumber: next.seasonNumber,
        episodeNumber: next.episodeNumber,
        resumePosition: Duration.zero,
        availableReleases: releases,
        activeRelease: picked,
      );

      await play(source: nextSource);
      if (currentRate != 1.0) await setRate(currentRate);
      await setVolume(currentVolume);
      _showInfoToast('Memutar episode berikutnya', next.displayLabel);
      return true;
    } on ProviderException catch (e) {
      if (session == _sessionId) {
        state = state.copyWith(isLoadingNextEpisode: false);
        _showErrorToast('Gagal memuat episode berikutnya', e.userMessage);
      }
      return false;
    } catch (_) {
      if (session == _sessionId) {
        state = state.copyWith(isLoadingNextEpisode: false);
        _showErrorToast(
          'Gagal memuat episode berikutnya',
          'Stream episode berikutnya tidak bisa dimuat.',
        );
      }
      return false;
    }
  }

  Future<void> _loadNextEpisode(PlaybackSource source, int session) async {
    final catalog = _catalog;
    final se = source.seasonNumber;
    final ep = source.episodeNumber;
    if (catalog == null ||
        se == null ||
        ep == null ||
        source.title.subjectId.isEmpty) {
      return;
    }
    try {
      final details = await catalog.getTitleDetails(
        source.title.provider,
        source.title.subjectId,
      );
      if (session != _sessionId || _currentSource == null) return;
      final next = findNextEpisode(
        details.seasons,
        seasonNumber: se,
        episodeNumber: ep,
      );
      if (next != null) {
        state = state.copyWith(nextEpisode: next);
      }
    } catch (_) {
      // Best-effort: kegagalan memuat info episode lanjutan tidak memengaruhi pemutaran.
    }
  }

  /// Berhenti + simpan posisi tonton. Dipakai saat menutup layar pemutar.
  Future<void> stop() async {
    _sessionId++;
    _reconnecting = false;
    _clearPendingResume();
    await _saveProgress(force: true);
    try {
      await _engine?.stop();
    } catch (_) {}
    state = state.copyWith(
      isPlaying: false,
      isLoading: false,
      isBuffering: false,
      isReconnecting: false,
      reconnectAttempt: 0,
    );
  }

  /// Hentikan player + simpan posisi terakhir. Dipanggil saat provider
  /// di-dispose (mis. aplikasi ditutup).
  Future<void> dispose() async {
    _sessionId++;
    _reconnecting = false;
    _clearPendingResume();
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
      final prepared =
          await (_catalog?.prepareSubtitle(
            track,
            season: _effectiveSubtitleSeason(_currentSource),
            episode: _currentSource?.episodeNumber,
          ) ??
          Future.value(track));
      if (prepared.url.startsWith('subsource://') &&
          (prepared.localPath == null || prepared.localPath!.isEmpty)) {
        throw StateError('gagal unduh subtitle SubSource');
      }
      final uri = _subtitleUri(prepared);
      final ok = await _setEngineSubtitle(
        mk.SubtitleTrack.uri(
          uri,
          title: prepared.name,
          language: prepared.language,
        ),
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

  void _armPendingResume(
    Duration resumePosition, {
    bool durationAlreadyKnown = false,
  }) {
    _lastEnginePosition = Duration.zero;
    if (resumePosition <= Duration.zero) {
      _clearPendingResume();
      return;
    }
    _pendingResumePosition = resumePosition;
    _pendingResumeDeadline = _now.add(_pendingResumeWindow);
    _pendingResumeDurationKnown = durationAlreadyKnown;
    _pendingResumePositionKnown = false;
    _pendingResumeAttempts = 0;
    _lastPendingResumeSeekAt = null;
  }

  void _clearPendingResume() {
    _pendingResumePosition = null;
    _pendingResumeDeadline = null;
    _pendingResumeDurationKnown = false;
    _pendingResumePositionKnown = false;
    _pendingResumeAttempts = 0;
    _lastPendingResumeSeekAt = null;
  }

  bool get _pendingResumeExpired {
    final deadline = _pendingResumeDeadline;
    return deadline != null && _now.isAfter(deadline);
  }

  /// Fallback resume dengan verifikasi & retry terbatas: bila durasi sudah
  /// diketahui dan posisi engine masih jauh di belakang target, seek ke target
  /// dan pertahankan target sampai engine benar-benar tiba di dekat target
  /// (atau batas percobaan/waktu tercapai). Ini mencegah seek awal yang
  /// diabaikan libmpv/HLS saat buffering membuat video mengulang dari 0:00.
  void _maybeApplyPendingResume() {
    final target = _pendingResumePosition;
    if (target == null) return;
    if (_pendingResumeExpired) {
      _clearPendingResume();
      return;
    }
    if (_lastEnginePosition >= target - _pendingResumeTolerance) {
      _clearPendingResume();
      return;
    }
    // Tunggu event durasi media yang baru dibuka — durasi sesi lama
    // tidak membuktikan media ini siap di-seek.
    if (!_pendingResumeDurationKnown ||
        !_pendingResumePositionKnown ||
        _currentDuration <= Duration.zero) {
      return;
    }
    if (_currentDuration <= target) {
      // Target di luar durasi media ini — tidak bisa di-seek.
      _clearPendingResume();
      return;
    }
    if (_pendingResumeAttempts >= _pendingResumeMaxAttempts) {
      _clearPendingResume();
      return;
    }
    final lastSeekAt = _lastPendingResumeSeekAt;
    if (lastSeekAt != null &&
        _now.difference(lastSeekAt) < _pendingResumeRetryInterval) {
      return;
    }
    _pendingResumeAttempts++;
    _lastPendingResumeSeekAt = _now;
    _currentPosition = target;
    state = state.copyWith(position: target);
    unawaited(() async {
      try {
        await _engine?.seek(target);
      } catch (_) {
        // Gagal seek resume bukan fatal — dicoba ulang bila masih ada jatah.
      }
    }());
  }

  void _onPosition(Duration position) {
    final value = position.isNegative ? Duration.zero : position;
    _lastEnginePosition = value;
    // Posisi yang dilaporkan setelah durasi diketahui adalah bukti
    // posisi awal engine yang sebenarnya (Media.start bekerja/tidak).
    if (_pendingResumeDurationKnown) _pendingResumePositionKnown = true;
    final target = _pendingResumePosition;
    if (target != null) {
      if (_pendingResumeExpired || value >= target - _pendingResumeTolerance) {
        _clearPendingResume();
      } else {
        // Engine masih di awal padahal resume diminta: jangan timpa
        // posisi resume di state/riwayat dengan posisi awal ini.
        _maybeApplyPendingResume();
        return;
      }
    }
    _currentPosition = value;
    final deltaMs = (value.inMilliseconds - state.position.inMilliseconds)
        .abs();
    if (state.position != value &&
        (value == Duration.zero ||
            deltaMs >= 500 ||
            value.inSeconds != state.position.inSeconds)) {
      state = state.copyWith(position: value);
    }
    unawaited(_saveProgress());
  }

  void _onDuration(Duration duration) {
    final value = duration.isNegative ? Duration.zero : duration;
    _currentDuration = value;
    if (value > Duration.zero) _pendingResumeDurationKnown = true;
    if (state.duration != value) {
      state = state.copyWith(duration: value);
    }
    _maybeApplyPendingResume();
  }

  void _onPlaying(bool playing) {
    if (playing) {
      if (!state.isPlaying ||
          state.isReconnecting ||
          state.reconnectAttempt != 0 ||
          state.isCompleted) {
        state = state.copyWith(
          isPlaying: true,
          isReconnecting: false,
          reconnectAttempt: 0,
          isCompleted: false,
        );
      }
      _maybeApplyPendingResume();
    } else if (state.isPlaying) {
      state = state.copyWith(isPlaying: false);
    }
  }

  void _onBuffering(bool buffering) {
    if (state.isBuffering != buffering) {
      state = state.copyWith(isBuffering: buffering);
    }
    if (!buffering && _pendingResumePosition != null) {
      if (_currentDuration > Duration.zero) {
        _pendingResumeDurationKnown = true;
      }
      _maybeApplyPendingResume();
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

  void _onSubtitleTracks(List<mk.SubtitleTrack> tracks) {
    final embedded = tracks
        .where(
          (t) =>
              t.id != 'auto' && t.id != 'no' && t.uri != true && t.data != true,
        )
        .toList();
    state = state.copyWith(embeddedSubtitles: embedded);
  }

  void _onVideoTrack(mk.VideoTrack track) {
    _activeEngineVideoTrack = track;
    if (!state.qualityOptions.any((o) => o.videoTrack != null)) return;
    final matched = _matchActiveTrackOption(state.qualityOptions, track);
    if (matched != null && matched.id != state.selectedQuality?.id) {
      state = state.copyWith(selectedQuality: matched);
    }
  }

  void _onAudioTracks(List<mk.AudioTrack> tracks) {
    final realTracks = tracks
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    if (!_userPickedAudioTrack && realTracks.length >= 2) {
      final preferred = pickPreferredAudioTrack(
        realTracks,
        _preferredAudioLangForSession,
      );
      if (preferred != null) {
        _userPickedAudioTrack = true;
        if (_activeEngineAudioTrack?.id != preferred.id) {
          _activeEngineAudioTrack = preferred;
          unawaited(_engine?.setAudioTrack(preferred));
        }
        state = state.copyWith(
          audioTracks: realTracks,
          selectedAudioTrack: preferred,
        );
        return;
      }
    }

    mk.AudioTrack? nextSelected;
    final activeId = _activeEngineAudioTrack?.id;
    if (activeId != null) {
      for (final track in realTracks) {
        if (track.id == activeId) {
          nextSelected = track;
          break;
        }
      }
    }
    if (nextSelected == null && state.selectedAudioTrack != null) {
      final currentId = state.selectedAudioTrack!.id;
      for (final track in realTracks) {
        if (track.id == currentId) {
          nextSelected = track;
          break;
        }
      }
    }
    if (nextSelected == null && realTracks.isNotEmpty) {
      nextSelected = realTracks.firstWhere(
        (t) => t.isDefault == true,
        orElse: () => realTracks.first,
      );
    }
    state = state.copyWith(
      audioTracks: realTracks,
      selectedAudioTrack: nextSelected,
    );
  }

  void _onAudioTrack(mk.AudioTrack track) {
    if (track.id == 'auto' || track.id == 'no') return;
    _activeEngineAudioTrack = track;
    var resolved = track;
    for (final candidate in state.audioTracks) {
      if (candidate.id == track.id) {
        resolved = candidate;
        break;
      }
    }
    if (resolved.id != state.selectedAudioTrack?.id) {
      state = state.copyWith(selectedAudioTrack: resolved);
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
      final label =
          r.quality == ReleaseQuality.unknown ||
              r.quality == ReleaseQuality.multi
          ? (h != null && h > 0 ? '${h}p' : 'Otomatis')
          : r.quality.label;
      final parts = <String>[
        if (r.codec != null && r.codec!.isNotEmpty) r.codec!,
        if (r.sizeBytes != null && r.sizeBytes! > 0) _formatSize(r.sizeBytes!),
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
        return options.firstWhere((o) => o.isAuto, orElse: () => options.first);
      }
      for (final opt in options) {
        if (opt.videoTrack?.id == active.id) return opt;
      }
    }
    return options.firstWhere((o) => o.isAuto, orElse: () => options.first);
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
  Future<void> _onCompleted(bool completed) async {
    if (!completed) return;
    state = state.copyWith(
      isPlaying: false,
      isBuffering: false,
      isCompleted: true,
    );
    await _saveProgress(force: true);
    await _markCompleted();
  }

  static bool _looksTransientNetworkError(String message) {
    if (_looksExpired(message)) return false;
    final text = message.toLowerCase();
    if (text.contains('unrecognized file format') ||
        text.contains('unsupported') ||
        text.contains('no such file') ||
        text.contains('does not exist') ||
        text.contains('invalid argument') ||
        text.contains('404')) {
      return false;
    }
    return text.contains('timed out') ||
        text.contains('timeout') ||
        text.contains('connection reset') ||
        text.contains('connection refused') ||
        text.contains('connection closed') ||
        text.contains('broken pipe') ||
        text.contains('end of file') ||
        text.contains('eof') ||
        text.contains('network') ||
        text.contains('socket') ||
        text.contains('tls') ||
        text.contains('ssl') ||
        text.contains('http') ||
        text.contains('failed to open') ||
        text.contains('loading failed') ||
        text.contains('error reading') ||
        text.contains('i/o error') ||
        text.contains('server returned 5');
  }

  /// Error dari player: token kedaluwarsa -> refresh sekali; gangguan jaringan
  /// sementara -> sambung ulang otomatis dari posisi terakhir; selain itu
  /// tampilkan pesan ramah di state + toast.
  void _onError(String message) {
    if (message.isEmpty) return;
    final source = _currentSource;
    if (source == null || _reconnecting) return;
    if (_looksExpired(message) && !_didRefresh) {
      _didRefresh = true;
      unawaited(_refreshAndReplay(source));
      return;
    }
    final isHttp =
        source.url.startsWith('http://') || source.url.startsWith('https://');
    if (isHttp && _looksTransientNetworkError(message)) {
      unawaited(_reconnectCurrentSource(source));
      return;
    }
    const userMessage = 'Video gagal diputar. Periksa koneksi lalu coba lagi.';
    state = state.copyWith(
      error: userMessage,
      isPlaying: false,
      isLoading: false,
      isBuffering: false,
      isReconnecting: false,
      reconnectAttempt: 0,
    );
    _showErrorToast('Video gagal diputar', 'Periksa koneksi lalu coba lagi.');
  }

  Future<void> _reconnectCurrentSource(PlaybackSource source) async {
    final session = _sessionId;
    _reconnecting = true;
    await _saveProgress(force: true);
    if (session != _sessionId || _currentSource == null) {
      _reconnecting = false;
      return;
    }

    final resumeAt = _currentPosition;
    final currentRate = state.rate;
    final currentVolume = state.volume;
    final activeSub = state.subtitlesEnabled ? state.selectedSubtitle : null;
    const delays = [
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
    ];

    var expiredHit = false;
    final delayFn = _delay ?? Future<void>.delayed;
    for (var i = 0; i < delays.length; i++) {
      final attempt = i + 1;
      state = state.copyWith(
        isReconnecting: true,
        reconnectAttempt: attempt,
        isLoading: true,
        isPlaying: false,
        error: null,
      );
      await delayFn(delays[i]);
      if (session != _sessionId || _currentSource == null) {
        _reconnecting = false;
        return;
      }
      final replaySource = _copySource(
        source,
        resumePosition: resumeAt,
        selectedSubtitle: activeSub,
        clearSelectedSubtitle: activeSub == null,
      );
      try {
        await _openSource(replaySource, allowRefreshOnExpired: false);
        if (session != _sessionId) {
          _reconnecting = false;
          return;
        }
        if (currentRate != 1.0) await setRate(currentRate);
        await setVolume(currentVolume);
        _reconnecting = false;
        state = state.copyWith(
          isReconnecting: false,
          reconnectAttempt: 0,
          isLoading: false,
          isBuffering: false,
          error: null,
        );
        return;
      } catch (e) {
        if (_looksExpired(e)) {
          expiredHit = true;
          break;
        }
      }
    }

    if ((expiredHit || !_didRefresh) &&
        !_didRefresh &&
        session == _sessionId &&
        _currentSource != null) {
      _didRefresh = true;
      try {
        final refreshed = await _refreshSource(
          _copySource(
            source,
            resumePosition: resumeAt,
            selectedSubtitle: activeSub,
            clearSelectedSubtitle: activeSub == null,
          ),
        );
        if (session != _sessionId) {
          _reconnecting = false;
          return;
        }
        _currentSource = refreshed;
        state = state.copyWith(source: refreshed);
        await _openSource(refreshed, allowRefreshOnExpired: false);
        if (session != _sessionId) {
          _reconnecting = false;
          return;
        }
        if (currentRate != 1.0) await setRate(currentRate);
        await setVolume(currentVolume);
        _reconnecting = false;
        state = state.copyWith(
          isReconnecting: false,
          reconnectAttempt: 0,
          isLoading: false,
          isBuffering: false,
          error: null,
        );
        return;
      } catch (_) {}
    }

    if (session == _sessionId) {
      _reconnecting = false;
      const userMessage =
          'Video gagal diputar. Periksa koneksi lalu coba lagi.';
      state = state.copyWith(
        error: userMessage,
        isPlaying: false,
        isLoading: false,
        isBuffering: false,
        isReconnecting: false,
        reconnectAttempt: 0,
      );
      _showErrorToast('Video gagal diputar', 'Periksa koneksi lalu coba lagi.');
    }
  }

  /// Refresh stream lalu putar ulang dari posisi terakhir (jalur error
  /// async — tidak bisa melempar ke pemanggil, jadi error masuk state).
  Future<void> _refreshAndReplay(PlaybackSource source) async {
    try {
      final refreshed = await _refreshSource(source);
      _currentSource = refreshed;
      state = state.copyWith(source: refreshed);
      await _openSource(refreshed);
    } on ProviderException catch (e) {
      state = state.copyWith(isLoading: false, error: e.userMessage);
      _showErrorToast('Tidak bisa memutar', e.userMessage);
    } catch (_) {
      state = state.copyWith(isLoading: false, error: _expiredMessage);
      _showErrorToast('Tidak bisa memutar', _expiredMessage);
    }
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
    List<SubtitleTrack>? subtitles,
    SubtitleTrack? selectedSubtitle,
    bool clearSelectedSubtitle = false,
    List<Release>? availableReleases,
    Release? activeRelease,
  }) {
    return PlaybackSource(
      url: source.url,
      headers: source.headers,
      subtitles: subtitles ?? source.subtitles,
      selectedSubtitle: clearSelectedSubtitle
          ? null
          : (selectedSubtitle ?? source.selectedSubtitle),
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
