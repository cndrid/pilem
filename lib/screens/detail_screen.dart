import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_shell.dart';
import '../data/fake_catalog_service.dart';
import '../data/repositories.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../services/provider_helpers.dart';
import '../widgets/pilem_motion.dart';
import '../widgets/poster_card.dart';

/// Detail Judul (S04/S05/S13/S14/S15, recon + PRD §5.2).
///
/// Menerima [Title] lewat constructor, memuat [TitleDetails] via
/// [CatalogService]. Serial: pemilih bahasa/dub → season → episode
/// (Season 0 = Specials), lencana progres per episode dari riwayat.
///
/// - Putar → resolve via `catalogService.resolvePlaybackSource`, lalu
///   teruskan [PlaybackSource] ke [onPlay] (integrasi → pemutar internal).
/// - Unduh → [onDownload] (bila null: toast info).
/// - Favorit → toggle via [FavoritesRepository] + toast.
/// - Refresh → `refreshStreams` (ambil token CDN baru).
/// - Pemilih resolusi (S14): dialog bila >1 kualitas, bila 1 langsung pakai.
/// - Pemilih subtitle (S15): dialog sebelum Putar bila ada subtitle;
///   gagal muat → lanjut tanpa subtitle + toast.
/// - Episode tanpa stream → pesan jelas, bukan crash.
class DetailScreen extends ConsumerStatefulWidget {
  const DetailScreen({
    super.key,
    required this.title,
    this.resumePosition = Duration.zero,
    required this.onPlay,
    this.onDownload,
    this.onBack,
  });

  /// Judul yang dibuka (dari kartu hasil / deck / favorit).
  final Title title;

  /// Posisi lanjut-menonton (dari deck Riwayat).
  final Duration resumePosition;

  /// Putar sumber final (integrasi → pemutar internal).
  final PlayCallback onPlay;

  /// Unduh rilis terpilih (integrasi → manajer unduhan).
  final DownloadCallback? onDownload;

  /// Tombol "Kembali" (error state). Bila null, tombol disembunyikan.
  final VoidCallback? onBack;

  @override
  ConsumerState<DetailScreen> createState() => _DetailScreenState();
}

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

  bool _isFavorite = false;
  bool _busy = false;

  /// Progres tonton per episode: "$season:$episode" → rasio 0.0–1.0.
  Map<String, double> _episodeProgress = {};

  Title get _title => _details?.title ?? widget.title;
  bool get _isSeries => _title.mediaType == MediaType.series;

  @override
  void initState() {
    super.initState();
    _loadFavorite();
    _loadEpisodeProgress();
    _loadDetails(null);
  }

  Future<void> _loadFavorite() async {
    final fav = await ref
        .read(favoritesRepositoryProvider)
        .isFavorite(widget.title.provider, widget.title.subjectId);
    if (mounted) setState(() => _isFavorite = fav);
  }

  Future<void> _loadEpisodeProgress() async {
    final history = await ref
        .read(watchHistoryRepositoryProvider)
        .listHistory();
    if (!mounted) return;
    final map = <String, double>{};
    for (final entry in history) {
      if (entry.provider != widget.title.provider) continue;
      if (entry.subjectId != widget.title.subjectId) continue;
      if (entry.durationSeconds == null || entry.durationSeconds! <= 0) {
        continue;
      }
      map['${entry.seasonNumber}:${entry.episodeNumber}'] =
          entry.progressSeconds / entry.durationSeconds!;
    }
    setState(() => _episodeProgress = map);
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
      }
      final defaultAudio = details.audioTracks
          .where((t) => t.isDefault)
          .firstOrNull;
      setState(() {
        _details = details;
        _detailsLoading = false;
        _selectedAudioId =
            audioId ?? defaultAudio?.subjectId ?? details.title.subjectId;
        _selectedSeason = firstSeason?.number;
        _selectedEpisode = firstEpisode;
      });
      await _loadStreams();
    } on ProviderException catch (e) {
      if (!mounted) return;
      setState(() {
        _detailsLoading = false;
        _detailsError = e.userMessage;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _detailsLoading = false;
        _detailsError = 'Detail tidak bisa dimuat. Provider sedang sibuk.';
      });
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
        _streamsError = 'Daftar stream tidak bisa dimuat.';
      });
    }
  }

  Future<void> _refreshStreams() async {
    await _loadStreams(refresh: true);
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showInfo('Stream disegarkan', 'Daftar stream diambil ulang.');
  }

  // -- Favorit ---------------------------------------------------------------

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
          nowFav ? 'Ditambahkan ke Favorit' : 'Dihapus dari Favorit',
          _title.title,
        );
  }

  // -- Pilihan season / episode / audio --------------------------------------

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
    _loadStreams();
  }

  void _selectEpisode(Episode episode) {
    setState(() => _selectedEpisode = episode);
    _loadStreams();
  }

  void _selectAudio(String audioId) {
    setState(() => _selectedAudioId = audioId);
    _loadDetails(audioId);
  }

  // -- Dialog sinopsis (S13) -------------------------------------------------

  void _showSynopsis({Episode? episode}) {
    final isEpisode = episode != null;
    final text = isEpisode
        ? episode.overview
        : _title.overview;
    showDialog<void>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text(
            isEpisode
                ? 'Episode ${episode.number}'
                    '${episode.title != null ? ' — ${episode.title}' : ''}'
                : _title.title,
          ),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Text(
                text?.isNotEmpty == true
                    ? text!
                    : 'Sinopsis belum tersedia untuk judul ini.',
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.6,
                  color: PilemColors.text,
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Tutup'),
            ),
          ],
        );
      },
    );
  }

  // -- Pemilih resolusi (S14) ------------------------------------------------

  /// Kualitas berbeda yang tersedia pada daftar stream saat ini.
  List<ReleaseQuality> get _availableQualities {
    final seen = <ReleaseQuality>{};
    for (final release in _releases) {
      if (release.quality != ReleaseQuality.unknown &&
          release.quality != ReleaseQuality.multi) {
        seen.add(release.quality);
      }
    }
    return seen.toList();
  }

  /// Bila >1 kualitas: dialog pilihan. Bila 1: langsung pakai rilis itu.
  /// Mengembalikan rilis terpilih, atau null bila dibatalkan.
  Future<Release?> _pickRelease(Release preferred) async {
    final qualities = _availableQualities;
    if (qualities.length <= 1) return preferred;
    final isMovieBox = preferred.provider == 'moviebox';
    final orderedQualities = isMovieBox && qualities.contains(ReleaseQuality.p480)
        ? [
            ReleaseQuality.p480,
            ...qualities.where((q) => q != ReleaseQuality.p480),
          ]
        : qualities;
    final chosen = await showDialog<ReleaseQuality>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Pilih Kualitas'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: orderedQualities.map((quality) {
                final match = _releases.firstWhere(
                  (r) => r.quality == quality,
                  orElse: () => preferred,
                );
                final baseInfo = match.isDash
                    ? '${formatFileSize(match.sizeBytes)} • DASH'
                    : formatFileSize(match.sizeBytes);
                final vipNote = !isMovieBox
                    ? null
                    : quality == ReleaseQuality.p480
                    ? 'Full (Non-VIP)'
                    : (quality == ReleaseQuality.fourK ||
                              quality == ReleaseQuality.p1080 ||
                              quality == ReleaseQuality.p720)
                    ? 'Preview 15 mnt (Non-VIP)'
                    : null;
                final subtitleText = vipNote == null
                    ? baseInfo
                    : '$baseInfo • $vipNote';
                return ListTile(
                  title: Text(
                    quality.label,
                    style: const TextStyle(color: PilemColors.text),
                  ),
                  subtitle: Text(
                    subtitleText,
                    style: const TextStyle(color: PilemColors.textMuted),
                  ),
                  trailing: quality == preferred.quality
                      ? const Icon(Icons.check, color: PilemColors.accent)
                      : null,
                  onTap: () => Navigator.of(context).pop(quality),
                );
              }).toList(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Batal'),
            ),
          ],
        );
      },
    );
    if (chosen == null) return null;
    return _releases.firstWhere(
      (r) => r.quality == chosen,
      orElse: () => preferred,
    );
  }

  // -- Pemilih subtitle (S15) ------------------------------------------------

  /// Muat subtitle untuk rilis; dialog bila ada. Gagal muat → null +
  /// toast, pemutaran tetap jalan tanpa subtitle.
  Future<({List<SubtitleTrack> all, SubtitleTrack? picked})> _pickSubtitle(
    Release release,
  ) async {
    if (release.provider == 'moviebox' &&
        (release.resourceId == null || release.resourceId!.isEmpty)) {
      return (all: const <SubtitleTrack>[], picked: null);
    }
    List<SubtitleTrack> subtitles;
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
      subtitles = sortSubtitlesPreferIndonesian(raw);
    } on ProviderException {
      if (!mounted) return (all: const <SubtitleTrack>[], picked: null);
      ref
          .read(toastProvider.notifier)
          .showWarning(
            'Subtitle tidak bisa dimuat',
            'Memutar tanpa subtitle.',
          );
      return (all: const <SubtitleTrack>[], picked: null);
    } catch (_) {
      if (!mounted) return (all: const <SubtitleTrack>[], picked: null);
      ref
          .read(toastProvider.notifier)
          .showWarning(
            'Subtitle tidak bisa dimuat',
            'Memutar tanpa subtitle.',
          );
      return (all: const <SubtitleTrack>[], picked: null);
    }
    if (subtitles.isEmpty || !mounted) {
      return (all: const <SubtitleTrack>[], picked: null);
    }
    final fromMovieBox = release.provider == '4khdhub';
    final picked = await showDialog<SubtitleTrack?>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Pilih Subtitle'),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  title: const Text(
                    'Tanpa Subtitle',
                    style: TextStyle(color: PilemColors.text),
                  ),
                  onTap: () => Navigator.of(context).pop(null),
                ),
                for (final track in subtitles)
                  ListTile(
                    title: Text(
                      track.name,
                      style: const TextStyle(color: PilemColors.text),
                    ),
                    subtitle: _subtitleTileMeta(track, fromMovieBox),
                    onTap: () => Navigator.of(context).pop(track),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(null),
              child: const Text('Tanpa Subtitle'),
            ),
          ],
        );
      },
    );
    return (all: subtitles, picked: picked);
  }

  Widget? _subtitleTileMeta(SubtitleTrack track, bool fromMovieBox) {
    final parts = <String>[
      if (track.format != SubtitleFormat.unknown)
        track.format.name.toUpperCase(),
      if (fromMovieBox) 'Dari MovieBox',
    ];
    if (parts.isEmpty) return null;
    return Text(
      parts.join(' • '),
      style: const TextStyle(color: PilemColors.textMuted),
    );
  }

  // -- Putar / Unduh ----------------------------------------------------------

  Future<void> _play([Release? release]) async {
    final target = release ?? _selectedRelease;
    if (target == null || _busy) return;
    setState(() => _busy = true);
    try {
      final picked = release ?? await _pickRelease(target);
      if (picked == null || !mounted) return;
      final subResult = await _pickSubtitle(picked);
      if (!mounted) return;
      final resolved = await ref
          .read(catalogServiceProvider)
          .resolvePlaybackSource(
            picked,
            quality: picked.quality,
            subtitle: subResult.picked,
          );
      if (!mounted) return;
      widget.onPlay(
        PlaybackSource(
          url: resolved.url,
          headers: resolved.headers,
          subtitles: subResult.all.isNotEmpty
              ? subResult.all
              : resolved.subtitles,
          selectedSubtitle: resolved.selectedSubtitle,
          maxHeight: resolved.maxHeight,
          isDash: resolved.isDash,
          title: resolved.title.subjectId.isNotEmpty ? resolved.title : _title,
          seasonNumber:
              resolved.seasonNumber ?? (_isSeries ? _selectedSeason : null),
          episodeNumber:
              resolved.episodeNumber ??
              (_isSeries ? _selectedEpisode?.number : null),
          resumePosition: widget.resumePosition,
          availableReleases: _releases,
          activeRelease: picked,
        ),
      );
    } on ProviderException catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).showError('Gagal memutar', e.userMessage);
    } catch (_) {
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .showError('Gagal memutar', 'Provider sedang sibuk, coba lagi.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _download([Release? release]) async {
    final target = release ?? _selectedRelease;
    if (target == null || _busy) return;
    final onDownload = widget.onDownload;
    if (onDownload == null) {
      ref
          .read(toastProvider.notifier)
          .showInfo('Unduhan', 'Manajer unduhan segera hadir di M0.');
      return;
    }
    setState(() => _busy = true);
    try {
      final picked = release ?? await _pickRelease(target);
      if (picked == null || !mounted) return;
      onDownload(picked);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // -- Build -----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    if (_detailsLoading) {
      return const _DetailLoading();
    }
    if (_detailsError != null) {
      return _DetailError(
        message: _detailsError!,
        title: widget.title,
        onRetry: () => _loadDetails(_selectedAudioId),
        onBack: widget.onBack,
      );
    }
    final title = _title;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 48),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: pilemMaxContentWidth),
          child: SizedBox(
            width: double.infinity,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.onBack != null) ...[
                TextButton.icon(
                  onPressed: widget.onBack,
                  style: TextButton.styleFrom(
                    foregroundColor: PilemColors.textMuted2,
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                  ),
                  icon: const Icon(Icons.chevron_left, size: 18),
                  label: const Text('Kembali ke Beranda'),
                ),
                const SizedBox(height: 16),
              ],
              _DetailHeader(
                title: title,
                onShowSynopsis: () => _showSynopsis(),
              ),
              const SizedBox(height: 24),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  ElevatedButton.icon(
                    onPressed: _busy || _selectedRelease == null
                        ? null
                        : () => _play(),
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                    ),
                    icon: const Icon(Icons.play_arrow, size: 20),
                    label: Text(
                      widget.resumePosition > Duration.zero
                          ? 'Lanjutkan'
                          : 'Putar',
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy || _selectedRelease == null
                        ? null
                        : () => _download(),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                    ),
                    icon: const Icon(Icons.download_outlined, size: 18),
                    label: const Text('Unduh'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _toggleFavorite,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      foregroundColor: _isFavorite
                          ? PilemColors.accent
                          : PilemColors.text,
                      side: BorderSide(
                        color: _isFavorite
                            ? PilemColors.accent
                            : PilemColors.border,
                      ),
                    ),
                    icon: Icon(
                      _isFavorite ? Icons.favorite : Icons.favorite_outline,
                      size: 18,
                      color: _isFavorite
                          ? PilemColors.accent
                          : PilemColors.text,
                    ),
                    label: Text(_isFavorite ? 'Favorit' : 'Tambah Favorit'),
                  ),
                  TextButton.icon(
                    onPressed: _refreshStreams,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                    ),
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Muat Ulang Stream'),
                  ),
                ],
              ),
              if (_isSeries) ...[
                const SizedBox(height: 28),
                _SeriesPickers(
                  details: _details!,
                  selectedAudioId: _selectedAudioId,
                  selectedSeason: _selectedSeason,
                  selectedEpisode: _selectedEpisode,
                  episodeProgress: _episodeProgress,
                  onSelectAudio: _selectAudio,
                  onSelectSeason: _selectSeason,
                  onSelectEpisode: _selectEpisode,
                  onShowEpisodeSynopsis: _showSynopsis,
                ),
              ],
              const SizedBox(height: 28),
              _StreamsSection(
                releases: _releases,
                loading: _streamsLoading,
                error: _streamsError,
                selectedRelease: _selectedRelease,
                busy: _busy,
                onSelect: (release) =>
                    setState(() => _selectedRelease = release),
                onPlay: _play,
                onDownload: _download,
                onRefresh: _refreshStreams,
                episodeLabel: _isSeries && _selectedEpisode != null
                    ? 'Season ${_selectedSeason ?? 1} Episode ${_selectedEpisode!.number}'
                    : null,
              ),
            ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Header detail: poster besar + judul, tahun, durasi, rating, genre,
/// lencana kualitas, sinopsis terpotong + "Selengkapnya".
class _DetailHeader extends StatelessWidget {
  const _DetailHeader({required this.title, required this.onShowSynopsis});

  final Title title;
  final VoidCallback onShowSynopsis;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 640;
    final poster = Container(
      width: compact ? 116 : 240,
      height: compact ? 174 : 360,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(PilemColors.radiusMd),
        border: Border.all(color: PilemColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: PilemNetworkImage(
        url: title.posterUrl,
        title: title.title,
        provider: title.provider,
      ),
    );
    final infoColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title.title,
          style: TextStyle(
            fontSize: compact ? 20 : 28,
            fontWeight: FontWeight.w700,
            height: 1.2,
            color: PilemColors.text,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 6,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.star,
                  size: 16,
                  color: PilemColors.warning,
                ),
                const SizedBox(width: 4),
                Text(
                  '${formatRating(title.imdbRating)} / 10',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: PilemColors.warning,
                  ),
                ),
              ],
            ),
            if (title.releaseYear != null)
              Text(
                '${title.releaseYear}',
                style: const TextStyle(
                  fontSize: 15,
                  color: PilemColors.textMuted2,
                ),
              ),
            if (title.durationSeconds != null)
              Text(
                formatDuration(title.durationSeconds),
                style: const TextStyle(
                  fontSize: 15,
                  color: PilemColors.textMuted2,
                ),
              ),
            Text(
              title.mediaType.label,
              style: const TextStyle(
                fontSize: 15,
                color: PilemColors.textMuted2,
              ),
            ),
            if (title.seasonCount != null)
              Text(
                '${title.seasonCount} Season',
                style: const TextStyle(
                  fontSize: 15,
                  color: PilemColors.textMuted2,
                ),
              ),
            QualityBadge(
              label: providerDisplayName(title.provider),
              accent: true,
            ),
          ],
        ),
        if (title.genres.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            title.genres.join(' · '),
            style: const TextStyle(
              fontSize: 14,
              color: PilemColors.textMuted,
            ),
          ),
        ],
        if (title.qualityBadges.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: title.qualityBadges
                .map((badge) => QualityBadge(label: badge))
                .toList(),
          ),
        ],
        if (!compact) ...[
          const SizedBox(height: 16),
          Text(
            title.overview ?? 'Sinopsis belum tersedia untuk judul ini.',
            style: const TextStyle(
              fontSize: 15,
              height: 1.5,
              color: PilemColors.textMuted2,
            ),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 6),
          TextButton(
            onPressed: onShowSynopsis,
            style: TextButton.styleFrom(
              foregroundColor: PilemColors.accent,
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 4),
            ),
            child: const Text('Selengkapnya'),
          ),
        ],
      ],
    );

    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              poster,
              const SizedBox(width: 14),
              Expanded(child: infoColumn),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            title.overview ?? 'Sinopsis belum tersedia untuk judul ini.',
            style: const TextStyle(
              fontSize: 14,
              height: 1.5,
              color: PilemColors.textMuted2,
            ),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 4),
          TextButton(
            onPressed: onShowSynopsis,
            style: TextButton.styleFrom(
              foregroundColor: PilemColors.accent,
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 4),
            ),
            child: const Text('Selengkapnya'),
          ),
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        poster,
        const SizedBox(width: 24),
        Expanded(child: infoColumn),
      ],
    );
  }
}

/// Pemilih serial: bahasa/dub → season → episode (+ progres per episode).
class _SeriesPickers extends StatelessWidget {
  const _SeriesPickers({
    required this.details,
    required this.selectedAudioId,
    required this.selectedSeason,
    required this.selectedEpisode,
    required this.episodeProgress,
    required this.onSelectAudio,
    required this.onSelectSeason,
    required this.onSelectEpisode,
    required this.onShowEpisodeSynopsis,
  });

  final TitleDetails details;
  final String? selectedAudioId;
  final int? selectedSeason;
  final Episode? selectedEpisode;
  final Map<String, double> episodeProgress;
  final ValueChanged<String> onSelectAudio;
  final ValueChanged<int> onSelectSeason;
  final ValueChanged<Episode> onSelectEpisode;
  final void Function({Episode? episode}) onShowEpisodeSynopsis;

  @override
  Widget build(BuildContext context) {
    final seasons = details.seasons;
    final currentSeason = seasons
        .where((s) => s.number == selectedSeason)
        .firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (details.audioTracks.length > 1)
          Row(
            children: [
              const Text(
                'Bahasa',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: PilemColors.text,
                ),
              ),
              const SizedBox(width: 12),
              DropdownButton<String>(
                value: selectedAudioId,
                items: details.audioTracks
                    .map(
                      (track) => DropdownMenuItem<String>(
                        value: track.subjectId,
                        child: Text(track.label),
                      ),
                    )
                    .toList(),
                onChanged: (value) {
                  if (value != null) onSelectAudio(value);
                },
              ),
            ],
          ),
        const SizedBox(height: 12),
        Row(
          children: [
            const Text(
              'Season',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: PilemColors.text,
              ),
            ),
            const SizedBox(width: 12),
            DropdownButton<int>(
              value: selectedSeason,
              items: seasons
                  .map(
                    (season) => DropdownMenuItem<int>(
                      value: season.number,
                      child: Text(season.label),
                    ),
                  )
                  .toList(),
              onChanged: (value) {
                if (value != null) onSelectSeason(value);
              },
            ),
            if (currentSeason != null) ...[
              const SizedBox(width: 12),
              Text(
                '${currentSeason.episodes.length} episode',
                style: const TextStyle(
                  fontSize: 14,
                  color: PilemColors.textMuted,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        if (currentSeason == null)
          const Text(
            'Serial ini belum punya daftar season.',
            style: TextStyle(fontSize: 14, color: PilemColors.textMuted),
          )
        else if (currentSeason.episodes.isEmpty)
          const Text(
            'Belum ada episode di season ini.',
            style: TextStyle(fontSize: 14, color: PilemColors.textMuted),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: currentSeason.episodes.map((episode) {
              final selected = episode.number == selectedEpisode?.number;
              final progress =
                  episodeProgress['${currentSeason.number}:${episode.number}'];
              final subLabel = progress != null
                  ? 'Lanjut ${(progress * 100).round()}%'
                  : (selected ? 'Dipilih' : null);
              return Material(
                color: selected ? PilemColors.accent : PilemColors.surface,
                borderRadius: BorderRadius.circular(PilemColors.radiusMd),
                child: InkWell(
                  onTap: () => onSelectEpisode(episode),
                  onLongPress: episode.overview == null
                      ? null
                      : () => onShowEpisodeSynopsis(episode: episode),
                  borderRadius: BorderRadius.circular(PilemColors.radiusMd),
                  child: Container(
                    constraints: const BoxConstraints(
                      minWidth: 96,
                      minHeight: 44,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(PilemColors.radiusMd),
                      border: Border.all(
                        color: selected
                            ? Colors.transparent
                            : PilemColors.border,
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Episode ${episode.number}',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: PilemColors.text,
                          ),
                        ),
                        if (subLabel != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            subLabel,
                            style: TextStyle(
                              fontSize: 11,
                              color: selected
                                  ? Colors.white.withValues(alpha: 0.85)
                                  : PilemColors.textMuted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
      ],
    );
  }
}

/// Tabel stream: tiap rilis (kualitas, codec, ukuran) + aksi Putar/Unduh.
class _StreamsSection extends StatelessWidget {
  const _StreamsSection({
    required this.releases,
    required this.loading,
    required this.error,
    required this.selectedRelease,
    required this.busy,
    required this.onSelect,
    required this.onPlay,
    required this.onDownload,
    required this.onRefresh,
    this.episodeLabel,
  });

  final List<Release> releases;
  final bool loading;
  final String? error;
  final Release? selectedRelease;
  final bool busy;
  final ValueChanged<Release> onSelect;
  final void Function([Release? release]) onPlay;
  final void Function([Release? release]) onDownload;
  final VoidCallback onRefresh;
  final String? episodeLabel;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              episodeLabel == null
                  ? 'Stream'
                  : 'Stream — $episodeLabel',
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: PilemColors.text,
              ),
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Segarkan'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (loading)
          ...List.generate(
            3,
            (_) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Container(
                height: 48,
                decoration: BoxDecoration(
                  color: PilemColors.surfaceRaised,
                  borderRadius: BorderRadius.circular(PilemColors.radiusMd),
                ),
              ),
            ),
          )
        else if (error != null)
          _StreamsMessage(
            icon: Icons.warning_amber_outlined,
            title: 'Daftar stream tidak bisa dimuat',
            message: error!,
            actions: [
              ElevatedButton(
                onPressed: onRefresh,
                child: const Text('Segarkan'),
              ),
            ],
          )
        else if (releases.isEmpty)
          _StreamsMessage(
            icon: Icons.inbox_outlined,
            title: 'Belum ada stream untuk episode ini.',
            message: 'Coba segarkan daftar stream untuk memuat ulang.',
            actions: [
              ElevatedButton(
                onPressed: onRefresh,
                child: const Text('Segarkan'),
              ),
            ],
          )
        else
          Container(
            decoration: BoxDecoration(
              color: PilemColors.surface,
              borderRadius: BorderRadius.circular(PilemColors.radiusMd),
              border: Border.all(color: PilemColors.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: const BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: PilemColors.border),
                    ),
                  ),
                  child: const Row(
                    children: [
                      SizedBox(
                        width: 72,
                        child: Text(
                          'KUALITAS',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.6,
                            color: PilemColors.textMuted,
                          ),
                        ),
                      ),
                      SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'RILIS & UKURAN',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.6,
                            color: PilemColors.textMuted,
                          ),
                        ),
                      ),
                      Text(
                        'AKSI',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.6,
                          color: PilemColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                for (var i = 0; i < releases.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _StreamRow(
                    release: releases[i],
                    selected: releases[i] == selectedRelease,
                    busy: busy,
                    onSelect: () => onSelect(releases[i]),
                    onPlay: () => onPlay(releases[i]),
                    onDownload: () => onDownload(releases[i]),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

/// Pesan kosong/error di seksi stream (bukan layar blank).
class _StreamsMessage extends StatelessWidget {
  const _StreamsMessage({
    required this.icon,
    required this.title,
    required this.message,
    required this.actions,
  });

  final IconData icon;
  final String title;
  final String message;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: PilemColors.surface,
        borderRadius: BorderRadius.circular(PilemColors.radiusMd),
        border: Border.all(color: PilemColors.border),
      ),
      child: Column(
        children: [
          Icon(icon, size: 40, color: PilemColors.textMuted),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: PilemColors.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 14, color: PilemColors.textMuted),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: actions,
          ),
        ],
      ),
    );
  }
}

/// Satu baris stream.
class _StreamRow extends StatelessWidget {
  const _StreamRow({
    required this.release,
    required this.selected,
    required this.busy,
    required this.onSelect,
    required this.onPlay,
    required this.onDownload,
  });

  final Release release;
  final bool selected;
  final bool busy;
  final VoidCallback onSelect;
  final VoidCallback onPlay;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 640;
    return InkWell(
      onTap: onSelect,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: selected ? PilemColors.surfaceRaised : Colors.transparent,
          border: Border(
            left: BorderSide(
              color: selected ? PilemColors.accent : Colors.transparent,
              width: 3,
            ),
          ),
        ),
        child: compact
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        height: 24,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: PilemColors.surfaceRaised,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: PilemColors.border),
                        ),
                        child: Text(
                          release.quality.label,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: PilemColors.text,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          release.filename,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: PilemColors.text,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          [
                            if (release.codec != null) release.codec!,
                            formatFileSize(release.sizeBytes),
                            if (release.isDash) 'DASH',
                          ].join(' • '),
                          style: const TextStyle(
                            fontSize: 12,
                            color: PilemColors.textMuted,
                          ),
                        ),
                      ),
                      PilemBounceTap(
                        onTap: busy ? null : onPlay,
                        child: ElevatedButton(
                          onPressed: busy ? null : onPlay,
                          style: ElevatedButton.styleFrom(
                            minimumSize: const Size(0, 34),
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          child: const Text('Putar'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      PilemBounceTap(
                        onTap: busy ? null : onDownload,
                        child: OutlinedButton(
                          onPressed: busy ? null : onDownload,
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 34),
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          child: const Text('Unduh'),
                        ),
                      ),
                    ],
                  ),
                ],
              )
            : Row(
                children: [
                  Container(
                    height: 24,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: PilemColors.surfaceRaised,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: PilemColors.border),
                    ),
                    child: Text(
                      release.quality.label,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: PilemColors.text,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          release.filename,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: PilemColors.text,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          [
                            if (release.codec != null) release.codec!,
                            formatFileSize(release.sizeBytes),
                            if (release.isDash) 'DASH',
                          ].join(' • '),
                          style: const TextStyle(
                            fontSize: 12,
                            color: PilemColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  ElevatedButton(
                    onPressed: busy ? null : onPlay,
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size(0, 32),
                    ),
                    child: const Text('Putar'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: busy ? null : onDownload,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 32),
                    ),
                    child: const Text('Unduh'),
                  ),
                ],
              ),
      ),
    );
  }
}

/// Skeleton saat detail dimuat.
class _DetailLoading extends StatelessWidget {
  const _DetailLoading();

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 200,
                height: 300,
                decoration: BoxDecoration(
                  color: PilemColors.surfaceRaised,
                  borderRadius: BorderRadius.circular(PilemColors.radiusMd),
                ),
              ),
              const SizedBox(width: 24),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      height: 32,
                      width: 320,
                      color: PilemColors.surfaceRaised,
                    ),
                    const SizedBox(height: 12),
                    Container(
                      height: 16,
                      width: 200,
                      color: PilemColors.surfaceRaised,
                    ),
                    const SizedBox(height: 16),
                    Container(
                      height: 16,
                      width: double.infinity,
                      color: PilemColors.surfaceRaised,
                    ),
                    const SizedBox(height: 8),
                    Container(
                      height: 16,
                      width: double.infinity,
                      color: PilemColors.surfaceRaised,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          const Text(
            'Memuat detail…',
            style: TextStyle(fontSize: 14, color: PilemColors.textMuted),
          ),
        ],
      ),
    );
  }
}

/// Error saat detail gagal dimuat (fallback: data kartu tetap tampil).
class _DetailError extends StatelessWidget {
  const _DetailError({
    required this.message,
    required this.title,
    required this.onRetry,
    this.onBack,
  });

  final String message;
  final Title title;
  final VoidCallback onRetry;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.warning_amber_outlined,
              size: 48,
              color: PilemColors.danger,
            ),
            const SizedBox(height: 16),
            const Text(
              'Detail tidak bisa dimuat',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: PilemColors.text,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 14, color: PilemColors.textMuted),
            ),
            const SizedBox(height: 8),
            Text(
              title.title,
              style: const TextStyle(fontSize: 14, color: PilemColors.text),
            ),
            const SizedBox(height: 24),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ElevatedButton(
                  onPressed: onRetry,
                  child: const Text('Coba Lagi'),
                ),
                if (onBack != null) ...[
                  const SizedBox(width: 12),
                  OutlinedButton(
                    onPressed: onBack,
                    child: const Text('Kembali'),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
