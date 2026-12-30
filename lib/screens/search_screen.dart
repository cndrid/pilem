import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_shell.dart';
import '../data/fake_catalog_service.dart';
import '../data/repositories.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../navigation.dart';
import '../services/provider_helpers.dart';
import '../utils/platform_info.dart';
import '../widgets/pilem_glass.dart';
import '../widgets/poster_card.dart';

const String _recentSearchesSettingKey = 'recent_searches';

/// Pencarian Pilem (`design (1).md` §4):
/// - Kolom pencarian kapsul kaca buram dengan ikon cari dan tombol hapus.
/// - Sebelum mengetik: Pencarian Terakhir (bisa dihapus satuan/semua),
///   baris poster Sedang Tren, dan kapsul Jelajahi Genre.
/// - Saat mengetik/memfilter: grid poster overlay 2:3 dengan judul & tahun
///   menimpa gradasi gelap di bawah poster + lencana rating di pojok atas.
/// - Hasil kosong: logo Pilem redup + kalimat ramah + saran judul mirip.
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
    'Aksi',
    'Kriminal',
    'Drama',
    'Anime',
    'Horor',
    'Komedi',
    'Thriller',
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
  List<String> _recentSearches = [];
  List<Title> _results = [];
  List<Title> _fallbackCatalog = [];
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  int _page = 1;
  bool _hasMore = true;
  bool _initialized = false;
  Timer? _typingTimer;

  bool get _isIdle =>
      _query.trim().isEmpty &&
      _selectedGenre == 'Semua' &&
      _selectedMeta == 'Semua';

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
      unawaited(_loadRecentSearches());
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
    _typingTimer?.cancel();
    _scrollController.dispose();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _loadRecentSearches() async {
    try {
      final raw = await ref
          .read(settingsRepositoryProvider)
          .getString(_recentSearchesSettingKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is List && mounted) {
        setState(() {
          _recentSearches = decoded
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .take(8)
              .toList();
        });
      }
    } catch (_) {}
  }

  Future<void> _saveRecentSearches(List<String> items) async {
    try {
      await ref
          .read(settingsRepositoryProvider)
          .setString(_recentSearchesSettingKey, jsonEncode(items));
    } catch (_) {}
  }

  void _recordRecentSearch(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    final next = <String>[
      trimmed,
      ..._recentSearches.where(
        (e) => e.toLowerCase() != trimmed.toLowerCase(),
      ),
    ].take(8).toList();
    setState(() => _recentSearches = next);
    unawaited(_saveRecentSearches(next));
  }

  void _removeRecentSearch(String item) {
    final next = _recentSearches.where((e) => e != item).toList();
    setState(() => _recentSearches = next);
    unawaited(_saveRecentSearches(next));
  }

  void _clearRecentSearches() {
    setState(() => _recentSearches = []);
    unawaited(_saveRecentSearches(const []));
    ref
        .read(toastProvider.notifier)
        .showInfo('Pencarian terakhir', 'Riwayat pencarian dihapus.');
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
    _controller.text = trimmed;
    _recordRecentSearch(trimmed);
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
        final target = normalizeGenreKey(_selectedGenre);
        if (target == 'animation') {
          if (!isAnimationOrAnimeTitle(t)) return false;
        } else {
          final hit = t.genres.any((x) => normalizeGenreKey(x) == target);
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

    return Material(
      color: PilemColors.bg,
      child: SafeArea(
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
                    'Film, serial, dan anime favoritmu',
                    style: TextStyle(fontSize: 13.5, color: PilemColors.textMuted),
                  ),
                  const SizedBox(height: 14),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: PilemGlassCard(
                      borderRadius: 16,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: TextField(
                        controller: _controller,
                        focusNode: _focusNode,
                        onSubmitted: _submit,
                        onChanged: (value) {
                          setState(() {});
                          _typingTimer?.cancel();
                          final trimmed = value.trim();
                          if (trimmed.length >= 2 && trimmed != _query) {
                            _typingTimer = Timer(
                              const Duration(milliseconds: 800),
                              () {
                                if (mounted &&
                                    _controller.text.trim() == trimmed) {
                                  _submit(trimmed);
                                }
                              },
                            );
                          }
                        },
                        textInputAction: TextInputAction.search,
                        style: const TextStyle(
                          color: PilemColors.text,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                        decoration: InputDecoration(
                          hintText: 'Cari judul…',
                          hintStyle: const TextStyle(
                            color: Color(0xFF7D9488),
                            fontWeight: FontWeight.w500,
                          ),
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 14,
                          ),
                          prefixIcon: const Icon(
                            Icons.search_rounded,
                            color: PilemColors.textMuted,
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
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: _isIdle && typeFilter == null
                        ? _buildIdleDiscovery(compact: compact)
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SizedBox(
                                height: 36,
                                child: ListView.separated(
                                  scrollDirection: Axis.horizontal,
                                  itemCount: _genres.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(width: 8),
                                  itemBuilder: (context, index) {
                                    final g = _genres[index];
                                    return _FilterPill(
                                      label: g,
                                      active: _selectedGenre == g,
                                      onTap: () =>
                                          setState(() => _selectedGenre = g),
                                    );
                                  },
                                ),
                              ),
                              const SizedBox(height: 10),
                              SizedBox(
                                height: 34,
                                child: ListView.separated(
                                  scrollDirection: Axis.horizontal,
                                  itemCount: _metas.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(width: 8),
                                  itemBuilder: (context, index) {
                                    final m = _metas[index];
                                    return _FilterPill(
                                      label: m,
                                      active: _selectedMeta == m,
                                      onTap: () =>
                                          setState(() => _selectedMeta = m),
                                    );
                                  },
                                ),
                              ),
                              const SizedBox(height: 14),
                              Expanded(
                                child: _buildResultsBody(
                                  filtered: filtered,
                                  compact: compact,
                                ),
                              ),
                            ],
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildIdleDiscovery({required bool compact}) {
    final bottomPad = compact ? 116.0 : 48.0;
    final trending = _fallbackCatalog.take(12).toList();
    final posterW = compact ? 116.0 : 148.0;

    return SingleChildScrollView(
      padding: EdgeInsets.only(bottom: bottomPad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_recentSearches.isNotEmpty) ...[
            Row(
              children: [
                const Text(
                  'Pencarian Terakhir',
                  style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w800,
                    color: PilemColors.text,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: _clearRecentSearches,
                  style: TextButton.styleFrom(
                    foregroundColor: PilemColors.accent,
                    minimumSize: const Size(0, 30),
                  ),
                  child: const Text(
                    'Hapus',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final term in _recentSearches)
                  _RecentChip(
                    label: term,
                    onTap: () => _submit(term),
                    onDelete: () => _removeRecentSearch(term),
                  ),
              ],
            ),
            const SizedBox(height: 22),
          ],
          const Text(
            'Sedang Tren',
            style: TextStyle(
              fontSize: 16.5,
              fontWeight: FontWeight.w800,
              color: PilemColors.text,
            ),
          ),
          const SizedBox(height: 12),
          if (_loading && trending.isEmpty)
            SizedBox(
              height: posterW * 1.5 + 48,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: 6,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (_, _) => SkeletonPosterCard(width: posterW),
              ),
            )
          else if (trending.isNotEmpty)
            SizedBox(
              height: posterW * 1.5 + 52,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: trending.length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (context, index) {
                  final item = trending[index];
                  return PosterCard(
                    title: item,
                    width: posterW,
                    onTap: () => widget.onOpenTitle(item, Duration.zero),
                  );
                },
              ),
            ),
          const SizedBox(height: 24),
          const Text(
            'Jelajahi Genre',
            style: TextStyle(
              fontSize: 16.5,
              fontWeight: FontWeight.w800,
              color: PilemColors.text,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final g in _genres.where((x) => x != 'Semua'))
                _FilterPill(
                  label: g,
                  active: false,
                  onTap: () => setState(() => _selectedGenre = g),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildResultsBody({
    required List<Title> filtered,
    required bool compact,
  }) {
    final bottomPad = compact ? 116.0 : 44.0;
    final crossAxisExtent = compact ? 130.0 : 185.0;

    if (_loading) {
      return GridView.builder(
        padding: EdgeInsets.only(bottom: bottomPad),
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: crossAxisExtent,
          crossAxisSpacing: 12,
          mainAxisSpacing: 14,
          childAspectRatio: 2 / 3,
        ),
        itemCount: compact ? 6 : 12,
        itemBuilder: (_, _) => const SkeletonPosterCard(),
      );
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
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
              const SizedBox(height: 14),
              ElevatedButton(
                onPressed: () => _search(reset: true),
                child: const Text('Coba lagi'),
              ),
            ],
          ),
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
            PilemEmptyState(
              title: _query.isNotEmpty
                  ? 'Belum ketemu untuk "$_query"'
                  : 'Belum ada judul untuk filter ini',
              subtitle:
                  'Coba judul yang lebih pendek, atau longgarkan filternya.',
              actionLabel: 'Reset pencarian',
              onAction: _resetAll,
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
                  mainAxisSpacing: 14,
                  childAspectRatio: 2 / 3,
                ),
                itemCount: suggestions.length,
                itemBuilder: (context, index) {
                  final item = suggestions[index];
                  return PilemOverlayPosterCard(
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
            fontSize: 12.5,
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
              mainAxisSpacing: 14,
              childAspectRatio: 2 / 3,
            ),
            itemCount: filtered.length + (_loadingMore ? 2 : 0),
            itemBuilder: (context, index) {
              if (index >= filtered.length) {
                return const SkeletonPosterCard();
              }
              final item = filtered[index];
              return PilemOverlayPosterCard(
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

class _RecentChip extends StatelessWidget {
  const _RecentChip({
    required this.label,
    required this.onTap,
    required this.onDelete,
  });

  final String label;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: PilemColors.surface.withValues(alpha: PilemColors.buttonBackgroundOpacity),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.fromLTRB(13, 7, 8, 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.history_rounded,
                size: 14,
                color: PilemColors.textMuted,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFFE6F2EA),
                ),
              ),
              const SizedBox(width: 4),
              InkWell(
                onTap: onDelete,
                borderRadius: BorderRadius.circular(999),
                child: const Padding(
                  padding: EdgeInsets.all(2),
                  child: Icon(
                    Icons.close_rounded,
                    size: 14,
                    color: PilemColors.textMuted2,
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
      color: active ? PilemColors.accent.withValues(alpha: PilemColors.buttonBackgroundOpacity) : PilemColors.surface.withValues(alpha: PilemColors.buttonBackgroundOpacity),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active
                  ? PilemColors.accent
                  : Colors.white.withValues(alpha: 0.14),
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: active ? PilemColors.onAccent : const Color(0xFFE6F2EA),
            ),
          ),
        ),
      ),
    );
  }
}
