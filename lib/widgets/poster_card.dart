import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_shell.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';

/// Callback buka detail judul. [resumePosition] adalah posisi
/// lanjut-menonton (nol bila mulai dari awal).
typedef OpenTitleCallback =
    void Function(Title title, Duration resumePosition);

/// Callback putar: integrasi meneruskan [PlaybackSource] ke pemutar internal.
typedef PlayCallback = void Function(PlaybackSource source);

/// Callback unduh: integrasi membuat tugas unduh dari [Release].
typedef DownloadCallback = void Function(Release release);

// ---------------------------------------------------------------------------
// Perintah `/` (recon F09, PRD §5.1)
// ---------------------------------------------------------------------------

/// Satu perintah slash: (perintah, deskripsi singkat).
typedef SlashCommand = ({String command, String description});

/// Daftar perintah `/` yang didukung kolom pencarian.
const List<SlashCommand> slashCommands = [
  (command: '/browse', description: 'Buka Jelajah'),
  (command: '/history', description: 'Buka Riwayat'),
  (command: '/favorites', description: 'Buka Favorit'),
  (command: '/settings', description: 'Buka Pengaturan'),
  (command: '/help', description: 'Buka Bantuan'),
  (command: '/clear', description: 'Bersihkan pencarian'),
];

/// Perintah yang cocok dengan [query] (query diawali `/`).
List<SlashCommand> matchingSlashCommands(String query) {
  final needle = query.trim().toLowerCase();
  if (!needle.startsWith('/')) return const [];
  return slashCommands
      .where((c) => c.command.startsWith(needle))
      .toList();
}

// ---------------------------------------------------------------------------
// Helper format (dipakai semua layar)
// ---------------------------------------------------------------------------

/// "8,5" dari 8.5 (koma desimal Indonesia).
String formatRating(double? rating) {
  if (rating == null) return '–';
  return rating.toStringAsFixed(1).replaceAll('.', ',');
}

/// "2,4 GB" / "850 MB" / "Ukuran tidak diketahui".
String formatFileSize(int? bytes) {
  if (bytes == null) return 'Ukuran tidak diketahui';
  if (bytes >= 1073741824) {
    return '${(bytes / 1073741824).toStringAsFixed(1).replaceAll('.', ',')} GB';
  }
  if (bytes >= 1048576) {
    return '${(bytes / 1048576).toStringAsFixed(0)} MB';
  }
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '$bytes B';
}

/// "2j 47m" / "45m" / "1j 5m" dari durasi detik.
String formatDuration(int? seconds) {
  if (seconds == null || seconds <= 0) return '–';
  final hours = seconds ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  if (hours > 0) return '${hours}j ${minutes}m';
  return '${minutes}m';
}

/// "24:10" dari posisi detik.
String formatPosition(int seconds) {
  final hours = seconds ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  final secs = seconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = secs.toString().padLeft(2, '0');
  if (hours > 0) return '$hours:$mm:$ss';
  return '$minutes:$ss';
}

// ---------------------------------------------------------------------------
// PosterCard (components.md §2)
// ---------------------------------------------------------------------------

/// Kartu poster rasio 2:3: poster, judul (maks. 2 baris), tahun + tipe,
/// rating IMDb + bintang emas, lencana provider + kualitas.
///
/// [progress] (0.0–1.0) menampilkan bar progres tonton di bawah poster
/// (deck Lanjutkan Menonton); [resumeLabel] menampilkan teks
/// "Lanjut dari 24:10" di bawah bar.
class PosterCard extends StatelessWidget {
  const PosterCard({
    super.key,
    required this.title,
    this.onTap,
    this.width,
    this.progress,
    this.resumeLabel,
  });

  final Title title;
  final VoidCallback? onTap;
  final double? width;
  final double? progress;
  final String? resumeLabel;

  @override
  Widget build(BuildContext context) {
    final card = SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          AspectRatio(
            aspectRatio: 2 / 3,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(PilemColors.radiusMd),
              child: Container(
                color: PilemColors.surfaceRaised,
                child: title.posterUrl == null
                    ? _PosterFallback(title: title.title)
                    : Image.network(
                        title.posterUrl!,
                        fit: BoxFit.cover,
                        loadingBuilder: (context, child, loadingProgress) {
                          if (loadingProgress == null) return child;
                          return const _PosterSkeleton();
                        },
                        errorBuilder: (context, error, stackTrace) {
                          return _PosterFallback(title: title.title);
                        },
                      ),
              ),
            ),
          ),
          if (progress != null) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: progress!.clamp(0.0, 1.0),
                minHeight: 4,
                backgroundColor: PilemColors.border,
                valueColor: const AlwaysStoppedAnimation<Color>(
                  PilemColors.accent,
                ),
              ),
            ),
          ],
          if (resumeLabel != null) ...[
            const SizedBox(height: 4),
            Text(
              resumeLabel!,
              style: const TextStyle(
                fontSize: 12,
                color: PilemColors.accent,
                fontWeight: FontWeight.w600,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          const SizedBox(height: 6),
          Text(
            title.title,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: PilemColors.text,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            [
              if (title.releaseYear != null) '${title.releaseYear}',
              title.mediaType.label,
            ].join(' • '),
            style: const TextStyle(fontSize: 12, color: PilemColors.textMuted),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              const Icon(Icons.star, size: 14, color: PilemColors.warning),
              const SizedBox(width: 4),
              Text(
                formatRating(title.imdbRating),
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: PilemColors.text,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    _Badge(
                      label: providerDisplayName(title.provider),
                      accent: true,
                    ),
                    if (title.qualityBadges.isNotEmpty)
                      _Badge(label: title.qualityBadges.first),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );

    if (onTap == null) return card;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(PilemColors.radiusMd),
      child: card,
    );
  }
}

/// Placeholder saat poster gagal dimuat / tidak ada URL.
class _PosterFallback extends StatelessWidget {
  const _PosterFallback({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: PilemColors.surfaceRaised,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.image_not_supported_outlined,
            size: 32,
            color: PilemColors.textMuted,
          ),
          const SizedBox(height: 8),
          Text(
            'Poster tidak tersedia',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12, color: PilemColors.textMuted),
          ),
        ],
      ),
    );
  }
}

class _PosterSkeleton extends StatelessWidget {
  const _PosterSkeleton();

  @override
  Widget build(BuildContext context) {
    return Container(color: PilemColors.surfaceRaised);
  }
}

/// Kartu skeleton saat daftar hasil sedang dimuat (bukan spinner saja).
class SkeletonPosterCard extends StatelessWidget {
  const SkeletonPosterCard({super.key, this.width});

  final double? width;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          AspectRatio(
            aspectRatio: 2 / 3,
            child: Container(
              decoration: BoxDecoration(
                color: PilemColors.surfaceRaised,
                borderRadius: BorderRadius.circular(PilemColors.radiusMd),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Container(
            height: 14,
            width: double.infinity,
            decoration: BoxDecoration(
              color: PilemColors.surfaceRaised,
              borderRadius: BorderRadius.circular(PilemColors.radiusSm),
            ),
          ),
          const SizedBox(height: 4),
          Container(
            height: 12,
            width: 80,
            decoration: BoxDecoration(
              color: PilemColors.surfaceRaised,
              borderRadius: BorderRadius.circular(PilemColors.radiusSm),
            ),
          ),
        ],
      ),
    );
  }
}

/// Lencana kecil (pill): provider, kualitas, codec.
class _Badge extends StatelessWidget {
  const _Badge({required this.label, this.accent = false});

  final String label;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: accent ? PilemColors.accent : PilemColors.surfaceRaised,
        borderRadius: BorderRadius.circular(999),
        border: accent
            ? null
            : Border.all(color: PilemColors.border),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: accent ? PilemColors.onAccent : PilemColors.text,
        ),
      ),
    );
  }
}

/// Lencana kualitas/codec publik (dipakai DetailHeader/StreamTable).
class QualityBadge extends StatelessWidget {
  const QualityBadge({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: PilemColors.surfaceRaised,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: PilemColors.border),
      ),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: PilemColors.textMuted,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// TitleRow — baris horizontal deck dengan panah scroll
// ---------------------------------------------------------------------------

/// Baris horizontal kartu judul dengan judul seksi + panah scroll
/// kiri/kanan (deck Beranda, components.md §19).
class TitleRow extends StatefulWidget {
  const TitleRow({
    super.key,
    required this.sectionTitle,
    required this.children,
    this.onSeeAll,
  });

  final String sectionTitle;
  final List<Widget> children;
  final VoidCallback? onSeeAll;

  @override
  State<TitleRow> createState() => _TitleRowState();
}

class _TitleRowState extends State<TitleRow> {
  final _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollBy(double delta) {
    if (!_scrollController.hasClients) return;
    final target = (_scrollController.offset + delta).clamp(
      0.0,
      _scrollController.position.maxScrollExtent,
    );
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Text(
              widget.sectionTitle,
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: PilemColors.text,
              ),
            ),
            const Spacer(),
            if (widget.onSeeAll != null)
              TextButton(
                onPressed: widget.onSeeAll,
                child: const Text('Lihat Semua'),
              ),
            IconButton(
              tooltip: 'Gulir ke kiri',
              onPressed: () => _scrollBy(-640),
              icon: const Icon(
                Icons.chevron_left,
                color: PilemColors.text,
              ),
            ),
            IconButton(
              tooltip: 'Gulir ke kanan',
              onPressed: () => _scrollBy(640),
              icon: const Icon(
                Icons.chevron_right,
                color: PilemColors.text,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 380,
          child: ListView.separated(
            controller: _scrollController,
            scrollDirection: Axis.horizontal,
            itemCount: widget.children.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              return SizedBox(width: 160, child: widget.children[index]);
            },
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Pilihan saran / perintah di bawah kolom pencarian
// ---------------------------------------------------------------------------

/// Kolom pencarian dengan dropdown saran (maks. 6): saran judul +
/// perintah `/` bila query diawali `/`.
///
/// Dipakai Beranda (S01) dan Hasil Pencarian (S02). Saran judul dipasok
/// pemanggil lewat [suggestions]; perintah diteruskan lewat [onCommand].
class PilemSearchField extends ConsumerWidget {
  const PilemSearchField({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.onSubmitted,
    required this.onCommand,
    required this.onSuggestionSelected,
    this.suggestions = const [],
    this.showSuggestions = false,
    this.hintText = 'Cari film, serial, atau anime…',
    this.onChanged,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onSubmitted;
  final ValueChanged<String> onCommand;
  final ValueChanged<Title> onSuggestionSelected;
  final List<Title> suggestions;
  final bool showSuggestions;
  final String hintText;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final query = controller.text;
    final commands = matchingSlashCommands(query);
    final showCommands = query.trim().startsWith('/');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: controller,
          focusNode: focusNode,
          onSubmitted: onSubmitted,
          onChanged: onChanged,
          textInputAction: TextInputAction.search,
          style: const TextStyle(color: PilemColors.text),
          decoration: InputDecoration(
            hintText: hintText,
            prefixIcon: const Icon(Icons.search, color: PilemColors.textMuted),
            suffixIcon: controller.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Bersihkan pencarian',
                    onPressed: () {
                      controller.clear();
                      onChanged?.call('');
                    },
                    icon: const Icon(
                      Icons.close,
                      color: PilemColors.textMuted,
                    ),
                  ),
          ),
        ),
        if (showSuggestions && (showCommands || suggestions.isNotEmpty))
          Container(
            margin: const EdgeInsets.only(top: 4),
            decoration: BoxDecoration(
              color: PilemColors.surfaceRaised,
              borderRadius: BorderRadius.circular(PilemColors.radiusMd),
              border: Border.all(color: PilemColors.border),
            ),
            constraints: const BoxConstraints(maxHeight: 320),
            child: ListView(
              shrinkWrap: true,
              children: [
                if (showCommands)
                  for (final cmd in commands)
                    ListTile(
                      leading: const Icon(
                        Icons.terminal,
                        color: PilemColors.accent,
                      ),
                      title: Text(
                        cmd.command,
                        style: const TextStyle(color: PilemColors.text),
                      ),
                      subtitle: Text(
                        cmd.description,
                        style: const TextStyle(
                          color: PilemColors.textMuted,
                        ),
                      ),
                      onTap: () => onCommand(cmd.command),
                    )
                else
                  for (final title in suggestions.take(6))
                    ListTile(
                      leading: title.posterUrl == null
                          ? const Icon(
                              Icons.movie_outlined,
                              color: PilemColors.textMuted,
                            )
                          : ClipRRect(
                              borderRadius: BorderRadius.circular(
                                PilemColors.radiusSm,
                              ),
                              child: Image.network(
                                title.posterUrl!,
                                width: 28,
                                height: 42,
                                fit: BoxFit.cover,
                                errorBuilder: (context, error, stackTrace) {
                                  return const Icon(
                                    Icons.movie_outlined,
                                    color: PilemColors.textMuted,
                                  );
                                },
                              ),
                            ),
                      title: Text(
                        title.title,
                        style: const TextStyle(color: PilemColors.text),
                      ),
                      subtitle: Text(
                        [
                          if (title.releaseYear != null)
                            '${title.releaseYear}',
                          title.mediaType.label,
                        ].join(' • '),
                        style: const TextStyle(
                          color: PilemColors.textMuted,
                        ),
                      ),
                      onTap: () => onSuggestionSelected(title),
                    ),
              ],
            ),
          ),
      ],
    );
  }
}
