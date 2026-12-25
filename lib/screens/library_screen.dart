import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_shell.dart';
import '../data/app_database.dart' as app_db;
import '../data/repositories.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../services/download_service.dart';
import '../utils/platform_info.dart';
import '../widgets/poster_card.dart';

/// Layar Perpustakaan terpadu (`design.md`):
/// mengumpulkan **Lanjut Nonton**, **Watchlist Saya** (Favorit),
/// **Unduhan**, dan **Riwayat** dalam satu tab.
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({
    super.key,
    required this.onResumeHistory,
    required this.onOpenFavorite,
    required this.onPlayOffline,
    required this.onOpenSearch,
  });

  final ValueChanged<app_db.WatchHistoryEntry> onResumeHistory;
  final ValueChanged<app_db.Favorite> onOpenFavorite;
  final PlayCallback onPlayOffline;
  final VoidCallback onOpenSearch;

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  Future<_LibrarySnapshot>? _future;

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
      historyRepo.listHistory(),
      favRepo.listFavorites(),
    ]);
    return _LibrarySnapshot(
      continueWatching: results[0] as List<app_db.ContinueWatchingEntry>,
      history: results[1] as List<app_db.WatchHistoryEntry>,
      favorites: results[2] as List<app_db.Favorite>,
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
        titleId: entry.titleId,
        episodeId: entry.episodeId,
        title: entry.title,
        coverUrl: entry.coverUrl,
        mediaType: entry.mediaType,
        releaseYear: entry.releaseYear,
        seasonNumber: entry.seasonNumber,
        episodeNumber: entry.episodeNumber,
        progressSeconds: entry.progressSeconds,
        durationSeconds: entry.durationSeconds,
        completed: false,
        lastStreamFilename: entry.lastStreamFilename,
        lastWatchedAt: entry.lastWatchedAt,
        createdAt: entry.lastWatchedAt,
        updatedAt: entry.lastWatchedAt,
      ),
    );
  }

  Future<void> _removeFavorite(app_db.Favorite fav) async {
    await ref.read(favoritesRepositoryProvider).toggleFavorite(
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

  @override
  Widget build(BuildContext context) {
    final compact = isCompactLayout(context);
    final downloadsAsync = ref.watch(downloadsProvider);
    final downloads = downloadsAsync.maybeWhen(
      data: (list) => list,
      orElse: () => const <app_db.Download>[],
    );

    final horizontalPad = compact ? 20.0 : 36.0;
    final topPad = compact ? 16.0 : 28.0;
    final bottomPad = compact ? 110.0 : 48.0;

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

          final sections = [
            _LibrarySection(
              title: 'Lanjut Nonton',
              emptyMessage:
                  'Judul yang kamu tonton sebagian akan muncul otomatis di sini.',
              children: [
                for (final entry in continueList)
                  _LibraryItemTile(
                    posterUrl: entry.coverUrl,
                    provider: entry.provider,
                    title: entry.title,
                    subtitle: _continueSubtitle(entry),
                    progress: entry.progressRatio,
                    onTap: () => _openContinue(entry),
                  ),
              ],
            ),
            _LibrarySection(
              title: 'Watchlist Saya',
              actionLabel: 'Tambah',
              onAction: widget.onOpenSearch,
              emptyMessage:
                  'Belum ada judul tersimpan. Ketuk tombol + di poster untuk menambahkan.',
              children: [
                for (final fav in favorites)
                  _LibraryItemTile(
                    posterUrl: fav.coverUrl,
                    provider: fav.provider,
                    title: fav.title,
                    subtitle: [
                      if (fav.releaseYear != null) '${fav.releaseYear}',
                      MediaType.fromDbValue(fav.mediaType).label,
                    ].join(' · '),
                    trailing: IconButton(
                      tooltip: 'Hapus dari Watchlist',
                      onPressed: () => unawaited(_removeFavorite(fav)),
                      icon: const Icon(
                        Icons.bookmark_remove_outlined,
                        size: 19,
                        color: PilemColors.textMuted,
                      ),
                    ),
                    onTap: () => widget.onOpenFavorite(fav),
                  ),
              ],
            ),
            _LibrarySection(
              title: 'Unduhan',
              emptyMessage: 'Belum ada film atau episode yang diunduh.',
              children: [
                for (final item in downloads)
                  _DownloadTile(
                    entry: item,
                    onPlay: () => _playDownload(item),
                    onPauseResume: () {
                      final svc = ref.read(downloadServiceProvider);
                      if (item.status == DownloadStatus.downloading) {
                        unawaited(svc.pauseDownload(item.id));
                      } else if (item.status == DownloadStatus.paused) {
                        unawaited(svc.resumeDownload(item.id));
                      } else if (item.status == DownloadStatus.failed) {
                        unawaited(svc.retryDownload(item.id));
                      }
                    },
                    onDelete: () => unawaited(
                      ref.read(downloadServiceProvider).deleteDownload(item.id),
                    ),
                  ),
              ],
            ),
            _LibrarySection(
              title: 'Riwayat',
              emptyMessage: 'Riwayat tontonan kamu masih kosong.',
              children: [
                for (final entry in history.take(12))
                  _LibraryItemTile(
                    posterUrl: entry.coverUrl,
                    provider: entry.provider,
                    title: entry.title,
                    subtitle: entry.completed
                        ? 'Selesai ditonton${entry.releaseYear != null ? ' · ${entry.releaseYear}' : ''}'
                        : 'Terakhir di ${formatPosition(entry.progressSeconds)}${entry.releaseYear != null ? ' · ${entry.releaseYear}' : ''}',
                    onTap: () => widget.onResumeHistory(entry),
                  ),
              ],
            ),
          ];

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
                  constraints: const BoxConstraints(maxWidth: 1280),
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
                        'Semua yang pernah kamu sentuh, di satu tempat.',
                        style: TextStyle(
                          fontSize: 13.5,
                          color: PilemColors.textMuted,
                        ),
                      ),
                      const SizedBox(height: 24),
                      if (snapshot.connectionState == ConnectionState.waiting &&
                          data == null)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 48),
                          child: Center(child: CircularProgressIndicator()),
                        )
                      else if (!compact)
                        Column(
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(child: sections[0]),
                                const SizedBox(width: 24),
                                Expanded(child: sections[1]),
                              ],
                            ),
                            const SizedBox(height: 28),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(child: sections[2]),
                                const SizedBox(width: 24),
                                Expanded(child: sections[3]),
                              ],
                            ),
                          ],
                        )
                      else
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var i = 0; i < sections.length; i++) ...[
                              sections[i],
                              if (i < sections.length - 1)
                                const SizedBox(height: 26),
                            ],
                          ],
                        ),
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

  String _continueSubtitle(app_db.ContinueWatchingEntry entry) {
    final remaining = (entry.durationSeconds - entry.progressSeconds).clamp(
      0,
      entry.durationSeconds,
    );
    final leftLabel = remaining >= 60
        ? '${(remaining / 60).ceil()} mnt lagi'
        : '$remaining dtk lagi';
    if (entry.seasonNumber > 0 && entry.episodeNumber > 0) {
      return 'S${entry.seasonNumber} E${entry.episodeNumber} · $leftLabel';
    }
    return '${entry.releaseYear ?? 'Film'} · $leftLabel';
  }
}

class _LibrarySnapshot {
  const _LibrarySnapshot({
    required this.continueWatching,
    required this.history,
    required this.favorites,
  });

  final List<app_db.ContinueWatchingEntry> continueWatching;
  final List<app_db.WatchHistoryEntry> history;
  final List<app_db.Favorite> favorites;
}

class _LibrarySection extends StatelessWidget {
  const _LibrarySection({
    required this.title,
    required this.emptyMessage,
    required this.children,
    this.actionLabel,
    this.onAction,
  });

  final String title;
  final String emptyMessage;
  final List<Widget> children;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
                color: PilemColors.text,
              ),
            ),
            const Spacer(),
            if (actionLabel != null && onAction != null)
              TextButton(
                onPressed: onAction,
                style: TextButton.styleFrom(
                  foregroundColor: PilemColors.accent,
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: Text(
                  actionLabel!,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (children.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: PilemColors.surfaceAlt,
              borderRadius: BorderRadius.circular(PilemColors.radiusMd),
              border: Border.all(color: PilemColors.border),
            ),
            child: Text(
              emptyMessage,
              style: const TextStyle(
                fontSize: 13,
                color: PilemColors.textMuted,
                height: 1.5,
              ),
            ),
          )
        else
          Column(
            children: [
              for (var i = 0; i < children.length; i++) ...[
                children[i],
                if (i < children.length - 1) const SizedBox(height: 10),
              ],
            ],
          ),
      ],
    );
  }
}

class _LibraryItemTile extends StatelessWidget {
  const _LibraryItemTile({
    required this.posterUrl,
    required this.provider,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.progress,
    this.trailing,
  });

  final String? posterUrl;
  final String provider;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final double? progress;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: PilemColors.surfaceAlt,
      borderRadius: BorderRadius.circular(PilemColors.radiusMd),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(PilemColors.radiusMd),
        hoverColor: PilemColors.surface,
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(PilemColors.radiusMd),
            border: Border.all(color: PilemColors.border),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(9),
                child: SizedBox(
                  width: 50,
                  height: 72,
                  child: PilemNetworkImage(
                    url: posterUrl,
                    title: title,
                    provider: provider,
                    showInitialsFallback: false,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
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
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: PilemColors.textMuted,
                      ),
                    ),
                    if (progress != null) ...[
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: progress!.clamp(0.0, 1.0),
                          minHeight: 5,
                          backgroundColor: Colors.white.withValues(alpha: 0.14),
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            PilemColors.accent,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              trailing ??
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
      color: PilemColors.surfaceAlt,
      borderRadius: BorderRadius.circular(PilemColors.radiusMd),
      child: InkWell(
        onTap: isDone ? onPlay : onPauseResume,
        borderRadius: BorderRadius.circular(PilemColors.radiusMd),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(PilemColors.radiusMd),
            border: Border.all(color: PilemColors.border),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: PilemColors.accentSoft,
                  borderRadius: BorderRadius.circular(11),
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
                        fontSize: 14,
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
                        fontSize: 12,
                        color: PilemColors.textMuted,
                      ),
                    ),
                    if (!isDone) ...[
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: ratio,
                          minHeight: 5,
                          backgroundColor: Colors.white.withValues(alpha: 0.14),
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            PilemColors.accent,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (!isDone)
                IconButton(
                  tooltip: entry.status == DownloadStatus.downloading
                      ? 'Jeda'
                      : 'Lanjutkan',
                  onPressed: onPauseResume,
                  icon: Icon(
                    entry.status == DownloadStatus.downloading
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    size: 20,
                    color: PilemColors.accent,
                  ),
                ),
              IconButton(
                tooltip: 'Hapus unduhan',
                onPressed: onDelete,
                icon: const Icon(
                  Icons.delete_outline_rounded,
                  size: 19,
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
