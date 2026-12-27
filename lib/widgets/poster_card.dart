import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../services/hdplay4u_client.dart';

/// Logo resmi Pilem (`assets/logo/pilem-logo.png`) dengan fallback ikon play.
class PilemBrandLogo extends StatelessWidget {
  const PilemBrandLogo({super.key, this.size = 34, this.radius = 10});

  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Image.asset(
        'assets/logo/pilem-logo.png',
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) {
          return Container(
            width: size,
            height: size,
            color: PilemColors.accent,
            alignment: Alignment.center,
            child: Icon(
              Icons.play_arrow_rounded,
              size: size * 0.62,
              color: PilemColors.onAccent,
            ),
          );
        },
      ),
    );
  }
}

/// Callback buka detail judul. [resumePosition] adalah posisi
/// lanjut-menonton (nol bila mulai dari awal).
typedef OpenTitleCallback =
    void Function(
      Title title,
      Duration resumePosition, {
      int? resumeSeason,
      int? resumeEpisode,
    });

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
// Helper gambar & fallback poster gradien + inisial
// ---------------------------------------------------------------------------

/// Header HTTP untuk memuat poster/backdrop dari CDN provider agar tidak
/// ditolak (403 hotlink protection).
Map<String, String> pilemImageHeaders(String? url, {String? provider}) {
  final headers = <String, String>{
    'User-Agent': hdPlay4uBrowserUserAgent,
  };
  final lower = (url ?? '').toLowerCase();
  if (provider == 'hdplay4u' || lower.contains('hdplay4u')) {
    headers['Referer'] = 'https://hdplay4u.net/';
  } else if (provider == 'moviebox' ||
      lower.contains('aoneroom') ||
      lower.contains('inmoviebox') ||
      lower.contains('moviebox') ||
      lower.contains('pbcdn')) {
    headers['Referer'] = 'https://aoneroom.com/';
  }
  return headers;
}

const List<List<Color>> _posterGradients = [
  [Color(0xFF3B82F6), Color(0xFF7C3AED)],
  [Color(0xFF0EA5E9), Color(0xFF2563EB)],
  [Color(0xFF0891B2), Color(0xFF164E63)],
  [Color(0xFF16A34A), Color(0xFF065F46)],
  [Color(0xFFF59E0B), Color(0xFFB45309)],
  [Color(0xFFBE185D), Color(0xFF7C2D12)],
  [Color(0xFF4C1D95), Color(0xFF1E1B4B)],
  [Color(0xFF334155), Color(0xFF0F172A)],
];

List<Color> _gradientForTitle(String title) {
  var hash = 0;
  for (final code in title.codeUnits) {
    hash = (hash * 31 + code) & 0x7FFFFFFF;
  }
  return _posterGradients[hash % _posterGradients.length];
}

String _initialsForTitle(String title) {
  final words = title
      .trim()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.isEmpty) return 'PL';
  if (words.length == 1) {
    final w = words.first;
    return w.substring(0, w.length >= 2 ? 2 : 1).toUpperCase();
  }
  return '${words[0][0]}${words[1][0]}'.toUpperCase();
}

/// Gambar jaringan dengan header provider + fallback gradien & inisial gaya
/// preview saat URL kosong atau gagal dimuat.
class PilemNetworkImage extends StatelessWidget {
  const PilemNetworkImage({
    super.key,
    required this.url,
    required this.title,
    this.provider,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.width,
    this.height,
    this.showInitialsFallback = true,
  });

  final String? url;
  final String title;
  final String? provider;
  final BoxFit fit;
  final Alignment alignment;
  final double? width;
  final double? height;
  final bool showInitialsFallback;

  @override
  Widget build(BuildContext context) {
    final cleanUrl = url?.trim();
    if (cleanUrl == null || cleanUrl.isEmpty) {
      return _buildFallback();
    }
    return Image.network(
      cleanUrl,
      width: width,
      height: height,
      fit: fit,
      alignment: alignment,
      headers: pilemImageHeaders(cleanUrl, provider: provider),
      loadingBuilder: (context, child, loadingProgress) {
        if (loadingProgress == null) return child;
        return _buildFallback(loading: true);
      },
      errorBuilder: (context, error, stackTrace) {
        return _buildFallback();
      },
    );
  }

  Widget _buildFallback({bool loading = false}) {
    final colors = _gradientForTitle(title);
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ),
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.4, 1.0],
                  colors: [
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.55),
                  ],
                ),
              ),
            ),
          ),
          if (showInitialsFallback && !loading)
            Positioned(
              left: 12,
              bottom: 12,
              child: Text(
                _initialsForTitle(title),
                style: TextStyle(
                  fontSize: 36,
                  fontWeight: FontWeight.w800,
                  height: 1,
                  color: Colors.white.withValues(alpha: 0.92),
                  shadows: [
                    Shadow(
                      color: Colors.black.withValues(alpha: 0.4),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// PosterCard (gaya preview resmi Pilem)
// ---------------------------------------------------------------------------

/// Kartu poster rasio 2:3 gaya editorial Pilem (tanpa lencana provider).
/// Mendukung angka ranking besar bergaris hijau zamrud untuk Top 10 serta
/// bar progres untuk Lanjut Nonton.
class PosterCard extends StatefulWidget {
  const PosterCard({
    super.key,
    required this.title,
    this.onTap,
    this.width,
    this.progress,
    this.resumeLabel,
    this.rank,
  });

  final Title title;
  final VoidCallback? onTap;
  final double? width;
  final double? progress;
  final String? resumeLabel;
  final int? rank;

  @override
  State<PosterCard> createState() => _PosterCardState();
}

class _PosterCardState extends State<PosterCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final title = widget.title;
    final rank = widget.rank;

    final posterBox = AspectRatio(
      aspectRatio: 2 / 3,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(PilemColors.radiusMd),
          border: Border.all(
            color: _hovered
                ? PilemColors.accent.withValues(alpha: 0.6)
                : PilemColors.border,
            width: _hovered ? 1.5 : 1,
          ),
          boxShadow: _hovered
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.5),
                    blurRadius: 20,
                    offset: const Offset(0, 10),
                  ),
                ]
              : const [],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(PilemColors.radiusMd - 1),
          child: Stack(
            fit: StackFit.expand,
            children: [
              PilemNetworkImage(
                url: title.posterUrl,
                title: title.title,
                provider: title.provider,
              ),
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0.58, 1.0],
                      colors: [
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.65),
                      ],
                    ),
                  ),
                ),
              ),
              if (title.imdbRating != null && title.imdbRating! > 0)
                Positioned(
                  left: 8,
                  top: 8,
                  child: _DarkPill(
                    label: title.imdbRating!.toStringAsFixed(1),
                    leadingIcon: Icons.star_rounded,
                    leadingColor: PilemColors.warning,
                    textColor: PilemColors.warning,
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    final metaParts = <String>[
      if (title.releaseYear != null) '${title.releaseYear}',
      title.mediaType.label,
      if (title.genres.isNotEmpty) title.genres.first,
    ];
    final subtitleText = metaParts.join(' · ');

    final Widget cardContent;
    if (rank != null) {
      final posterW = (widget.width ?? 148).clamp(108.0, 220.0);
      cardContent = SizedBox(
        width: posterW + 38,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            SizedBox(
              width: 48,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.bottomRight,
                child: Stack(
                  children: [
                    Text(
                      '$rank',
                      style: TextStyle(
                        fontSize: 96,
                        height: 0.82,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -4,
                        foreground: Paint()
                          ..style = PaintingStyle.stroke
                          ..strokeWidth = 2.6
                          ..color = PilemColors.accent,
                      ),
                    ),
                    Text(
                      '$rank',
                      style: const TextStyle(
                        fontSize: 96,
                        height: 0.82,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -4,
                        color: PilemColors.bg,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: Transform.translate(
                offset: const Offset(-10, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    posterBox,
                    const SizedBox(height: 8),
                    Text(
                      title.title,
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
                      subtitleText,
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
            ),
          ],
        ),
      );
    } else {
      cardContent = SizedBox(
        width: widget.width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            posterBox,
            const SizedBox(height: 8),
            Text(
              title.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                height: 1.25,
                color: PilemColors.text,
              ),
            ),
            if (widget.progress != null) ...[
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: widget.progress!.clamp(0.0, 1.0),
                  minHeight: 5,
                  backgroundColor: PilemColors.surfaceRaised,
                  valueColor: const AlwaysStoppedAnimation<Color>(
                    PilemColors.accent,
                  ),
                ),
              ),
              if (widget.resumeLabel != null) ...[
                const SizedBox(height: 4),
                Text(
                  widget.resumeLabel!,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: PilemColors.textMuted,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ] else ...[
              const SizedBox(height: 2),
              Text(
                subtitleText,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: PilemColors.textMuted,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ],
        ),
      );
    }

    if (widget.onTap == null) return cardContent;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: cardContent,
      ),
    );
  }
}

class _DarkPill extends StatelessWidget {
  const _DarkPill({
    required this.label,
    this.leadingIcon,
    this.leadingColor,
    this.textColor = PilemColors.text,
  });

  final String label;
  final IconData? leadingIcon;
  final Color? leadingColor;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leadingIcon != null) ...[
            Icon(leadingIcon, size: 11, color: leadingColor ?? textColor),
            const SizedBox(width: 3),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: textColor,
            ),
          ),
        ],
      ),
    );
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
          const SizedBox(height: 8),
          Container(
            height: 15,
            width: double.infinity,
            decoration: BoxDecoration(
              color: PilemColors.surfaceRaised,
              borderRadius: BorderRadius.circular(PilemColors.radiusSm),
            ),
          ),
          const SizedBox(height: 4),
          Container(
            height: 13,
            width: 90,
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

/// Lencana kualitas/codec publik (dipakai DetailHeader/StreamTable).
class QualityBadge extends StatelessWidget {
  const QualityBadge({super.key, required this.label, this.accent = false});

  final String label;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: accent ? PilemColors.accent : PilemColors.surfaceRaised,
        borderRadius: BorderRadius.circular(999),
        border: accent ? null : Border.all(color: PilemColors.border),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: accent ? PilemColors.onAccent : PilemColors.textMuted2,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// PilemFilterChips — chip filter gaya preview (.chip)
// ---------------------------------------------------------------------------

class PilemFilterChips<T> extends StatelessWidget {
  const PilemFilterChips({
    super.key,
    required this.options,
    required this.selected,
    required this.labelOf,
    required this.onSelected,
  });

  final List<T> options;
  final T selected;
  final String Function(T value) labelOf;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: options.map((option) {
        final active = option == selected;
        return Material(
          color: active ? PilemColors.text : PilemColors.surfaceRaised,
          borderRadius: BorderRadius.circular(999),
          child: InkWell(
            onTap: () => onSelected(option),
            borderRadius: BorderRadius.circular(999),
            child: Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: active ? Colors.transparent : PilemColors.border,
                ),
              ),
              child: Text(
                labelOf(option),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: active ? PilemColors.bg : PilemColors.textMuted2,
                ),
              ),
            ),
          ),
        );
      }).toList(),
    );
  }
}

// ---------------------------------------------------------------------------
// TitleRow — baris horizontal deck dengan panah scroll melayang (.row-arrow)
// ---------------------------------------------------------------------------

/// Baris horizontal kartu judul dengan judul seksi, filter chip/Lihat semua
/// opsional, serta panah geser melayang kiri/kanan seperti preview.
class TitleRow extends StatefulWidget {
  const TitleRow({
    super.key,
    required this.sectionTitle,
    required this.children,
    this.onSeeAll,
    this.headerActions,
    this.cardWidth = 190,
    this.rowHeight = 365,
    this.topPadding = 0,
  });

  final String sectionTitle;
  final List<Widget> children;
  final VoidCallback? onSeeAll;
  final List<Widget>? headerActions;
  final double cardWidth;
  final double rowHeight;
  final double topPadding;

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
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.end,
          spacing: 12,
          runSpacing: 8,
          children: [
            Text(
              widget.sectionTitle,
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
                color: PilemColors.text,
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (widget.headerActions != null) ...widget.headerActions!,
                if (widget.onSeeAll != null)
                  TextButton(
                    onPressed: widget.onSeeAll,
                    style: TextButton.styleFrom(
                      foregroundColor: PilemColors.textMuted2,
                      minimumSize: const Size(0, 32),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: const Text(
                      'Lihat semua',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 16),
        SizedBox(
          height: widget.rowHeight + widget.topPadding,
          child: Stack(
            children: [
              Padding(
                padding: EdgeInsets.only(top: widget.topPadding),
                child: ListView.separated(
                  controller: _scrollController,
                  scrollDirection: Axis.horizontal,
                  itemCount: widget.children.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 16),
                  itemBuilder: (context, index) {
                    return SizedBox(
                      width: widget.cardWidth,
                      child: widget.children[index],
                    );
                  },
                ),
              ),
              Positioned(
                left: 0,
                top: 120 + widget.topPadding,
                child: _RowArrowButton(
                  tooltip: 'Gulir ke kiri',
                  icon: Icons.chevron_left,
                  onTap: () => _scrollBy(-820),
                ),
              ),
              Positioned(
                right: 0,
                top: 120 + widget.topPadding,
                child: _RowArrowButton(
                  tooltip: 'Gulir ke kanan',
                  icon: Icons.chevron_right,
                  onTap: () => _scrollBy(820),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _RowArrowButton extends StatefulWidget {
  const _RowArrowButton({
    required this.tooltip,
    required this.icon,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;

  @override
  State<_RowArrowButton> createState() => _RowArrowButtonState();
}

class _RowArrowButtonState extends State<_RowArrowButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Material(
          color: _hovered
              ? PilemColors.accent
              : PilemColors.bg.withValues(alpha: 0.85),
          shape: CircleBorder(
            side: BorderSide(
              color: _hovered ? PilemColors.accent : PilemColors.border,
            ),
          ),
          child: InkWell(
            onTap: widget.onTap,
            customBorder: const CircleBorder(),
            child: SizedBox(
              width: 40,
              height: 40,
              child: Icon(widget.icon, size: 22, color: PilemColors.text),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// PilemFooter — footer aplikasi sesuai preview
// ---------------------------------------------------------------------------

class PilemFooter extends StatelessWidget {
  const PilemFooter({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: PilemColors.border)),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: pilemMaxContentWidth),
          child: const SizedBox(
            width: double.infinity,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'PILEM',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.3,
                    color: PilemColors.accent,
                  ),
                ),
                SizedBox(height: 6),
                Text(
                  'Pilem by cndr.id  ·  Bahasa Indonesia',
                  style: TextStyle(
                    fontSize: 13,
                    color: PilemColors.textMuted,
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

// ---------------------------------------------------------------------------
// Pilihan saran / perintah di bawah kolom pencarian
// ---------------------------------------------------------------------------

/// Kolom pencarian dengan dropdown saran (maks. 6): saran judul +
/// perintah `/` bila query diawali `/`.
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
                      leading: ClipRRect(
                        borderRadius: BorderRadius.circular(
                          PilemColors.radiusSm,
                        ),
                        child: SizedBox(
                          width: 28,
                          height: 42,
                          child: PilemNetworkImage(
                            url: title.posterUrl,
                            title: title.title,
                            provider: title.provider,
                            showInitialsFallback: false,
                          ),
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
