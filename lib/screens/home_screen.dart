import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_shell.dart';
import '../data/fake_catalog_service.dart';
import '../data/repositories.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../widgets/poster_card.dart';

/// Beranda (S01, recon + PRD §5.1/§5.5).
///
/// - Kolom pencarian (pakai [searchQueryProvider]) + badge provider aktif.
/// - Hero statis dari judul trending pertama (tanpa carousel otomatis).
/// - Kartu kategori Discover: 6 preset [BrowsePreset] → buka Jelajah.
/// - Deck "Lanjutkan Menonton" (maks. 5, dari
///   `WatchHistoryRepository.listContinueWatching`) dan deck "Favorit"
///   (maks. 5, dari `FavoritesRepository`).
/// - Bila kedua deck kosong: hanya Discover + teks ajakan.
///
/// Navigasi dilakukan integrasi lewat callback constructor; layar ini
/// tidak menyentuh [navigationProvider] sendiri.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({
    super.key,
    required this.onOpenTitle,
    required this.onOpenBrowse,
    required this.onCommand,
    this.onSearchSubmitted,
  });

  /// Buka detail judul; [Duration] = posisi resume (nol = dari awal).
  final OpenTitleCallback onOpenTitle;

  /// Buka Jelajah dengan preset terpilih.
  final ValueChanged<BrowsePreset> onOpenBrowse;

  /// Perintah `/` terpilih (mis. '/browse', '/history').
  final ValueChanged<String> onCommand;

  /// Query pencarian disubmit (Enter); bila null, query hanya disimpan
  /// ke [searchQueryProvider] dan integrasi membaca provider itu.
  final ValueChanged<String>? onSearchSubmitted;

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  final _searchController = TextEditingController();
  final _searchFocusNode = FocusNode();
  List<Title> _suggestions = [];
  bool _showSuggestions = false;

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  Future<void> _onSearchChanged(String value) async {
    if (value.trim().startsWith('/')) {
      setState(() {
        _suggestions = const [];
        _showSuggestions = true;
      });
      return;
    }
    final query = value.trim();
    if (query.length < 2) {
      setState(() {
        _suggestions = const [];
        _showSuggestions = false;
      });
      return;
    }
    final results = await ref
        .read(catalogServiceProvider)
        .searchTitles(query);
    if (!mounted) return;
    setState(() {
      _suggestions = results.take(6).toList();
      _showSuggestions = results.isNotEmpty;
    });
  }

  void _submitSearch(String query) {
    final trimmed = query.trim();
    setState(() => _showSuggestions = false);
    if (trimmed.isEmpty) return;
    if (trimmed.startsWith('/')) {
      widget.onCommand(trimmed.split(' ').first);
      return;
    }
    ref.read(searchQueryProvider.notifier).set(trimmed);
    widget.onSearchSubmitted?.call(trimmed);
  }

  void _onCommand(String command) {
    setState(() => _showSuggestions = false);
    if (command == '/clear') {
      _searchController.clear();
      ref.read(searchQueryProvider.notifier).set('');
      return;
    }
    widget.onCommand(command);
  }

  @override
  Widget build(BuildContext context) {
    final providerKey = ref.watch(activeProviderProvider);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: PilemSearchField(
                    controller: _searchController,
                    focusNode: _searchFocusNode,
                    onSubmitted: _submitSearch,
                    onChanged: _onSearchChanged,
                    onCommand: _onCommand,
                    onSuggestionSelected: (title) {
                      setState(() => _showSuggestions = false);
                      widget.onOpenTitle(title, Duration.zero);
                    },
                    suggestions: _suggestions,
                    showSuggestions: _showSuggestions,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              _ProviderBadgeChip(providerKey: providerKey),
            ],
          ),
          const SizedBox(height: 24),
          const _HeroBanner(),
          const SizedBox(height: 32),
          const Text(
            'Jelajah',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: PilemColors.text,
            ),
          ),
          const SizedBox(height: 12),
          _DiscoverGrid(onOpenBrowse: widget.onOpenBrowse),
          const SizedBox(height: 32),
          _ContinueWatchingDeck(onOpenTitle: widget.onOpenTitle),
          const SizedBox(height: 32),
          _FavoritesDeck(onOpenTitle: widget.onOpenTitle),
        ],
      ),
    );
  }
}

/// Badge provider aktif (tampil saja; pemilih provider = S17, worker lain).
class _ProviderBadgeChip extends StatelessWidget {
  const _ProviderBadgeChip({required this.providerKey});

  final String providerKey;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: providerKey == 'moviebox'
            ? PilemColors.accent
            : PilemColors.surfaceRaised,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        providerDisplayName(providerKey),
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: providerKey == 'moviebox'
              ? PilemColors.onAccent
              : PilemColors.text,
        ),
      ),
    );
  }
}

/// Hero statis (1 banner) dari judul trending pertama — tanpa carousel
/// otomatis yang berat (keputusan tugas M0).
class _HeroBanner extends ConsumerWidget {
  const _HeroBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return FutureBuilder<List<Title>>(
      future: ref.watch(catalogServiceProvider).browse(BrowsePreset.trending),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Container(
            height: 220,
            decoration: BoxDecoration(
              color: PilemColors.surfaceRaised,
              borderRadius: BorderRadius.circular(PilemColors.radiusLg),
            ),
          );
        }
        final titles = snapshot.data ?? const <Title>[];
        if (titles.isEmpty) return const SizedBox.shrink();
        final title = titles.first;
        return Container(
          height: 220,
          decoration: BoxDecoration(
            color: PilemColors.surface,
            borderRadius: BorderRadius.circular(PilemColors.radiusLg),
            border: Border.all(color: PilemColors.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: Row(
            children: [
              if (title.backdropUrl != null)
                Expanded(
                  flex: 2,
                  child: Image.network(
                    title.backdropUrl!,
                    height: 220,
                    fit: BoxFit.cover,
                    errorBuilder: (context, error, stackTrace) {
                      return Container(color: PilemColors.surfaceRaised);
                    },
                  ),
                ),
              Expanded(
                flex: 3,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Text(
                        'Sedang Tren',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: PilemColors.accent,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        title.title,
                        style: const TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w700,
                          color: PilemColors.text,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        [
                          if (title.releaseYear != null)
                            '${title.releaseYear}',
                          title.mediaType.label,
                          if (title.imdbRating != null)
                            'Rating ${formatRating(title.imdbRating)}',
                        ].join(' • '),
                        style: const TextStyle(
                          fontSize: 14,
                          color: PilemColors.textMuted,
                        ),
                      ),
                      if (title.overview != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          title.overview!,
                          style: const TextStyle(
                            fontSize: 14,
                            color: PilemColors.text,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Kartu kategori Discover (components.md §19): 6 preset BrowsePreset.
class _DiscoverGrid extends StatelessWidget {
  const _DiscoverGrid({required this.onOpenBrowse});

  final ValueChanged<BrowsePreset> onOpenBrowse;

  static const _icons = <BrowsePreset, IconData>{
    BrowsePreset.trending: Icons.trending_up,
    BrowsePreset.topRatedSeries: Icons.star_outline,
    BrowsePreset.topRatedAllTime: Icons.emoji_events_outlined,
    BrowsePreset.topRatedRecent: Icons.new_releases_outlined,
    BrowsePreset.latestReleases: Icons.calendar_today_outlined,
    BrowsePreset.mostWatched: Icons.visibility_outlined,
  };

  static const _descriptions = <BrowsePreset, String>{
    BrowsePreset.trending: 'Film dan serial yang paling banyak dicari.',
    BrowsePreset.topRatedSeries: 'Serial dengan rating tertinggi.',
    BrowsePreset.topRatedAllTime: 'Judul terbaik sepanjang masa.',
    BrowsePreset.topRatedRecent: 'Judul terbaru dengan rating tertinggi.',
    BrowsePreset.latestReleases: 'Rilisan paling baru di katalog.',
    BrowsePreset.mostWatched: 'Judul yang paling banyak ditonton.',
  };

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        crossAxisSpacing: 12,
        mainAxisSpacing: 12,
        childAspectRatio: 3.2,
      ),
      itemCount: BrowsePreset.values.length,
      itemBuilder: (context, index) {
        final preset = BrowsePreset.values[index];
        return Material(
          color: PilemColors.surfaceRaised,
          borderRadius: BorderRadius.circular(PilemColors.radiusMd),
          child: InkWell(
            onTap: () => onOpenBrowse(preset),
            borderRadius: BorderRadius.circular(PilemColors.radiusMd),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  Icon(
                    _icons[preset],
                    size: 28,
                    color: PilemColors.accent,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          preset.label,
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
                          _descriptions[preset]!,
                          style: const TextStyle(
                            fontSize: 12,
                            color: PilemColors.textMuted,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Deck "Lanjutkan Menonton" (maks. 5). Kosong → tidak tampil.
class _ContinueWatchingDeck extends ConsumerWidget {
  const _ContinueWatchingDeck({required this.onOpenTitle});

  final OpenTitleCallback onOpenTitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return FutureBuilder(
      future: ref
          .watch(watchHistoryRepositoryProvider)
          .listContinueWatching(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const SizedBox.shrink();
        }
        final entries = (snapshot.data ?? const []).take(5).toList();
        if (entries.isEmpty) return const SizedBox.shrink();
        return TitleRow(
          sectionTitle: 'Lanjutkan Menonton',
          children: entries.map((entry) {
            final title = Title(
              provider: entry.provider,
              subjectId: entry.subjectId,
              mediaType: MediaType.fromDbValue(entry.mediaType),
              title: entry.title,
              releaseYear: entry.releaseYear,
              posterUrl: entry.coverUrl,
              durationSeconds: entry.durationSeconds,
            );
            final resume = Duration(seconds: entry.progressSeconds);
            return PosterCard(
              title: title,
              progress: entry.progressRatio,
              resumeLabel: 'Lanjut dari ${formatPosition(entry.progressSeconds)}',
              onTap: () => onOpenTitle(title, resume),
            );
          }).toList(),
        );
      },
    );
  }
}

/// Deck "Favorit" (maks. 5). Kosong → ajakan (bila deck resume juga kosong,
/// Beranda hanya menampilkan Discover + ajakan ini).
class _FavoritesDeck extends ConsumerWidget {
  const _FavoritesDeck({required this.onOpenTitle});

  final OpenTitleCallback onOpenTitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return FutureBuilder(
      future: ref.watch(favoritesRepositoryProvider).listFavorites(),
      builder: (context, favSnapshot) {
        return FutureBuilder(
          future: ref
              .watch(watchHistoryRepositoryProvider)
              .listContinueWatching(),
          builder: (context, historySnapshot) {
            final favorites = (favSnapshot.data ?? const []).take(5).toList();
            final historyCount =
                (historySnapshot.data ?? const []).length;
            if (favSnapshot.connectionState == ConnectionState.waiting) {
              return const SizedBox.shrink();
            }
            if (favorites.isEmpty) {
              if (historyCount > 0) return const SizedBox.shrink();
              return const _EmptyDecksHint();
            }
            return TitleRow(
              sectionTitle: 'Favorit',
              children: favorites.map((fav) {
                final title = Title(
                  provider: fav.provider,
                  subjectId: fav.subjectId,
                  mediaType: MediaType.fromDbValue(fav.mediaType),
                  title: fav.title,
                  releaseYear: fav.releaseYear,
                  posterUrl: fav.coverUrl,
                );
                return PosterCard(
                  title: title,
                  onTap: () => onOpenTitle(title, Duration.zero),
                );
              }).toList(),
            );
          },
        );
      },
    );
  }
}

/// Teks ajakan saat kedua deck kosong (hanya Discover yang tampil).
class _EmptyDecksHint extends StatelessWidget {
  const _EmptyDecksHint();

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
      child: const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Belum ada yang ditonton',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: PilemColors.text,
            ),
          ),
          SizedBox(height: 4),
          Text(
            'Cari film atau serial di atas, lalu tandai favorit supaya cepat '
            'ditemukan lagi. Judul yang kamu tonton sebagian akan muncul di '
            'Lanjutkan Menonton.',
            style: TextStyle(fontSize: 14, color: PilemColors.textMuted),
          ),
        ],
      ),
    );
  }
}
