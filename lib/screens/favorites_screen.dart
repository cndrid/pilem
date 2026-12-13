import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_shell.dart';
import '../data/app_database.dart' show Favorite;
import '../data/repositories.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../utils/platform_info.dart';
import '../widgets/poster_card.dart';

/// Layar Favorit (S07, alur F07/F13, PRD §5.5).
///
/// Daftar favorit dari [FavoritesRepository.listFavorites], terbaru dulu.
/// Tiap item bisa dibuka ke Detail dan dihapus dari favorit (toggle).
///
/// Favorit yang sumbernya sudah tidak ada tetap tampil dari data lokal,
/// tapi gagal dibuka: saat dibuka, [checkAvailable] (bila diberikan) atau
/// [onOpenFavorite] yang melempar akan ditangkap di sini dan pengguna
/// hanya melihat toast "Sumber tidak ditemukan" — bukan crash.
///
/// Wiring integrasi (app_shell/main):
/// - [onOpenFavorite]: dipanggil dengan entri favorit saat pengguna
///   menekan "Buka" (dan sumbernya tersedia). Integrasi membuka Detail
///   judul (provider + subjectId) — bila detail gagal dimuat karena
///   sumbernya hilang, integrasi melempar [ProviderException.notFound]
///   dan layar ini menampilkannya sebagai toast.
/// - [checkAvailable]: opsional, dicek sebelum membuka (mis. katalog
///   service mengecek judul masih ada). Bila mengembalikan false,
///   tampil toast "Sumber tidak ditemukan" tanpa memanggil
///   [onOpenFavorite].
/// - [onBrowse]: dipanggil dari state kosong ("Jelajahi Katalog").
class FavoritesScreen extends ConsumerStatefulWidget {
  const FavoritesScreen({
    super.key,
    this.onOpenFavorite,
    this.checkAvailable,
    this.onBrowse,
    this.onOpenHistory,
  });

  /// Dipanggil saat pengguna membuka satu favorit yang tersedia.
  final ValueChanged<Favorite>? onOpenFavorite;

  /// Cek ketersediaan sumber sebelum membuka (opsional).
  final Future<bool> Function(Favorite favorite)? checkAvailable;

  /// Dipanggil dari state kosong ("Jelajahi Katalog").
  final VoidCallback? onBrowse;

  /// Dipanggil pada mode mobile untuk berpindah ke layar Riwayat.
  final VoidCallback? onOpenHistory;

  @override
  ConsumerState<FavoritesScreen> createState() => _FavoritesScreenState();
}

class _FavoritesScreenState extends ConsumerState<FavoritesScreen> {
  Future<List<Favorite>>? _future;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    final repo = ref.read(favoritesRepositoryProvider);
    setState(() {
      _future = repo.listFavorites();
    });
  }

  Future<void> _openFavorite(Favorite favorite) async {
    // 1) Cek ketersediaan sumber bila pemeriksa disediakan.
    if (widget.checkAvailable != null) {
      final available = await widget.checkAvailable!(favorite);
      if (!mounted) return;
      if (!available) {
        _showSourceMissing(favorite);
        return;
      }
    }
    // 2) Buka detail lewat integrasi; kegagalan apa pun (mis. sumber
    //    hilang di provider) ditangkap jadi pesan yang jelas, bukan crash.
    try {
      widget.onOpenFavorite?.call(favorite);
    } on ProviderException catch (e) {
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .showError('Sumber tidak ditemukan', e.userMessage);
      return;
    } catch (_) {
      if (!mounted) return;
      _showSourceMissing(favorite);
      return;
    }
    if (widget.onOpenFavorite == null && widget.checkAvailable == null) {
      ref
          .read(toastProvider.notifier)
          .showInfo(
            'Buka Favorit',
            'Membuka detail "${favorite.title}" segera hadir.',
          );
    }
  }

  void _showSourceMissing(Favorite favorite) {
    ref
        .read(toastProvider.notifier)
        .showError(
          'Sumber tidak ditemukan',
          '"${favorite.title}" sudah tidak tersedia di provider.',
        );
  }

  Future<void> _removeFavorite(Favorite favorite) async {
    await ref
        .read(favoritesRepositoryProvider)
        .removeFavorite(favorite.provider, favorite.subjectId);
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess(
          'Favorit dihapus',
          '"${favorite.title}" dihapus dari favorit.',
        );
    _reload();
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
                if (isCompactLayout(context) && widget.onOpenHistory != null) ...[
                  Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: PilemColors.surface,
                      borderRadius: BorderRadius.circular(PilemColors.radiusMd),
                      border: Border.all(color: PilemColors.border),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Container(
                            height: 34,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: PilemColors.accent,
                              borderRadius: BorderRadius.circular(7),
                            ),
                            child: const Text(
                              'Favorit',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: PilemColors.onAccent,
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: InkWell(
                            onTap: widget.onOpenHistory,
                            borderRadius: BorderRadius.circular(7),
                            child: Container(
                              height: 34,
                              alignment: Alignment.center,
                              child: const Text(
                                'Riwayat',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: PilemColors.textMuted2,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                const Text(
                  'Favorit',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: PilemColors.text,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Judul favoritmu, terbaru dulu.',
                  style: TextStyle(fontSize: 14, color: PilemColors.textMuted),
                ),
                const SizedBox(height: 16),
                Expanded(
                  child: FutureBuilder<List<Favorite>>(
                    future: _future,
                    builder: (context, snapshot) {
                      if (snapshot.connectionState == ConnectionState.waiting) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      if (snapshot.hasError) {
                        return _ErrorState(
                          message: 'Favorit tidak bisa dimuat.',
                          onRetry: _reload,
                        );
                      }
                      final items = snapshot.data ?? const <Favorite>[];
                      if (items.isEmpty) {
                        return _EmptyState(
                          icon: Icons.favorite_outline,
                          title: 'Belum ada favorit',
                          message:
                              'Tandai judul dengan ikon hati supaya cepat '
                              'ditemukan lagi.',
                          actionLabel: widget.onBrowse == null
                              ? null
                              : 'Jelajahi Katalog',
                          onAction: widget.onBrowse,
                        );
                      }
                      return ListView.separated(
                        itemCount: items.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, index) {
                          final favorite = items[index];
                          return _FavoriteRow(
                            favorite: favorite,
                            onOpen: () => _openFavorite(favorite),
                            onRemove: () => _removeFavorite(favorite),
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

/// Satu baris favorit (komponen 20: FavoriteItem).
class _FavoriteRow extends StatelessWidget {
  const _FavoriteRow({
    required this.favorite,
    required this.onOpen,
    required this.onRemove,
  });

  final Favorite favorite;
  final VoidCallback onOpen;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final mediaType = MediaType.fromDbValue(favorite.mediaType);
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
                url: favorite.coverUrl,
                title: favorite.title,
                provider: favorite.provider,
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
                  favorite.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: PilemColors.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    mediaType.label,
                    if (favorite.releaseYear != null)
                      '${favorite.releaseYear}',
                    providerDisplayName(favorite.provider),
                  ].join(' • '),
                  style: const TextStyle(
                    fontSize: 12,
                    color: PilemColors.textMuted,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Ditambahkan ${_formatDate(favorite.addedAt)}',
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
              ElevatedButton(onPressed: onOpen, child: const Text('Buka')),
              const SizedBox(height: 8),
              IconButton(
                key: ValueKey('remove-favorite-${favorite.subjectId}'),
                tooltip: 'Hapus dari favorit',
                onPressed: onRemove,
                icon: const Icon(
                  Icons.favorite,
                  color: PilemColors.accent,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Tanggal Bahasa Indonesia dari epoch ms, mis. "3 Des 2026".
String _formatDate(int epochMs) {
  final at = DateTime.fromMillisecondsSinceEpoch(epochMs);
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'Mei', 'Jun',
    'Jul', 'Agu', 'Sep', 'Okt', 'Nov', 'Des',
  ];
  return '${at.day} ${months[at.month - 1]} ${at.year}';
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
