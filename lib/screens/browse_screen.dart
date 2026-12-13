import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/fake_catalog_service.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../utils/platform_info.dart';
import '../widgets/poster_card.dart';

/// Jelajah (S03, recon + PRD §5.1).
///
/// Daftar preset kurasi di kiri, grid hasil seperti S02 di kanan.
/// State loading (skeleton), kosong, dan error lengkap.
class BrowseScreen extends ConsumerStatefulWidget {
  const BrowseScreen({
    super.key,
    this.initialPreset = BrowsePreset.trending,
    required this.onOpenTitle,
  });

  final BrowsePreset initialPreset;

  /// Buka detail judul.
  final OpenTitleCallback onOpenTitle;

  @override
  ConsumerState<BrowseScreen> createState() => _BrowseScreenState();
}

class _BrowseScreenState extends ConsumerState<BrowseScreen> {
  late BrowsePreset _preset;
  List<Title> _results = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _preset = widget.initialPreset;
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await ref
          .read(catalogServiceProvider)
          .browse(_preset);
      if (!mounted) return;
      setState(() {
        _results = results;
        _loading = false;
      });
    } on ProviderException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.userMessage;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Katalog tidak bisa dimuat. Provider sedang sibuk.';
      });
    }
  }

  void _selectPreset(BrowsePreset preset) {
    if (preset == _preset) return;
    setState(() => _preset = preset);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final compact = isCompactLayout(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: pilemMaxContentWidth),
        child: compact
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 52,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                      itemCount: BrowsePreset.values.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (context, index) {
                        final preset = BrowsePreset.values[index];
                        final selected = preset == _preset;
                        return ChoiceChip(
                          label: Text(preset.label),
                          selected: selected,
                          selectedColor: PilemColors.accentSoft,
                          backgroundColor: PilemColors.surface,
                          side: BorderSide(
                            color: selected
                                ? PilemColors.accent
                                : PilemColors.border,
                          ),
                          labelStyle: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: selected
                                ? PilemColors.accentHover
                                : PilemColors.textMuted2,
                          ),
                          onSelected: (_) => _selectPreset(preset),
                        );
                      },
                    ),
                  ),
                  Expanded(child: _buildResults(compact: true)),
                ],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 260,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 24, 12, 24),
                      children: [
                        const Text(
                          'Jelajah',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                            color: PilemColors.text,
                          ),
                        ),
                        const SizedBox(height: 12),
                        for (final preset in BrowsePreset.values)
                          _PresetItem(
                            preset: preset,
                            selected: preset == _preset,
                            onTap: () => _selectPreset(preset),
                          ),
                      ],
                    ),
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(child: _buildResults(compact: false)),
                ],
              ),
      ),
    );
  }

  Widget _buildResults({required bool compact}) {
    final padding = compact
        ? const EdgeInsets.fromLTRB(16, 16, 16, 0)
        : const EdgeInsets.fromLTRB(24, 24, 24, 0);
    final gridPadding = compact
        ? const EdgeInsets.fromLTRB(16, 0, 16, 24)
        : const EdgeInsets.fromLTRB(24, 0, 24, 24);
    final maxExtent = compact ? 180.0 : 210.0;
    if (_loading) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: padding,
            child: Text(
              _preset.label,
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: PilemColors.text,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: GridView.builder(
              padding: gridPadding,
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: maxExtent,
                crossAxisSpacing: 16,
                mainAxisSpacing: 24,
                childAspectRatio: 0.54,
              ),
              itemCount: 8,
              itemBuilder: (context, index) => const SkeletonPosterCard(),
            ),
          ),
        ],
      );
    }
    if (_error != null) {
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
                'Katalog tidak bisa dimuat',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: PilemColors.text,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 14,
                  color: PilemColors.textMuted,
                ),
              ),
              const SizedBox(height: 24),
              ElevatedButton(
                onPressed: _load,
                child: const Text('Coba Lagi'),
              ),
            ],
          ),
        ),
      );
    }
    if (_results.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.inbox_outlined,
                size: 48,
                color: PilemColors.textMuted,
              ),
              const SizedBox(height: 16),
              const Text(
                'Belum ada item di kategori ini',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: PilemColors.text,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Coba kategori lain di daftar sebelah kiri.',
                style: TextStyle(fontSize: 14, color: PilemColors.textMuted),
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: padding,
          child: Text(
            '${_preset.label} • ${_results.length} judul',
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: PilemColors.text,
            ),
          ),
        ),
        const SizedBox(height: 16),
        Expanded(
          child: GridView.builder(
            padding: gridPadding,
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: maxExtent,
              crossAxisSpacing: 16,
              mainAxisSpacing: 24,
              childAspectRatio: 0.54,
            ),
            itemCount: _results.length,
            itemBuilder: (context, index) {
              final title = _results[index];
              return PosterCard(
                title: title,
                onTap: () => widget.onOpenTitle(title, Duration.zero),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Satu baris preset di daftar kiri.
class _PresetItem extends StatelessWidget {
  const _PresetItem({
    required this.preset,
    required this.selected,
    required this.onTap,
  });

  final BrowsePreset preset;
  final bool selected;
  final VoidCallback onTap;

  static const _icons = <BrowsePreset, IconData>{
    BrowsePreset.trending: Icons.trending_up,
    BrowsePreset.topRatedSeries: Icons.star_outline,
    BrowsePreset.topRatedAllTime: Icons.emoji_events_outlined,
    BrowsePreset.topRatedRecent: Icons.new_releases_outlined,
    BrowsePreset.latestReleases: Icons.calendar_today_outlined,
    BrowsePreset.mostWatched: Icons.visibility_outlined,
  };

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: selected ? PilemColors.surfaceRaised : Colors.transparent,
        borderRadius: BorderRadius.circular(PilemColors.radiusMd),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(PilemColors.radiusMd),
          child: Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: selected ? PilemColors.accent : Colors.transparent,
                  width: 3,
                ),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  _icons[preset],
                  size: 20,
                  color: selected
                      ? PilemColors.accent
                      : PilemColors.textMuted,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    preset.label,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: selected
                          ? FontWeight.w600
                          : FontWeight.w400,
                      color: selected
                          ? PilemColors.text
                          : PilemColors.textMuted,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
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
