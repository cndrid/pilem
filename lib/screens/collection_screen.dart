import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' hide Title;

import '../data/fake_catalog_service.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../utils/platform_info.dart';
import '../widgets/poster_card.dart';

enum _CollectionSort { defaultOrder, newest, rating }

/// Halaman penuh satu katalog ("Lihat semua"):
/// menampilkan seluruh judul dalam katalog terpilih dalam grid responsif penuh
/// layar dengan paginasi otomatis (infinite scroll + tombol Muat lebih banyak),
/// filter tipe media, dan urutkan.
class CollectionScreen extends ConsumerStatefulWidget {
  const CollectionScreen({
    super.key,
    required this.collection,
    required this.onOpenTitle,
    required this.onBack,
  });

  final CatalogCollection collection;
  final OpenTitleCallback onOpenTitle;
  final VoidCallback onBack;

  @override
  ConsumerState<CollectionScreen> createState() => _CollectionScreenState();
}

class _CollectionScreenState extends ConsumerState<CollectionScreen> {
  final ScrollController _scrollController = ScrollController();

  final List<Title> _items = [];
  final Set<String> _seenIds = {};
  int _page = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  String? _error;

  MediaType? _mediaFilter;
  _CollectionSort _sort = _CollectionSort.defaultOrder;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    unawaited(_loadInitial());
  }

  @override
  void didUpdateWidget(covariant CollectionScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.collection.id != widget.collection.id) {
      _mediaFilter = null;
      _sort = _CollectionSort.defaultOrder;
      unawaited(_loadInitial());
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_hasMore || _loading || _loadingMore) return;
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 420) {
      unawaited(_loadNextPage());
    }
  }

  Future<void> _loadInitial() async {
    setState(() {
      _items.clear();
      _seenIds.clear();
      _page = 0;
      _loading = true;
      _loadingMore = false;
      _hasMore = true;
      _error = null;
    });
    try {
      final catalog = ref.read(catalogServiceProvider);
      final batch = await catalog.fetchCollection(widget.collection, page: 1);
      if (!mounted) return;
      _appendUnique(batch);
      setState(() {
        _page = 1;
        _loading = false;
        _hasMore = batch.length >= 16;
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
        _error = 'Katalog tidak bisa dimuat saat ini. Coba lagi.';
      });
    }
  }

  Future<void> _loadNextPage() async {
    if (_loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    final nextPage = _page + 1;
    try {
      final catalog = ref.read(catalogServiceProvider);
      final batch = await catalog.fetchCollection(
        widget.collection,
        page: nextPage,
      );
      if (!mounted) return;
      final added = _appendUnique(batch);
      setState(() {
        _page = nextPage;
        _loadingMore = false;
        _hasMore = added > 0 && batch.length >= 12;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingMore = false;
        _hasMore = false;
      });
    }
  }

  int _appendUnique(List<Title> batch) {
    var added = 0;
    for (final t in batch) {
      if (_seenIds.add('${t.provider}|${t.subjectId}')) {
        _items.add(t);
        added++;
      }
    }
    return added;
  }

  List<Title> get _visibleItems {
    Iterable<Title> list = _items;
    if (_mediaFilter != null) {
      list = list.where((t) => t.mediaType == _mediaFilter);
    }
    final out = list.toList();
    switch (_sort) {
      case _CollectionSort.defaultOrder:
        return out;
      case _CollectionSort.newest:
        out.sort((a, b) => (b.releaseYear ?? 0).compareTo(a.releaseYear ?? 0));
        return out;
      case _CollectionSort.rating:
        out.sort((a, b) => (b.imdbRating ?? 0).compareTo(a.imdbRating ?? 0));
        return out;
    }
  }

  @override
  Widget build(BuildContext context) {
    final compact = isCompactLayout(context);
    final padX = compact ? 18.0 : 36.0;
    final bottomPad = compact ? 116.0 : 48.0;
    final crossAxisExtent = compact ? 130.0 : 185.0;
    final visible = _visibleItems;

    return Material(
      color: PilemColors.bg,
      child: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                padX,
                compact ? 14 : 24,
                padX,
                14,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Material(
                        color: PilemColors.surface,
                        shape: const CircleBorder(
                          side: BorderSide(color: PilemColors.border),
                        ),
                        child: InkWell(
                          onTap: widget.onBack,
                          customBorder: const CircleBorder(),
                          child: const Tooltip(
                            message: 'Kembali',
                            child: SizedBox(
                              width: 40,
                              height: 40,
                              child: Icon(
                                Icons.arrow_back_rounded,
                                size: 20,
                                color: PilemColors.text,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.collection.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: compact ? 22 : 28,
                                fontWeight: FontWeight.w900,
                                letterSpacing: -0.4,
                                color: PilemColors.text,
                              ),
                            ),
                            if (widget.collection.subtitle != null &&
                                widget.collection.subtitle!.isNotEmpty)
                              Text(
                                widget.collection.subtitle!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: PilemColors.textMuted,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (!_loading && visible.isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: PilemColors.accentSoft,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: PilemColors.accent.withValues(
                                alpha: 0.35,
                              ),
                            ),
                          ),
                          child: Text(
                            '${visible.length} judul',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: PilemColors.accent,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _Chip(
                          label: 'Semua',
                          active: _mediaFilter == null,
                          onTap: () => setState(() => _mediaFilter = null),
                        ),
                        const SizedBox(width: 8),
                        _Chip(
                          label: 'Film',
                          active: _mediaFilter == MediaType.movie,
                          onTap: () =>
                              setState(() => _mediaFilter = MediaType.movie),
                        ),
                        const SizedBox(width: 8),
                        _Chip(
                          label: 'Serial',
                          active: _mediaFilter == MediaType.series,
                          onTap: () =>
                              setState(() => _mediaFilter = MediaType.series),
                        ),
                        const SizedBox(width: 16),
                        Container(
                          width: 1,
                          height: 20,
                          color: PilemColors.border,
                        ),
                        const SizedBox(width: 16),
                        _Chip(
                          label: 'Populer',
                          active: _sort == _CollectionSort.defaultOrder,
                          onTap: () => setState(
                            () => _sort = _CollectionSort.defaultOrder,
                          ),
                        ),
                        const SizedBox(width: 8),
                        _Chip(
                          label: 'Terbaru',
                          active: _sort == _CollectionSort.newest,
                          onTap: () =>
                              setState(() => _sort = _CollectionSort.newest),
                        ),
                        const SizedBox(width: 8),
                        _Chip(
                          label: 'Rating',
                          active: _sort == _CollectionSort.rating,
                          onTap: () =>
                              setState(() => _sort = _CollectionSort.rating),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                color: PilemColors.accent,
                backgroundColor: PilemColors.surface,
                onRefresh: _loadInitial,
                child: CustomScrollView(
                  controller: _scrollController,
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    if (_loading)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(padX, 6, padX, bottomPad),
                        sliver: SliverGrid(
                          gridDelegate:
                              SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: crossAxisExtent,
                                crossAxisSpacing: 14,
                                mainAxisSpacing: 20,
                                childAspectRatio: compact ? 0.50 : 0.54,
                              ),
                          delegate: SliverChildBuilderDelegate(
                            (_, _) => const SkeletonPosterCard(),
                            childCount: compact ? 9 : 18,
                          ),
                        ),
                      )
                    else if (_error != null && visible.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(28),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.cloud_off_rounded,
                                  size: 44,
                                  color: PilemColors.textMuted2,
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  _error!,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    fontSize: 14,
                                    color: PilemColors.textMuted,
                                  ),
                                ),
                                const SizedBox(height: 16),
                                ElevatedButton(
                                  onPressed: _loadInitial,
                                  child: const Text('Coba lagi'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                    else if (visible.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(28),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.movie_filter_outlined,
                                  size: 44,
                                  color: PilemColors.textMuted2,
                                ),
                                const SizedBox(height: 12),
                                const Text(
                                  'Belum ada judul untuk filter ini.',
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    color: PilemColors.textMuted,
                                  ),
                                ),
                                if (_mediaFilter != null) ...[
                                  const SizedBox(height: 14),
                                  OutlinedButton(
                                    onPressed: () =>
                                        setState(() => _mediaFilter = null),
                                    child: const Text('Tampilkan semua'),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      )
                    else ...[
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(padX, 6, padX, 20),
                        sliver: SliverGrid(
                          gridDelegate:
                              SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: crossAxisExtent,
                                crossAxisSpacing: 14,
                                mainAxisSpacing: 20,
                                childAspectRatio: compact ? 0.50 : 0.54,
                              ),
                          delegate: SliverChildBuilderDelegate((
                            context,
                            index,
                          ) {
                            final item = visible[index];
                            return PosterCard(
                              title: item,
                              onTap: () =>
                                  widget.onOpenTitle(item, Duration.zero),
                            );
                          }, childCount: visible.length),
                        ),
                      ),
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            padX,
                            4,
                            padX,
                            bottomPad,
                          ),
                          child: Center(
                            child: _loadingMore
                                ? const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 16),
                                    child: SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2.2,
                                        color: PilemColors.accent,
                                      ),
                                    ),
                                  )
                                : _hasMore
                                ? OutlinedButton.icon(
                                    onPressed: _loadNextPage,
                                    icon: const Icon(
                                      Icons.expand_more_rounded,
                                      size: 18,
                                    ),
                                    label: const Text('Muat lebih banyak'),
                                  )
                                : Text(
                                    'Menampilkan semua ${visible.length} judul di ${widget.collection.title}',
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      color: PilemColors.textMuted2,
                                    ),
                                  ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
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
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active ? PilemColors.accent : PilemColors.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: active ? PilemColors.onAccent : PilemColors.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}
