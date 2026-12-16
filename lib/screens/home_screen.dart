import 'dart:async';

import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_shell.dart';
import '../data/fake_catalog_service.dart';
import '../data/repositories.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../services/provider_helpers.dart';
import '../utils/platform_info.dart';
import '../widgets/pilem_motion.dart';
import '../widgets/poster_card.dart';

/// Beranda (gaya preview resmi Pilem):
/// - Hero Carousel (maks. 4 judul unggulan dari feed trending, auto-slide 6 dtk)
/// - Lanjutkan Menonton (dari WatchHistoryRepository)
/// - Trending Sekarang (dengan ranking angka 1..10)
/// - Baru Ditambahkan — Film & Serial
/// - Favorit (dari FavoritesRepository, atau ajakan ringkas bila keduanya kosong)
/// - Jelajahi (grid 2 kolom 6 preset BrowsePreset)
/// - Footer aplikasi
///
/// Tanpa banner "Buat akun gratis", menu akun "Tamu", maupun tombol Live Chat.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({
    super.key,
    required this.onOpenTitle,
    required this.onOpenBrowse,
    required this.onCommand,
    this.onSearchSubmitted,
    this.onOpenTypeFilter,
    this.onPlayTitle,
    this.onOpenHistory,
  });

  /// Buka detail judul; [Duration] = posisi resume (nol = dari awal).
  final OpenTitleCallback onOpenTitle;

  /// Buka Jelajah dengan preset terpilih.
  final ValueChanged<BrowsePreset> onOpenBrowse;

  /// Perintah `/` terpilih (mis. '/browse', '/history').
  final ValueChanged<String> onCommand;

  /// Query pencarian disubmit.
  final ValueChanged<String>? onSearchSubmitted;

  /// Buka layar pencarian dengan filter tipe Film/Serial.
  final ValueChanged<MediaType>? onOpenTypeFilter;

  /// Putar langsung dari Hero Carousel.
  final ValueChanged<Title>? onPlayTitle;

  /// Buka layar Riwayat ("Lihat semua" Lanjutkan Menonton).
  final VoidCallback? onOpenHistory;

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  CatalogService? _lastCatalog;
  String? _lastProviderKey;
  Future<List<Title>>? _trendingFuture;
  Future<List<Title>>? _latestFuture;
  Future<List<Title>>? _topSeriesFuture;

  void _ensureBrowseFutures(CatalogService catalog, String providerKey) {
    if (_lastCatalog == catalog &&
        _lastProviderKey == providerKey &&
        _trendingFuture != null &&
        _latestFuture != null &&
        _topSeriesFuture != null) {
      return;
    }
    _lastCatalog = catalog;
    _lastProviderKey = providerKey;
    _trendingFuture = catalog.browse(BrowsePreset.trending);
    _latestFuture = catalog.browse(BrowsePreset.latestReleases);
    _topSeriesFuture = catalog.browse(BrowsePreset.topRatedSeries);
  }

  @override
  Widget build(BuildContext context) {
    final catalog = ref.watch(catalogServiceProvider);
    final providerKey = ref.watch(activeProviderProvider);
    _ensureBrowseFutures(catalog, providerKey);

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: pilemMaxContentWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _HeroCarousel(
                    future: _trendingFuture!,
                    onPlayTitle: (title) {
                      if (widget.onPlayTitle != null) {
                        widget.onPlayTitle!(title);
                      } else {
                        widget.onOpenTitle(title, Duration.zero);
                      }
                    },
                    onOpenTitle: (title) =>
                        widget.onOpenTitle(title, Duration.zero),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 36),
                        _ContinueWatchingDeck(
                          onOpenTitle: widget.onOpenTitle,
                          onSeeAll: widget.onOpenHistory,
                        ),
                        _CatalogRowSection(
                          title: 'Trending Sekarang',
                          future: _trendingFuture!,
                          ranked: true,
                          onSeeAll: () =>
                              widget.onOpenBrowse(BrowsePreset.trending),
                          onOpenTitle: (t) =>
                              widget.onOpenTitle(t, Duration.zero),
                        ),
                        _CatalogRowSection(
                          title: 'Film Indonesia',
                          future: _trendingFuture!,
                          titleFilter: isIndonesianTitle,
                          topSpacing: 40,
                          ranked: false,
                          onSeeAll: () =>
                              widget.onOpenBrowse(BrowsePreset.trending),
                          onOpenTitle: (t) =>
                              widget.onOpenTitle(t, Duration.zero),
                        ),
                        const SizedBox(height: 40),
                        _CatalogRowSection(
                          title: 'Baru Ditambahkan — Film',
                          future: _latestFuture!,
                          mediaTypeFilter: MediaType.movie,
                          ranked: false,
                          onSeeAll: () {
                            if (widget.onOpenTypeFilter != null) {
                              widget.onOpenTypeFilter!(MediaType.movie);
                            } else {
                              widget.onOpenBrowse(BrowsePreset.latestReleases);
                            }
                          },
                          onOpenTitle: (t) =>
                              widget.onOpenTitle(t, Duration.zero),
                        ),
                        const SizedBox(height: 40),
                        _CatalogRowSection(
                          title: 'Baru Ditambahkan — Serial',
                          future: _topSeriesFuture!,
                          mediaTypeFilter: MediaType.series,
                          ranked: false,
                          onSeeAll: () {
                            if (widget.onOpenTypeFilter != null) {
                              widget.onOpenTypeFilter!(MediaType.series);
                            } else {
                              widget.onOpenBrowse(BrowsePreset.topRatedSeries);
                            }
                          },
                          onOpenTitle: (t) =>
                              widget.onOpenTitle(t, Duration.zero),
                        ),
                        const SizedBox(height: 40),
                        _FavoritesDeck(onOpenTitle: widget.onOpenTitle),
                        const SizedBox(height: 40),
                        const Text(
                          'Jelajahi',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                            color: PilemColors.text,
                          ),
                        ),
                        const SizedBox(height: 16),
                        _DiscoverGrid(onOpenBrowse: widget.onOpenBrowse),
                        const SizedBox(height: 48),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const PilemFooter(),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Hero Carousel (auto-slide 6 dtk, pause saat hover, panah + dot indikator)
// ---------------------------------------------------------------------------

class _HeroCarousel extends ConsumerStatefulWidget {
  const _HeroCarousel({
    required this.future,
    required this.onPlayTitle,
    required this.onOpenTitle,
  });

  final Future<List<Title>> future;
  final ValueChanged<Title> onPlayTitle;
  final ValueChanged<Title> onOpenTitle;

  @override
  ConsumerState<_HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends ConsumerState<_HeroCarousel> {
  int _index = 0;
  Timer? _timer;
  bool _hovered = false;
  int _slideCount = 0;
  Set<String> _favoriteIds = {};

  @override
  void initState() {
    super.initState();
    _loadFavoriteIds();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _loadFavoriteIds() async {
    try {
      final favs = await ref.read(favoritesRepositoryProvider).listFavorites();
      if (!mounted) return;
      setState(() {
        _favoriteIds = favs.map((f) => '${f.provider}|${f.subjectId}').toSet();
      });
    } catch (_) {
      // Abaikan jika DB belum siap.
    }
  }

  Future<void> _toggleFavorite(Title title) async {
    final nowFav = await ref
        .read(favoritesRepositoryProvider)
        .toggleFavorite(
          provider: title.provider,
          subjectId: title.subjectId,
          title: title.title,
          coverUrl: title.posterUrl,
          mediaType: title.mediaType,
          releaseYear: title.releaseYear,
        );
    if (!mounted) return;
    final key = '${title.provider}|${title.subjectId}';
    setState(() {
      if (nowFav) {
        _favoriteIds.add(key);
      } else {
        _favoriteIds.remove(key);
      }
    });
    ref
        .read(toastProvider.notifier)
        .showSuccess(
          nowFav ? 'Ditambahkan ke Daftar Saya' : 'Dihapus dari Daftar Saya',
          title.title,
        );
  }

  void _ensureTimer(int count) {
    if (count <= 1) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    if (_slideCount == count && _timer != null) return;
    _slideCount = count;
    _restartTimer();
  }

  void _restartTimer() {
    _timer?.cancel();
    if (_slideCount <= 1 || _hovered) return;
    _timer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (!mounted || _hovered || _slideCount <= 1) return;
      setState(() => _index = (_index + 1) % _slideCount);
    });
  }

  void _go(int next, int count) {
    if (count <= 0) return;
    setState(() => _index = (next + count) % count);
    _restartTimer();
  }

  @override
  void didUpdateWidget(covariant _HeroCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.future != widget.future) {
      _index = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Title>>(
      future: widget.future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Container(
            height: 520,
            color: PilemColors.surface,
          );
        }
        final slides = (snapshot.data ?? const <Title>[]).take(4).toList();
        if (slides.isEmpty) return const SizedBox.shrink();
        if (_index >= slides.length) _index = 0;
        _ensureTimer(slides.length);

        final current = slides[_index];
        final isFav = _favoriteIds.contains(
          '${current.provider}|${current.subjectId}',
        );
        final metaParts = <String>[
          if (current.releaseYear != null) '${current.releaseYear}',
          if (current.durationSeconds != null)
            formatDuration(current.durationSeconds),
          if (current.genres.isNotEmpty) current.genres.take(3).join(', '),
        ];

        final compact = isCompactLayout(context);
        return Padding(
          padding: compact
              ? const EdgeInsets.fromLTRB(12, 10, 12, 0)
              : EdgeInsets.zero,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(compact ? 16 : 0),
            child: MouseRegion(
              onEnter: (_) {
                _hovered = true;
                _timer?.cancel();
              },
              onExit: (_) {
                _hovered = false;
                _restartTimer();
              },
              child: SizedBox(
                height: compact ? 404 : 520,
                width: double.infinity,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 500),
                      child: SizedBox.expand(
                        key: ValueKey('${current.provider}:${current.subjectId}'),
                        child: PilemNetworkImage(
                          url: current.backdropUrl ?? current.posterUrl,
                          title: current.title,
                          provider: current.provider,
                          showInitialsFallback: false,
                        ),
                      ),
                    ),
                    // Gradient overlay horizontal + bottom fade ke #0A0F0D
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.centerLeft,
                          end: Alignment.centerRight,
                          stops: const [0.0, 0.45, 0.75, 1.0],
                          colors: [
                            PilemColors.bg.withValues(alpha: 0.92),
                            PilemColors.bg.withValues(alpha: 0.68),
                            PilemColors.bg.withValues(alpha: 0.20),
                            PilemColors.bg.withValues(alpha: 0.35),
                          ],
                        ),
                      ),
                    ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment.topCenter,
                          stops: const [0.0, 0.45],
                          colors: [
                            PilemColors.bg,
                            PilemColors.bg.withValues(alpha: 0.0),
                          ],
                        ),
                      ),
                    ),
                    // Konten kiri
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: compact ? 16 : 56,
                        vertical: compact ? 22 : 0,
                      ),
                      child: Align(
                        alignment: compact
                            ? Alignment.bottomLeft
                            : Alignment.centerLeft,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 640),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: PilemColors.accent,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  current.mediaType == MediaType.series
                                      ? 'SERIAL'
                                      : 'FILM',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 1.2,
                                    color: PilemColors.onAccent,
                                  ),
                                ),
                              ),
                              SizedBox(height: compact ? 8 : 12),
                              Text(
                                current.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: compact ? 22 : 40,
                                  fontWeight: FontWeight.w900,
                                  height: 1.12,
                                  letterSpacing: -0.6,
                                  color: PilemColors.text,
                                ),
                              ),
                              SizedBox(height: compact ? 8 : 12),
                              Wrap(
                                crossAxisAlignment: WrapCrossAlignment.center,
                                spacing: 8,
                                runSpacing: 4,
                                children: [
                                  if (current.imdbRating != null)
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(
                                          Icons.star,
                                          size: 15,
                                          color: PilemColors.warning,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          current.imdbRating!.toStringAsFixed(1),
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700,
                                            color: PilemColors.warning,
                                          ),
                                        ),
                                      ],
                                    ),
                                  if (current.imdbRating != null &&
                                      metaParts.isNotEmpty)
                                    const Text(
                                      '·',
                                      style: TextStyle(
                                        color: PilemColors.textMuted2,
                                      ),
                                    ),
                                  if (metaParts.isNotEmpty)
                                    Text(
                                      metaParts.join('  ·  '),
                                      style: const TextStyle(
                                        fontSize: 13,
                                        color: PilemColors.textMuted2,
                                      ),
                                    ),
                                ],
                              ),
                              if (current.overview != null &&
                                  current.overview!.trim().isNotEmpty) ...[
                                SizedBox(height: compact ? 8 : 12),
                                Text(
                                  current.overview!,
                                  maxLines: compact ? 2 : 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: compact ? 12.5 : 15,
                                    height: 1.45,
                                    color: PilemColors.textMuted2,
                                  ),
                                ),
                              ],
                              SizedBox(height: compact ? 14 : 20),
                              Wrap(
                                spacing: 10,
                                runSpacing: 10,
                                children: [
                                  PilemBounceTap(
                                    onTap: () => widget.onPlayTitle(current),
                                    child: ElevatedButton.icon(
                                      onPressed: () =>
                                          widget.onPlayTitle(current),
                                      style: ElevatedButton.styleFrom(
                                        minimumSize: Size(
                                          0,
                                          compact ? 42 : 48,
                                        ),
                                        padding: EdgeInsets.symmetric(
                                          horizontal: compact ? 16 : 20,
                                        ),
                                      ),
                                      icon: const Icon(
                                        Icons.play_arrow,
                                        size: 20,
                                      ),
                                      label: Text(
                                        compact ? 'Tonton' : 'Tonton Sekarang',
                                      ),
                                    ),
                                  ),
                                  PilemBounceTap(
                                    onTap: () => _toggleFavorite(current),
                                    child: OutlinedButton(
                                      onPressed: () => _toggleFavorite(current),
                                      style: OutlinedButton.styleFrom(
                                        minimumSize: Size(
                                          0,
                                          compact ? 42 : 48,
                                        ),
                                        padding: EdgeInsets.symmetric(
                                          horizontal: compact ? 14 : 20,
                                        ),
                                      ),
                                      child: Text(
                                        isFav
                                            ? '✓ Tersimpan'
                                            : (compact
                                                ? '+ Daftar'
                                                : '+ Daftar Saya'),
                                      ),
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: () =>
                                        widget.onOpenTitle(current),
                                    style: TextButton.styleFrom(
                                      minimumSize: Size(0, compact ? 42 : 48),
                                      foregroundColor: PilemColors.textMuted2,
                                    ),
                                    child: const Text('Detail'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (slides.length > 1) ...[
                      if (!compact) ...[
                        Positioned(
                          left: 12,
                          top: 0,
                          bottom: 0,
                          child: Center(
                            child: Material(
                              color: Colors.black.withValues(alpha: 0.4),
                              shape: const CircleBorder(),
                              child: IconButton(
                                tooltip: 'Slide sebelumnya',
                                onPressed: () => _go(_index - 1, slides.length),
                                icon: const Icon(
                                  Icons.chevron_left,
                                  color: PilemColors.text,
                                ),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          right: 12,
                          top: 0,
                          bottom: 0,
                          child: Center(
                            child: Material(
                              color: Colors.black.withValues(alpha: 0.4),
                              shape: const CircleBorder(),
                              child: IconButton(
                                tooltip: 'Slide berikutnya',
                                onPressed: () => _go(_index + 1, slides.length),
                                icon: const Icon(
                                  Icons.chevron_right,
                                  color: PilemColors.text,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                      Positioned(
                        left: compact ? 16 : 32,
                        bottom: compact ? 12 : 20,
                        child: Row(
                          children: [
                            for (var i = 0; i < slides.length; i++) ...[
                              GestureDetector(
                                onTap: () => _go(i, slides.length),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 220),
                                  width: i == _index ? 24 : 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: i == _index
                                        ? PilemColors.accent
                                        : Colors.white.withValues(alpha: 0.45),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                ),
                              ),
                              if (i < slides.length - 1)
                                const SizedBox(width: 8),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Baris katalog (Trending / Baru Ditambahkan Film & Serial)
// ---------------------------------------------------------------------------

class _CatalogRowSection extends StatelessWidget {
  const _CatalogRowSection({
    required this.title,
    required this.future,
    required this.ranked,
    required this.onSeeAll,
    required this.onOpenTitle,
    this.mediaTypeFilter,
    this.titleFilter,
    this.topSpacing = 0,
  });

  final String title;
  final Future<List<Title>> future;
  final MediaType? mediaTypeFilter;
  final bool Function(Title)? titleFilter;
  final double topSpacing;
  final bool ranked;
  final VoidCallback onSeeAll;
  final ValueChanged<Title> onOpenTitle;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Title>>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          if (titleFilter != null) return const SizedBox.shrink();
          return TitleRow(
            sectionTitle: title,
            onSeeAll: onSeeAll,
            children: List.generate(6, (_) => const SkeletonPosterCard()),
          );
        }
        final all = snapshot.data ?? const <Title>[];
        if (all.isEmpty) return const SizedBox.shrink();
        final byType = mediaTypeFilter == null
            ? all
            : all.where((t) => t.mediaType == mediaTypeFilter).toList();
        final baseList = byType.isEmpty && titleFilter == null ? all : byType;
        final List<Title> list;
        if (titleFilter != null) {
          final matching = baseList.where(titleFilter!).take(10).toList();
          if (matching.isEmpty) return const SizedBox.shrink();
          list = matching;
        } else {
          list = baseList.take(10).toList();
        }

        final row = TitleRow(
          sectionTitle: title,
          topPadding: ranked ? 14 : 0,
          onSeeAll: onSeeAll,
          children: [
            for (var i = 0; i < list.length; i++)
              PosterCard(
                title: list[i],
                rank: ranked ? i + 1 : null,
                onTap: () => onOpenTitle(list[i]),
              ),
          ],
        );
        if (topSpacing > 0) {
          return Padding(
            padding: EdgeInsets.only(top: topSpacing),
            child: row,
          );
        }
        return row;
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Kartu kategori Jelajahi (grid 2 kolom sesuai preview)
// ---------------------------------------------------------------------------

class _DiscoverGrid extends StatelessWidget {
  const _DiscoverGrid({required this.onOpenBrowse});

  final ValueChanged<BrowsePreset> onOpenBrowse;

  static const _icons = <BrowsePreset, IconData>{
    BrowsePreset.trending: Icons.trending_up,
    BrowsePreset.topRatedSeries: Icons.tv_outlined,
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
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 640 ? 2 : 1;
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: 16,
            mainAxisSpacing: 16,
            mainAxisExtent: 96,
          ),
          itemCount: BrowsePreset.values.length,
          itemBuilder: (context, index) {
            final preset = BrowsePreset.values[index];
            return Material(
              color: PilemColors.surface,
              borderRadius: BorderRadius.circular(PilemColors.radiusLg),
              child: InkWell(
                onTap: () => onOpenBrowse(preset),
                borderRadius: BorderRadius.circular(PilemColors.radiusLg),
                hoverColor: PilemColors.surfaceRaised,
                child: Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(PilemColors.radiusLg),
                    border: Border.all(color: PilemColors.border),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: PilemColors.accentSoft,
                          borderRadius: BorderRadius.circular(
                            PilemColors.radiusMd,
                          ),
                        ),
                        child: Icon(
                          _icons[preset],
                          size: 24,
                          color: PilemColors.accent,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              preset.label,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: PilemColors.text,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _descriptions[preset]!,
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
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// Deck "Lanjutkan Menonton" (maks. 6). Kosong → tidak tampil.
class _ContinueWatchingDeck extends ConsumerWidget {
  const _ContinueWatchingDeck({
    required this.onOpenTitle,
    this.onSeeAll,
  });

  final OpenTitleCallback onOpenTitle;
  final VoidCallback? onSeeAll;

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
        final entries = (snapshot.data ?? const []).take(6).toList();
        if (entries.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(bottom: 40),
          child: TitleRow(
            sectionTitle: 'Lanjutkan Menonton',
            rowHeight: 380,
            onSeeAll: onSeeAll,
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
                resumeLabel:
                    'Lanjut dari ${formatPosition(entry.progressSeconds)}',
                onTap: () => onOpenTitle(title, resume),
              );
            }).toList(),
          ),
        );
      },
    );
  }
}

/// Deck "Favorit" (maks. 6). Kosong → ajakan bila deck resume juga kosong.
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
            final favorites = (favSnapshot.data ?? const []).take(6).toList();
            final historyCount = (historySnapshot.data ?? const []).length;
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

/// Teks ajakan saat kedua deck lokal kosong.
class _EmptyDecksHint extends StatelessWidget {
  const _EmptyDecksHint();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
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
            'Cari film atau serial lewat ikon cari di atas, lalu tandai '
            'favorit supaya cepat ditemukan lagi. Judul yang kamu tonton '
            'sebagian akan muncul di Lanjutkan Menonton.',
            style: TextStyle(fontSize: 14, color: PilemColors.textMuted),
          ),
        ],
      ),
    );
  }
}
