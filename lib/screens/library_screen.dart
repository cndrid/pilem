import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' hide Title;

import '../app_shell.dart';
import '../data/app_database.dart' as app_db;
import '../data/repositories.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../services/download_service.dart';
import '../utils/platform_info.dart';
import '../widgets/pilem_glass.dart';
import '../widgets/poster_card.dart';

enum _LibraryTab { continueWatching, watchlist, downloads }

/// Layar Perpustakaan terpadu (`design (1).md` §5):
/// - Kapsul tab: **Lanjut Nonton / Watchlist / Unduhan** satu bahasa dengan
///   kapsul kategori Beranda.
/// - Lanjut Nonton: kartu kaca buram dengan gambar 16:9, bilah kemajuan
///   hijau zamrud, sisa waktu ("Sisa X menit"), dan tombol putar zamrud.
/// - Watchlist: grid poster overlay 2:3 seperti hasil Pencarian.
/// - Unduhan: kartu kaca dengan ukuran berkas, status, dan dialog konfirmasi
///   hapus kaca buram.
/// - Keadaan kosong tiap tab: logo Pilem redup + tombol "Jelajahi Beranda".
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({
    super.key,
    required this.onResumeHistory,
    required this.onOpenFavorite,
    required this.onPlayOffline,
    required this.onOpenSearch,
    this.onExploreHome,
  });

  final ValueChanged<app_db.WatchHistoryEntry> onResumeHistory;
  final ValueChanged<app_db.Favorite> onOpenFavorite;
  final PlayCallback onPlayOffline;
  final VoidCallback onOpenSearch;
  final VoidCallback? onExploreHome;

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  Future<_LibrarySnapshot>? _future;
  _LibraryTab _activeTab = _LibraryTab.continueWatching;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<_LibrarySnapshot> _load() async {
    final historyRepo = ref.read(watchHistoryRepositoryProvider);
    final favRepo = ref.read(favoritesRepositoryProvider);
    final results = await Future.wait([
      historyRepo.listContinueWatching(),
      favRepo.listFavorites(),
      historyRepo.listHistory(),
    ]);
    return _LibrarySnapshot(
      continueWatching: results[0] as List<app_db.ContinueWatchingEntry>,
      favorites: results[1] as List<app_db.Favorite>,
      history: results[2] as List<app_db.WatchHistoryEntry>,
    );
  }

  Future<void> _refresh() async {
    final next = _load();
    setState(() => _future = next);
    await next;
  }

  void _openContinue(app_db.ContinueWatchingEntry entry) {
    widget.onResumeHistory(
      app_db.WatchHistoryEntry(
        id: entry.id,
        provider: entry.provider,
        subjectId: entry.subjectId,
        title: entry.title,
        coverUrl: entry.coverUrl,
        mediaType: entry.mediaType,
        releaseYear: entry.releaseYear,
        seasonNumber: entry.seasonNumber,
        episodeNumber: entry.episodeNumber,
        progressSeconds: entry.progressSeconds,
        durationSeconds: entry.durationSeconds,
        completed: false,
        lastWatchedAt: entry.lastWatchedAt,
        createdAt: entry.lastWatchedAt,
        updatedAt: entry.lastWatchedAt,
      ),
    );
  }

  Future<void> _removeFavorite(app_db.Favorite fav) async {
    await ref
        .read(favoritesRepositoryProvider)
        .toggleFavorite(
          provider: fav.provider,
          subjectId: fav.subjectId,
          title: fav.title,
          coverUrl: fav.coverUrl,
          mediaType: MediaType.fromDbValue(fav.mediaType),
          releaseYear: fav.releaseYear,
        );
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showInfo('Watchlist diperbarui', '${fav.title} dihapus dari Watchlist.');
    unawaited(_refresh());
  }

  void _playDownload(app_db.Download item) {
    final path = item.destinationPath;
    if (path.isEmpty || !File(path).existsSync()) {
      ref.read(toastProvider.notifier).showWarning(
            'File tidak ditemukan',
            'File unduhan tidak lagi tersedia di penyimpanan.',
          );
      return;
    }
    widget.onPlayOffline(
      PlaybackSource(
        url: Uri.file(path).toString(),
        title: Title(
          provider: item.provider,
          subjectId: item.subjectId,
          mediaType: MediaType.movie,
          title: item.title,
        ),
      ),
    );
  }

  Future<void> _confirmDeleteDownload(app_db.Download item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Hapus unduhan?'),
        content: Text(
          'Hapus "${item.title}" dari daftar unduhan beserta berkasnya?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: PilemColors.danger,
              foregroundColor: PilemColors.text,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(downloadServiceProvider).deleteDownload(item.id);
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showInfo('Unduhan dihapus', item.title);
  }

  @override
  Widget build(BuildContext context) {
    final compact = isCompactLayout(context);
    final downloadsAsync = ref.watch(downloadsProvider);
    final downloads = downloadsAsync.maybeWhen(
      data: (list) => list,
      orElse: () => const <app_db.Download>[],
    );

    final horizontalPad = compact ? 18.0 : 36.0;
    final topPad = compact ? 14.0 : 28.0;
    final bottomPad = compact ? 116.0 : 48.0;
    final exploreAction = widget.onExploreHome ?? widget.onOpenSearch;

    return Material(
      color: PilemColors.bg,
      child: RefreshIndicator(
        color: PilemColors.accent,
        backgroundColor: PilemColors.surface,
        onRefresh: _refresh,
        child: FutureBuilder<_LibrarySnapshot>(
          future: _future,
          builder: (context, snapshot) {
            final data = snapshot.data;
            final continueList = data?.continueWatching ?? const [];
            final favorites = data?.favorites ?? const [];
            final history = data?.history ?? const [];

            return SafeArea(
              bottom: false,
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(
                  horizontalPad,
                  topPad,
                  horizontalPad,
                  bottomPad,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1180),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Perpustakaan',
                          style: TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4,
                            color: PilemColors.text,
                          ),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'Tontonan dan simpananmu, semua di sini',
                          style: TextStyle(
                            fontSize: 13.5,
                            color: PilemColors.textMuted,
                          ),
                        ),
                        const SizedBox(height: 18),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              _LibCapsule(
                                label: 'Lanjut Nonton',
                                count: continueList.length,
                                active:
                                    _activeTab == _LibraryTab.continueWatching,
                                onTap: () => setState(
                                  () =>
                                      _activeTab = _LibraryTab.continueWatching,
                                ),
                              ),
                              const SizedBox(width: 9),
                              _LibCapsule(
                                label: 'Watchlist',
                                count: favorites.length,
                                active: _activeTab == _LibraryTab.watchlist,
                                onTap: () => setState(
                                  () => _activeTab = _LibraryTab.watchlist,
                                ),
                              ),
                              const SizedBox(width: 9),
                              _LibCapsule(
                                label: 'Unduhan',
                                count: downloads.length,
                                active: _activeTab == _LibraryTab.downloads,
                                onTap: () => setState(
                                  () => _activeTab = _LibraryTab.downloads,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 20),
                        if (snapshot.connectionState ==
                                ConnectionState.waiting &&
                            data == null)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 48),
                            child: Center(
                              child: CircularProgressIndicator(
                                color: PilemColors.accent,
                              ),
                            ),
                          )
                        else
                          switch (_activeTab) {
                            _LibraryTab.continueWatching =>
                              _buildContinueTab(
                                continueList: continueList,
                                history: history,
                                compact: compact,
                                onExplore: exploreAction,
                              ),
                            _LibraryTab.watchlist => _buildWatchlistTab(
                              favorites: favorites,
                              compact: compact,
                              onExplore: exploreAction,
                            ),
                            _LibraryTab.downloads => _buildDownloadsTab(
                              downloads: downloads,
                              compact: compact,
                              onExplore: exploreAction,
                            ),
                          },
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildContinueTab({
    required List<app_db.ContinueWatchingEntry> continueList,
    required List<app_db.WatchHistoryEntry> history,
    required bool compact,
    required VoidCallback onExplore,
  }) {
    final completedHistory = history.where((h) => h.completed).take(10).toList();
    if (continueList.isEmpty && completedHistory.isEmpty) {
      return PilemEmptyState(
        title: 'Belum ada tontonan berjalan',
        subtitle:
            'Film dan episode yang belum selesai kamu tonton akan muncul di sini lengkap dengan sisa waktunya.',
        actionLabel: 'Jelajahi Beranda',
        onAction: onExplore,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (continueList.isNotEmpty)
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: compact ? 1 : 2,
              crossAxisSpacing: 14,
              mainAxisSpacing: 12,
              mainAxisExtent: 102,
            ),
            itemCount: continueList.length,
            itemBuilder: (context, index) {
              final entry = continueList[index];
              return _ContinueGlassCard(
                entry: entry,
                remainingText: _remainingLabel(entry),
                onTap: () => _openContinue(entry),
              );
            },
          ),
        if (completedHistory.isNotEmpty) ...[
          const SizedBox(height: 28),
          const Text(
            'Riwayat Tontonan',
            style: TextStyle(
              fontSize: 16.5,
              fontWeight: FontWeight.w800,
              color: PilemColors.text,
            ),
          ),
          const SizedBox(height: 12),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: compact ? 1 : 2,
              crossAxisSpacing: 14,
              mainAxisSpacing: 10,
              mainAxisExtent: 82,
            ),
            itemCount: completedHistory.length,
            itemBuilder: (context, index) {
              final entry = completedHistory[index];
              return _HistoryGlassTile(
                entry: entry,
                onTap: () => widget.onResumeHistory(entry),
              );
            },
          ),
        ],
      ],
    );
  }

  Widget _buildWatchlistTab({
    required List<app_db.Favorite> favorites,
    required bool compact,
    required VoidCallback onExplore,
  }) {
    if (favorites.isEmpty) {
      return PilemEmptyState(
        title: 'Watchlist masih kosong',
        subtitle:
            'Simpan film atau serial yang ingin kamu tonton nanti supaya cepat ditemukan kembali.',
        actionLabel: 'Jelajahi Beranda',
        onAction: onExplore,
      );
    }
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: compact ? 132 : 185,
        crossAxisSpacing: 12,
        mainAxisSpacing: 14,
        childAspectRatio: 2 / 3,
      ),
      itemCount: favorites.length,
      itemBuilder: (context, index) {
        final fav = favorites[index];
        final title = Title(
          provider: fav.provider,
          subjectId: fav.subjectId,
          mediaType: MediaType.fromDbValue(fav.mediaType),
          title: fav.title,
          posterUrl: fav.coverUrl,
          releaseYear: fav.releaseYear,
        );
        return PilemOverlayPosterCard(
          title: title,
          onTap: () => widget.onOpenFavorite(fav),
          trailingAction: Material(
            color: const Color(0xB3060C09),
            shape: const CircleBorder(),
            child: InkWell(
              onTap: () => unawaited(_removeFavorite(fav)),
              customBorder: const CircleBorder(),
              child: const Tooltip(
                message: 'Hapus dari Watchlist',
                child: Padding(
                  padding: EdgeInsets.all(5),
                  child: Icon(
                    Icons.bookmark_remove_outlined,
                    size: 15,
                    color: PilemColors.text,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildDownloadsTab({
    required List<app_db.Download> downloads,
    required bool compact,
    required VoidCallback onExplore,
  }) {
    if (downloads.isEmpty) {
      return PilemEmptyState(
        title: 'Belum ada unduhan',
        subtitle:
            'Film dan episode yang kamu unduh akan muncul di sini, siap ditonton tanpa internet.',
        actionLabel: 'Jelajahi Beranda',
        onAction: onExplore,
      );
    }
    return Column(
      children: [
        for (var i = 0; i < downloads.length; i++) ...[
          _DownloadTile(
            entry: downloads[i],
            onPlay: () => _playDownload(downloads[i]),
            onPauseResume: () {
              final item = downloads[i];
              final svc = ref.read(downloadServiceProvider);
              if (item.status == DownloadStatus.downloading) {
                unawaited(svc.pauseDownload(item.id));
              } else if (item.status == DownloadStatus.paused) {
                unawaited(svc.resumeDownload(item.id));
              } else if (item.status == DownloadStatus.failed) {
                unawaited(svc.retryDownload(item.id));
              }
            },
            onDelete: () => unawaited(_confirmDeleteDownload(downloads[i])),
          ),
          if (i < downloads.length - 1) const SizedBox(height: 12),
        ],
      ],
    );
  }

  String _remainingLabel(app_db.ContinueWatchingEntry entry) {
    final remaining = (entry.durationSeconds - entry.progressSeconds).clamp(
      0,
      entry.durationSeconds,
    );
    if (remaining >= 60) {
      return 'Sisa ${(remaining / 60).ceil()} menit';
    }
    return 'Sisa $remaining detik';
  }
}

class _LibrarySnapshot {
  const _LibrarySnapshot({
    required this.continueWatching,
    required this.favorites,
    required this.history,
  });

  final List<app_db.ContinueWatchingEntry> continueWatching;
  final List<app_db.Favorite> favorites;
  final List<app_db.WatchHistoryEntry> history;
}

class _LibCapsule extends StatelessWidget {
  const _LibCapsule({
    required this.label,
    required this.count,
    required this.active,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active ? PilemColors.accent.withValues(alpha: PilemColors.buttonBackgroundOpacity) : PilemColors.surface.withValues(alpha: PilemColors.buttonBackgroundOpacity),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active
                  ? PilemColors.accent
                  : Colors.white.withValues(alpha: 0.14),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: active ? PilemColors.onAccent : const Color(0xFFE6F2EA),
                ),
              ),
              if (count > 0) ...[
                const SizedBox(width: 7),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: active
                        ? PilemColors.onAccent.withValues(alpha: 0.16)
                        : Colors.white.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: active ? PilemColors.onAccent : PilemColors.text,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ContinueGlassCard extends StatelessWidget {
  const _ContinueGlassCard({
    required this.entry,
    required this.remainingText,
    required this.onTap,
  });

  final app_db.ContinueWatchingEntry entry;
  final String remainingText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final epLine = entry.seasonNumber > 0 && entry.episodeNumber > 0
        ? 'S${entry.seasonNumber} · Episode ${entry.episodeNumber}'
        : '${entry.releaseYear ?? MediaType.fromDbValue(entry.mediaType).label}';

    return Material(
      color: PilemColors.surface.withValues(alpha: 0.56),
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 128,
                  height: 76,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      PilemNetworkImage(
                        url: entry.coverUrl,
                        title: entry.title,
                        provider: entry.provider,
                        fit: BoxFit.cover,
                      ),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: LinearProgressIndicator(
                          value: entry.progressRatio.clamp(0.0, 1.0),
                          minHeight: 4,
                          backgroundColor: Colors.white24,
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            PilemColors.accent,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                        color: PilemColors.text,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      epLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: PilemColors.textMuted,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      remainingText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: PilemColors.accent,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Container(
                width: 38,
                height: 38,
                decoration: const BoxDecoration(
                  color: PilemColors.accent,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.play_arrow_rounded,
                  size: 22,
                  color: PilemColors.onAccent,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HistoryGlassTile extends StatelessWidget {
  const _HistoryGlassTile({required this.entry, required this.onTap});

  final app_db.WatchHistoryEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: PilemColors.surface.withValues(alpha: 0.46),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 44,
                  height: 62,
                  child: PilemNetworkImage(
                    url: entry.coverUrl,
                    title: entry.title,
                    provider: entry.provider,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: PilemColors.text,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Selesai ditonton${entry.releaseYear != null ? ' · ${entry.releaseYear}' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: PilemColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: PilemColors.textMuted2,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DownloadTile extends StatelessWidget {
  const _DownloadTile({
    required this.entry,
    required this.onPlay,
    required this.onPauseResume,
    required this.onDelete,
  });

  final app_db.Download entry;
  final VoidCallback onPlay;
  final VoidCallback onPauseResume;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final total = entry.totalBytes ?? 0;
    final ratio = total > 0
        ? (entry.downloadedBytes / total).clamp(0.0, 1.0)
        : (entry.status == DownloadStatus.completed ? 1.0 : entry.progress);
    final isDone = entry.status == DownloadStatus.completed;
    final statusText = switch (entry.status) {
      DownloadStatus.completed => 'Siap ditonton offline',
      DownloadStatus.downloading => 'Mengunduh ${(ratio * 100).round()}%',
      DownloadStatus.paused => 'Dijeda · ${(ratio * 100).round()}%',
      DownloadStatus.failed => 'Gagal · ketuk lanjutkan',
      DownloadStatus.queued => 'Menunggu antrean…',
      DownloadStatus.cancelled => 'Dibatalkan',
      _ => entry.status,
    };

    return Material(
      color: PilemColors.surface.withValues(alpha: 0.56),
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: isDone ? onPlay : onPauseResume,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: PilemColors.accentSoft,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  isDone ? Icons.play_arrow_rounded : Icons.download_rounded,
                  color: PilemColors.accent,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: PilemColors.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        if (entry.totalBytes != null)
                          formatFileSize(entry.totalBytes),
                        statusText,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: PilemColors.textMuted,
                      ),
                    ),
                    if (!isDone) ...[
                      const SizedBox(height: 7),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: ratio,
                          minHeight: 4,
                          backgroundColor: Colors.white12,
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            PilemColors.accent,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Hapus unduhan',
                onPressed: onDelete,
                icon: const Icon(
                  Icons.delete_outline_rounded,
                  size: 20,
                  color: PilemColors.danger,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
