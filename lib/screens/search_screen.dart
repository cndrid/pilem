import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_shell.dart';
import '../data/fake_catalog_service.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../widgets/poster_card.dart';

/// Hasil Pencarian (S02, recon + PRD §5.1).
///
/// - Grid kartu poster, paginasi otomatis saat scroll ke bawah (page+1).
/// - Saran dropdown maks. 6 (saran judul dari hasil + perintah `/`).
/// - State loading = skeleton kartu (bukan spinner saja); kosong
///   ("Tidak ada hasil untuk …" + "Coba provider lain" + "Bersihkan");
///   error ("Gagal mencari" + Retry/Kembali).
/// - Klik kartu → [onOpenTitle] (detail).
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({
    super.key,
    this.initialQuery,
    required this.onOpenTitle,
    required this.onCommand,
    this.onBack,
  });

  /// Query awal (tes / integrasi). Bila null, dipakai
  /// [searchQueryProvider] saat ini.
  final String? initialQuery;

  /// Buka detail judul.
  final OpenTitleCallback onOpenTitle;

  /// Perintah `/` terpilih.
  final ValueChanged<String> onCommand;

  /// Tombol "Kembali" (error state). Bila null, tombol disembunyikan.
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
    if (_query.isEmpty) {
      final initial =
          widget.initialQuery ?? ref.read(searchQueryProvider) ?? '';
      if (initial.trim().isNotEmpty) {
        _query = initial.trim();
        _controller.text = _query;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _search(reset: true);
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
    if (!_hasMore || _error != null) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 400) {
      _loadNextPage();
    }
  }

  Future<void> _search({required bool reset}) async {
    if (_query.trim().isEmpty) return;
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
    if (trimmed.isEmpty) return;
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
  }

  /// Ganti provider aktif lalu cari ulang (tombol "Coba provider lain").
  void _tryOtherProvider() {
    final current = ref.read(activeProviderProvider);
    final next = current == 'moviebox' ? '4khdhub' : 'moviebox';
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

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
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
        const SizedBox(height: 16),
        Expanded(child: _buildBody()),
      ],
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              'Mencari "$_query"…',
              style: const TextStyle(fontSize: 14, color: PilemColors.textMuted),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: GridView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              gridDelegate:
                  const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 200,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 16,
                    childAspectRatio: 0.44,
                  ),
              itemCount: 8,
              itemBuilder: (context, index) =>
                  const SkeletonPosterCard(),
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
    if (_query.trim().isEmpty) {
      return const _EmptyQueryHint();
    }
    if (_results.isEmpty) {
      return _EmptyResultsState(
        query: _query,
        onTryOtherProvider: _tryOtherProvider,
        onClear: _clear,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Text(
            '${_results.length} judul ditemukan untuk "$_query"',
            style: const TextStyle(fontSize: 14, color: PilemColors.textMuted),
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: GridView.builder(
            controller: _scrollController,
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 200,
              crossAxisSpacing: 12,
              mainAxisSpacing: 16,
              childAspectRatio: 0.44,
            ),
            itemCount: _results.length + (_loadingMore ? 4 : 0),
            itemBuilder: (context, index) {
              if (index >= _results.length) {
                return const SkeletonPosterCard();
              }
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
      child: Padding(
        padding: const EdgeInsets.all(32),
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
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ElevatedButton(
                  onPressed: onTryOtherProvider,
                  child: const Text('Coba provider lain'),
                ),
                const SizedBox(width: 12),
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
