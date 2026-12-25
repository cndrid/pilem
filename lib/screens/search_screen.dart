import 'dart:async';

import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_shell.dart';
import '../data/fake_catalog_service.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../navigation.dart';
import '../services/provider_helpers.dart';
import '../utils/platform_info.dart';
import '../widgets/poster_card.dart';

/// Pencarian Pilem (`design.md`):
/// - Pencarian memaafkan (judul sebagian tetap ketemu).
/// - Filter Genre serta Tahun & Negara.
/// - Hasil kosong diganti saran judul mirip yang siap diputar.
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({
    super.key,
    this.initialQuery,
    required this.onOpenTitle,
    required this.onCommand,
    this.onBack,
  });

  final String? initialQuery;
  final OpenTitleCallback onOpenTitle;
  final ValueChanged<String> onCommand;
  final VoidCallback? onBack;

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  static const List<String> _genres = [
    'Semua',
    'Drama',
    'Aksi',
    'Thriller',
    'Anime',
    'Horor',
    'Komedi',
    'Romansa',
  ];

  static const List<String> _metas = [
    'Semua',
    '2026',
    '2025',
    '2024',
    'Indonesia',
    'Jepang',
    'Korea',
  ];

  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  final _scrollController = ScrollController();

  String _query = '';
  String _selectedGenre = 'Semua';
  String _selectedMeta = 'Semua';
  List<Title> _results = [];
  List<Title> _fallbackCatalog = [];
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  int _page = 1;
  bool _hasMore = true;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
    _focusNode = FocusNode();
    _scrollController.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      final rawInitial = widget.initialQuery ?? ref.read(searchQueryProvider);
      final initial = rawInitial == null ? '' : rawInitial.trim();
      if (initial.isNotEmpty) {
        _query = initial;
        _controller.text = _query;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            unawaited(_loadFallbackCatalog());
            unawaited(_search(reset: true));
          }
        });
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_loadBrowseCatalog());
        });
      }
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients || _loading || _loadingMore) return;
    if (!_hasMore || _error != null || _query.trim().isEmpty) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 400) {
      unawaited(_loadNextPage());
    }
  }

  Future<void> _loadFallbackCatalog() async {
    try {
      final list = await ref
          .read(catalogServiceProvider)
          .browse(BrowsePreset.trending);
      if (mounted) setState(() => _fallbackCatalog = list);
    } catch (_) {}
  }

  Future<void> _loadBrowseCatalog() async {
    setState(() {
      _loading = true;
      _error = null;
      _hasMore = false;
    });
    try {
      final list = await ref
          .read(catalogServiceProvider)
          .browse(BrowsePreset.trending);
      if (!mounted) return;
      setState(() {
        _results = list;
        _fallbackCatalog = list;
        _loading = false;
        _error = null;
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
        _error = 'Katalog sedang sibuk, coba lagi sebentar lagi.';
      });
    }
  }

  Future<void> _search({required bool reset}) async {
    if (_query.trim().isEmpty) {
      await _loadBrowseCatalog();
      return;
    }
    if (reset) {
      setState(() {
        _loading = true;
        _error = null;
        _page = 1;
        _hasMore = true;
        _results = [];
      });
    }
    try {
      final page = await ref
          .read(catalogServiceProvider)
          .searchTitles(_query.trim(), page: _page);
      if (!mounted) return;
      setState(() {
        _results = reset ? page : [..._results, ...page];
        _hasMore = page.isNotEmpty;
        _loading = false;
        _loadingMore = false;
        _error = null;
      });
    } on ProviderException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = e.userMessage;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = 'Pencarian sedang sibuk, coba lagi sebentar lagi.';
      });
    }
  }

  Future<void> _loadNextPage() async {
    setState(() {
      _loadingMore = true;
      _page += 1;
    });
    await _search(reset: false);
  }

  void _submit(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      _resetAll();
      return;
    }
    if (trimmed.startsWith('/')) {
      widget.onCommand(trimmed.split(' ').first);
      return;
    }
    _query = trimmed;
    ref.read(searchQueryProvider.notifier).set(trimmed);
    unawaited(_search(reset: true));
  }

  void _resetAll() {
    setState(() {
      _controller.clear();
      _query = '';
      _selectedGenre = 'Semua';
      _selectedMeta = 'Semua';
      _error = null;
    });
    ref.read(searchQueryProvider.notifier).set('');
    ref.read(searchMediaTypeFilterProvider.notifier).set(null);
    unawaited(_loadBrowseCatalog());
  }

  List<Title> _applyFilters(List<Title> source, MediaType? typeFilter) {
    return source.where((t) {
      if (typeFilter != null && t.mediaType != typeFilter) return false;
      if (_selectedGenre != 'Semua') {
        final g = _selectedGenre.toLowerCase();
        if (g == 'anime') {
          final isAnime =
              t.provider == 'samehadaku' ||
              t.genres.any(
                (x) =>
                    x.toLowerCase().contains('anime') ||
                    x.toLowerCase().contains('animasi'),
              );
          if (!isAnime) return false;
        } else {
          final genreMap = <String, List<String>>{
            'aksi': ['aksi', 'action'],
            'komedi': ['komedi', 'comedy'],
            'horor': ['horor', 'horror'],
            'romansa': ['romansa', 'romance'],
            'drama': ['drama'],
            'thriller': ['thriller'],
          };
          final aliases = genreMap[g] ?? [g];
          final hit = t.genres.any(
            (x) => aliases.any((a) => x.toLowerCase().contains(a)),
          );
          if (!hit) return false;
        }
      }
      if (_selectedMeta != 'Semua') {
        final yearVal = int.tryParse(_selectedMeta);
        if (yearVal != null) {
          if (t.releaseYear != yearVal) return false;
        } else if (_selectedMeta == 'Indonesia') {
          if (!isIndonesianTitle(t)) return false;
        } else {
          final needle = _selectedMeta.toLowerCase();
          final country = (t.country ?? '').toLowerCase();
          final matchesCountry =
              country.contains(needle) ||
              (needle == 'jepang' &&
                  (country.contains('japan') || t.provider == 'samehadaku')) ||
              (needle == 'korea' && country.contains('korea'));
          if (!matchesCountry) return false;
        }
      }
      return true;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final compact = isCompactLayout(context);
    final typeFilter = ref.watch(searchMediaTypeFilterProvider);
    final padX = compact ? 18.0 : 36.0;
    final filtered = _applyFilters(_results, typeFilter);

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(padX, compact ? 14 : 26, padX, 0),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1280),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Cari',
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                    color: PilemColors.text,
                  ),
                ),
                const SizedBox(height: 3),
                const Text(
                  'Ketik sebagian judul saja, Pilem yang mencarikan.',
                  style: TextStyle(fontSize: 13, color: PilemColors.textMuted),
                ),
                const SizedBox(height: 14),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: TextField(
                    controller: _controller,
                    focusNode: _focusNode,
                    onSubmitted: _submit,
                    onChanged: (_) => setState(() {}),
                    textInputAction: TextInputAction.search,
                    style: const TextStyle(
                      color: PilemColors.text,
                      fontSize: 15,
                    ),
                    decoration: InputDecoration(
                      hintText: 'Judul film, serial, anime…',
                      filled: true,
                      fillColor: PilemColors.surface,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 14,
                      ),
                      prefixIcon: const Icon(
                        Icons.search_rounded,
                        color: PilemColors.textMuted2,
                      ),
                      suffixIcon: _controller.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Bersihkan pencarian',
                              onPressed: _resetAll,
                              icon: const Icon(
                                Icons.close_rounded,
                                color: PilemColors.textMuted,
                              ),
                            ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: const BorderSide(color: PilemColors.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: const BorderSide(color: PilemColors.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: const BorderSide(
                          color: PilemColors.accent,
                          width: 1.8,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  'GENRE',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.9,
                    color: PilemColors.textMuted2,
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 36,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _genres.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (context, index) {
                      final g = _genres[index];
                      return _FilterPill(
                        label: g,
                        active: _selectedGenre == g,
                        onTap: () => setState(() => _selectedGenre = g),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'TAHUN & NEGARA',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.9,
                    color: PilemColors.textMuted2,
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 36,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _metas.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (context, index) {
                      final m = _metas[index];
                      return _FilterPill(
                        label: m,
                        active: _selectedMeta == m,
                        onTap: () => setState(() => _selectedMeta = m),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 16),
                Expanded(
                  child: _buildResultsBody(
                    filtered: filtered,
                    compact: compact,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildResultsBody({
    required List<Title> filtered,
    required bool compact,
  }) {
    final bottomPad = compact ? 110.0 : 40.0;
    final crossAxisExtent = compact ? 130.0 : 195.0;

    if (_loading) {
      return GridView.builder(
        padding: EdgeInsets.only(bottom: bottomPad),
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: crossAxisExtent,
          crossAxisSpacing: 12,
          mainAxisSpacing: 18,
          childAspectRatio: compact ? 0.50 : 0.54,
        ),
        itemCount: compact ? 6 : 12,
        itemBuilder: (_, _) => const SkeletonPosterCard(),
      );
    }

    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: PilemColors.textMuted),
            ),
            const SizedBox(height: 14),
            ElevatedButton(
              onPressed: () => _search(reset: true),
              child: const Text('Coba Lagi'),
            ),
          ],
        ),
      );
    }

    if (filtered.isEmpty) {
      final suggestions = _fallbackCatalog.take(6).toList();
      return SingleChildScrollView(
        padding: EdgeInsets.only(bottom: bottomPad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Column(
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: PilemColors.surface,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: PilemColors.border),
                    ),
                    child: const Icon(
                      Icons.search_off_rounded,
                      size: 30,
                      color: PilemColors.textMuted2,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    _query.isNotEmpty
                        ? 'Belum ketemu untuk "$_query"'
                        : 'Belum ada judul untuk filter ini',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: PilemColors.text,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Coba judul yang lebih pendek, atau longgarkan filternya.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: PilemColors.textMuted),
                  ),
                  const SizedBox(height: 14),
                  ElevatedButton(
                    onPressed: _resetAll,
                    child: const Text('Reset pencarian'),
                  ),
                ],
              ),
            ),
            if (suggestions.isNotEmpty) ...[
              const Text(
                'SARAN JUDUL MIRIP',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.9,
                  color: PilemColors.accent,
                ),
              ),
              const SizedBox(height: 12),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: crossAxisExtent,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 18,
                  childAspectRatio: compact ? 0.50 : 0.54,
                ),
                itemCount: suggestions.length,
                itemBuilder: (context, index) {
                  final item = suggestions[index];
                  return PosterCard(
                    title: item,
                    onTap: () => widget.onOpenTitle(item, Duration.zero),
                  );
                },
              ),
            ],
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${filtered.length} judul ditemukan',
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: PilemColors.textMuted2,
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: GridView.builder(
            controller: _scrollController,
            padding: EdgeInsets.only(bottom: bottomPad),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: crossAxisExtent,
              crossAxisSpacing: 12,
              mainAxisSpacing: 18,
              childAspectRatio: compact ? 0.50 : 0.54,
            ),
            itemCount: filtered.length + (_loadingMore ? 2 : 0),
            itemBuilder: (context, index) {
              if (index >= filtered.length) {
                return const SkeletonPosterCard();
              }
              final item = filtered[index];
              return PosterCard(
                title: item,
                onTap: () => widget.onOpenTitle(item, Duration.zero),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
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
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 7),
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
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: active ? PilemColors.onAccent : PilemColors.text,
            ),
          ),
        ),
      ),
    );
  }
}
