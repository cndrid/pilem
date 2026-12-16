import 'dart:async';

import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import 'data/app_database.dart' as app_db;
import 'data/fake_catalog_service.dart';
import 'data/repositories.dart';
import 'design/pilem_theme.dart';
import 'models/audio_preferences.dart';
import 'models/catalog.dart';
import 'models/subtitle_style.dart';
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
import 'services/provider_helpers.dart';
import 'utils/platform_info.dart';
import 'widgets/command_palette.dart';
import 'widgets/pilem_motion.dart';

/// Layar-layar utama Pilem (navigasi top header & menu Lainnya).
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
    'pusatfilm21' => 'PusatFilm21',
    'samehadaku' => 'Samehadaku',
    'moviebox' => 'MovieBox',
    '4khdhub' => '4KHDHub',
    'dramachi' => 'Dramachi',
    'bdix_circleftp' => 'CircleFTP',
    'bdix_dhakaflix' => 'DhakaFlix',
    'addons' => 'Addon Stremio',
    _ => providerKey,
  };
}

/// Query pencarian saat ini.
class SearchQueryNotifier extends Notifier<String> {
  @override
  String build() => '';

  void set(String query) => state = query;
}

final searchQueryProvider = NotifierProvider<SearchQueryNotifier, String>(
  SearchQueryNotifier.new,
);

// ---------------------------------------------------------------------------
// Toast (kiri bawah, border kiri aksen hijau/oranye/emas)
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
    ToastKind.success => PilemColors.accent,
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

/// State toast: daftar kartu yang sedang tampil (maks. 3).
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

  void dismiss(int id) {
    _timers.remove(id)?.cancel();
    state = state.where((toast) => toast.id != id).toList();
  }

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
// App shell: sticky top header (tanpa sidebar) + konten + toast kiri bawah
// ---------------------------------------------------------------------------

/// Shell utama aplikasi: top header navigasi (tanpa sidebar) + area konten.
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  /// True selama route Pemutar sedang terbuka (mencegah push ganda).
  bool _playerRouteOpen = false;

  /// Riwayat layar sebelumnya agar tombol Back di Android kembali ke slide/layar
  /// sebelumnya di dalam aplikasi, bukan langsung keluar ke home HP.
  final List<PilemScreen> _screenHistory = [];

  /// True bila layar Detail terakhir dibuka dari layar Pencarian.
  bool _detailOpenedFromSearch = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncActiveProvider());
  }

  /// Sinkronkan badge provider header dan gaya subtitle tersimpan.
  Future<void> _syncActiveProvider() async {
    try {
      final settings = ref.read(settingsRepositoryProvider);
      final saved = await settings.activeProvider;
      await ref.read(subtitleStyleProvider.notifier).loadFrom(settings);
      await ref
          .read(preferredAudioLanguageProvider.notifier)
          .loadFrom(settings);
      if (!mounted) return;
      if (saved != ref.read(activeProviderProvider)) {
        ref.read(activeProviderProvider.notifier).set(saved);
      }
    } catch (_) {
      // Pengaturan belum bisa dibaca — badge tetap memakai default.
    }
  }

  // -- Navigasi ---------------------------------------------------------------

  void _goTo(PilemScreen screen, {bool recordHistory = true}) {
    final current = ref.read(navigationProvider);
    if (recordHistory) {
      if (screen == PilemScreen.home) {
        _screenHistory.clear();
      } else if (current != screen) {
        if (_screenHistory.isEmpty || _screenHistory.last != current) {
          _screenHistory.add(current);
          if (_screenHistory.length > 20) {
            _screenHistory.removeAt(0);
          }
        }
      }
    }
    _detailOpenedFromSearch = false;
    ref.read(detailSelectionProvider.notifier).clear();
    ref.read(searchOpenProvider.notifier).set(false);
    ref.read(searchMediaTypeFilterProvider.notifier).set(null);
    ref.read(navigationProvider.notifier).goTo(screen);
  }

  void _openSearchScreen({MediaType? typeFilter, String query = ''}) {
    _detailOpenedFromSearch = false;
    ref.read(detailSelectionProvider.notifier).clear();
    ref.read(searchQueryProvider.notifier).set(query);
    ref.read(searchMediaTypeFilterProvider.notifier).set(typeFilter);
    ref.read(searchOpenProvider.notifier).set(true);
  }

  /// Buka detail satu judul (dari kartu, deck, riwayat, atau favorit).
  void _openTitle(Title title, Duration resumePosition) {
    _detailOpenedFromSearch = ref.read(searchOpenProvider);
    ref.read(searchOpenProvider.notifier).set(false);
    ref.read(detailSelectionProvider.notifier).open(title, resumePosition);
  }

  void _closeDetail() {
    ref.read(detailSelectionProvider.notifier).clear();
    if (_detailOpenedFromSearch) {
      _detailOpenedFromSearch = false;
      ref.read(searchOpenProvider.notifier).set(true);
    }
  }

  void _closeSearch() {
    ref.read(searchOpenProvider.notifier).set(false);
    ref.read(searchMediaTypeFilterProvider.notifier).set(null);
  }

  void _handleBackNavigation() {
    if (ref.read(detailSelectionProvider) != null) {
      _closeDetail();
      return;
    }
    if (ref.read(searchOpenProvider)) {
      _closeSearch();
      return;
    }
    if (_screenHistory.isNotEmpty) {
      final previous = _screenHistory.removeLast();
      _goTo(previous, recordHistory: false);
      return;
    }
    if (ref.read(navigationProvider) != PilemScreen.home) {
      _goTo(PilemScreen.home, recordHistory: false);
    }
  }

  /// Putar cepat dari tombol Hero Carousel Beranda: muat detail & stream lalu
  /// langsung putar stream pertama bila tersedia; jika butuh pilihan/gagal,
  /// buka Detail agar pengguna memilih sendiri.
  Future<void> _quickPlayTitle(Title title) async {
    try {
      final catalog = ref.read(catalogServiceProvider);
      final releases = await catalog.getStreams(
        title.provider,
        title.subjectId,
        season: title.mediaType == MediaType.series ? 1 : null,
        episode: title.mediaType == MediaType.series ? 1 : null,
      );
      if (!mounted) return;
      if (releases.isEmpty) {
        _openTitle(title, Duration.zero);
        return;
      }
      final preferred = pickPreferredRelease(releases)!;
      List<SubtitleTrack> subtitles = const [];
      try {
        final fetched = await catalog
            .getSubtitles(
              preferred.provider,
              title.subjectId,
              preferred.resourceId ?? '',
              title: title.title,
              releaseYear: title.releaseYear,
              season: title.mediaType == MediaType.series ? 1 : null,
              episode: title.mediaType == MediaType.series ? 1 : null,
            )
            .timeout(const Duration(seconds: 8));
        subtitles = sortSubtitlesPreferIndonesian(fetched);
      } catch (_) {}
      if (!mounted) return;
      final autoSubtitle = pickIndonesianSubtitle(subtitles);
      final resolved = await catalog.resolvePlaybackSource(
        preferred,
        quality: preferred.quality,
        subtitle: autoSubtitle,
      );
      if (!mounted) return;
      final mergedSubtitles =
          subtitles.isNotEmpty ? subtitles : resolved.subtitles;
      final source = PlaybackSource(
        url: resolved.url,
        headers: resolved.headers,
        subtitles: mergedSubtitles,
        selectedSubtitle: resolved.selectedSubtitle ?? autoSubtitle,
        maxHeight: resolved.maxHeight,
        isDash: resolved.isDash,
        title: resolved.title.subjectId.isNotEmpty ? resolved.title : title,
        seasonNumber: resolved.seasonNumber,
        episodeNumber: resolved.episodeNumber,
        resumePosition: resolved.resumePosition,
        availableReleases: releases,
        activeRelease: preferred,
      );
      await _handlePlay(source);
    } catch (_) {
      if (mounted) _openTitle(title, Duration.zero);
    }
  }

  /// Buka Jelajah dengan preset terpilih (kartu Discover di Beranda).
  void _openBrowse(BrowsePreset preset) {
    ref.read(browsePresetProvider.notifier).set(preset);
    _goTo(PilemScreen.browse);
  }

  /// Petakan id palet perintah / perintah `/` ke navigasi atau aksi.
  void _handleCommand(String command) {
    final id = command.trim();
    if (id == '/clear') {
      _screenHistory.clear();
      _detailOpenedFromSearch = false;
      ref.read(searchQueryProvider.notifier).set('');
      ref.read(searchMediaTypeFilterProvider.notifier).set(null);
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

  /// Submit pencarian: tampilkan layar Cari.
  void _submitSearch(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    if (trimmed.startsWith('/')) {
      _handleCommand(trimmed.split(' ').first);
      return;
    }
    _openSearchScreen(
      typeFilter: ref.read(searchMediaTypeFilterProvider),
      query: trimmed,
    );
  }

  Future<void> _openCommandPalette() async {
    final id = await CommandPalette.show(context);
    if (id == null || !mounted) return;
    _handleCommand(id);
  }

  // -- Putar / unduh -----------------------------------------------------------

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
    final mediaFilter = ref.watch(searchMediaTypeFilterProvider);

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
        onBack: _closeDetail,
      );
    }
    if (searchOpen) {
      return SearchScreen(
        key: ValueKey('search:$query:${mediaFilter?.name ?? 'all'}'),
        initialQuery: query.isEmpty ? null : query,
        onOpenTitle: _openTitle,
        onCommand: _handleCommand,
        onBack: _closeSearch,
      );
    }
    return switch (screen) {
      PilemScreen.home => HomeScreen(
        onOpenTitle: _openTitle,
        onOpenBrowse: _openBrowse,
        onCommand: _handleCommand,
        onSearchSubmitted: _submitSearch,
        onOpenTypeFilter: (type) => _openSearchScreen(typeFilter: type),
        onPlayTitle: (title) => unawaited(_quickPlayTitle(title)),
        onOpenHistory: () => _goTo(PilemScreen.history),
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
        onOpenHistory: () => _goTo(PilemScreen.history),
      ),
      PilemScreen.downloads => DownloadsScreen(
        onPlayOffline: (source) => unawaited(_handlePlay(source)),
      ),
      PilemScreen.settings => SettingsScreen(
        onOpenBrowse: () => _goTo(PilemScreen.browse),
      ),
      PilemScreen.help => const HelpScreen(),
    };
  }

  static const _mobileTabs = <PilemScreen>[
    PilemScreen.home,
    PilemScreen.browse,
    PilemScreen.downloads,
    PilemScreen.favorites,
    PilemScreen.settings,
  ];

  int _mobileTabIndex(PilemScreen screen) {
    if (screen == PilemScreen.history) return 3;
    if (screen == PilemScreen.help) return 4;
    final idx = _mobileTabs.indexOf(screen);
    return idx >= 0 ? idx : 0;
  }

  @override
  Widget build(BuildContext context) {
    final screen = ref.watch(navigationProvider);
    final detail = ref.watch(detailSelectionProvider);
    final searchOpen = ref.watch(searchOpenProvider);
    final mediaFilter = ref.watch(searchMediaTypeFilterProvider);
    final compact = isCompactLayout(context);
    final downloadsAsync = ref.watch(downloadsProvider);
    final activeDownloads = downloadsAsync.maybeWhen(
      data: (list) =>
          list.where((d) => d.status == DownloadStatus.downloading).length,
      orElse: () => 0,
    );

    final content = Expanded(
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeIn,
        child: KeyedSubtree(
          key: ValueKey(
            '${screen.name}:${detail?.title.subjectId ?? ''}:$searchOpen:${mediaFilter?.name ?? ''}',
          ),
          child: _buildContent(),
        ),
      ),
    );

    final canPopApp =
        detail == null &&
        !searchOpen &&
        screen == PilemScreen.home &&
        _screenHistory.isEmpty;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
            _openSearchScreen(),
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            _openCommandPalette,
      },
      child: Focus(
        autofocus: true,
        child: PopScope(
          canPop: canPopApp,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            _handleBackNavigation();
          },
          child: Scaffold(
          backgroundColor: PilemColors.bg,
          bottomNavigationBar: compact
              ? PilemMobileBottomBar(
                  selectedIndex: _mobileTabIndex(screen),
                  onSelected: (idx) => _goTo(_mobileTabs[idx]),
                  items: [
                    const PilemNavSlot(
                      tooltip: 'Beranda',
                      icon: Icons.home_outlined,
                      activeIcon: Icons.home,
                    ),
                    const PilemNavSlot(
                      tooltip: 'Jelajah',
                      icon: Icons.explore_outlined,
                      activeIcon: Icons.explore,
                    ),
                    PilemNavSlot(
                      tooltip: 'Unduhan',
                      icon: Icons.download_outlined,
                      activeIcon: Icons.download,
                      badgeCount: activeDownloads,
                    ),
                    const PilemNavSlot(
                      tooltip: 'Favorit',
                      icon: Icons.favorite_outline,
                      activeIcon: Icons.favorite,
                    ),
                    const PilemNavSlot(
                      tooltip: 'Pengaturan',
                      icon: Icons.settings_outlined,
                      activeIcon: Icons.settings,
                    ),
                  ],
                )
              : null,
          body: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (compact)
                    _MobileTopBar(
                      onGoHome: () => _goTo(PilemScreen.home),
                      onOpenSearch: () => _openSearchScreen(),
                    )
                  else
                    _TopHeader(
                      activeScreen: screen,
                      detailOpen: detail != null,
                      searchOpen: searchOpen,
                      mediaFilter: mediaFilter,
                      onGoHome: () => _goTo(PilemScreen.home),
                      onOpenMovies: () =>
                          _openSearchScreen(typeFilter: MediaType.movie),
                      onOpenSeries: () =>
                          _openSearchScreen(typeFilter: MediaType.series),
                      onOpenSearch: () => _openSearchScreen(),
                      onOpenScreen: _goTo,
                    ),
                  content,
                ],
              ),
              _ToastOverlay(compact: compact),
            ],
          ),
        ),
        ),
      ),
    );
  }
}

/// Sticky top header gaya preview resmi Pilem (tanpa sidebar, tanpa menu akun).
class _TopHeader extends ConsumerWidget {
  const _TopHeader({
    required this.activeScreen,
    required this.detailOpen,
    required this.searchOpen,
    required this.mediaFilter,
    required this.onGoHome,
    required this.onOpenMovies,
    required this.onOpenSeries,
    required this.onOpenSearch,
    required this.onOpenScreen,
  });

  final PilemScreen activeScreen;
  final bool detailOpen;
  final bool searchOpen;
  final MediaType? mediaFilter;
  final VoidCallback onGoHome;
  final VoidCallback onOpenMovies;
  final VoidCallback onOpenSeries;
  final VoidCallback onOpenSearch;
  final ValueChanged<PilemScreen> onOpenScreen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final downloadsAsync = ref.watch(downloadsProvider);
    final activeDownloads = downloadsAsync.maybeWhen(
      data: (list) =>
          list.where((d) => d.status == DownloadStatus.downloading).length,
      orElse: () => 0,
    );

    final isHome =
        !detailOpen && !searchOpen && activeScreen == PilemScreen.home;
    final isMovies =
        !detailOpen && searchOpen && mediaFilter == MediaType.movie;
    final isSeries =
        !detailOpen && searchOpen && mediaFilter == MediaType.series;
    final isMore =
        !detailOpen &&
        !searchOpen &&
        activeScreen != PilemScreen.home;

    return Container(
      height: pilemHeaderHeight,
      decoration: BoxDecoration(
        color: PilemColors.bg.withValues(alpha: 0.90),
        border: Border(
          bottom: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (_) => unawaited(_startWindowDrag()),
            onDoubleTap: () => unawaited(_toggleWindowMaximize()),
            child: const SizedBox.expand(),
          ),
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: pilemMaxContentWidth),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    InkWell(
                      onTap: onGoHome,
                      borderRadius: BorderRadius.circular(PilemColors.radiusMd),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(
                              PilemColors.radiusMd,
                            ),
                            child: Image.asset(
                              'assets/logo/pilem-logo.png',
                              width: 40,
                              height: 40,
                              fit: BoxFit.cover,
                              errorBuilder: (context, error, stackTrace) {
                                return Container(
                                  width: 40,
                                  height: 40,
                                  color: PilemColors.accent,
                                  alignment: Alignment.center,
                                  child: const Icon(
                                    Icons.play_arrow,
                                    size: 24,
                                    color: PilemColors.onAccent,
                                  ),
                                );
                              },
                            ),
                          ),
                          const SizedBox(width: 10),
                          const Text(
                            'PILEM',
                            style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -0.5,
                              color: PilemColors.text,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _NavPill(
                                label: 'Beranda',
                                active: isHome,
                                onTap: onGoHome,
                              ),
                              const SizedBox(width: 4),
                              _NavPill(
                                label: 'Film',
                                active: isMovies,
                                onTap: onOpenMovies,
                              ),
                              const SizedBox(width: 4),
                              _NavPill(
                                label: 'Serial',
                                active: isSeries,
                                onTap: onOpenSeries,
                              ),
                              const SizedBox(width: 4),
                              _MoreMenuButton(
                                active: isMore,
                                activeDownloads: activeDownloads,
                                onSelectScreen: onOpenScreen,
                                onOpenCollections: onGoHome,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: 'Cari film, serial, dan anime',
                      onPressed: onOpenSearch,
                      icon: const Icon(Icons.search, color: PilemColors.text),
                    ),
                    IconButton(
                      tooltip: 'Pengaturan',
                      onPressed: () => onOpenScreen(PilemScreen.settings),
                      icon: const Icon(
                        Icons.settings_outlined,
                        color: PilemColors.text,
                      ),
                    ),
                    if (isDesktopPlatform) ...[
                      const SizedBox(width: 6),
                      Container(
                        width: 1,
                        height: 22,
                        color: PilemColors.border,
                      ),
                      const SizedBox(width: 6),
                      const _WindowControls(),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static Future<void> _startWindowDrag() async {
    if (!isDesktopPlatform) return;
    try {
      await windowManager.startDragging();
    } catch (_) {}
  }

  static Future<void> _toggleWindowMaximize() async {
    if (!isDesktopPlatform) return;
    try {
      if (await windowManager.isMaximized()) {
        await windowManager.unmaximize();
      } else {
        await windowManager.maximize();
      }
    } catch (_) {}
  }
}

/// Top AppBar ringkas untuk tampilan mobile Android.
class _MobileTopBar extends StatelessWidget {
  const _MobileTopBar({
    required this.onGoHome,
    required this.onOpenSearch,
  });

  final VoidCallback onGoHome;
  final VoidCallback onOpenSearch;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: PilemColors.bg.withValues(alpha: 0.94),
        border: Border(
          bottom: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: 56,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                PilemBounceTap(
                  onTap: onGoHome,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(
                          PilemColors.radiusMd,
                        ),
                        child: Image.asset(
                          'assets/logo/pilem-logo.png',
                          width: 32,
                          height: 32,
                          fit: BoxFit.cover,
                          errorBuilder: (context, error, stackTrace) {
                            return Container(
                              width: 32,
                              height: 32,
                              color: PilemColors.accent,
                              alignment: Alignment.center,
                              child: const Icon(
                                Icons.play_arrow,
                                size: 20,
                                color: PilemColors.onAccent,
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(width: 9),
                      const Text(
                        'PILEM',
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -0.4,
                          color: PilemColors.text,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Cari film, serial, dan anime',
                  onPressed: onOpenSearch,
                  icon: const Icon(Icons.search, color: PilemColors.text),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Tombol kontrol jendela Windows yang menyatu dengan top header
/// (Minimalkan, Maksimalkan/Pulihkan, Tutup aplikasi).
class _WindowControls extends StatefulWidget {
  const _WindowControls();

  @override
  State<_WindowControls> createState() => _WindowControlsState();
}

class _WindowControlsState extends State<_WindowControls> with WindowListener {
  bool _isMaximized = false;

  @override
  void initState() {
    super.initState();
    if (isDesktopPlatform) {
      try {
        windowManager.addListener(this);
      } catch (_) {}
      unawaited(_syncMaximized());
    }
  }

  @override
  void dispose() {
    if (isDesktopPlatform) {
      try {
        windowManager.removeListener(this);
      } catch (_) {}
    }
    super.dispose();
  }

  Future<void> _syncMaximized() async {
    if (!isDesktopPlatform) return;
    try {
      final max = await windowManager.isMaximized();
      if (mounted && max != _isMaximized) {
        setState(() => _isMaximized = max);
      }
    } catch (_) {}
  }

  @override
  void onWindowMaximize() {
    if (mounted) setState(() => _isMaximized = true);
  }

  @override
  void onWindowUnmaximize() {
    if (mounted) setState(() => _isMaximized = false);
  }

  @override
  void onWindowRestore() {
    unawaited(_syncMaximized());
  }

  Future<void> _minimize() async {
    try {
      await windowManager.minimize();
    } catch (_) {}
  }

  Future<void> _toggleMaximize() async {
    try {
      if (await windowManager.isMaximized()) {
        await windowManager.unmaximize();
        if (mounted) setState(() => _isMaximized = false);
      } else {
        await windowManager.maximize();
        if (mounted) setState(() => _isMaximized = true);
      }
    } catch (_) {}
  }

  Future<void> _close() async {
    try {
      await windowManager.close();
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _CaptionButton(
          tooltip: 'Minimalkan',
          icon: Icons.remove,
          iconSize: 18,
          onTap: _minimize,
        ),
        const SizedBox(width: 2),
        _CaptionButton(
          tooltip: _isMaximized ? 'Pulihkan' : 'Maksimalkan',
          icon: _isMaximized ? Icons.filter_none : Icons.crop_square,
          iconSize: 15,
          onTap: _toggleMaximize,
        ),
        const SizedBox(width: 2),
        _CaptionButton(
          tooltip: 'Tutup aplikasi',
          icon: Icons.close,
          iconSize: 18,
          hoverColor: const Color(0xFFE81123),
          onTap: _close,
        ),
      ],
    );
  }
}

class _CaptionButton extends StatelessWidget {
  const _CaptionButton({
    required this.tooltip,
    required this.icon,
    required this.iconSize,
    required this.onTap,
    this.hoverColor,
  });

  final String tooltip;
  final IconData icon;
  final double iconSize;
  final VoidCallback onTap;
  final Color? hoverColor;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(PilemColors.radiusSm),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(PilemColors.radiusSm),
          hoverColor: hoverColor ?? Colors.white.withValues(alpha: 0.12),
          child: SizedBox(
            width: 36,
            height: 34,
            child: Icon(
              icon,
              size: iconSize,
              color: PilemColors.text,
            ),
          ),
        ),
      ),
    );
  }
}

class _NavPill extends StatelessWidget {
  const _NavPill({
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
      color: active ? PilemColors.accentSoft : Colors.transparent,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        hoverColor: Colors.white.withValues(alpha: 0.10),
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: active ? PilemColors.text : PilemColors.textMuted2,
            ),
          ),
        ),
      ),
    );
  }
}

class _MoreMenuButton extends StatelessWidget {
  const _MoreMenuButton({
    required this.active,
    required this.activeDownloads,
    required this.onSelectScreen,
    required this.onOpenCollections,
  });

  final bool active;
  final int activeDownloads;
  final ValueChanged<PilemScreen> onSelectScreen;
  final VoidCallback onOpenCollections;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: 'Menu Lainnya',
      color: PilemColors.surface,
      offset: const Offset(0, 48),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(PilemColors.radiusLg),
        side: const BorderSide(color: PilemColors.border),
      ),
      onSelected: (value) {
        switch (value) {
          case 'downloads':
            onSelectScreen(PilemScreen.downloads);
          case 'collections':
            onOpenCollections();
          case 'browse':
            onSelectScreen(PilemScreen.browse);
          case 'history':
            onSelectScreen(PilemScreen.history);
          case 'favorites':
            onSelectScreen(PilemScreen.favorites);
          case 'help':
            onSelectScreen(PilemScreen.help);
          case 'settings':
            onSelectScreen(PilemScreen.settings);
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem<String>(
          value: 'downloads',
          child: Row(
            children: [
              const Icon(
                Icons.download_outlined,
                size: 18,
                color: PilemColors.textMuted,
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Unduhan',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    color: PilemColors.text,
                  ),
                ),
              ),
              if (activeDownloads > 0)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: PilemColors.accent,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '$activeDownloads',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: PilemColors.onAccent,
                    ),
                  ),
                ),
            ],
          ),
        ),
        const PopupMenuItem<String>(
          value: 'browse',
          child: _MoreMenuItemRow(
            icon: Icons.explore_outlined,
            label: 'Jelajah',
          ),
        ),
        const PopupMenuItem<String>(
          value: 'history',
          child: _MoreMenuItemRow(
            icon: Icons.history_outlined,
            label: 'Riwayat',
          ),
        ),
        const PopupMenuItem<String>(
          value: 'favorites',
          child: _MoreMenuItemRow(
            icon: Icons.favorite_outline,
            label: 'Favorit',
          ),
        ),
        const PopupMenuItem<String>(
          value: 'help',
          child: _MoreMenuItemRow(
            icon: Icons.help_outline,
            label: 'Bantuan',
          ),
        ),
        const PopupMenuItem<String>(
          value: 'settings',
          child: _MoreMenuItemRow(
            icon: Icons.settings_outlined,
            label: 'Pengaturan',
          ),
        ),
      ],
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: active ? PilemColors.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Lainnya',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: active ? PilemColors.text : PilemColors.textMuted2,
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.keyboard_arrow_down,
              size: 18,
              color: active ? PilemColors.text : PilemColors.textMuted2,
            ),
          ],
        ),
      ),
    );
  }
}

class _MoreMenuItemRow extends StatelessWidget {
  const _MoreMenuItemRow({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 18, color: PilemColors.textMuted),
        const SizedBox(width: 10),
        Text(
          label,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            color: PilemColors.text,
          ),
        ),
      ],
    );
  }
}

/// Overlay toast: maks. 3 kartu di kiri bawah dengan border kiri 4px.
class _ToastOverlay extends ConsumerWidget {
  const _ToastOverlay({this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final toasts = ref.watch(toastProvider);
    if (toasts.isEmpty) return const SizedBox.shrink();
    return Positioned(
      left: compact ? 14 : 16,
      right: compact ? 14 : null,
      bottom: 16,
      child: Column(
        crossAxisAlignment:
            compact ? CrossAxisAlignment.stretch : CrossAxisAlignment.start,
        children: toasts.map((toast) {
          return Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _ToastCard(toast: toast, compact: compact),
          );
        }).toList(),
      ),
    );
  }
}

class _ToastCard extends ConsumerWidget {
  const _ToastCard({required this.toast, this.compact = false});

  final ToastMessage toast;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Material(
      color: PilemColors.surface,
      elevation: 10,
      borderRadius: BorderRadius.circular(PilemColors.radiusMd),
      child: Container(
        width: compact ? null : 360,
        decoration: BoxDecoration(
          border: Border.all(color: PilemColors.border),
          borderRadius: BorderRadius.circular(PilemColors.radiusMd),
        ),
        clipBehavior: Clip.antiAlias,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(color: toast.kind.color, width: 4),
            ),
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
                        fontSize: 15,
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
      ),
    );
  }
}
