import 'dart:async';
import 'dart:ui';

import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_shell.dart';
import '../data/app_database.dart' show ContinueWatchingEntry;
import '../data/fake_catalog_service.dart';
import '../data/repositories.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../services/provider_helpers.dart';
import '../utils/platform_info.dart';
import '../widgets/poster_card.dart';

/// Beranda Pilem (`design.md`):
/// - Tarik dari atas ke bawah (pull-to-refresh) untuk menyegarkan katalog.
/// - Hero carousel penuh (geser menyamping + auto-slide 6 dtk), tombol Putar
///   hijau zamrud, Detail, dan Watchlist (+).
/// - Tab kategori (`Semua`, `Film`, `Serial`, `Anime`, `Indonesia`).
/// - Lanjut Nonton (kartu 16:9 dengan bilah kemajuan & sisa waktu).
/// - Top 10 Hari Ini (angka ranking besar bergaris hijau zamrud).
/// - Nonton Sesuai Suasana (4 kartu mood).
/// - Untuk Kamu, Film Indonesia, dan Serial & Anime.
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
    this.onOpenSearch,
    this.onOpenSettings,
  });

  final OpenTitleCallback onOpenTitle;
  final ValueChanged<BrowsePreset> onOpenBrowse;
  final ValueChanged<String> onCommand;
  final ValueChanged<String>? onSearchSubmitted;
  final ValueChanged<MediaType>? onOpenTypeFilter;
  final ValueChanged<Title>? onPlayTitle;
  final VoidCallback? onOpenHistory;
  final VoidCallback? onOpenSearch;
  final VoidCallback? onOpenSettings;

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  static const List<String> _categories = [
    'Semua',
    'Film',
    'Serial',
    'Anime',
    'Indonesia',
  ];

  CatalogService? _lastCatalog;
  String? _lastProviderKey;
  Future<List<Title>>? _feedFuture;
  Future<List<ContinueWatchingEntry>>? _continueFuture;
  String _selectedCategory = 'Semua';

  /// Cache daftar per kategori (kapsul di bawah hero) supaya berpindah
  /// kategori tidak memuat ulang dari jaringan.
  final Map<String, Future<List<Title>>> _categoryFutures = {};

  /// Baris rekomendasi kurasi: label tampil, kata kunci "Lihat semua",
  /// dan judul-judul yang dicari satu per satu ke katalog.
  static const List<({String label, String keyword, List<String> titles})>
  _curatedRows = [
    (
      label: 'Netflix Originals',
      keyword: 'Netflix',
      titles: [
        'Wednesday',
        'Stranger Things',
        'Squid Game',
        'Money Heist',
        'The Witcher',
        'Bridgerton',
        'Extraction',
        'Glass Onion',
      ],
    ),
    (
      label: 'Animation',
      keyword: 'Animation',
      titles: [
        'Inside Out',
        'Toy Story',
        'Minions',
        'Kung Fu Panda',
        'Spider-Man Across the Spider-Verse',
        'The Wild Robot',
        'Moana',
        'Despicable Me',
      ],
    ),
    (
      label: 'Marvel',
      keyword: 'Marvel',
      titles: [
        'Avengers',
        'Spider-Man',
        'Iron Man',
        'Thor',
        'Black Panther',
        'Doctor Strange',
        'Guardians of the Galaxy',
        'Deadpool',
      ],
    ),
    (
      label: 'Drama Korea',
      keyword: 'Korean drama',
      titles: [
        'Squid Game',
        'Crash Landing on You',
        'Queen of Tears',
        'My Demon',
        'Vincenzo',
        'Business Proposal',
        'True Beauty',
        'Goblin',
      ],
    ),
  ];

  final Map<String, Future<List<Title>>> _curatedFutures = {};

  void _ensureFutures(CatalogService catalog, String providerKey) {
    if (_lastCatalog == catalog &&
        _lastProviderKey == providerKey &&
        _feedFuture != null) {
      return;
    }
    _lastCatalog = catalog;
    _lastProviderKey = providerKey;
    _categoryFutures.clear();
    _curatedFutures.clear();
    _feedFuture = catalog.browse(BrowsePreset.trending);
    _continueFuture = ref
        .read(watchHistoryRepositoryProvider)
        .listContinueWatching();
  }

  Future<void> _handleRefresh() async {
    final catalog = ref.read(catalogServiceProvider);
    final freshFeed = catalog.refreshBrowse(BrowsePreset.trending);
    final freshContinue = ref
        .read(watchHistoryRepositoryProvider)
        .listContinueWatching();
    setState(() {
      _categoryFutures.clear();
      _curatedFutures.clear();
      _feedFuture = freshFeed;
      _continueFuture = freshContinue;
    });
    try {
      await freshFeed;
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .showInfo(
            'Beranda diperbarui',
            'Daftar film terbaru berhasil dimuat.',
          );
    } catch (_) {
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .showWarning(
            'Gagal menyegarkan',
            'Mencoba kembali sumber lain sebentar lagi.',
          );
    }
  }

  List<Title> _filterByCategory(List<Title> all, String category) {
    switch (category) {
      case 'Film':
        return all.where((t) => t.mediaType == MediaType.movie).toList();
      case 'Serial':
        return all.where((t) => t.mediaType == MediaType.series).toList();
      case 'Anime':
        return all.where(_isAnimeTitle).toList();
      case 'Indonesia':
        return all.where(isIndonesianTitle).toList();
      default:
        return all;
    }
  }

  bool _isAnimeTitle(Title t) {
    if (t.provider == 'samehadaku') return true;
    return t.genres.any(
      (g) =>
          g.toLowerCase().contains('anime') ||
          g.toLowerCase().contains('animasi'),
    );
  }

  List<Title> _dedupeTitles(Iterable<Title> titles, {int cap = 20}) {
    final seen = <String>{};
    final out = <Title>[];
    for (final t in titles) {
      if (!seen.add('${t.provider}|${t.subjectId}')) continue;
      out.add(t);
      if (out.length >= cap) break;
    }
    return out;
  }

  /// Daftar asli untuk kapsul kategori: gabungan judul dari feed tren dan
  /// pencarian/jelajah katalog, bukan sekadar menyaring feed. Hasil
  /// di-cache per kategori selama beranda hidup.
  Future<List<Title>> _categoryFuture(
    CatalogService catalog,
    List<Title> feed,
    String category,
  ) {
    return _categoryFutures.putIfAbsent(category, () async {
      final fromFeed = _filterByCategory(feed, category);
      try {
        switch (category) {
          case 'Film':
            final latest = await catalog.browse(BrowsePreset.latestReleases);
            return _dedupeTitles([
              ...fromFeed,
              ...latest.where((t) => t.mediaType == MediaType.movie),
            ]);
          case 'Serial':
            final series = await catalog.browse(BrowsePreset.topRatedSeries);
            return _dedupeTitles([
              ...fromFeed,
              ...series.where((t) => t.mediaType == MediaType.series),
            ]);
          case 'Anime':
            final found = await catalog.searchTitles('anime');
            return _dedupeTitles([...fromFeed, ...found.where(_isAnimeTitle)]);
          case 'Indonesia':
            final found = await catalog.searchTitles('Indonesia');
            return _dedupeTitles([
              ...fromFeed,
              ...found.where(isIndonesianTitle),
            ]);
          default:
            return _dedupeTitles(feed);
        }
      } catch (_) {
        // Jaringan gagal: tampilkan yang sudah ada dari feed.
        return _dedupeTitles(fromFeed);
      }
    });
  }

  /// Baris rekomendasi kurasi: cari tiap judul, ambil hasil pertama yang
  /// judul ternormalisasinya mengandung judul kurasi. Kegagalan satu judul
  /// tidak menggagalkan barisnya; baris kosong disembunyikan.
  Future<List<Title>> _curatedFuture(
    CatalogService catalog,
    ({String label, String keyword, List<String> titles}) row,
  ) {
    return _curatedFutures.putIfAbsent(row.label, () async {
      final results = await Future.wait(
        row.titles.map((curated) async {
          try {
            final found = await catalog.searchTitles(curated);
            final wanted = normalizeMatchTitle(curated);
            for (final t in found) {
              if (normalizeMatchTitle(t.title).contains(wanted)) return t;
            }
          } catch (_) {}
          return null;
        }),
      );
      return _dedupeTitles(results.whereType<Title>(), cap: 12);
    });
  }

  void _openSearch(String keyword) {
    if (widget.onSearchSubmitted != null) {
      widget.onSearchSubmitted!(keyword);
    } else if (widget.onOpenSearch != null) {
      widget.onOpenSearch!();
    }
  }

  @override
  Widget build(BuildContext context) {
    final catalog = ref.watch(catalogServiceProvider);
    final providerKey = ref.watch(activeProviderProvider);
    final posterSize = ref.watch(posterSizeProvider);
    final compact = isCompactLayout(context);
    _ensureFutures(catalog, providerKey);

    final padX = compact ? 18.0 : 36.0;
    final posterW = (compact ? 128.0 : 158.0) * posterWidthScale(posterSize);

    return ScrollConfiguration(
      behavior: const _PullScrollBehavior(),
      child: RefreshIndicator(
        color: PilemColors.accent,
        backgroundColor: PilemColors.surface,
        onRefresh: _handleRefresh,
        child: FutureBuilder<List<Title>>(
          future: _feedFuture,
          builder: (context, snapshot) {
            final isLoading =
                snapshot.connectionState == ConnectionState.waiting &&
                !snapshot.hasData;
            final feed = snapshot.data ?? const <Title>[];
            final indonesian = feed.where(isIndonesianTitle).toList();
            final seriesAndAnime = feed
                .where(
                  (t) => t.mediaType == MediaType.series || _isAnimeTitle(t),
                )
                .toList();

            return SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _HeroCarousel(
                    titles: feed.take(4).toList(),
                    loading: isLoading,
                    compact: compact,
                    onPlayTitle: (title) {
                      if (widget.onPlayTitle != null) {
                        widget.onPlayTitle!(title);
                      } else {
                        widget.onOpenTitle(title, Duration.zero);
                      }
                    },
                    onOpenTitle: (title) =>
                        widget.onOpenTitle(title, Duration.zero),
                    onOpenSearch: widget.onOpenSearch,
                    onOpenSettings: widget.onOpenSettings,
                  ),
                  const SizedBox(height: 18),
                  // Tab kategori di bawah hero.
                  SizedBox(
                    height: 40,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: EdgeInsets.symmetric(horizontal: padX),
                      itemCount: _categories.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (context, index) {
                        final cat = _categories[index];
                        final active = _selectedCategory == cat;
                        return _CategoryPill(
                          label: cat,
                          active: active,
                          onTap: () => setState(() => _selectedCategory = cat),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 22),
                  _ContinueWatchingSection(
                    future: _continueFuture!,
                    compact: compact,
                    padX: padX,
                    onOpenTitle: widget.onOpenTitle,
                    onSeeAll: widget.onOpenHistory,
                  ),
                  _PosterHorizontalSection(
                    title: 'Top 10 Hari Ini',
                    titles: feed.take(10).toList(),
                    loading: isLoading,
                    ranked: true,
                    padX: padX,
                    posterWidth: compact ? 114 : 138,
                    onSeeAll: () => widget.onOpenBrowse(BrowsePreset.trending),
                    onOpenTitle: (t) => widget.onOpenTitle(t, Duration.zero),
                  ),
                  const SizedBox(height: 26),
                  _MoodDiscoverySection(
                    compact: compact,
                    padX: padX,
                    onPickMood: (mood, query) {
                      ref
                          .read(toastProvider.notifier)
                          .showInfo('Suasana dipilih', mood);
                      if (widget.onSearchSubmitted != null) {
                        widget.onSearchSubmitted!(query);
                      } else if (widget.onOpenSearch != null) {
                        widget.onOpenSearch!();
                      }
                    },
                  ),
                  const SizedBox(height: 26),
                  FutureBuilder<List<Title>>(
                    future: isLoading
                        ? null
                        : _categoryFuture(catalog, feed, _selectedCategory),
                    builder: (context, catSnapshot) {
                      final catLoading =
                          isLoading ||
                          (catSnapshot.connectionState ==
                                  ConnectionState.waiting &&
                              !catSnapshot.hasData);
                      final catTitles =
                          catSnapshot.data ??
                          _filterByCategory(feed, _selectedCategory);
                      return _PosterHorizontalSection(
                        title: _selectedCategory == 'Semua'
                            ? 'Untuk Kamu'
                            : 'Kategori $_selectedCategory',
                        titles: catTitles.take(14).toList(),
                        loading: catLoading,
                        padX: padX,
                        posterWidth: posterW,
                        onSeeAll: () {
                          switch (_selectedCategory) {
                            case 'Semua':
                              widget.onOpenBrowse(BrowsePreset.trending);
                            case 'Film':
                              widget.onOpenBrowse(BrowsePreset.latestReleases);
                            case 'Serial':
                              widget.onOpenBrowse(BrowsePreset.topRatedSeries);
                            case 'Anime':
                              _openSearch('anime');
                            case 'Indonesia':
                              _openSearch('Indonesia');
                          }
                        },
                        onOpenTitle: (t) =>
                            widget.onOpenTitle(t, Duration.zero),
                      );
                    },
                  ),
                  // Baris rekomendasi kurasi (dimuat setelah feed tampil).
                  if (!isLoading)
                    for (final row in _curatedRows)
                      FutureBuilder<List<Title>>(
                        future: _curatedFuture(catalog, row),
                        builder: (context, rowSnapshot) {
                          final rowTitles = rowSnapshot.data ?? const <Title>[];
                          if (rowTitles.isEmpty) {
                            return const SizedBox.shrink();
                          }
                          return Padding(
                            padding: const EdgeInsets.only(top: 26),
                            child: _PosterHorizontalSection(
                              title: row.label,
                              titles: rowTitles,
                              loading: false,
                              padX: padX,
                              posterWidth: posterW,
                              onSeeAll: () => _openSearch(row.keyword),
                              onOpenTitle: (t) =>
                                  widget.onOpenTitle(t, Duration.zero),
                            ),
                          );
                        },
                      ),
                  if (indonesian.isNotEmpty) ...[
                    const SizedBox(height: 26),
                    _PosterHorizontalSection(
                      title: 'Film Indonesia',
                      titles: indonesian.take(14).toList(),
                      loading: false,
                      padX: padX,
                      posterWidth: posterW,
                      onSeeAll: () => _openSearch('Indonesia'),
                      onOpenTitle: (t) => widget.onOpenTitle(t, Duration.zero),
                    ),
                  ],
                  if (seriesAndAnime.isNotEmpty) ...[
                    const SizedBox(height: 26),
                    _PosterHorizontalSection(
                      title: 'Serial & Anime',
                      titles: seriesAndAnime.take(14).toList(),
                      loading: false,
                      padX: padX,
                      posterWidth: posterW,
                      onSeeAll: () =>
                          widget.onOpenBrowse(BrowsePreset.topRatedSeries),
                      onOpenTitle: (t) => widget.onOpenTitle(t, Duration.zero),
                    ),
                  ],
                  SizedBox(height: compact ? 116 : 56),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Izinkan geser mouse & sentuh agar pull-to-refresh dan baris horizontal
/// mulus di Windows maupun Android.
class _PullScrollBehavior extends MaterialScrollBehavior {
  const _PullScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
  };
}

class _CategoryPill extends StatelessWidget {
  const _CategoryPill({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active ? PilemColors.accent : PilemColors.surface,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active ? PilemColors.accent : PilemColors.border,
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: active ? PilemColors.onAccent : PilemColors.text,
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Hero Carousel penuh (geser menyamping + auto-slide 6 dtk)
// ---------------------------------------------------------------------------

class _HeroCarousel extends ConsumerStatefulWidget {
  const _HeroCarousel({
    required this.titles,
    required this.loading,
    required this.compact,
    required this.onPlayTitle,
    required this.onOpenTitle,
    this.onOpenSearch,
    this.onOpenSettings,
  });

  final List<Title> titles;
  final bool loading;
  final bool compact;
  final ValueChanged<Title> onPlayTitle;
  final ValueChanged<Title> onOpenTitle;
  final VoidCallback? onOpenSearch;
  final VoidCallback? onOpenSettings;

  @override
  ConsumerState<_HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends ConsumerState<_HeroCarousel> {
  final PageController _pageController = PageController();
  int _index = 0;
  Timer? _timer;
  bool _hovered = false;
  Set<String> _favoriteIds = {};

  @override
  void initState() {
    super.initState();
    _loadFavoriteIds();
    _restartTimer();
  }

  @override
  void didUpdateWidget(covariant _HeroCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.titles.length != oldWidget.titles.length) {
      if (_index >= widget.titles.length) _index = 0;
      _restartTimer();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _loadFavoriteIds() async {
    try {
      final favs = await ref.read(favoritesRepositoryProvider).listFavorites();
      if (!mounted) return;
      setState(() {
        _favoriteIds = favs.map((f) => '${f.provider}|${f.subjectId}').toSet();
      });
    } catch (_) {}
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
          nowFav ? 'Masuk Watchlist' : 'Dihapus dari Watchlist',
          title.title,
        );
  }

  void _restartTimer() {
    _timer?.cancel();
    if (widget.titles.length <= 1 || _hovered) return;
    _timer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (!mounted || _hovered || widget.titles.length <= 1) return;
      final next = (_index + 1) % widget.titles.length;
      if (_pageController.hasClients) {
        _pageController.animateToPage(
          next,
          duration: const Duration(milliseconds: 420),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void _goTo(int next) {
    if (widget.titles.isEmpty) return;
    final target = (next + widget.titles.length) % widget.titles.length;
    if (_pageController.hasClients) {
      _pageController.animateToPage(
        target,
        duration: const Duration(milliseconds: 360),
        curve: Curves.easeOutCubic,
      );
    }
    _restartTimer();
  }

  @override
  Widget build(BuildContext context) {
    final heroHeight = widget.compact ? 500.0 : 450.0;
    if (widget.loading) {
      return Container(
        height: heroHeight,
        color: PilemColors.surfaceAlt,
        alignment: Alignment.center,
        child: const CircularProgressIndicator(),
      );
    }
    if (widget.titles.isEmpty) {
      return SizedBox(height: widget.compact ? 84 : 16);
    }

    return MouseRegion(
      onEnter: (_) {
        _hovered = true;
        _timer?.cancel();
      },
      onExit: (_) {
        _hovered = false;
        _restartTimer();
      },
      child: Column(
        children: [
          SizedBox(
            height: heroHeight,
            width: double.infinity,
            child: Stack(
              fit: StackFit.expand,
              children: [
                PageView.builder(
                  controller: _pageController,
                  itemCount: widget.titles.length,
                  onPageChanged: (i) => setState(() => _index = i),
                  itemBuilder: (context, index) {
                    final item = widget.titles[index];
                    final isFav = _favoriteIds.contains(
                      '${item.provider}|${item.subjectId}',
                    );
                    return _HeroSlide(
                      title: item,
                      isFirst: index == 0,
                      compact: widget.compact,
                      isFavorite: isFav,
                      onPlay: () => widget.onPlayTitle(item),
                      onOpen: () => widget.onOpenTitle(item),
                      onToggleFavorite: () => unawaited(_toggleFavorite(item)),
                    );
                  },
                ),
                // Bilah atas transparan khusus Android di atas hero.
                if (widget.compact)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: SafeArea(
                      bottom: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(18, 10, 18, 0),
                        child: Row(
                          children: [
                            const PilemBrandLogo(size: 32, radius: 9),
                            const SizedBox(width: 9),
                            const Text(
                              'Pilem',
                              style: TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.3,
                                color: PilemColors.text,
                                shadows: [
                                  Shadow(color: Colors.black87, blurRadius: 10),
                                ],
                              ),
                            ),
                            const Spacer(),
                            if (widget.onOpenSearch != null)
                              _GlassCircleButton(
                                tooltip: 'Cari film, serial, dan anime',
                                icon: Icons.search_rounded,
                                onTap: widget.onOpenSearch!,
                              ),
                            if (widget.onOpenSettings != null) ...[
                              const SizedBox(width: 8),
                              _GlassCircleButton(
                                tooltip: 'Pengaturan',
                                icon: Icons.settings_outlined,
                                onTap: widget.onOpenSettings!,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                // Panah geser Desktop + dots di kanan bawah.
                if (!widget.compact && widget.titles.length > 1)
                  Positioned(
                    right: 36,
                    bottom: 32,
                    child: Row(
                      children: [
                        _HeroDots(
                          count: widget.titles.length,
                          activeIndex: _index,
                          onSelect: _goTo,
                        ),
                        const SizedBox(width: 14),
                        _GlassCircleButton(
                          tooltip: 'Slide sebelumnya',
                          icon: Icons.chevron_left_rounded,
                          onTap: () => _goTo(_index - 1),
                        ),
                        const SizedBox(width: 8),
                        _GlassCircleButton(
                          tooltip: 'Slide berikutnya',
                          icon: Icons.chevron_right_rounded,
                          onTap: () => _goTo(_index + 1),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (widget.compact && widget.titles.length > 1) ...[
            const SizedBox(height: 10),
            _HeroDots(
              count: widget.titles.length,
              activeIndex: _index,
              onSelect: _goTo,
            ),
          ],
        ],
      ),
    );
  }
}

class _HeroSlide extends StatelessWidget {
  const _HeroSlide({
    required this.title,
    required this.isFirst,
    required this.compact,
    required this.isFavorite,
    required this.onPlay,
    required this.onOpen,
    required this.onToggleFavorite,
  });

  final Title title;
  final bool isFirst;
  final bool compact;
  final bool isFavorite;
  final VoidCallback onPlay;
  final VoidCallback onOpen;
  final VoidCallback onToggleFavorite;

  @override
  Widget build(BuildContext context) {
    final imageUrl =
        (title.backdropUrl != null && title.backdropUrl!.isNotEmpty)
        ? title.backdropUrl
        : title.posterUrl;

    return Stack(
      fit: StackFit.expand,
      children: [
        PilemNetworkImage(
          url: imageUrl,
          title: title.title,
          provider: title.provider,
          fit: BoxFit.cover,
          showInitialsFallback: false,
        ),
        // Vignette kiri & bawah menyatu mulus ke latar #0A0F0D.
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: const [0.0, 0.35, 0.72, 1.0],
              colors: [
                PilemColors.bg.withValues(alpha: compact ? 0.50 : 0.22),
                Colors.transparent,
                PilemColors.bg.withValues(alpha: 0.76),
                PilemColors.bg,
              ],
            ),
          ),
        ),
        if (!compact)
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                stops: const [0.0, 0.55, 1.0],
                colors: [
                  PilemColors.bg.withValues(alpha: 0.90),
                  PilemColors.bg.withValues(alpha: 0.42),
                  Colors.transparent,
                ],
              ),
            ),
          ),
        Positioned(
          left: compact ? 20 : 36,
          right: compact ? 20 : 220,
          bottom: compact ? 18 : 34,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 660),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 22,
                      height: 2,
                      decoration: BoxDecoration(
                        color: PilemColors.accent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${isFirst ? 'UNGGULAN HARI INI' : 'SEDANG RAMAI'} · ${title.mediaType.label.toUpperCase()}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.0,
                        color: PilemColors.accent,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  title.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: compact ? 32 : 42,
                    fontWeight: FontWeight.w900,
                    height: 1.06,
                    letterSpacing: -0.8,
                    color: PilemColors.text,
                    shadows: const [
                      Shadow(color: Colors.black54, blurRadius: 20),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 7,
                  runSpacing: 6,
                  children: [
                    if (title.imdbRating != null && title.imdbRating! > 0)
                      _MetaChip(
                        label: '★ ${title.imdbRating!.toStringAsFixed(1)}',
                        textColor: PilemColors.warning,
                      ),
                    if (title.releaseYear != null)
                      _MetaChip(label: '${title.releaseYear}'),
                    if (title.durationSeconds != null &&
                        title.durationSeconds! > 0)
                      _MetaChip(label: formatDuration(title.durationSeconds)),
                    if (title.qualityBadges.isNotEmpty)
                      _MetaChip(
                        label: title.qualityBadges.first,
                        textColor: PilemColors.accent,
                        bgColor: PilemColors.accentSoft,
                      ),
                    if (title.genres.isNotEmpty)
                      _MetaChip(label: title.genres.first),
                  ],
                ),
                if (!compact &&
                    title.overview != null &&
                    title.overview!.trim().isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    title.overview!.trim(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      height: 1.5,
                      color: Color(0xFFC9DCD2),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      flex: compact ? 5 : 0,
                      child: ElevatedButton.icon(
                        onPressed: onPlay,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: PilemColors.accent,
                          foregroundColor: PilemColors.onAccent,
                          minimumSize: Size(compact ? 0 : 148, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 22),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          textStyle: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        icon: const Icon(Icons.play_arrow_rounded, size: 22),
                        label: const Text('Putar'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: compact ? 4 : 0,
                      child: OutlinedButton(
                        onPressed: onOpen,
                        style: OutlinedButton.styleFrom(
                          backgroundColor: Colors.white.withValues(alpha: 0.13),
                          foregroundColor: PilemColors.text,
                          side: const BorderSide(color: PilemColors.border),
                          minimumSize: Size(compact ? 0 : 112, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          textStyle: const TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        child: const Text('Detail'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Tooltip(
                      message: isFavorite
                          ? 'Hapus dari Watchlist'
                          : 'Tambah ke Watchlist',
                      child: Material(
                        color: isFavorite
                            ? PilemColors.accent
                            : Colors.white.withValues(alpha: 0.13),
                        borderRadius: BorderRadius.circular(14),
                        child: InkWell(
                          onTap: onToggleFavorite,
                          borderRadius: BorderRadius.circular(14),
                          child: SizedBox(
                            width: 48,
                            height: 48,
                            child: Icon(
                              isFavorite
                                  ? Icons.check_rounded
                                  : Icons.add_rounded,
                              size: 22,
                              color: isFavorite
                                  ? PilemColors.onAccent
                                  : PilemColors.text,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _HeroDots extends StatelessWidget {
  const _HeroDots({
    required this.count,
    required this.activeIndex,
    required this.onSelect,
  });

  final int count;
  final int activeIndex;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < count; i++) ...[
          GestureDetector(
            onTap: () => onSelect(i),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              width: i == activeIndex ? 22 : 6,
              height: 6,
              decoration: BoxDecoration(
                color: i == activeIndex
                    ? PilemColors.accent
                    : Colors.white.withValues(alpha: 0.32),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
          if (i < count - 1) const SizedBox(width: 6),
        ],
      ],
    );
  }
}

class _GlassCircleButton extends StatelessWidget {
  const _GlassCircleButton({
    required this.tooltip,
    required this.icon,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: PilemColors.bg.withValues(alpha: 0.56),
        shape: const CircleBorder(
          side: BorderSide(color: PilemColors.borderStrong),
        ),
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: SizedBox(
            width: 38,
            height: 38,
            child: Icon(icon, size: 19, color: PilemColors.text),
          ),
        ),
      ),
    );
  }
}

class _MetaChip extends StatelessWidget {
  const _MetaChip({
    required this.label,
    this.textColor = PilemColors.text,
    this.bgColor,
  });

  final String label;
  final Color textColor;
  final Color? bgColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      decoration: BoxDecoration(
        color: bgColor ?? Colors.white.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: textColor,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Lanjut Nonton (kartu 16:9 dengan bilah kemajuan)
// ---------------------------------------------------------------------------

class _ContinueWatchingSection extends StatelessWidget {
  const _ContinueWatchingSection({
    required this.future,
    required this.compact,
    required this.padX,
    required this.onOpenTitle,
    this.onSeeAll,
  });

  final Future<List<ContinueWatchingEntry>> future;
  final bool compact;
  final double padX;
  final OpenTitleCallback onOpenTitle;
  final VoidCallback? onSeeAll;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<ContinueWatchingEntry>>(
      future: future,
      builder: (context, snapshot) {
        final entries = (snapshot.data ?? const []).take(8).toList();
        if (entries.isEmpty) return const SizedBox.shrink();
        final cardW = compact ? 236.0 : 272.0;
        final thumbH = cardW * 9 / 16;

        return Padding(
          padding: const EdgeInsets.only(bottom: 26),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.symmetric(horizontal: padX),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Lanjut Nonton',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: compact ? 18 : 20,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.2,
                          color: PilemColors.text,
                        ),
                      ),
                    ),
                    if (onSeeAll != null)
                      TextButton(
                        onPressed: onSeeAll,
                        style: TextButton.styleFrom(
                          foregroundColor: PilemColors.accent,
                          minimumSize: const Size(0, 32),
                        ),
                        child: const Text(
                          'Lihat semua',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                height: thumbH + 54,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.symmetric(horizontal: padX),
                  itemCount: entries.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 14),
                  itemBuilder: (context, index) {
                    final entry = entries[index];
                    final remaining =
                        (entry.durationSeconds - entry.progressSeconds).clamp(
                          0,
                          entry.durationSeconds,
                        );
                    final leftLabel = remaining >= 60
                        ? '${(remaining / 60).ceil()} mnt lagi'
                        : '$remaining dtk lagi';
                    final subtitle =
                        entry.seasonNumber > 0 && entry.episodeNumber > 0
                        ? 'S${entry.seasonNumber} E${entry.episodeNumber}'
                        : '${entry.releaseYear ?? 'Film'}';
                    final title = Title(
                      provider: entry.provider,
                      subjectId: entry.subjectId,
                      mediaType: MediaType.fromDbValue(entry.mediaType),
                      title: entry.title,
                      releaseYear: entry.releaseYear,
                      posterUrl: entry.coverUrl,
                      durationSeconds: entry.durationSeconds,
                    );

                    return SizedBox(
                      width: cardW,
                      child: InkWell(
                        onTap: () => onOpenTitle(
                          title,
                          Duration(seconds: entry.progressSeconds),
                          resumeSeason: entry.seasonNumber > 0
                              ? entry.seasonNumber
                              : null,
                          resumeEpisode: entry.episodeNumber > 0
                              ? entry.episodeNumber
                              : null,
                        ),
                        borderRadius: BorderRadius.circular(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(14),
                              child: SizedBox(
                                width: cardW,
                                height: thumbH,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    PilemNetworkImage(
                                      url: entry.coverUrl,
                                      title: entry.title,
                                      provider: entry.provider,
                                    ),
                                    Container(
                                      color: Colors.black.withValues(alpha: 0.22),
                                    ),
                                    Center(
                                      child: Container(
                                        width: 44,
                                        height: 44,
                                        decoration: BoxDecoration(
                                          color: PilemColors.bg.withValues(
                                            alpha: 0.62,
                                          ),
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: Colors.white.withValues(
                                              alpha: 0.5,
                                            ),
                                            width: 1.5,
                                          ),
                                        ),
                                        child: const Icon(
                                          Icons.play_arrow_rounded,
                                          color: PilemColors.text,
                                          size: 24,
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      right: 10,
                                      bottom: 12,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 3,
                                        ),
                                        decoration: BoxDecoration(
                                          color: PilemColors.bg.withValues(
                                            alpha: 0.78,
                                          ),
                                          borderRadius: BorderRadius.circular(7),
                                        ),
                                        child: Text(
                                          leftLabel,
                                          style: const TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                            color: PilemColors.text,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      left: 0,
                                      right: 0,
                                      bottom: 0,
                                      child: LinearProgressIndicator(
                                        value: entry.progressRatio.clamp(0.0, 1.0),
                                        minHeight: 4,
                                        backgroundColor: Colors.white.withValues(
                                          alpha: 0.25,
                                        ),
                                        valueColor:
                                            const AlwaysStoppedAnimation<Color>(
                                              PilemColors.accent,
                                            ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              entry.title,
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
                              subtitle,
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
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Baris Poster Horizontal (Top 10, Untuk Kamu, Film Indonesia, Serial & Anime)
// ---------------------------------------------------------------------------

class _PosterHorizontalSection extends StatelessWidget {
  const _PosterHorizontalSection({
    required this.title,
    required this.titles,
    required this.loading,
    required this.padX,
    required this.posterWidth,
    required this.onOpenTitle,
    this.ranked = false,
    this.onSeeAll,
  });

  final String title;
  final List<Title> titles;
  final bool loading;
  final double padX;
  final double posterWidth;
  final ValueChanged<Title> onOpenTitle;
  final bool ranked;
  final VoidCallback? onSeeAll;

  @override
  Widget build(BuildContext context) {
    if (!loading && titles.isEmpty) return const SizedBox.shrink();
    final rowHeight = (posterWidth * 1.5) + 56;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: padX),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                    color: PilemColors.text,
                  ),
                ),
              ),
              if (onSeeAll != null)
                TextButton(
                  onPressed: onSeeAll,
                  style: TextButton.styleFrom(
                    foregroundColor: PilemColors.accent,
                    minimumSize: const Size(0, 32),
                  ),
                  child: const Text(
                    'Lihat semua',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: rowHeight,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: padX),
            itemCount: loading ? 6 : titles.length,
            separatorBuilder: (_, _) => SizedBox(width: ranked ? 10 : 14),
            itemBuilder: (context, index) {
              if (loading) {
                return SkeletonPosterCard(width: posterWidth);
              }
              final item = titles[index];
              return PosterCard(
                title: item,
                width: posterWidth,
                rank: ranked ? index + 1 : null,
                onTap: () => onOpenTitle(item),
              );
            },
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Nonton Sesuai Suasana (4 kartu mood)
// ---------------------------------------------------------------------------

class _MoodDiscoverySection extends StatelessWidget {
  const _MoodDiscoverySection({
    required this.compact,
    required this.padX,
    required this.onPickMood,
  });

  final bool compact;
  final double padX;
  final void Function(String mood, String query) onPickMood;

  static const _moods = [
    (
      title: 'Santai Malam Ini',
      subtitle: 'Drama & romansa ringan',
      query: 'Drama',
      colors: [Color(0xFF123B2A), Color(0xFF19C57D)],
    ),
    (
      title: 'Tegang Sampai Akhir',
      subtitle: 'Thriller & misteri',
      query: 'Thriller',
      colors: [Color(0xFF1B1035), Color(0xFF7C3AED)],
    ),
    (
      title: 'Nangis Dikit Gapapa',
      subtitle: 'Kisah keluarga',
      query: 'Keluarga',
      colors: [Color(0xFF3B1D12), Color(0xFFF97316)],
    ),
    (
      title: 'Seru Bareng Keluarga',
      subtitle: 'Aman untuk semua umur',
      query: 'Animasi',
      colors: [Color(0xFF0A1E3C), Color(0xFF38BDF8)],
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: padX),
          child: const Text(
            'Nonton Sesuai Suasana',
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
              color: PilemColors.text,
            ),
          ),
        ),
        const SizedBox(height: 10),
        if (!compact)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: padX),
            child: Row(
              children: [
                for (var i = 0; i < _moods.length; i++) ...[
                  Expanded(
                    child: _MoodCard(
                      title: _moods[i].title,
                      subtitle: _moods[i].subtitle,
                      colors: _moods[i].colors,
                      onTap: () => onPickMood(_moods[i].title, _moods[i].query),
                    ),
                  ),
                  if (i < _moods.length - 1) const SizedBox(width: 12),
                ],
              ],
            ),
          )
        else
          SizedBox(
            height: 86,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(horizontal: padX),
              itemCount: _moods.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final m = _moods[index];
                return SizedBox(
                  width: 162,
                  child: _MoodCard(
                    title: m.title,
                    subtitle: m.subtitle,
                    colors: m.colors,
                    onTap: () => onPickMood(m.title, m.query),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}

class _MoodCard extends StatelessWidget {
  const _MoodCard({
    required this.title,
    required this.subtitle,
    required this.colors,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final List<Color> colors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          height: 86,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: colors,
            ),
            border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w800,
                  height: 1.2,
                  color: PilemColors.text,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: PilemColors.text.withValues(alpha: 0.85),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
