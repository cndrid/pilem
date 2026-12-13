import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_shell.dart';
import '../data/fake_catalog_service.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../navigation.dart';
import '../utils/platform_info.dart';
import '../widgets/poster_card.dart';

/// Hasil Pencarian (S02, gaya preview resmi Pilem).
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
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  final _scrollController = ScrollController();

  String _query = '';
  List<Title> _results = [];
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  int _page = 1;
  bool _hasMore = true;
  bool _showSuggestions = false;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
    _focusNode = FocusNode();
    _scrollController.addListener(_onScroll);
    _focusNode.addListener(() {
      if (!_focusNode.hasFocus && mounted) {
        setState(() => _showSuggestions = false);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      final rawInitial =
          widget.initialQuery ?? ref.read(searchQueryProvider);
      final initial = rawInitial == null ? '' : rawInitial.trim();
      final typeFilter = ref.read(searchMediaTypeFilterProvider);
      if (initial.isNotEmpty) {
        _query = initial;
        _controller.text = _query;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _search(reset: true);
        });
      } else if (typeFilter != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _loadBrowseCatalog();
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
      _loadNextPage();
    }
  }

  Future<void> _loadBrowseCatalog() async {
    setState(() {
      _loading = true;
      _error = null;
      _hasMore = false;
      _results = [];
    });
    try {
      final list = await ref
          .read(catalogServiceProvider)
          .browse(BrowsePreset.trending);
      if (!mounted) return;
      setState(() {
        _results = list;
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
        _error = 'Katalog tidak bisa dimuat. Provider sedang sibuk.';
      });
    }
  }

  Future<void> _search({required bool reset}) async {
    if (_query.trim().isEmpty) {
      if (ref.read(searchMediaTypeFilterProvider) != null) {
        await _loadBrowseCatalog();
      }
      return;
    }
    if (reset) {
      setState(() {
        _loading = true;
        _error = null;
        _page = 1;
        _hasMore = true;
        _results = [];
        _showSuggestions = false;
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
        _error = 'Pencarian tidak bisa dimuat. Provider sedang sibuk.';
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

  Future<void> _retry() => _search(reset: true);

  void _submit(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      _query = '';
      ref.read(searchQueryProvider.notifier).set('');
      if (ref.read(searchMediaTypeFilterProvider) != null) {
        _loadBrowseCatalog();
      } else {
        setState(() {
          _results = [];
          _error = null;
          _showSuggestions = false;
        });
      }
      return;
    }
    if (trimmed.startsWith('/')) {
      widget.onCommand(trimmed.split(' ').first);
      return;
    }
    _query = trimmed;
    ref.read(searchQueryProvider.notifier).set(trimmed);
    _search(reset: true);
  }

  void _onChanged(String value) {
    setState(() => _showSuggestions = value.trim().isNotEmpty);
  }

  void _onCommand(String command) {
    setState(() => _showSuggestions = false);
    if (command == '/clear') {
      _clear();
      return;
    }
    widget.onCommand(command);
  }

  void _clear() {
    setState(() {
      _controller.clear();
      _query = '';
      _results = [];
      _error = null;
      _loading = false;
      _showSuggestions = false;
    });
    ref.read(searchQueryProvider.notifier).set('');
    ref.read(searchMediaTypeFilterProvider.notifier).set(null);
  }

  /// Ganti provider aktif lalu cari ulang (tombol "Coba provider lain").
  void _tryOtherProvider() {
    final current = ref.read(activeProviderProvider);
    final next = switch (current) {
      'moviebox' => '4khdhub',
      '4khdhub' => 'idlix',
      _ => 'moviebox',
    };
    ref.read(activeProviderProvider.notifier).set(next);
    ref
        .read(toastProvider.notifier)
        .showInfo(
          'Provider diganti',
          'Mencari lagi lewat ${providerDisplayName(next)}.',
        );
    _search(reset: true);
  }

  List<Title> get _suggestions {
    final needle = _controller.text.trim().toLowerCase();
    if (needle.isEmpty || needle.startsWith('/')) return const [];
    return _results
        .where((t) => t.title.toLowerCase().contains(needle))
        .take(6)
        .toList();
  }

  List<Title> _filteredResults(MediaType? filter) {
    if (filter == null) return _results;
    return _results.where((t) => t.mediaType == filter).toList();
  }

  @override
  Widget build(BuildContext context) {
    final providerKey = ref.watch(activeProviderProvider);
    final typeFilter = ref.watch(searchMediaTypeFilterProvider);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: pilemMaxContentWidth),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: PilemSearchField(
                      controller: _controller,
                      focusNode: _focusNode,
                      onSubmitted: _submit,
                      onChanged: _onChanged,
                      onCommand: _onCommand,
                      onSuggestionSelected: (title) {
                        setState(() => _showSuggestions = false);
                        widget.onOpenTitle(title, Duration.zero);
                      },
                      suggestions: _suggestions,
                      showSuggestions: _showSuggestions,
                    ),
                  ),
                  _ProviderSwitchButton(
                    providerKey: providerKey,
                    onTap: _tryOtherProvider,
                  ),
                  PilemFilterChips<MediaType?>(
                    options: const [null, MediaType.movie, MediaType.series],
                    selected: typeFilter,
                    labelOf: (t) => switch (t) {
                      null => 'Semua',
                      MediaType.movie => 'Film',
                      MediaType.series => 'Serial',
                    },
                    onSelected: (next) {
                      ref.read(searchMediaTypeFilterProvider.notifier).set(next);
                      if (_query.trim().isEmpty && _results.isEmpty) {
                        _loadBrowseCatalog();
                      }
                    },
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Expanded(child: _buildBody(typeFilter, providerKey)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(MediaType? typeFilter, String providerKey) {
    if (_loading) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _query.trim().isEmpty
                ? 'Memuat katalog…'
                : 'Mencari "$_query"…',
            style: const TextStyle(fontSize: 14, color: PilemColors.textMuted),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: GridView.builder(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: isCompactLayout(context) ? 180 : 210,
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
      return _ErrorState(
        message: _error!,
        onRetry: _retry,
        onBack: widget.onBack,
      );
    }
    final filtered = _filteredResults(typeFilter);
    if (_query.trim().isEmpty && typeFilter == null && filtered.isEmpty) {
      return const _EmptyQueryHint();
    }
    if (filtered.isEmpty) {
      return _EmptyResultsState(
        query: _query.trim().isEmpty
            ? (typeFilter?.label ?? 'katalog')
            : _query,
        onTryOtherProvider: _tryOtherProvider,
        onClear: _clear,
      );
    }

    final typeLabel = typeFilter == null ? '' : ' · ${typeFilter.label}';
    final countText = _query.trim().isEmpty
        ? '${filtered.length} judul tersedia$typeLabel · Provider: ${providerDisplayName(providerKey)}'
        : '${filtered.length} judul ditemukan untuk "$_query"$typeLabel · Provider: ${providerDisplayName(providerKey)}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Hasil Pencarian',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w700,
            color: PilemColors.text,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          countText,
          style: const TextStyle(fontSize: 14, color: PilemColors.textMuted),
        ),
        const SizedBox(height: 16),
        Expanded(
          child: GridView.builder(
            controller: _scrollController,
            padding: const EdgeInsets.only(bottom: 32),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: isCompactLayout(context) ? 180 : 210,
              crossAxisSpacing: 16,
              mainAxisSpacing: 24,
              childAspectRatio: 0.54,
            ),
            itemCount: filtered.length + (_loadingMore ? 4 : 0),
            itemBuilder: (context, index) {
              if (index >= filtered.length) {
                return const SkeletonPosterCard();
              }
              final title = filtered[index];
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

class _ProviderSwitchButton extends StatelessWidget {
  const _ProviderSwitchButton({
    required this.providerKey,
    required this.onTap,
  });

  final String providerKey;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: PilemColors.surface,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: PilemColors.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: const BoxDecoration(
                  color: PilemColors.success,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                providerDisplayName(providerKey),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: PilemColors.text,
                ),
              ),
              const SizedBox(width: 4),
              const Icon(
                Icons.keyboard_arrow_down,
                size: 16,
                color: PilemColors.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// State kosong sebelum ada query.
class _EmptyQueryHint extends StatelessWidget {
  const _EmptyQueryHint();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.search, size: 48, color: PilemColors.textMuted),
            SizedBox(height: 16),
            Text(
              'Cari film, serial, atau anime',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: PilemColors.text,
              ),
            ),
            SizedBox(height: 8),
            Text(
              'Ketik judul di kolom pencarian di atas.',
              style: TextStyle(fontSize: 14, color: PilemColors.textMuted),
            ),
          ],
        ),
      ),
    );
  }
}

/// State kosong: tidak ada hasil.
class _EmptyResultsState extends StatelessWidget {
  const _EmptyResultsState({
    required this.query,
    required this.onTryOtherProvider,
    required this.onClear,
  });

  final String query;
  final VoidCallback onTryOtherProvider;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 520),
        padding: const EdgeInsets.all(32),
        decoration: BoxDecoration(
          color: PilemColors.surface,
          borderRadius: BorderRadius.circular(PilemColors.radiusMd),
          border: Border.all(color: PilemColors.border),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.search_off_outlined,
              size: 48,
              color: PilemColors.textMuted,
            ),
            const SizedBox(height: 16),
            Text(
              'Tidak ada hasil untuk "$query"',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: PilemColors.text,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Coba kata kunci lain, atau ganti provider sumber.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: PilemColors.textMuted),
            ),
            const SizedBox(height: 24),
            Wrap(
              spacing: 12,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                ElevatedButton(
                  onPressed: onTryOtherProvider,
                  child: const Text('Coba provider lain'),
                ),
                OutlinedButton(
                  onPressed: onClear,
                  child: const Text('Bersihkan'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// State error pencarian.
class _ErrorState extends StatelessWidget {
  const _ErrorState({
    required this.message,
    required this.onRetry,
    this.onBack,
  });

  final String message;
  final VoidCallback onRetry;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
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
              'Gagal mencari',
              style: TextStyle(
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
            const SizedBox(height: 24),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ElevatedButton(
                  onPressed: onRetry,
                  child: const Text('Coba Lagi'),
                ),
                if (onBack != null) ...[
                  const SizedBox(width: 12),
                  OutlinedButton(
                    onPressed: onBack,
                    child: const Text('Kembali'),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
