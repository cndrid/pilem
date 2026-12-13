import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_shell.dart';
import '../data/app_database.dart' show WatchHistoryEntry;
import '../data/repositories.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../widgets/poster_card.dart';

/// Layar Riwayat (S06, alur F12/F13, PRD §5.5).
///
/// Daftar riwayat tontonan dari [WatchHistoryRepository.listHistory],
/// terakhir ditonton dulu. Tiap item menampilkan judul, tipe, tahun, bar
/// progres + persentase, dan waktu terakhir ditonton, plus tombol
/// "Lanjutkan" dan hapus.
///
/// Wiring integrasi (app_shell/main):
/// - [onResume]: dipanggil dengan entri riwayat saat pengguna menekan
///   "Lanjutkan". Integrasi membuka Detail judul lalu resume dari
///   `progressSeconds` (dan `seasonNumber`/`episodeNumber` untuk serial).
/// - [onBrowse]: dipanggil dari state kosong ("Cari Judul") untuk kembali
///   ke pencarian. Bila null, tombol state kosong tidak tampil.
class HistoryScreen extends ConsumerStatefulWidget {
  const HistoryScreen({super.key, this.onResume, this.onBrowse});

  /// Dipanggil saat pengguna menekan "Lanjutkan" pada satu entri.
  final ValueChanged<WatchHistoryEntry>? onResume;

  /// Dipanggil dari state kosong ("Cari Judul").
  final VoidCallback? onBrowse;

  @override
  ConsumerState<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends ConsumerState<HistoryScreen> {
  final _filterController = TextEditingController();
  String _filter = '';
  Future<List<WatchHistoryEntry>>? _future;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _filterController.dispose();
    super.dispose();
  }

  void _reload() {
    final repo = ref.read(watchHistoryRepositoryProvider);
    setState(() {
      _future = repo.listHistory(
        filter: _filter.isEmpty ? null : _filter,
      );
    });
  }

  Future<void> _deleteEntry(WatchHistoryEntry entry) async {
    await ref.read(watchHistoryRepositoryProvider).deleteEntry(entry.id);
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess('Riwayat dihapus', '"${entry.title}" dihapus dari riwayat.');
    _reload();
  }

  void _resume(WatchHistoryEntry entry) {
    if (widget.onResume != null) {
      widget.onResume!(entry);
      return;
    }
    // Belum di-wire ke Detail (langkah integrasi): beri tahu pengguna.
    ref
        .read(toastProvider.notifier)
        .showInfo('Lanjutkan', 'Membuka detail "${entry.title}" segera hadir.');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: PilemColors.bg,
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: pilemMaxContentWidth),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Riwayat',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: PilemColors.text,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Judul yang pernah ditonton, terakhir ditonton dulu.',
                  style: TextStyle(fontSize: 14, color: PilemColors.textMuted),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _filterController,
                  onChanged: (value) {
                    _filter = value.trim();
                    _reload();
                  },
                  textInputAction: TextInputAction.search,
                  style: const TextStyle(color: PilemColors.text),
                  decoration: InputDecoration(
                    hintText: 'Filter riwayat…',
                    prefixIcon: const Icon(
                      Icons.search,
                      color: PilemColors.textMuted,
                    ),
                    suffixIcon: _filter.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Bersihkan filter',
                            onPressed: () {
                              _filterController.clear();
                              _filter = '';
                              _reload();
                            },
                            icon: const Icon(
                              Icons.close,
                              color: PilemColors.textMuted,
                            ),
                          ),
                  ),
                ),
                const SizedBox(height: 16),
                Expanded(
                  child: FutureBuilder<List<WatchHistoryEntry>>(
                    future: _future,
                    builder: (context, snapshot) {
                      if (snapshot.connectionState == ConnectionState.waiting) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      if (snapshot.hasError) {
                        return _ErrorState(
                          message: 'Riwayat tidak bisa dimuat.',
                          onRetry: _reload,
                        );
                      }
                      final items =
                          snapshot.data ?? const <WatchHistoryEntry>[];
                      if (items.isEmpty) {
                        if (_filter.isNotEmpty) {
                          return _EmptyState(
                            icon: Icons.search_off_outlined,
                            title: 'Tidak ada riwayat yang cocok',
                            message:
                                'Coba kata kunci lain atau bersihkan filter.',
                            actionLabel: 'Bersihkan Filter',
                            onAction: () {
                              _filterController.clear();
                              _filter = '';
                              _reload();
                            },
                          );
                        }
                        return _EmptyState(
                          icon: Icons.history_outlined,
                          title: 'Belum ada riwayat tontonan',
                          message: 'Judul yang kamu tonton akan muncul di sini.',
                          actionLabel: widget.onBrowse == null
                              ? null
                              : 'Cari Judul',
                          onAction: widget.onBrowse,
                        );
                      }
                      return ListView.separated(
                        itemCount: items.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, index) {
                          final entry = items[index];
                          return _HistoryRow(
                            entry: entry,
                            onResume: () => _resume(entry),
                            onDelete: () => _deleteEntry(entry),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Satu baris riwayat (komponen 20: HistoryItem).
class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    required this.entry,
    required this.onResume,
    required this.onDelete,
  });

  final WatchHistoryEntry entry;
  final VoidCallback onResume;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final mediaType = MediaType.fromDbValue(entry.mediaType);
    final percent = _progressPercent(entry);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: PilemColors.surface,
        border: Border.all(color: PilemColors.border),
        borderRadius: BorderRadius.circular(PilemColors.radiusMd),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(PilemColors.radiusSm),
            child: SizedBox(
              width: 48,
              height: 72,
              child: PilemNetworkImage(
                url: entry.coverUrl,
                title: entry.title,
                provider: entry.provider,
                showInitialsFallback: false,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        entry.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: PilemColors.text,
                        ),
                      ),
                    ),
                    if (entry.completed) ...[
                      const SizedBox(width: 8),
                      _Pill(label: 'Selesai', color: PilemColors.success),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  _metaLine(entry, mediaType),
                  style: const TextStyle(
                    fontSize: 12,
                    color: PilemColors.textMuted,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(
                          PilemColors.radiusSm,
                        ),
                        child: LinearProgressIndicator(
                          value: percent == null ? 0 : percent / 100,
                          minHeight: 4,
                          backgroundColor: PilemColors.border,
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            PilemColors.accent,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      percent == null
                          ? 'Progres tidak diketahui'
                          : '$percent%',
                      style: const TextStyle(
                        fontSize: 12,
                        color: PilemColors.textMuted,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Terakhir ditonton ${_relativeTime(entry.lastWatchedAt)}'
                  '${entry.lastStreamFilename == null ? '' : ' • ${entry.lastStreamFilename}'}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: PilemColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ElevatedButton(
                onPressed: onResume,
                child: const Text('Lanjutkan'),
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: onDelete,
                icon: const Icon(
                  Icons.delete_outline,
                  size: 18,
                  color: PilemColors.danger,
                ),
                label: const Text(
                  'Hapus',
                  style: TextStyle(color: PilemColors.danger),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _metaLine(WatchHistoryEntry entry, MediaType mediaType) {
    final parts = <String>[mediaType.label];
    if (entry.releaseYear != null) parts.add('${entry.releaseYear}');
    if (mediaType == MediaType.series &&
        (entry.seasonNumber > 0 || entry.episodeNumber > 0)) {
      parts.add(
        'Season ${entry.seasonNumber} • Episode ${entry.episodeNumber}',
      );
    }
    parts.add(providerDisplayName(entry.provider));
    return parts.join(' • ');
  }
}

/// Persentase progres (0–100), null bila durasi tidak diketahui.
int? _progressPercent(WatchHistoryEntry entry) {
  final duration = entry.durationSeconds;
  if (duration == null || duration <= 0) return null;
  if (entry.completed) return 100;
  return ((entry.progressSeconds / duration) * 100).clamp(0, 100).round();
}

/// Lencana kecil (pill) — mis. "Selesai".
class _Pill extends StatelessWidget {
  const _Pill({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: PilemColors.surfaceRaised,
        border: Border.all(color: PilemColors.border),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

/// State kosong (komponen 18: EmptyState).
class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 48, color: PilemColors.textMuted),
          const SizedBox(height: 16),
          Text(
            title,
            style: const TextStyle(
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
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 24),
            ElevatedButton(onPressed: onAction, child: Text(actionLabel!)),
          ],
        ],
      ),
    );
  }
}

/// State error (komponen 18: ErrorState).
class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.warning_amber_outlined,
            size: 48,
            color: PilemColors.danger,
          ),
          const SizedBox(height: 16),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 14, color: PilemColors.text),
          ),
          const SizedBox(height: 24),
          ElevatedButton(onPressed: onRetry, child: const Text('Coba Lagi')),
        ],
      ),
    );
  }
}

/// Waktu relatif Bahasa Indonesia dari epoch ms.
String _relativeTime(int epochMs) {
  final at = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final diff = DateTime.now().difference(at);
  if (diff.inMinutes < 1) return 'baru saja';
  if (diff.inMinutes < 60) return '${diff.inMinutes} menit lalu';
  if (diff.inHours < 24) return '${diff.inHours} jam lalu';
  if (diff.inDays < 7) return '${diff.inDays} hari lalu';
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'Mei', 'Jun',
    'Jul', 'Agu', 'Sep', 'Okt', 'Nov', 'Des',
  ];
  return '${at.day} ${months[at.month - 1]} ${at.year}';
}
