import 'dart:async';
import 'dart:io';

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

  Future<void> open(mk.Media media);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> setVolume(double volume);
  Future<void> setRate(double rate);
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

  /// Pesan error ramah terakhir (null bila tidak ada error).
  final String? error;

  bool get hasSource => source != null;
  bool get hasError => error != null;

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

  /// Apakah token sudah di-refresh sekali untuk sumber yang sedang diputar.
  bool _didRefresh = false;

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
    _didRefresh = false;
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
    );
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
  /// Dipakai tombol "Coba lagi" di layar pemutar. Mengizinkan satu kali
  /// refresh token lagi (sesi coba-ulang yang baru).
  Future<void> retry() async {
    final current = _currentSource;
    if (current == null) return;
    await play(source: _copySource(current, resumePosition: _currentPosition));
  }

  /// Buka satu sumber di engine; refresh token sekali bila kedaluwarsa.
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
      if (_looksExpired(e) && !_didRefresh) {
        _didRefresh = true;
        final refreshed = await _refreshSource(source);
        _currentSource = refreshed;
        state = state.copyWith(source: refreshed);
        await _openSource(refreshed);
        return;
      }
      throw _wrapOpenError(e, source);
    }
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
    );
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
        resumePosition: _currentPosition,
        selectedSubtitle:
            resolved.selectedSubtitle ?? source.selectedSubtitle,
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
    _currentPosition = value;
    if (state.position != value) {
      state = state.copyWith(position: value);
    }
    unawaited(_saveProgress());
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

  /// Player mencapai akhir (EOF): simpan posisi + tandai selesai.
  Future<void> _onCompleted(bool completed) async {
    if (!completed) return;
    state = state.copyWith(isPlaying: false);
    await _saveProgress(force: true);
    await _markCompleted();
  }

  /// Error dari player: token kedaluwarsa -> refresh sekali; selain itu
  /// tampilkan pesan ramah di state + toast.
  void _onError(String message) {
    if (message.isEmpty) return;
    final source = _currentSource;
    if (source == null) return;
    if (_looksExpired(message) && !_didRefresh) {
      _didRefresh = true;
      unawaited(_refreshAndReplay(source));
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

  static PlaybackSource _copySource(
    PlaybackSource source, {
    Duration? resumePosition,
    SubtitleTrack? selectedSubtitle,
  }) {
    return PlaybackSource(
      url: source.url,
      headers: source.headers,
      subtitles: source.subtitles,
      selectedSubtitle: selectedSubtitle ?? source.selectedSubtitle,
      maxHeight: source.maxHeight,
      isDash: source.isDash,
      title: source.title,
      seasonNumber: source.seasonNumber,
      episodeNumber: source.episodeNumber,
      resumePosition: resumePosition ?? source.resumePosition,
    );
  }
}

/// Provider layanan pemutar (satu instance, state [PlaybackState]).
final playbackServiceProvider =
    NotifierProvider<PlaybackService, PlaybackState>(PlaybackService.new);
