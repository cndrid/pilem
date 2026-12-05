import 'dart:async';

import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'data/app_database.dart' as app_db;
import 'data/fake_catalog_service.dart';
import 'data/repositories.dart';
import 'design/pilem_theme.dart';
import 'models/catalog.dart';
import 'navigation.dart';
import 'screens/browse_screen.dart';
import 'screens/detail_screen.dart';
import 'screens/downloads_screen.dart';
import 'screens/favorites_screen.dart';
import 'screens/help_screen.dart';
import 'screens/history_screen.dart';
import 'screens/home_screen.dart';
import 'screens/player_screen.dart';
import 'screens/search_screen.dart';
import 'screens/settings_screen.dart';
import 'services/download_service.dart';
import 'services/playback_service.dart';
import 'widgets/command_palette.dart';

/// Layar-layar utama Pilem (navigasi sidebar).
///
/// Urutan mengikuti sidebar: Beranda, Jelajah, Riwayat, Favorit, Unduhan,
/// Pengaturan, Bantuan. Isi tiap layar adalah layar nyata (worker UI);
/// wiring navigasi + detail + pemutar ada di [AppShell].
enum PilemScreen {
  home,
  browse,
  history,
  favorites,
  downloads,
  settings,
  help;

  /// Label tampil Bahasa Indonesia.
  String get label => switch (this) {
    PilemScreen.home => 'Beranda',
    PilemScreen.browse => 'Jelajah',
    PilemScreen.history => 'Riwayat',
    PilemScreen.favorites => 'Favorit',
    PilemScreen.downloads => 'Unduhan',
    PilemScreen.settings => 'Pengaturan',
    PilemScreen.help => 'Bantuan',
  };

  /// Ikon Material (tanpa emoji sebagai ikon UI).
  IconData get icon => switch (this) {
    PilemScreen.home => Icons.home_outlined,
    PilemScreen.browse => Icons.explore_outlined,
    PilemScreen.history => Icons.history_outlined,
    PilemScreen.favorites => Icons.favorite_outline,
    PilemScreen.downloads => Icons.download_outlined,
    PilemScreen.settings => Icons.settings_outlined,
    PilemScreen.help => Icons.help_outline,
  };
}

/// State navigasi: layar yang sedang aktif.
class NavigationNotifier extends Notifier<PilemScreen> {
  @override
  PilemScreen build() => PilemScreen.home;

  void goTo(PilemScreen screen) => state = screen;
}

final navigationProvider = NotifierProvider<NavigationNotifier, PilemScreen>(
  NavigationNotifier.new,
);

/// Provider aktif yang tampil di badge header.
///
/// Default 'moviebox'. Disinkronkan dengan
/// `SettingsRepository.activeProvider` saat shell dibuka dan setiap kali
/// pengguna memilih provider dari dialog badge header.
class ActiveProviderNotifier extends Notifier<String> {
  @override
  String build() => 'moviebox';

  void set(String providerKey) => state = providerKey;
}

final activeProviderProvider = NotifierProvider<ActiveProviderNotifier, String>(
  ActiveProviderNotifier.new,
);

/// Nama tampil provider dari kuncinya.
String providerDisplayName(String providerKey) {
  return switch (providerKey) {
    'moviebox' => 'MovieBox',
    '4khdhub' => '4KHDHub',
    'dramachi' => 'Dramachi',
    'bdix_circleftp' => 'CircleFTP',
    'bdix_dhakaflix' => 'DhakaFlix',
    'addons' => 'Addon Stremio',
    _ => providerKey,
  };
}

/// Query pencarian saat ini (diisi dari kolom cari di header).
class SearchQueryNotifier extends Notifier<String> {
  @override
  String build() => '';

  void set(String query) => state = query;
}

final searchQueryProvider = NotifierProvider<SearchQueryNotifier, String>(
  SearchQueryNotifier.new,
);

// ---------------------------------------------------------------------------
// Toast (PRD §5.7: Info 4 dtk, Success 5 dtk, Warning 7 dtk, Error 10 dtk,
// maks. 3 kartu; jejak tersimpan di tabel `notifications` oleh pemanggil
// bila perlu dilihat lagi)
// ---------------------------------------------------------------------------

/// Jenis toast.
enum ToastKind {
  info,
  success,
  warning,
  error;

  /// Durasi tampil per varian (PRD §5.7).
  Duration get duration => switch (this) {
    ToastKind.info => const Duration(seconds: 4),
    ToastKind.success => const Duration(seconds: 5),
    ToastKind.warning => const Duration(seconds: 7),
    ToastKind.error => const Duration(seconds: 10),
  };

  IconData get icon => switch (this) {
    ToastKind.info => Icons.info_outline,
    ToastKind.success => Icons.check_circle_outline,
    ToastKind.warning => Icons.warning_amber_outlined,
    ToastKind.error => Icons.error_outline,
  };

  Color get color => switch (this) {
    ToastKind.info => PilemColors.accent,
    ToastKind.success => PilemColors.success,
    ToastKind.warning => PilemColors.warning,
    ToastKind.error => PilemColors.danger,
  };
}

/// Satu kartu toast.
class ToastMessage {
  const ToastMessage({
    required this.id,
    required this.kind,
    required this.title,
    required this.message,
  });

  final int id;
  final ToastKind kind;
  final String title;
  final String message;
}

/// State toast: daftar kartu yang sedang tampil (maks. 3, kartu ke-4
/// menggantikan yang paling lama).
class ToastNotifier extends Notifier<List<ToastMessage>> {
  final Map<int, Timer> _timers = {};
  var _nextId = 0;

  @override
  List<ToastMessage> build() {
    ref.onDispose(() {
      for (final timer in _timers.values) {
        timer.cancel();
      }
      _timers.clear();
    });
    return const [];
  }

  /// Tampilkan toast baru. Mengembalikan id kartu.
  int show(ToastKind kind, String title, String message) {
    final id = _nextId++;
    final entry = ToastMessage(
      id: id,
      kind: kind,
      title: title,
      message: message,
    );
    var next = [...state, entry];
    if (next.length > 3) {
      final removed = next.first;
      _timers.remove(removed.id)?.cancel();
      next = next.sublist(next.length - 3);
    }
    state = next;
    _timers[id] = Timer(kind.duration, () => dismiss(id));
    return id;
  }

  void showInfo(String title, String message) =>
      show(ToastKind.info, title, message);
  void showSuccess(String title, String message) =>
      show(ToastKind.success, title, message);
  void showWarning(String title, String message) =>
      show(ToastKind.warning, title, message);
  void showError(String title, String message) =>
      show(ToastKind.error, title, message);

  /// Tutup satu kartu (tombol tutup / timer habis).
  void dismiss(int id) {
    _timers.remove(id)?.cancel();
    state = state.where((toast) => toast.id != id).toList();
  }

  /// Tutup semua kartu.
  void dismissAll() {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    state = const [];
  }
}

final toastProvider = NotifierProvider<ToastNotifier, List<ToastMessage>>(
  ToastNotifier.new,
);

// ---------------------------------------------------------------------------
// App shell: sidebar + header + konten + status bar + toast overlay
// ---------------------------------------------------------------------------

/// Shell utama aplikasi: sidebar kiri 240px + header + area konten.
///
/// Wiring integrasi M0 (vertical slice cari → detail → putar → unduh):
/// - Submit cari di header / Beranda → [SearchScreen].
/// - Klik kartu/deck → [DetailScreen] (via [detailSelectionProvider]).
/// - Putar di Detail → `PlaybackService.play(source)` lalu
///   [PlayerScreen] sebagai route di atas shell (autoPlay false, karena
///   pemutaran sudah dimulai); tutup pemutar → kembali ke shell.
/// - Unduh di Detail → `DownloadService.startDownload` lalu layar Unduhan
///   + toast.
/// - Perintah `/` dan Ctrl+K → [CommandPalette.show] lalu dipetakan ke
///   navigasi/perintah (`/clear` → bersihkan pencarian + ke Beranda).
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  final _searchController = TextEditingController();
  final _searchFocusNode = FocusNode();

  /// True selama route Pemutar sedang terbuka (mencegah push ganda).
  bool _playerRouteOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncActiveProvider());
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  /// Sinkronkan badge provider header dengan pengaturan tersimpan.
  Future<void> _syncActiveProvider() async {
    try {
      final saved = await ref.read(settingsRepositoryProvider).activeProvider;
      if (!mounted) return;
      if (saved != ref.read(activeProviderProvider)) {
        ref.read(activeProviderProvider.notifier).set(saved);
      }
    } catch (_) {
      // Pengaturan belum bisa dibaca — badge tetap memakai default.
    }
  }

  // -- Navigasi ---------------------------------------------------------------

  /// Pindah ke layar sidebar; menutup detail/pencarian yang sedang terbuka.
  void _goTo(PilemScreen screen) {
    ref.read(detailSelectionProvider.notifier).clear();
    ref.read(searchOpenProvider.notifier).set(false);
    ref.read(navigationProvider.notifier).goTo(screen);
  }

  /// Buka detail satu judul (dari kartu, deck, riwayat, atau favorit).
  void _openTitle(Title title, Duration resumePosition) {
    ref.read(searchOpenProvider.notifier).set(false);
    ref.read(detailSelectionProvider.notifier).open(title, resumePosition);
  }

  /// Buka Jelajah dengan preset terpilih (kartu Discover di Beranda).
  void _openBrowse(BrowsePreset preset) {
    ref.read(browsePresetProvider.notifier).set(preset);
    _goTo(PilemScreen.browse);
  }

  /// Petakan id palet perintah / perintah `/` ke navigasi atau aksi.
  ///
  /// Id navigasi: 'home', 'browse', 'history', 'favorites', 'downloads',
  /// 'settings', 'help'. Id perintah: '/browse', '/history', '/favorites',
  /// '/settings', '/help', '/clear'.
  void _handleCommand(String command) {
    final id = command.trim();
    if (id == '/clear') {
      _searchController.clear();
      ref.read(searchQueryProvider.notifier).set('');
      ref.read(searchOpenProvider.notifier).set(false);
      ref.read(detailSelectionProvider.notifier).clear();
      ref.read(navigationProvider.notifier).goTo(PilemScreen.home);
      return;
    }
    final key = id.startsWith('/') ? id.substring(1) : id;
    final screen = switch (key) {
      'home' => PilemScreen.home,
      'browse' => PilemScreen.browse,
      'history' => PilemScreen.history,
      'favorites' => PilemScreen.favorites,
      'downloads' => PilemScreen.downloads,
      'settings' => PilemScreen.settings,
      'help' => PilemScreen.help,
      _ => null,
    };
    if (screen != null) _goTo(screen);
  }

  /// Submit pencarian (header atau Beranda): tampilkan layar Cari.
  void _submitSearch(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    if (trimmed.startsWith('/')) {
      _handleCommand(trimmed.split(' ').first);
      return;
    }
    ref.read(searchQueryProvider.notifier).set(trimmed);
    ref.read(detailSelectionProvider.notifier).clear();
    ref.read(searchOpenProvider.notifier).set(true);
  }

  Future<void> _openCommandPalette() async {
    final id = await CommandPalette.show(context);
    if (id == null || !mounted) return;
    _handleCommand(id);
  }

  /// Dialog pilih provider aktif (hanya yang enabled = 1 di tabel
  /// `providers`; M0: moviebox ↔ 4khdhub). Pilihan disimpan ke pengaturan.
  Future<void> _showProviderPicker() async {
    List rows;
    try {
      final db = ref.read(appDatabaseProvider);
      rows = await (db.select(
        db.providers,
      )..where((t) => t.enabled.equals(true))).get();
    } catch (_) {
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .showError('Gagal memuat provider', 'Coba lagi sebentar lagi.');
      return;
    }
    if (!mounted) return;
    final current = ref.read(activeProviderProvider);
    final chosen = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return SimpleDialog(
          title: const Text('Pilih Provider'),
          children: [
            for (final row in rows)
              SimpleDialogOption(
                onPressed: () =>
                    Navigator.of(dialogContext).pop(row.providerKey),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        row.displayName,
                        style: const TextStyle(color: PilemColors.text),
                      ),
                    ),
                    if (row.providerKey == current)
                      const Icon(
                        Icons.check,
                        size: 18,
                        color: PilemColors.accent,
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    );
    if (chosen == null || chosen == current || !mounted) return;
    ref.read(activeProviderProvider.notifier).set(chosen);
    unawaited(
      ref
          .read(settingsRepositoryProvider)
          .setString('active_provider', chosen),
    );
    ref
        .read(toastProvider.notifier)
        .showSuccess(
          'Provider diganti',
          'Provider aktif: ${providerDisplayName(chosen)}.',
        );
  }

  // -- Putar / unduh -----------------------------------------------------------

  /// Putar sumber final: mulai pemutaran dulu, lalu tampilkan Pemutar.
  /// Bila pemutaran gagal, service sudah menampilkan toast + state error,
  /// jadi pemutar tidak dibuka.
  Future<void> _handlePlay(PlaybackSource source) async {
    try {
      await ref.read(playbackServiceProvider.notifier).play(source: source);
    } on ProviderException {
      return;
    } catch (_) {
      return;
    }
    if (!mounted || _playerRouteOpen) return;
    _playerRouteOpen = true;
    ref.read(playerActiveProvider.notifier).setActive(true);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerScreen(source: source, autoPlay: false),
      ),
    );
    _playerRouteOpen = false;
    if (mounted) ref.read(playerActiveProvider.notifier).setActive(false);
  }

  /// Unduh satu rilis dari Detail: buat tugas lalu pindah ke Unduhan.
  Future<void> _handleDownload(Title title, Release release) async {
    try {
      await ref.read(downloadServiceProvider).startDownload(
        release,
        title.title,
        subjectId: title.subjectId,
        releaseYear: title.releaseYear,
        seasonNumber: release.seasonNumber,
        episodeNumber: release.episodeNumber,
      );
    } on ProviderException catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).showError('Gagal mengunduh', e.userMessage);
      return;
    } catch (_) {
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .showError('Gagal mengunduh', 'Provider sedang sibuk, coba lagi.');
      return;
    }
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess('Unduhan dimulai', '"${title.title}" sedang diunduh.');
    _goTo(PilemScreen.downloads);
  }

  // -- Riwayat / Favorit ---------------------------------------------------------

  /// "Lanjutkan" dari Riwayat: buka Detail judul + resume dari progres.
  void _resumeHistory(app_db.WatchHistoryEntry entry) {
    _openTitle(
      Title(
        provider: entry.provider,
        subjectId: entry.subjectId,
        mediaType: MediaType.fromDbValue(entry.mediaType),
        title: entry.title,
        posterUrl: entry.coverUrl,
        releaseYear: entry.releaseYear,
      ),
      Duration(seconds: entry.progressSeconds),
    );
  }

  /// Buka satu favorit ke Detail.
  void _openFavorite(app_db.Favorite favorite) {
    _openTitle(
      Title(
        provider: favorite.provider,
        subjectId: favorite.subjectId,
        mediaType: MediaType.fromDbValue(favorite.mediaType),
        title: favorite.title,
        posterUrl: favorite.coverUrl,
        releaseYear: favorite.releaseYear,
      ),
      Duration.zero,
    );
  }

  /// Cek apakah sumber favorit masih tersedia (detail bisa dimuat).
  /// Gagal dimuat → layar Favorit menampilkan toast "Sumber tidak
  /// ditemukan" tanpa membuka detail.
  Future<bool> _checkFavoriteAvailable(app_db.Favorite favorite) async {
    try {
      await ref
          .read(catalogServiceProvider)
          .getTitleDetails(favorite.provider, favorite.subjectId);
      return true;
    } catch (_) {
      return false;
    }
  }

  // -- Konten -------------------------------------------------------------------

  Widget _buildContent() {
    final screen = ref.watch(navigationProvider);
    final detail = ref.watch(detailSelectionProvider);
    final searchOpen = ref.watch(searchOpenProvider);
    final preset = ref.watch(browsePresetProvider);
    final query = ref.watch(searchQueryProvider);

    if (detail != null) {
      return DetailScreen(
        key: ValueKey(
          'detail:${detail.title.provider}:${detail.title.subjectId}',
        ),
        title: detail.title,
        resumePosition: detail.resumePosition,
        onPlay: (source) => unawaited(_handlePlay(source)),
        onDownload: (release) =>
            unawaited(_handleDownload(detail.title, release)),
        onBack: () => ref.read(detailSelectionProvider.notifier).clear(),
      );
    }
    if (searchOpen) {
      return SearchScreen(
        key: ValueKey('search:$query'),
        onOpenTitle: _openTitle,
        onCommand: _handleCommand,
        onBack: () => ref.read(searchOpenProvider.notifier).set(false),
      );
    }
    return switch (screen) {
      PilemScreen.home => HomeScreen(
        onOpenTitle: _openTitle,
        onOpenBrowse: _openBrowse,
        onCommand: _handleCommand,
        onSearchSubmitted: _submitSearch,
      ),
      PilemScreen.browse => BrowseScreen(
        key: ValueKey('browse:${preset.name}'),
        initialPreset: preset,
        onOpenTitle: _openTitle,
      ),
      PilemScreen.history => HistoryScreen(
        onResume: _resumeHistory,
        onBrowse: () => _goTo(PilemScreen.browse),
      ),
      PilemScreen.favorites => FavoritesScreen(
        onOpenFavorite: _openFavorite,
        checkAvailable: _checkFavoriteAvailable,
        onBrowse: () => _goTo(PilemScreen.browse),
      ),
      PilemScreen.downloads => const DownloadsScreen(),
      PilemScreen.settings => SettingsScreen(
        onOpenBrowse: () => _goTo(PilemScreen.browse),
      ),
      PilemScreen.help => const HelpScreen(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final screen = ref.watch(navigationProvider);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
            _searchFocusNode.requestFocus(),
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            _openCommandPalette,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: PilemColors.bg,
          body: Stack(
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _Sidebar(
                    activeScreen: screen,
                    onSelect: _goTo,
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _Header(
                          searchController: _searchController,
                          searchFocusNode: _searchFocusNode,
                          onSubmitSearch: _submitSearch,
                          onOpenCommandPalette: () =>
                              unawaited(_openCommandPalette()),
                          onOpenDownloads: () => _goTo(PilemScreen.downloads),
                          onOpenProviderPicker: () =>
                              unawaited(_showProviderPicker()),
                        ),
                        Expanded(child: _buildContent()),
                        const _StatusBar(),
                      ],
                    ),
                  ),
                ],
              ),
              const _ToastOverlay(),
            ],
          ),
        ),
      ),
    );
  }
}

/// Sidebar kiri 240px (tokens.json `layout.sidebar-width`).
class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.activeScreen, required this.onSelect});

  final PilemScreen activeScreen;
  final ValueChanged<PilemScreen> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: pilemSidebarWidth,
      color: PilemColors.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(PilemColors.radiusSm),
                  child: Image.asset(
                    'assets/logo/pilem-logo.png',
                    width: 36,
                    height: 36,
                    fit: BoxFit.cover,
                    errorBuilder: (context, error, stackTrace) {
                      return const Icon(
                        Icons.play_circle_filled,
                        size: 36,
                        color: PilemColors.accent,
                      );
                    },
                  ),
                ),
                const SizedBox(width: 12),
                const Text(
                  'Pilem',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: PilemColors.text,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          const SizedBox(height: 8),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              children: PilemScreen.values.map((screen) {
                final selected = screen == activeScreen;
                return _SidebarItem(
                  screen: screen,
                  selected: selected,
                  onTap: () => onSelect(screen),
                );
              }).toList(),
            ),
          ),
          const Divider(height: 1),
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Pilem 0.1.0 — M0',
              style: TextStyle(fontSize: 12, color: PilemColors.textMuted),
            ),
          ),
        ],
      ),
    );
  }
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    required this.screen,
    required this.selected,
    required this.onTap,
  });

  final PilemScreen screen;
  final bool selected;
  final VoidCallback onTap;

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
                  screen.icon,
                  size: 20,
                  color: selected ? PilemColors.accent : PilemColors.textMuted,
                ),
                const SizedBox(width: 12),
                Text(
                  screen.label,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected ? PilemColors.text : PilemColors.textMuted,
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

/// Header 56px: kolom pencarian + badge provider aktif + tombol unduhan.
class _Header extends ConsumerWidget {
  const _Header({
    required this.searchController,
    required this.searchFocusNode,
    required this.onSubmitSearch,
    required this.onOpenCommandPalette,
    required this.onOpenDownloads,
    required this.onOpenProviderPicker,
  });

  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final ValueChanged<String> onSubmitSearch;
  final VoidCallback onOpenCommandPalette;
  final VoidCallback onOpenDownloads;
  final VoidCallback onOpenProviderPicker;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final providerKey = ref.watch(activeProviderProvider);
    return Container(
      height: pilemHeaderHeight,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: const BoxDecoration(
        color: PilemColors.bg,
        border: Border(bottom: BorderSide(color: PilemColors.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: TextField(
                  controller: searchController,
                  focusNode: searchFocusNode,
                  onSubmitted: onSubmitSearch,
                  textInputAction: TextInputAction.search,
                  style: const TextStyle(color: PilemColors.text),
                  decoration: InputDecoration(
                    hintText: 'Cari film, serial, atau anime…',
                    prefixIcon: const Icon(
                      Icons.search,
                      color: PilemColors.textMuted,
                    ),
                    suffixIcon: searchController.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Bersihkan pencarian',
                            onPressed: () {
                              searchController.clear();
                              ref.read(searchQueryProvider.notifier).set('');
                            },
                            icon: const Icon(
                              Icons.close,
                              color: PilemColors.textMuted,
                            ),
                          ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          _ProviderBadge(
            providerKey: providerKey,
            onTap: onOpenProviderPicker,
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: 'Buka Unduhan',
            onPressed: onOpenDownloads,
            icon: const Icon(Icons.download_outlined, color: PilemColors.text),
          ),
          IconButton(
            tooltip: 'Palet Perintah (Ctrl+K)',
            onPressed: onOpenCommandPalette,
            icon: const Icon(Icons.terminal_outlined, color: PilemColors.text),
          ),
        ],
      ),
    );
  }
}

/// Lencana provider aktif di header (klik → dialog pemilih provider).
class _ProviderBadge extends StatelessWidget {
  const _ProviderBadge({required this.providerKey, required this.onTap});

  final String providerKey;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: providerKey == 'moviebox'
          ? PilemColors.accent
          : PilemColors.surfaceRaised,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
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
        ),
      ),
    );
  }
}

/// Bar status bawah 28px: pesan status + pintas kontekstual.
class _StatusBar extends StatelessWidget {
  const _StatusBar();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: const BoxDecoration(
        color: PilemColors.surface,
        border: Border(top: BorderSide(color: PilemColors.border)),
      ),
      child: const Row(
        children: [
          Text(
            'Siap',
            style: TextStyle(fontSize: 12, color: PilemColors.textMuted),
          ),
          Spacer(),
          Text(
            'Ctrl+K Perintah  •  Ctrl+F Cari  •  ? Bantuan',
            style: TextStyle(fontSize: 12, color: PilemColors.textMuted),
          ),
        ],
      ),
    );
  }
}

/// Overlay toast: maks. 3 kartu di kanan atas.
class _ToastOverlay extends ConsumerWidget {
  const _ToastOverlay();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final toasts = ref.watch(toastProvider);
    if (toasts.isEmpty) return const SizedBox.shrink();
    return Positioned(
      top: 16,
      right: 16,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: toasts.map((toast) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _ToastCard(toast: toast),
          );
        }).toList(),
      ),
    );
  }
}

class _ToastCard extends ConsumerWidget {
  const _ToastCard({required this.toast});

  final ToastMessage toast;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Material(
      color: PilemColors.surfaceRaised,
      elevation: 8,
      borderRadius: BorderRadius.circular(PilemColors.radiusMd),
      child: Container(
        width: 360,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          border: Border.all(color: PilemColors.border),
          borderRadius: BorderRadius.circular(PilemColors.radiusMd),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(toast.kind.icon, size: 20, color: toast.kind.color),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    toast.title,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: PilemColors.text,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    toast.message,
                    style: const TextStyle(
                      fontSize: 13,
                      color: PilemColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Tutup notifikasi',
              onPressed: () =>
                  ref.read(toastProvider.notifier).dismiss(toast.id),
              icon: const Icon(
                Icons.close,
                size: 18,
                color: PilemColors.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
