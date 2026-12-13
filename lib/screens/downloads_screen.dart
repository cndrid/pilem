/// Manajer Unduhan (layar S21, PRD §5.4).
///
/// Daftar unduhan + progres (persen, ukuran, kecepatan, ETA) + aksi per
/// item: Jeda / Lanjutkan / Batal / Hapus / Buka Folder + "Coba lagi"
/// untuk yang gagal. Pengguna tetap bisa menjelajah selagi unduhan
/// berjalan: layanan unduhan independen dari layar ini (progres di-push
/// lewat [DownloadService.progressStream], daftar di-refresh berkala).
///
/// Unduhan yang tertunda dari sesi sebelumnya (status `downloading`/
/// `paused` saat aplikasi mati) ditawarkan untuk dilanjutkan — tidak
/// auto-lanjut diam-diam (PRD §8).
library;
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../app_shell.dart';
import '../data/app_database.dart';
import '../data/repositories.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../services/download_service.dart';
import '../utils/platform_info.dart';

/// Layar Manajer Unduhan (S21).
class DownloadsScreen extends ConsumerStatefulWidget {
  const DownloadsScreen({super.key, this.onPlayOffline});

  /// Dipanggil saat tombol "Putar Offline" ditekan pada layar mobile/Android.
  final ValueChanged<PlaybackSource>? onPlayOffline;

  @override
  ConsumerState<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends ConsumerState<DownloadsScreen> {
  Timer? _refreshTimer;
  StreamSubscription<DownloadProgress>? _progressSub;

  /// Progres langsung per id tugas (kecepatan + ETA yang tidak ada di DB).
  final Map<int, DownloadProgress> _live = {};

  /// Unduhan tertunda dari sesi sebelumnya (ditawarkan, bukan auto-lanjut).
  List<Download> _pending = [];
  bool _pendingChecked = false;
  bool _pendingDismissed = false;

  @override
  void initState() {
    super.initState();
    final service = ref.read(downloadServiceProvider);
    _progressSub = service.progressStream.listen((progress) {
      if (!mounted) return;
      setState(() => _live[progress.id] = progress);
    });
    _refreshTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) ref.invalidate(downloadsProvider);
    });
    service.listPendingDownloads().then((pending) {
      if (!mounted) return;
      setState(() {
        _pending = pending;
        _pendingChecked = true;
      });
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _progressSub?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    ref.invalidate(downloadsProvider);
  }

  void _showError(String message) {
    ref.read(toastProvider.notifier).showError('Unduhan', message);
  }

  Future<void> _pause(Download task) async {
    try {
      await ref.read(downloadServiceProvider).pauseDownload(task.id);
      await _refresh();
    } on ProviderException catch (e) {
      _showError(e.userMessage);
    } catch (_) {
      _showError('Gagal menjeda unduhan. Coba lagi.');
    }
  }

  Future<void> _resume(Download task) async {
    try {
      await ref.read(downloadServiceProvider).resumeDownload(task.id);
      await _refresh();
    } on ProviderException catch (e) {
      _showError(e.userMessage);
    } catch (_) {
      _showError('Gagal melanjutkan unduhan. Coba lagi.');
    }
  }

  Future<void> _retry(Download task) async {
    try {
      await ref.read(downloadServiceProvider).retryDownload(task.id);
      await _refresh();
    } on ProviderException catch (e) {
      _showError(e.userMessage);
    } catch (_) {
      _showError('Gagal mencoba ulang unduhan. Coba lagi.');
    }
  }

  Future<void> _cancel(Download task) async {
    final deleteFile = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Batalkan unduhan?'),
        content: Text(
          'Unduhan "${task.title}" akan dibatalkan. File parsial yang '
          'sudah terunduh bisa disimpan untuk dilanjutkan nanti, atau '
          'dihapus.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Simpan parsial'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Hapus file parsial'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Kembali'),
          ),
        ],
      ),
    );
    if (deleteFile == null) return;
    try {
      await ref
          .read(downloadServiceProvider)
          .cancelDownload(task.id, deleteFile: deleteFile);
      await _refresh();
    } on ProviderException catch (e) {
      _showError(e.userMessage);
    } catch (_) {
      _showError('Gagal membatalkan unduhan. Coba lagi.');
    }
  }

  Future<void> _delete(Download task) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Hapus unduhan?'),
        content: Text(
          task.status == DownloadStatus.completed
              ? 'Tugas "${task.title}" dan file hasil unduhannya akan '
                    'dihapus dari perangkat.'
              : 'Tugas "${task.title}" beserta file parsialnya akan dihapus.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Batal'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await ref.read(downloadServiceProvider).deleteDownload(task.id);
      ref
          .read(toastProvider.notifier)
          .showSuccess('Unduhan', 'Unduhan "${task.title}" dihapus.');
      await _refresh();
    } on ProviderException catch (e) {
      _showError(e.userMessage);
    } catch (_) {
      _showError('Gagal menghapus unduhan. Coba lagi.');
    }
  }

  Future<void> _openFolder(Download task) async {
    final dir = p.dirname(task.destinationPath);
    try {
      if (Platform.isWindows) {
        await Process.run('explorer', ['/select,', task.destinationPath]);
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', [dir]);
      } else if (Platform.isMacOS) {
        await Process.run('open', [dir]);
      } else {
        _playOffline(task);
      }
    } catch (_) {
      _showError('Gagal membuka folder tujuan.');
    }
  }

  void _playOffline(Download task) {
    final file = File(task.destinationPath);
    if (!file.existsSync()) {
      _showError('File unduhan tidak ditemukan di perangkat.');
      return;
    }
    final callback = widget.onPlayOffline;
    if (callback == null) {
      ref.read(toastProvider.notifier).showInfo(
            'Putar Offline',
            'File siap diputar: ${task.filename}',
          );
      return;
    }
    callback(
      PlaybackSource(
        url: Uri.file(task.destinationPath).toString(),
        title: Title(
          provider: task.provider,
          subjectId: task.subjectId,
          mediaType: MediaType.movie,
          title: task.title,
        ),
      ),
    );
  }

  Future<void> _resumeAllPending() async {
    final service = ref.read(downloadServiceProvider);
    var resumed = 0;
    for (final task in _pending) {
      try {
        await service.resumeDownload(task.id);
        resumed++;
      } catch (_) {
        // Satu tugas gagal dilanjutkan: lanjut ke tugas berikutnya.
      }
    }
    setState(() {
      _pending = [];
      _pendingDismissed = true;
    });
    if (resumed > 0) {
      ref
          .read(toastProvider.notifier)
          .showSuccess(
            'Unduhan',
            'Melanjutkan $resumed unduhan yang tertunda.',
          );
    }
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final downloadsAsync = ref.watch(downloadsProvider);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: pilemMaxContentWidth),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Manajer Unduhan',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                            color: PilemColors.text,
                          ),
                        ),
                        SizedBox(height: 4),
                        Text(
                          'Unduhan berjalan di latar — jeda menyimpan file '
                          '.part agar dapat dilanjutkan dari byte terakhir.',
                          style: TextStyle(
                            fontSize: 14,
                            color: PilemColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Segarkan daftar',
                    onPressed: _refresh,
                    icon: const Icon(
                      Icons.refresh_outlined,
                      color: PilemColors.text,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (Platform.isAndroid)
                Container(
                  margin: const EdgeInsets.only(bottom: 14),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: PilemColors.accentSoft,
                    borderRadius: BorderRadius.circular(PilemColors.radiusMd),
                    border: Border.all(
                      color: PilemColors.accent.withValues(alpha: 0.35),
                    ),
                  ),
                  child: const Text(
                    'File disimpan di folder privat aplikasi agar lancar di '
                    'Android 11–15 tanpa dialog izin storage tambahan.',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.45,
                      color: PilemColors.text,
                    ),
                  ),
                ),
              if (_pendingChecked &&
                  _pending.isNotEmpty &&
                  !_pendingDismissed)
                _PendingBanner(
                  count: _pending.length,
                  onResumeAll: _resumeAllPending,
                  onDismiss: () => setState(() => _pendingDismissed = true),
                ),
              Expanded(
                child: downloadsAsync.when(
                  data: (tasks) {
                    if (tasks.isEmpty) return const _EmptyState();
                    final useOfflineAction =
                        Platform.isAndroid ||
                        (widget.onPlayOffline != null &&
                            isCompactLayout(context));
                    return ListView.separated(
                      itemCount: tasks.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                      itemBuilder: (context, index) => _DownloadCard(
                        task: tasks[index],
                        live: _live[tasks[index].id],
                        onPause: () => _pause(tasks[index]),
                        onResume: () => _resume(tasks[index]),
                        onRetry: () => _retry(tasks[index]),
                        onCancel: () => _cancel(tasks[index]),
                        onDelete: () => _delete(tasks[index]),
                        onOpenFolder: () => _openFolder(tasks[index]),
                        onPlayOffline: useOfflineAction
                            ? () => _playOffline(tasks[index])
                            : null,
                      ),
                    );
                  },
                  loading: () => const Center(
                    child: CircularProgressIndicator(),
                  ),
                  error: (error, _) => _ErrorState(
                    onRetry: _refresh,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Banner penawaran lanjutkan unduhan tertunda dari sesi sebelumnya.
class _PendingBanner extends StatelessWidget {
  const _PendingBanner({
    required this.count,
    required this.onResumeAll,
    required this.onDismiss,
  });

  final int count;
  final VoidCallback onResumeAll;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              const Icon(
                Icons.download_outlined,
                size: 24,
                color: PilemColors.warning,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Ada $count unduhan yang tertunda dari sesi sebelumnya. '
                  'Lanjutkan sekarang?',
                  style: const TextStyle(
                    fontSize: 14,
                    color: PilemColors.text,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              ElevatedButton(
                onPressed: onResumeAll,
                child: const Text('Lanjutkan Semua'),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: onDismiss,
                child: const Text('Abaikan'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// State kosong: belum ada unduhan sama sekali.
class _EmptyState extends ConsumerWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.download_outlined,
            size: 48,
            color: PilemColors.textMuted,
          ),
          const SizedBox(height: 16),
          const Text(
            'Belum ada unduhan',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w600,
              color: PilemColors.text,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Unduh film atau episode dari layar Detail, lalu pantau '
            'kemajuannya di sini.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: PilemColors.textMuted),
          ),
          const SizedBox(height: 24),
          ElevatedButton(
            onPressed: () => ref
                .read(navigationProvider.notifier)
                .goTo(PilemScreen.home),
            child: const Text('Kembali ke Beranda'),
          ),
        ],
      ),
    );
  }
}

/// State error saat daftar unduhan gagal dimuat.
class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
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
            'Daftar unduhan gagal dimuat',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w600,
              color: PilemColors.text,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Terjadi galat saat membaca data unduhan.',
            style: TextStyle(fontSize: 14, color: PilemColors.textMuted),
          ),
          const SizedBox(height: 24),
          ElevatedButton(
            onPressed: onRetry,
            child: const Text('Coba lagi'),
          ),
        ],
      ),
    );
  }
}

/// Satu kartu tugas unduhan: judul, progres, ukuran, kecepatan, ETA,
/// status, pesan galat bila ada, dan tombol aksi.
class _DownloadCard extends StatelessWidget {
  const _DownloadCard({
    required this.task,
    required this.live,
    required this.onPause,
    required this.onResume,
    required this.onRetry,
    required this.onCancel,
    required this.onDelete,
    required this.onOpenFolder,
    this.onPlayOffline,
  });

  final Download task;
  final DownloadProgress? live;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onRetry;
  final VoidCallback onCancel;
  final VoidCallback onDelete;
  final VoidCallback onOpenFolder;
  final VoidCallback? onPlayOffline;

  @override
  Widget build(BuildContext context) {
    final downloaded = live?.downloadedBytes ?? task.downloadedBytes;
    final total = live?.totalBytes ?? task.totalBytes;
    final progress = total != null && total > 0
        ? (downloaded / total).clamp(0.0, 1.0)
        : task.progress;
    final speed = live?.bytesPerSecond ?? task.bytesPerSecond;
    final eta = live?.eta;
    final status = task.status;
    final isFailed = status == DownloadStatus.failed;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: PilemColors.surfaceRaised,
                    borderRadius: BorderRadius.circular(PilemColors.radiusMd),
                  ),
                  child: const Icon(
                    Icons.download_outlined,
                    size: 22,
                    color: PilemColors.accent,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        task.title,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: PilemColors.text,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        task.filename,
                        style: const TextStyle(
                          fontSize: 13,
                          color: PilemColors.textMuted,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                _StatusChip(status: status),
              ],
            ),
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value: total != null && total > 0 ? progress : null,
              minHeight: 6,
              borderRadius: BorderRadius.circular(3),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Text(
                  total != null
                      ? '${formatBytes(downloaded)} / ${formatBytes(total)}'
                          ' (${(progress * 100).toStringAsFixed(0)}%)'
                      : formatBytes(downloaded),
                  style: const TextStyle(
                    fontSize: 12,
                    color: PilemColors.textMuted,
                  ),
                ),
                const Spacer(),
                if (status == DownloadStatus.downloading) ...[
                  Text(
                    speed != null && speed > 0
                        ? '${formatBytes(speed)}/dtk'
                        : 'Menghitung kecepatan…',
                    style: const TextStyle(
                      fontSize: 12,
                      color: PilemColors.textMuted,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    eta != null
                        ? 'Sisa ${_formatEta(eta)}'
                        : 'Sisa —',
                    style: const TextStyle(
                      fontSize: 12,
                      color: PilemColors.textMuted,
                    ),
                  ),
                ],
              ],
            ),
            if (isFailed && task.errorMessage != null) ...[
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.error_outline,
                    size: 16,
                    color: PilemColors.danger,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      task.errorMessage!,
                      style: const TextStyle(
                        fontSize: 13,
                        color: PilemColors.danger,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _actionsFor(status),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _actionsFor(String status) {
    switch (status) {
      case DownloadStatus.downloading:
        return [
          _actionButton(
            label: 'Jeda',
            icon: Icons.pause_outlined,
            onPressed: onPause,
          ),
          _actionButton(
            label: 'Batal',
            icon: Icons.close_outlined,
            onPressed: onCancel,
            danger: true,
          ),
        ];
      case DownloadStatus.paused:
        return [
          _actionButton(
            label: 'Lanjutkan',
            icon: Icons.play_arrow_outlined,
            onPressed: onResume,
            primary: true,
          ),
          _actionButton(
            label: 'Batal',
            icon: Icons.close_outlined,
            onPressed: onCancel,
            danger: true,
          ),
          _actionButton(
            label: 'Hapus',
            icon: Icons.delete_outline,
            onPressed: onDelete,
          ),
        ];
      case DownloadStatus.queued:
        return [
          _actionButton(
            label: 'Batal',
            icon: Icons.close_outlined,
            onPressed: onCancel,
            danger: true,
          ),
        ];
      case DownloadStatus.failed:
      case DownloadStatus.cancelled:
        return [
          _actionButton(
            label: 'Coba lagi',
            icon: Icons.refresh_outlined,
            onPressed: onRetry,
            primary: true,
          ),
          _actionButton(
            label: 'Hapus',
            icon: Icons.delete_outline,
            onPressed: onDelete,
          ),
        ];
      case DownloadStatus.completed:
        return [
          if (onPlayOffline != null)
            _actionButton(
              label: 'Putar Offline',
              icon: Icons.play_arrow,
              onPressed: onPlayOffline!,
              primary: true,
            )
          else
            _actionButton(
              label: 'Buka Folder',
              icon: Icons.folder_open_outlined,
              onPressed: onOpenFolder,
              primary: true,
            ),
          _actionButton(
            label: 'Hapus',
            icon: Icons.delete_outline,
            onPressed: onDelete,
          ),
        ];
      default:
        return [
          _actionButton(
            label: 'Hapus',
            icon: Icons.delete_outline,
            onPressed: onDelete,
          ),
        ];
    }
  }

  Widget _actionButton({
    required String label,
    required IconData icon,
    required VoidCallback onPressed,
    bool primary = false,
    bool danger = false,
  }) {
    final child = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18),
        const SizedBox(width: 6),
        Text(label),
      ],
    );
    if (primary) {
      return ElevatedButton(onPressed: onPressed, child: child);
    }
    if (danger) {
      return OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          backgroundColor: Colors.transparent,
          foregroundColor: PilemColors.danger,
          side: BorderSide(
            color: PilemColors.danger.withValues(alpha: 0.6),
          ),
        ),
        child: child,
      );
    }
    return OutlinedButton(onPressed: onPressed, child: child);
  }
}

/// Lencana status tugas unduhan.
class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (status) {
      DownloadStatus.queued => ('Mengantre', PilemColors.textMuted),
      DownloadStatus.downloading => ('Mengunduh', PilemColors.accent),
      DownloadStatus.paused => ('Dijeda', PilemColors.warning),
      DownloadStatus.completed => ('Selesai', PilemColors.success),
      DownloadStatus.failed => ('Gagal', PilemColors.danger),
      DownloadStatus.cancelled => ('Dibatalkan', PilemColors.danger),
      _ => (status, PilemColors.textMuted),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

/// Format ETA jadi teks ramah, mis. `2 mnt 30 dtk`.
String _formatEta(Duration eta) {
  final seconds = eta.inSeconds;
  if (seconds < 60) return '$seconds dtk';
  final minutes = seconds ~/ 60;
  if (minutes < 60) return '$minutes mnt ${seconds % 60} dtk';
  final hours = minutes ~/ 60;
  return '$hours jam ${minutes % 60} mnt';
}
