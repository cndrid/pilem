import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_shell.dart';
import '../data/app_database.dart' show WatchHistoryEntry;
import '../data/fake_catalog_service.dart';
import '../data/repositories.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../navigation.dart';
import '../services/provider_helpers.dart';
import '../services/watch_party.dart';
import '../utils/platform_info.dart';
import '../widgets/pilem_glass.dart';
import '../widgets/poster_card.dart';
import 'watch_party_screen.dart';

/// Detail Judul Pilem (`design.md`):
/// - Backdrop penuh memudar ke `#0A0F0D` + tombol Kembali & Bagikan melayang.
/// - Desktop: 2 kolom (konten utama kiri + kartu poster & ringkasan kanan).
/// - Android: 1 kolom tumpang-tindih di bawah backdrop.
/// - Maksimal dua ketukan: ketuk **Putar** langsung memutar sumber terbaik
///   (pengaturan kualitas/audio/subtitle ada di tombol gerigi Pemutar).
/// - Baris aksi: Watchlist, Unduh, Bagikan, Trailer.
/// - Tab: Episode (untuk serial/anime) / Detail & Pemeran / Mirip Ini.
/// - Bagian tanpa data disembunyikan; nama provider tidak pernah ditampilkan.
class DetailScreen extends ConsumerStatefulWidget {
  const DetailScreen({
    super.key,
    required this.title,
    this.resumePosition = Duration.zero,
    this.resumeSeason,
    this.resumeEpisode,
    required this.onPlay,
    this.onDownload,
    this.onBack,
    this.onOpenTitle,
  });

  final Title title;
  final Duration resumePosition;

  /// Season/episode terakhir ditonton; detail memilih episode ini
  /// (bukan episode pertama) dan resume hanya berlaku untuknya.
  final int? resumeSeason;
  final int? resumeEpisode;
  final PlayCallback onPlay;
  final DownloadCallback? onDownload;
  final VoidCallback? onBack;
  final OpenTitleCallback? onOpenTitle;

  @override
  ConsumerState<DetailScreen> createState() => _DetailScreenState();
}

enum _DetailTab { episode, detail, similar }

class _DetailScreenState extends ConsumerState<DetailScreen> {
  TitleDetails? _details;
  bool _detailsLoading = true;
  String? _detailsError;

  String? _selectedAudioId;
  int? _selectedSeason;
  Episode? _selectedEpisode;

  List<Release> _releases = [];
  bool _streamsLoading = false;
  String? _streamsError;
  Release? _selectedRelease;

  List<Title> _similarTitles = [];
  bool _similarLoading = true;
  bool _isFavorite = false;
  bool _busy = false;
  bool _synopsisExpanded = false;
  Color? _ambientTint;
  String? _tintedImageUrl;
  _DetailTab _activeTab = _DetailTab.detail;

  /// Progres tonton per episode: "$season:$episode" -> rasio 0.0–1.0.
  Map<String, double> _episodeProgress = {};

  /// Entri riwayat tonton terbaru milik judul ini: "$season:$episode" -> entry.
  Map<String, WatchHistoryEntry> _historyByKey = {};

  Title get _title => _details?.title ?? widget.title;

  static Duration _resumeDurationForEntry(WatchHistoryEntry entry) {
    if (entry.completed || entry.progressSeconds < 5) return Duration.zero;
    final dur = entry.durationSeconds;
    if (dur != null && dur > 0 && entry.progressSeconds >= 0.9 * dur) {
      return Duration.zero;
    }
    return Duration(seconds: entry.progressSeconds);
  }

  /// Resume berlaku untuk film / episode terakhir ditonton — membaca dari
  /// riwayat lokal terlebih dahulu agar selalu sinkron setelah keluar dari
  /// pemutar maupun saat dibuka dari Beranda/Cari, dengan fallback ke
  /// [widget.resumePosition].
  Duration get _effectiveResumePosition {
    final key = _isSeries
        ? '${_selectedSeason ?? 0}:${_selectedEpisode?.number ?? 0}'
        : '0:0';
    final saved = _historyByKey[key];
    if (saved != null) {
      return _resumeDurationForEntry(saved);
    }
    if (widget.resumePosition <= Duration.zero) return Duration.zero;
    final resumeEpisode = widget.resumeEpisode;
    if (resumeEpisode == null) return widget.resumePosition;
    final matches =
        _selectedSeason == widget.resumeSeason &&
        _selectedEpisode?.number == resumeEpisode;
    return matches ? widget.resumePosition : Duration.zero;
  }

  bool get _isSeries => _title.mediaType == MediaType.series;

  @override
  void initState() {
    super.initState();
    _activeTab = widget.title.mediaType == MediaType.series
            ? _DetailTab.episode
            : _DetailTab.detail;
    _loadFavorite();
    _loadEpisodeProgress();
    _loadDetails(null);
    _scheduleTintExtraction(widget.title);
  }

  void _scheduleTintExtraction(Title title) {
    final url = (title.backdropUrl != null && title.backdropUrl!.isNotEmpty)
        ? title.backdropUrl
        : title.posterUrl;
    if (url == null || url.isEmpty || url == _tintedImageUrl) return;
    _tintedImageUrl = url;
    unawaited(() async {
      final headers = pilemImageHeaders(url, provider: title.provider);
      final tint = await extractDominantTint(
        NetworkImage(url, headers: headers),
      );
      if (!mounted || tint == null) return;
      setState(() => _ambientTint = tint);
    }());
  }

  Future<void> _loadFavorite() async {
    try {
      final fav = await ref
          .read(favoritesRepositoryProvider)
          .isFavorite(widget.title.provider, widget.title.subjectId);
      if (mounted) setState(() => _isFavorite = fav);
    } catch (_) {}
  }

  Future<void> _loadEpisodeProgress() async {
    try {
      final history = await ref
          .read(watchHistoryRepositoryProvider)
          .listHistory();
      if (!mounted) return;
      final map = <String, double>{};
      final byKey = <String, WatchHistoryEntry>{};
      for (final entry in history) {
        if (entry.provider != widget.title.provider) continue;
        if (entry.subjectId != widget.title.subjectId) continue;
        final key = '${entry.seasonNumber}:${entry.episodeNumber}';
        byKey[key] = entry;
        if (entry.durationSeconds == null || entry.durationSeconds! <= 0) {
          continue;
        }
        map[key] = entry.progressSeconds / entry.durationSeconds!;
      }
      setState(() {
        _episodeProgress = map;
        _historyByKey = byKey;
      });
    } catch (_) {}
  }

  Future<void> _loadSimilar() async {
    if (mounted) setState(() => _similarLoading = true);
    try {
      final catalog = ref.read(catalogServiceProvider);
      final target = _title;
      final similar = await catalog.getSimilarTitles(target, limit: 10);
      if (!mounted) return;
      setState(() {
        _similarTitles = similar;
        _similarLoading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _similarLoading = false);
    }
  }

  Future<void> _loadDetails(String? audioId) async {
    setState(() {
      _detailsLoading = true;
      _detailsError = null;
    });
    try {
      final details = await ref
          .read(catalogServiceProvider)
          .getTitleDetails(
            widget.title.provider,
            widget.title.subjectId,
            audioId: audioId,
          );
      if (!mounted) return;
      Season? firstSeason;
      Episode? firstEpisode;
      if (details.seasons.isNotEmpty) {
        firstSeason = details.seasons.first;
        if (firstSeason.episodes.isNotEmpty) {
          firstEpisode = firstSeason.episodes.first;
        }
        // Lanjut nonton serial: pilih season/episode terakhir ditonton
        // bila masih ada di katalog, bukan selalu episode pertama.
        final resumeSeason = widget.resumeSeason;
        final resumeEpisode = widget.resumeEpisode;
        if (resumeSeason != null && resumeEpisode != null) {
          for (final season in details.seasons) {
            if (season.number != resumeSeason) continue;
            for (final episode in season.episodes) {
              if (episode.number == resumeEpisode) {
                firstSeason = season;
                firstEpisode = episode;
              }
            }
          }
        }
      }
      final defaultAudio = details.audioTracks
          .where((t) => t.isDefault)
          .firstOrNull;
      final hasSeries =
          details.title.mediaType == MediaType.series ||
          details.seasons.isNotEmpty;
      setState(() {
        _details = details;
        _detailsLoading = false;
        _selectedAudioId =
            audioId ?? defaultAudio?.subjectId ?? details.title.subjectId;
        _selectedSeason = firstSeason?.number;
        _selectedEpisode = firstEpisode;
        _activeTab = hasSeries ? _DetailTab.episode : _DetailTab.detail;
      });
      _scheduleTintExtraction(details.title);
      unawaited(_loadSimilar());
      await _loadStreams();
    } on ProviderException catch (e) {
      if (!mounted) return;
      setState(() {
        _detailsLoading = false;
        _detailsError = e.userMessage;
      });
      unawaited(_loadSimilar());
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _detailsLoading = false;
        _detailsError = 'Detail belum bisa dimuat. Coba lagi sebentar lagi.';
      });
      unawaited(_loadSimilar());
    }
  }

  Future<void> _loadStreams({bool refresh = false}) async {
    setState(() {
      _streamsLoading = true;
      _streamsError = null;
    });
    try {
      final service = ref.read(catalogServiceProvider);
      final releases = refresh
          ? await service.refreshStreams(
              widget.title.provider,
              widget.title.subjectId,
              season: _isSeries ? _selectedSeason : null,
              episode: _isSeries ? _selectedEpisode?.number : null,
              audioId: _selectedAudioId,
            )
          : await service.getStreams(
              widget.title.provider,
              widget.title.subjectId,
              season: _isSeries ? _selectedSeason : null,
              episode: _isSeries ? _selectedEpisode?.number : null,
              audioId: _selectedAudioId,
            );
      if (!mounted) return;
      setState(() {
        _releases = releases;
        _streamsLoading = false;
        _selectedRelease = pickPreferredRelease(releases);
      });
    } on ProviderException catch (e) {
      if (!mounted) return;
      setState(() {
        _streamsLoading = false;
        _streamsError = e.userMessage;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _streamsLoading = false;
        _streamsError = 'Sumber putar belum tersedia untuk episode ini.';
      });
    }
  }

  // -- Aksi utama -------------------------------------------------------------

  Future<void> _toggleFavorite() async {
    final nowFav = await ref
        .read(favoritesRepositoryProvider)
        .toggleFavorite(
          provider: _title.provider,
          subjectId: _title.subjectId,
          title: _title.title,
          coverUrl: _title.posterUrl,
          mediaType: _title.mediaType,
          releaseYear: _title.releaseYear,
        );
    if (!mounted) return;
    setState(() => _isFavorite = nowFav);
    ref
        .read(toastProvider.notifier)
        .showSuccess(
          nowFav ? 'Masuk Watchlist' : 'Dihapus dari Watchlist',
          _title.title,
        );
  }

  Future<void> _shareTitle() async {
    final text = _title.releaseYear != null
        ? '${_title.title} (${_title.releaseYear}) — Pilem'
        : '${_title.title} — Pilem';
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } catch (_) {}
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showInfo('Siap dibagikan', 'Judul "${_title.title}" disalin.');
  }

  void _openTrailerInfo() {
    ref
        .read(toastProvider.notifier)
        .showInfo('Trailer', 'Trailer belum tersedia untuk judul ini.');
  }

  void _selectSeason(int seasonNumber) {
    final season = _details?.seasons
        .where((s) => s.number == seasonNumber)
        .firstOrNull;
    setState(() {
      _selectedSeason = seasonNumber;
      _selectedEpisode = season?.episodes.isNotEmpty == true
          ? season!.episodes.first
          : null;
    });
    unawaited(_loadStreams());
  }

  Future<void> _playEpisode(Episode episode) async {
    setState(() => _selectedEpisode = episode);
    await _loadStreams();
    if (!mounted) return;
    if (_selectedRelease != null) {
      await _play(_selectedRelease);
    }
  }

  Future<void> _downloadEpisode(Episode episode) async {
    setState(() => _selectedEpisode = episode);
    await _loadStreams();
    if (!mounted) return;
    if (_selectedRelease != null) {
      await _download(_selectedRelease);
    }
  }

  Future<List<SubtitleTrack>> _fetchDefaultSubtitles(Release release) async {
    if (release.provider == 'moviebox' &&
        (release.resourceId == null || release.resourceId!.isEmpty)) {
      return const [];
    }
    try {
      final raw = await ref
          .read(catalogServiceProvider)
          .getSubtitles(
            release.provider,
            widget.title.subjectId,
            release.resourceId ?? '',
            title: _title.title,
            releaseYear: _title.releaseYear,
            season:
                release.seasonNumber ?? (_isSeries ? _selectedSeason : null),
            episode:
                release.episodeNumber ??
                (_isSeries ? _selectedEpisode?.number : null),
          );
      return sortSubtitlesPreferIndonesian(raw);
    } catch (_) {
      return const [];
    }
  }

  /// Langsung putar dengan sumber terbaik (2 ketukan dari poster ke video).
  Future<void> _play([Release? release]) async {
    if (_busy) return;
    var target = release ?? _selectedRelease;
    if (target == null) {
      await _loadStreams(refresh: true);
      target = _selectedRelease;
    }
    if (target == null || !mounted) {
      if (mounted) {
        ref
            .read(toastProvider.notifier)
            .showWarning(
              'Belum bisa memutar',
              'Mencoba sumber lain tidak menemukan stream yang siap.',
            );
      }
      return;
    }

    setState(() => _busy = true);
    try {
      final source = await _buildPlaybackSource(
        target,
        resumePosition: _effectiveResumePosition,
      );
      if (!mounted || source == null) return;
      widget.onPlay(source);
    } on ProviderException catch (e) {
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .showError('Gagal memutar', e.userMessage);
    } catch (_) {
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .showError('Gagal memutar', 'Sumber sedang sibuk, coba lagi.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Bangun sumber putar final dari satu rilis (subtitle bawaan +
  /// resolve stream). Dipakai tombol Putar dan Nonton Bareng.
  Future<PlaybackSource?> _buildPlaybackSource(
    Release target, {
    required Duration resumePosition,
  }) async {
    final subtitles = await _fetchDefaultSubtitles(target);
    if (!mounted) return null;
      final preferredSub = subtitles.isNotEmpty ? subtitles.first : null;
      final resolved = await ref
          .read(catalogServiceProvider)
          .resolvePlaybackSource(
            target,
            quality: target.quality,
            subtitle: preferredSub,
          );
    if (!mounted) return null;
    return PlaybackSource(
          url: resolved.url,
          headers: resolved.headers,
          subtitles: subtitles.isNotEmpty ? subtitles : resolved.subtitles,
          selectedSubtitle: resolved.selectedSubtitle ?? preferredSub,
          maxHeight: resolved.maxHeight,
          isDash: resolved.isDash,
          title: resolved.title.subjectId.isNotEmpty ? resolved.title : _title,
          seasonNumber:
              resolved.seasonNumber ?? (_isSeries ? _selectedSeason : null),
          episodeNumber:
              resolved.episodeNumber ??
              (_isSeries ? _selectedEpisode?.number : null),
      resumePosition: resumePosition,
          availableReleases: _releases,
          activeRelease: target,
      );
  }

  /// Identitas film untuk ruangan Nonton Bareng (bukan alamat stream).
  WatchPartyMedia get _watchPartyMedia => WatchPartyMedia(
    title: _title.title,
    year: _title.releaseYear,
    kind: _isSeries ? 'series' : 'movie',
    season: _isSeries ? _selectedSeason : null,
    episode: _isSeries ? (_selectedEpisode?.number ?? 1) : null,
    posterUrl: _title.posterUrl,
    providerHint: _selectedRelease?.provider ?? _title.provider,
    subjectId: _title.subjectId,
    durationSec: _selectedEpisode?.durationSeconds ?? _title.durationSeconds,
  );

  /// Sumber putar host Nonton Bareng: sumber terbaik judul/episode ini,
  /// mulai dari posisi 0 supaya semua peserta mulai bersamaan.
  Future<PlaybackSource?> _resolveWatchPartySource() async {
    var target = _selectedRelease;
    if (target == null) {
      await _loadStreams(refresh: true);
      target = _selectedRelease;
    }
    if (target == null || !mounted) {
      if (mounted) {
        ref
            .read(toastProvider.notifier)
            .showWarning(
              'Belum bisa memutar',
              'Mencoba sumber lain tidak menemukan stream yang siap.',
            );
      }
      return null;
    }
    try {
      return await _buildPlaybackSource(target, resumePosition: Duration.zero);
    } on ProviderException catch (e) {
      if (mounted) {
        ref
            .read(toastProvider.notifier)
            .showError('Gagal memutar', e.userMessage);
      }
      return null;
    } catch (_) {
      if (mounted) {
      ref
          .read(toastProvider.notifier)
          .showError('Gagal memutar', 'Sumber sedang sibuk, coba lagi.');
      }
      return null;
    }
  }

  void _openWatchParty() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WatchPartyScreen(
          media: _watchPartyMedia,
          resolveHostSource: _resolveWatchPartySource,
        ),
      ),
    );
  }

  Future<void> _download([Release? release]) async {
    final target = release ?? _selectedRelease;
    if (target == null || _busy) return;
    final onDownload = widget.onDownload;
    if (onDownload == null) {
      ref
          .read(toastProvider.notifier)
          .showInfo('Unduhan', 'Unduhan dimulai di latar belakang.');
      return;
    }
    onDownload(target);
  }

  /// Tombol Nonton Bareng di bawah tombol Putar (preview tahap 1):
  /// buat ruangan untuk film ini atau gabung ruangan teman.
  Widget _buildWatchTogetherButton({required bool compact}) {
    return SizedBox(
      width: compact ? double.infinity : null,
      child: OutlinedButton.icon(
        key: const ValueKey('detail-watch-together-btn'),
        onPressed: _busy ? null : _openWatchParty,
        style: OutlinedButton.styleFrom(
          backgroundColor: PilemColors.accent.withValues(
            alpha: PilemColors.buttonBackgroundOpacity,
          ),
          foregroundColor: PilemColors.text,
          side: const BorderSide(color: PilemColors.accent),
          minimumSize: Size(compact ? double.infinity : 220, compact ? 50 : 48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
        ),
        icon: const Icon(Icons.groups_rounded, size: 21),
        label: const Text('Nonton Bareng'),
      ),
    );
  }

  // -- Build ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(watchHistoryVersionProvider, (prev, next) {
      if (prev != null && prev != next) {
        unawaited(_loadEpisodeProgress());
      }
    });
    final compact = isCompactLayout(context);
    if (_detailsLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_detailsError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.movie_filter_outlined,
                size: 48,
                color: PilemColors.textMuted2,
              ),
              const SizedBox(height: 14),
              Text(
                _detailsError!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 15,
                  color: PilemColors.textMuted,
                ),
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 10,
                children: [
                  ElevatedButton(
                    onPressed: () => _loadDetails(_selectedAudioId),
                    child: const Text('Coba Lagi'),
                  ),
                  if (widget.onBack != null)
                    OutlinedButton(
                      onPressed: widget.onBack,
                      child: const Text('Kembali'),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final title = _title;
    final backdropUrl =
        (title.backdropUrl != null && title.backdropUrl!.isNotEmpty)
        ? title.backdropUrl
        : title.posterUrl;
    final seasons = _details?.seasons ?? const <Season>[];
    final hasEpisodes = _isSeries && seasons.isNotEmpty;
    final tabs = <_DetailTab>[
      if (hasEpisodes) _DetailTab.episode,
      _DetailTab.detail,
      _DetailTab.similar,
    ];
    final currentTab = tabs.contains(_activeTab) ? _activeTab : tabs.first;

    final playLabel = _effectiveResumePosition > Duration.zero
        ? 'Lanjutkan'
        : (hasEpisodes
              ? 'Putar E${_selectedEpisode?.number ?? 1}'
              : 'Putar Film');

    final mainContent = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title.title,
          style: TextStyle(
            fontSize: compact ? 30 : 40,
            fontWeight: FontWeight.w900,
            height: 1.08,
            letterSpacing: -0.7,
            color: PilemColors.text,
            shadows: const [Shadow(color: Colors.black54, blurRadius: 18)],
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 7,
          runSpacing: 7,
          children: [
            if (title.imdbRating != null && title.imdbRating! > 0)
              _DetailChip(
                label: '★ ${title.imdbRating!.toStringAsFixed(1)}',
                textColor: PilemColors.warning,
              ),
            if (title.releaseYear != null)
              _DetailChip(label: '${title.releaseYear}'),
            if (title.durationSeconds != null && title.durationSeconds! > 0)
              _DetailChip(label: formatDuration(title.durationSeconds)),
            if (_selectedRelease != null &&
                _selectedRelease!.quality != ReleaseQuality.unknown)
              _DetailChip(
                label: _selectedRelease!.quality.label,
                textColor: PilemColors.accent,
                bgColor: PilemColors.accentSoft,
              ),
            for (final g in title.genres.take(2)) _DetailChip(label: g),
            if (title.country != null && title.country!.trim().isNotEmpty)
              _DetailChip(label: title.country!.trim()),
          ],
        ),
        const SizedBox(height: 18),
        if (compact) ...[
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: _busy || _streamsLoading ? null : () => _play(),
              style: ElevatedButton.styleFrom(
                backgroundColor: PilemColors.accent.withValues(
                  alpha: PilemColors.buttonBackgroundOpacity,
                ),
                foregroundColor: PilemColors.text,
                side: const BorderSide(color: PilemColors.accent),
                minimumSize: const Size(double.infinity, 52),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                textStyle: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
              icon: _busy || _streamsLoading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: PilemColors.text,
                      ),
                    )
                  : const Icon(Icons.play_arrow_rounded, size: 24),
              label: Text(_streamsLoading ? 'Menyiapkan…' : playLabel),
            ),
          ),
          const SizedBox(height: 10),
          _buildWatchTogetherButton(compact: true),
          const SizedBox(height: 6),
          const Text(
            'Ajak teman, filmnya jalan barengan',
            style: TextStyle(color: PilemColors.textMuted, fontSize: 12.5),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _MobileActionCard(
                  icon: _isFavorite
                      ? Icons.bookmark_rounded
                      : Icons.bookmark_outline_rounded,
                  label: 'Watchlist',
                  active: _isFavorite,
                  onTap: _toggleFavorite,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _MobileActionCard(
                  icon: Icons.download_rounded,
                  label: 'Unduh',
                  onTap: _selectedRelease == null ? null : () => _download(),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _MobileActionCard(
                  icon: Icons.share_outlined,
                  label: 'Bagikan',
                  onTap: _shareTitle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _MobileActionCard(
                  icon: Icons.smart_display_outlined,
                  label: 'Trailer',
                  onTap: _openTrailerInfo,
                ),
              ),
            ],
          ),
        ] else ...[
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              ElevatedButton.icon(
                onPressed: _busy || _streamsLoading ? null : () => _play(),
                style: ElevatedButton.styleFrom(
                  backgroundColor: PilemColors.accent.withValues(
                    alpha: PilemColors.buttonBackgroundOpacity,
                  ),
                  foregroundColor: PilemColors.text,
                  side: const BorderSide(color: PilemColors.accent),
                  minimumSize: const Size(164, 50),
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  textStyle: const TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                icon: _busy || _streamsLoading
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: PilemColors.onAccent,
                        ),
                      )
                    : const Icon(Icons.play_arrow_rounded, size: 22),
                label: Text(_streamsLoading ? 'Menyiapkan…' : playLabel),
              ),
              _buildWatchTogetherButton(compact: false),
              _DesktopActionPill(
                icon: _isFavorite
                    ? Icons.bookmark_rounded
                    : Icons.bookmark_outline_rounded,
                label: 'Watchlist',
                active: _isFavorite,
                onTap: _toggleFavorite,
              ),
              _DesktopActionPill(
                icon: Icons.download_rounded,
                label: 'Unduh',
                onTap: _selectedRelease == null ? null : () => _download(),
              ),
              _DesktopActionPill(
                icon: Icons.smart_display_outlined,
                label: 'Trailer',
                onTap: _openTrailerInfo,
              ),
              _DesktopActionPill(
                icon: Icons.share_outlined,
                label: 'Bagikan',
                onTap: _shareTitle,
              ),
            ],
          ),
        ],
        if (_streamsError != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: PilemColors.surfaceAlt,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: PilemColors.danger.withValues(alpha: 0.4),
              ),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.info_outline_rounded,
                  size: 18,
                  color: PilemColors.danger,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _streamsError!,
                    style: const TextStyle(
                      fontSize: 13,
                      color: PilemColors.textMuted,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => _loadStreams(refresh: true),
                  child: const Text('Coba lagi'),
                ),
              ],
            ),
          ),
        ],
        if (title.overview != null && title.overview!.trim().isNotEmpty) ...[
          const SizedBox(height: 18),
          Text(
            title.overview!.trim(),
            maxLines: _synopsisExpanded ? null : 3,
            overflow: _synopsisExpanded
                ? TextOverflow.visible
                : TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 14.5,
              height: 1.62,
              color: Color(0xFFC4D8CD),
            ),
          ),
          if (title.overview!.trim().length > 155)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () =>
                    setState(() => _synopsisExpanded = !_synopsisExpanded),
                style: TextButton.styleFrom(
                  foregroundColor: PilemColors.accent,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  _synopsisExpanded ? 'Ringkas' : 'Selengkapnya',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
        ],
        const SizedBox(height: 22),
        // Tab bar: Episode / Detail & Pemeran / Mirip Ini
        Container(
          width: double.infinity,
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: PilemColors.border)),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < tabs.length; i++) ...[
                  _DetailTabButton(
                    label: switch (tabs[i]) {
                      _DetailTab.episode => 'Episode',
                      _DetailTab.detail => 'Detail & Info',
                      _DetailTab.similar => 'Mirip Ini',
                    },
                    active: currentTab == tabs[i],
                    onTap: () => setState(() => _activeTab = tabs[i]),
                  ),
                  if (i < tabs.length - 1) const SizedBox(width: 24),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        if (currentTab == _DetailTab.episode)
          _buildEpisodesTab(seasons, compact)
        else if (currentTab == _DetailTab.detail)
          _buildInfoTab(title, compact: compact)
        else
          _buildSimilarTab(compact),
      ],
    );

    final hasRealBackdrop =
        title.backdropUrl != null && title.backdropUrl!.isNotEmpty;
    final tintColor = _ambientTint ?? PilemColors.accent;

    return Stack(
      children: [
        // Semburat gradasi warna dominan poster/backdrop (design (1).md §3.2).
        Positioned(
          top: compact ? 220 : 180,
          left: -140,
          right: -140,
          height: 520,
          child: IgnorePointer(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 500),
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: Alignment.topCenter,
                  radius: 0.92,
                  colors: [
                    tintColor.withValues(
                      alpha: _ambientTint != null ? 0.28 : 0.10,
                    ),
                    tintColor.withValues(alpha: 0.0),
                  ],
                ),
              ),
            ),
          ),
        ),
        SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Backdrop penuh 45-55% layar atas memudar halus ke #0A0F0D.
              // Tanpa backdrop: poster diperbesar + diburamkan.
              SizedBox(
                height: compact ? 420 : 370,
                width: double.infinity,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (backdropUrl != null && backdropUrl.isNotEmpty)
                      hasRealBackdrop
                          ? PilemNetworkImage(
                              url: backdropUrl,
                              title: title.title,
                              provider: title.provider,
                              fit: BoxFit.cover,
                              alignment: Alignment.topCenter,
                              showInitialsFallback: false,
                            )
                          : ClipRect(
                              child: ImageFiltered(
                                imageFilter: ui.ImageFilter.blur(
                                  sigmaX: 16,
                                  sigmaY: 16,
                                ),
                                child: Transform.scale(
                                  scale: 1.12,
                                  child: PilemNetworkImage(
                                    url: backdropUrl,
                                    title: title.title,
                                    provider: title.provider,
                                    fit: BoxFit.cover,
                                    showInitialsFallback: false,
                                  ),
                                ),
                              ),
                            ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          stops: const [0.0, 0.32, 0.68, 1.0],
                          colors: [
                            PilemColors.bg.withValues(alpha: 0.42),
                            Colors.transparent,
                            PilemColors.bg.withValues(alpha: 0.62),
                            PilemColors.bg,
                          ],
                        ),
                      ),
                    ),
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: SafeArea(
                        bottom: false,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            compact ? 16 : 32,
                            14,
                            compact ? 16 : 32,
                            0,
                          ),
                          child: Row(
                            children: [
                              if (widget.onBack != null)
                                PilemGlassIconButton(
                                  tooltip: 'Kembali',
                                  icon: Icons.chevron_left_rounded,
                                  onTap: widget.onBack!,
                                ),
                              const Spacer(),
                              PilemGlassIconButton(
                                tooltip: 'Bagikan',
                                icon: Icons.share_outlined,
                                onTap: _shareTitle,
                              ),
                              const SizedBox(width: 10),
                              PilemGlassIconButton(
                                tooltip: _isFavorite
                                    ? 'Hapus dari Watchlist'
                                    : 'Simpan ke Watchlist',
                                icon: _isFavorite
                                    ? Icons.bookmark_rounded
                                    : Icons.bookmark_outline_rounded,
                                active: _isFavorite,
                                onTap: _toggleFavorite,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Transform.translate(
                offset: Offset(0, compact ? -104 : -132),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: compact ? 20 : 36),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1260),
                      child: compact
                          ? mainContent
                          : Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(child: mainContent),
                                const SizedBox(width: 32),
                                SizedBox(
                                  width: 260,
                                  child: _DesktopPosterSidebar(
                                    title: title,
                                    qualityLabel:
                                        _selectedRelease?.quality.label,
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEpisodesTab(List<Season> seasons, bool compact) {
    final activeSeason = seasons.firstWhere(
      (s) => s.number == _selectedSeason,
      orElse: () => seasons.first,
    );
    final episodes = activeSeason.episodes;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (seasons.length > 1) ...[
          SizedBox(
            height: 36,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: seasons.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final s = seasons[index];
                final active = s.number == activeSeason.number;
                return Material(
                  color: active ? PilemColors.accent : PilemColors.surface,
                  borderRadius: BorderRadius.circular(999),
                  child: InkWell(
                    onTap: () => _selectSeason(s.number),
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 15,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: active
                              ? PilemColors.accent
                              : PilemColors.border,
                        ),
                      ),
                      child: Text(
                        s.name ??
                            (s.number == 0 ? 'Specials' : 'Musim ${s.number}'),
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: active
                              ? PilemColors.onAccent
                              : PilemColors.text,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 14),
        ],
        if (episodes.isEmpty)
          const Text(
            'Daftar episode belum tersedia.',
            style: TextStyle(fontSize: 13.5, color: PilemColors.textMuted),
          )
        else
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: compact ? 2 : 3,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
              childAspectRatio: compact ? 1.42 : 1.55,
            ),
            itemCount: episodes.length,
            itemBuilder: (context, index) {
              final ep = episodes[index];
              final isSelected = _selectedEpisode?.number == ep.number;
              final prog =
                  _episodeProgress['${activeSeason.number}:${ep.number}'];
              final epLabel = (ep.title != null && ep.title!.trim().isNotEmpty)
                  ? ep.title!.trim()
                  : 'Episode ${ep.number}';
              return Material(
                color: isSelected
                    ? const Color(0x8C103426)
                    : PilemColors.surface.withValues(alpha: 0.54),
                borderRadius: BorderRadius.circular(16),
                child: InkWell(
                  onTap: () => unawaited(_playEpisode(ep)),
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: isSelected
                            ? PilemColors.accent
                            : Colors.white.withValues(alpha: 0.10),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                PilemNetworkImage(
                                  url:
                                      ep.stillUrl ??
                                      _title.backdropUrl ??
                                      _title.posterUrl,
                                  title: _title.title,
                                  provider: _title.provider,
                                  alignment: Alignment.topCenter,
                                  showInitialsFallback: false,
                                ),
                                Container(
                                  color: Colors.black.withValues(alpha: 0.24),
                                ),
                                Center(
                                  child: Container(
                                    width: 32,
                                    height: 32,
                                    decoration: BoxDecoration(
                                      color: Colors.black.withValues(
                                        alpha: 0.48,
                                      ),
                                      shape: BoxShape.circle,
                                    ),
                                    child: const Icon(
                                      Icons.play_arrow_rounded,
                                      color: PilemColors.text,
                                      size: 20,
                                    ),
                                  ),
                                ),
                                Positioned(
                                  left: 7,
                                  bottom: 6,
                                  child: Text(
                                    'E${ep.number}',
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w800,
                                      color: PilemColors.text,
                                      shadows: [
                                        Shadow(
                                          color: Colors.black,
                                          blurRadius: 6,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                if (prog != null && prog > 0)
                                  Positioned(
                                    left: 0,
                                    right: 0,
                                    bottom: 0,
                                    child: LinearProgressIndicator(
                                      value: prog.clamp(0.0, 1.0),
                                      minHeight: 3,
                                      backgroundColor: Colors.white24,
                                      valueColor:
                                          const AlwaysStoppedAnimation<Color>(
                                            PilemColors.accent,
                                          ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    epLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: PilemColors.text,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    ep.durationSeconds != null &&
                                            ep.durationSeconds! > 0
                                        ? formatDuration(ep.durationSeconds)
                                        : 'Episode ${ep.number}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      color: PilemColors.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            InkWell(
                              onTap: () => unawaited(_downloadEpisode(ep)),
                              borderRadius: BorderRadius.circular(999),
                              child: Tooltip(
                                message: 'Unduh Episode ${ep.number}',
                                child: const Padding(
                                  padding: EdgeInsets.all(5),
                                  child: Icon(
                                    Icons.download_rounded,
                                    size: 18,
                                    color: Color(0xFFB9CEC2),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _buildInfoTab(Title title, {required bool compact}) {
    final facts = <(String, String)>[
      ('Jenis', title.mediaType.label),
      if (title.genres.isNotEmpty) ('Genre', title.genres.join(', ')),
      if (title.releaseYear != null) ('Tahun Rilis', '${title.releaseYear}'),
      if (title.country != null && title.country!.trim().isNotEmpty)
        ('Negara', title.country!.trim()),
      if (title.durationSeconds != null && title.durationSeconds! > 0)
        ('Durasi', formatDuration(title.durationSeconds)),
      if (_selectedRelease != null &&
          _selectedRelease!.quality != ReleaseQuality.unknown)
        ('Kualitas Tersedia', _selectedRelease!.quality.label),
      ('Sumber', 'Dipilih otomatis oleh Pilem'),
    ];

    final labelWidth = compact ? 124.0 : 172.0;

    return Container(
      key: const ValueKey('detail-info-card'),
      decoration: BoxDecoration(
        color: PilemColors.surfaceAlt,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: PilemColors.border),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Column(
        children: [
          for (var i = 0; i < facts.length; i++)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: i < facts.length - 1
                  ? const BoxDecoration(
                      border: Border(
                        bottom: BorderSide(color: PilemColors.border),
                      ),
                    )
                  : null,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: labelWidth,
                    child: Text(
                      facts[i].$1,
                      style: const TextStyle(
                        fontSize: 13.5,
                        color: PilemColors.textMuted,
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      facts[i].$2,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: facts[i].$1 == 'Sumber'
                            ? PilemColors.accent
                            : PilemColors.text,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSimilarTab(bool compact) {
    if (_similarLoading && _similarTitles.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 28),
        child: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(
              strokeWidth: 2.2,
              color: PilemColors.accent,
            ),
          ),
        ),
      );
    }
    if (_similarTitles.isEmpty) {
      return const Text(
        'Belum ada rekomendasi serupa saat ini.',
        style: TextStyle(fontSize: 13.5, color: PilemColors.textMuted),
      );
    }
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: compact ? 3 : 5,
        crossAxisSpacing: 12,
        mainAxisSpacing: 16,
        childAspectRatio: compact ? 0.50 : 0.54,
      ),
      itemCount: _similarTitles.length,
      itemBuilder: (context, index) {
        final item = _similarTitles[index];
        return PosterCard(
          title: item,
          onTap: () {
            if (widget.onOpenTitle != null) {
              widget.onOpenTitle!(item, Duration.zero);
            } else {
              ref
                  .read(detailSelectionProvider.notifier)
                  .open(item, Duration.zero);
            }
          },
        );
      },
    );
  }
}

class _DesktopPosterSidebar extends StatelessWidget {
  const _DesktopPosterSidebar({required this.title, this.qualityLabel});

  final Title title;
  final String? qualityLabel;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: PilemColors.surfaceAlt,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: PilemColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: 2 / 3,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: PilemNetworkImage(
                url: title.posterUrl,
                title: title.title,
                provider: title.provider,
              ),
            ),
          ),
          const SizedBox(height: 14),
          if (qualityLabel != null && qualityLabel!.isNotEmpty)
            _SidebarRow(label: 'Kualitas', value: qualityLabel!, accent: true),
          if (title.durationSeconds != null && title.durationSeconds! > 0)
            _SidebarRow(
              label: 'Durasi',
              value: formatDuration(title.durationSeconds),
            ),
          if (title.country != null && title.country!.trim().isNotEmpty)
            _SidebarRow(label: 'Negara', value: title.country!.trim()),
          const _SidebarRow(label: 'Sumber', value: 'Otomatis', accent: true),
        ],
      ),
    );
  }
}

class _SidebarRow extends StatelessWidget {
  const _SidebarRow({
    required this.label,
    required this.value,
    this.accent = false,
  });

  final String label;
  final String value;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 12.5,
              color: PilemColors.textMuted,
            ),
          ),
          const Spacer(),
          Text(
            value,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: accent ? PilemColors.accent : PilemColors.text,
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailChip extends StatelessWidget {
  const _DetailChip({
    required this.label,
    this.textColor = PilemColors.text,
    this.bgColor,
  });

  final String label;
  final Color textColor;
  final Color? bgColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      decoration: BoxDecoration(
        color: bgColor ?? Colors.white.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: textColor,
        ),
      ),
    );
  }
}

class _MobileActionCard extends StatelessWidget {
  const _MobileActionCard({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final fg = active ? PilemColors.accent : PilemColors.textMuted;
    return Material(
      color: active ? PilemColors.accentSoft : PilemColors.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: active
                  ? PilemColors.accent.withValues(alpha: 0.5)
                  : PilemColors.border,
            ),
          ),
          child: Column(
            children: [
              Icon(icon, size: 20, color: fg),
              const SizedBox(height: 5),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopActionPill extends StatelessWidget {
  const _DesktopActionPill({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final fg = active ? PilemColors.accent : PilemColors.text;
    return Material(
      color: active ? PilemColors.accentSoft : PilemColors.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          height: 50,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: active
                  ? PilemColors.accent.withValues(alpha: 0.5)
                  : PilemColors.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: fg),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DetailTabButton extends StatelessWidget {
  const _DetailTabButton({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: active ? PilemColors.accent : Colors.transparent,
              width: 2.5,
            ),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: active ? PilemColors.text : PilemColors.textMuted,
          ),
        ),
      ),
    );
  }
}
