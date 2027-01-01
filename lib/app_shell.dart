import 'dart:async';
import 'dart:ui';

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
import 'screens/collection_screen.dart';
import 'screens/detail_screen.dart';
import 'screens/downloads_screen.dart';
import 'screens/favorites_screen.dart';
import 'screens/help_screen.dart';
import 'screens/history_screen.dart';
import 'screens/home_screen.dart';
import 'screens/library_screen.dart';
import 'screens/player_screen.dart';
import 'screens/search_screen.dart';
import 'screens/settings_screen.dart';
import 'services/download_service.dart';
import 'services/playback_service.dart';
import 'services/provider_helpers.dart';
import 'utils/platform_info.dart';
import 'widgets/command_palette.dart';
import 'widgets/pilem_motion.dart';
import 'widgets/pilem_splash_video.dart';
import 'widgets/poster_card.dart';

/// Layar-layar utama Pilem (4 tab utama: Beranda, Cari, Perpustakaan, Pengaturan,
/// ditambah layar sekunder untuk kompatibilitas perintah `/`).
enum PilemScreen {
  home,
  library,
  browse,
  history,
  favorites,
  downloads,
  settings,
  help;

  /// Label tampil Bahasa Indonesia.
  String get label => switch (this) {
    PilemScreen.home => 'Beranda',
    PilemScreen.library => 'Perpustakaan',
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
    PilemScreen.library => Icons.video_library_outlined,
    PilemScreen.browse => Icons.explore_outlined,
    PilemScreen.history => Icons.history_outlined,
    PilemScreen.favorites => Icons.favorite_outline,
    PilemScreen.downloads => Icons.download_outlined,
    PilemScreen.settings => Icons.settings_outlined,
    PilemScreen.help => Icons.help_outline,
  };
}

/// Ukuran poster pilihan pengguna (`'Kecil'`, `'Sedang'`, `'Besar'`).
class PosterSizeNotifier extends Notifier<String> {
  @override
  String build() => 'Sedang';

  void set(String value) => state = value;
}

final posterSizeProvider = NotifierProvider<PosterSizeNotifier, String>(
  PosterSizeNotifier.new,
);

/// Faktor skala lebar poster berdasarkan preferensi ukuran poster.
double posterWidthScale(String size) => switch (size) {
  'Kecil' => 0.85,
  'Besar' => 1.18,
  _ => 1.0,
};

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
    'hdplay4u' => 'HDPlay4u',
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
  const AppShell({super.key, this.showSplash = false});

  /// Tampilkan splash pembuka video logo sekali saat cold launch
  /// (`main.dart` memasang `true`; default `false` agar tes tidak tertunda).
  final bool showSplash;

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

  late bool _showSplashOverlay;

  @override
  void initState() {
    super.initState();
    _showSplashOverlay = widget.showSplash;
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
      final savedPosterSize = await settings.getString('poster_size');
      if (!mounted) return;
      if (savedPosterSize != null && savedPosterSize.isNotEmpty) {
        ref.read(posterSizeProvider.notifier).set(savedPosterSize);
      }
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
    if (screen == PilemScreen.downloads) {
      unawaited(showDownloadOnGoingDialog(context));
      return;
    }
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
    ref.read(collectionSelectionProvider.notifier).clear();
    ref.read(searchOpenProvider.notifier).set(false);
    ref.read(searchMediaTypeFilterProvider.notifier).set(null);
    ref.read(navigationProvider.notifier).goTo(screen);
  }

  void _openSearchScreen({MediaType? typeFilter, String query = ''}) {
    _detailOpenedFromSearch = false;
    ref.read(detailSelectionProvider.notifier).clear();
    ref.read(collectionSelectionProvider.notifier).clear();
    ref.read(searchQueryProvider.notifier).set(query);
    ref.read(searchMediaTypeFilterProvider.notifier).set(typeFilter);
    ref.read(searchOpenProvider.notifier).set(true);
  }

  void _openCollection(CatalogCollection collection) {
    _detailOpenedFromSearch = false;
    ref.read(detailSelectionProvider.notifier).clear();
    ref.read(searchOpenProvider.notifier).set(false);
    ref.read(searchMediaTypeFilterProvider.notifier).set(null);
    ref.read(collectionSelectionProvider.notifier).open(collection);
  }

  void _closeCollection() {
    ref.read(collectionSelectionProvider.notifier).clear();
  }

  /// Buka detail satu judul (dari kartu, deck, riwayat, atau favorit).
  void _openTitle(
    Title title,
    Duration resumePosition, {
    int? resumeSeason,
    int? resumeEpisode,
  }) {
    _detailOpenedFromSearch = ref.read(searchOpenProvider);
    ref.read(searchOpenProvider.notifier).set(false);
    ref
        .read(detailSelectionProvider.notifier)
        .open(
          title,
          resumePosition,
          resumeSeason: resumeSeason,
          resumeEpisode: resumeEpisode,
        );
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
    if (ref.read(collectionSelectionProvider) != null) {
      _closeCollection();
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
    if (!mounted) return;
    await showDownloadOnGoingDialog(context);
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
      resumeSeason: entry.seasonNumber > 0 ? entry.seasonNumber : null,
      resumeEpisode: entry.episodeNumber > 0 ? entry.episodeNumber : null,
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
    final collection = ref.watch(collectionSelectionProvider);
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
        resumeSeason: detail.resumeSeason,
        resumeEpisode: detail.resumeEpisode,
        onPlay: (source) => unawaited(_handlePlay(source)),
        onDownload: (release) =>
            unawaited(_handleDownload(detail.title, release)),
        onBack: _closeDetail,
      );
    }
    if (collection != null) {
      return CollectionScreen(
        key: ValueKey('collection:${collection.id}'),
        collection: collection,
        onOpenTitle: _openTitle,
        onBack: _closeCollection,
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
        onOpenCollection: _openCollection,
        onCommand: _handleCommand,
        onSearchSubmitted: _submitSearch,
        onOpenTypeFilter: (type) => _openSearchScreen(typeFilter: type),
        onPlayTitle: (title) => unawaited(_quickPlayTitle(title)),
        onOpenHistory: () => _goTo(PilemScreen.library),
        onOpenSearch: () => _openSearchScreen(),
        onOpenSettings: () => _goTo(PilemScreen.settings),
      ),
      PilemScreen.library => LibraryScreen(
        onResumeHistory: _resumeHistory,
        onOpenFavorite: _openFavorite,
        onPlayOffline: (source) => unawaited(_handlePlay(source)),
        onOpenSearch: () => _openSearchScreen(),
        onExploreHome: () => _goTo(PilemScreen.home),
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

  int _mobileTabIndex(PilemScreen screen, bool searchOpen) {
    if (searchOpen) return 1;
    if (screen == PilemScreen.library ||
        screen == PilemScreen.history ||
        screen == PilemScreen.favorites ||
        screen == PilemScreen.downloads) {
      return 2;
    }
    if (screen == PilemScreen.settings || screen == PilemScreen.help) {
      return 3;
    }
    return 0;
  }

  void _onMobileTabSelected(int index) {
    switch (index) {
      case 0:
        _goTo(PilemScreen.home);
      case 1:
        _openSearchScreen();
      case 2:
        _goTo(PilemScreen.library);
      case 3:
        _goTo(PilemScreen.settings);
    }
  }

  @override
  Widget build(BuildContext context) {
    final screen = ref.watch(navigationProvider);
    final detail = ref.watch(detailSelectionProvider);
    final collection = ref.watch(collectionSelectionProvider);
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
            '${screen.name}:${detail?.title.subjectId ?? ''}:${collection?.id ?? ''}:$searchOpen:${mediaFilter?.name ?? ''}',
          ),
          child: _buildContent(),
        ),
      ),
    );

    final canPopApp =
        detail == null &&
        collection == null &&
        !searchOpen &&
        screen == PilemScreen.home &&
        _screenHistory.isEmpty;

    final showFloatingBottomNav = compact && detail == null;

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
            body: Stack(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!compact)
                      _TopHeader(
                        activeScreen: screen,
                        detailOpen: detail != null,
                        searchOpen: searchOpen,
                        activeDownloads: activeDownloads,
                        onGoHome: () => _goTo(PilemScreen.home),
                        onOpenSearch: () => _openSearchScreen(),
                        onOpenLibrary: () => _goTo(PilemScreen.library),
                        onOpenSettings: () => _goTo(PilemScreen.settings),
                      ),
                    content,
                  ],
                ),
                if (showFloatingBottomNav)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: PilemMobileBottomBar(
                      selectedIndex: _mobileTabIndex(screen, searchOpen),
                      onSelected: _onMobileTabSelected,
                      items: [
                        const PilemNavSlot(
                          tooltip: 'Beranda',
                          icon: Icons.home_outlined,
                          activeIcon: Icons.home_rounded,
                        ),
                        const PilemNavSlot(
                          tooltip: 'Cari',
                          icon: Icons.search_rounded,
                          activeIcon: Icons.search_rounded,
                        ),
                        PilemNavSlot(
                          tooltip: 'Perpustakaan',
                          icon: Icons.video_library_outlined,
                          activeIcon: Icons.video_library_rounded,
                          badgeCount: activeDownloads,
                        ),
                        const PilemNavSlot(
                          tooltip: 'Pengaturan',
                          icon: Icons.settings_outlined,
                          activeIcon: Icons.settings_rounded,
                        ),
                      ],
                    ),
                  ),
                _ToastOverlay(compact: compact),
                if (_showSplashOverlay)
                  Positioned.fill(
                    child: PilemSplashVideoOverlay(
                      onFinished: () {
                        if (mounted) setState(() => _showSplashOverlay = false);
                      },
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

/// Bilah atas Desktop dengan logo Pilem, kapsul navigasi kaca melayang
/// (Beranda, Cari, Perpustakaan, Pengaturan), dan kontrol jendela Windows.
class _TopHeader extends StatelessWidget {
  const _TopHeader({
    required this.activeScreen,
    required this.detailOpen,
    required this.searchOpen,
    required this.activeDownloads,
    required this.onGoHome,
    required this.onOpenSearch,
    required this.onOpenLibrary,
    required this.onOpenSettings,
  });

  final PilemScreen activeScreen;
  final bool detailOpen;
  final bool searchOpen;
  final int activeDownloads;
  final VoidCallback onGoHome;
  final VoidCallback onOpenSearch;
  final VoidCallback onOpenLibrary;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final isHome =
        !detailOpen && !searchOpen && activeScreen == PilemScreen.home;
    final isSearch = !detailOpen && searchOpen;
    final isLibrary =
        !detailOpen &&
        !searchOpen &&
        (activeScreen == PilemScreen.library ||
            activeScreen == PilemScreen.history ||
            activeScreen == PilemScreen.favorites ||
            activeScreen == PilemScreen.downloads);
    final isSettings =
        !detailOpen &&
        !searchOpen &&
        (activeScreen == PilemScreen.settings ||
            activeScreen == PilemScreen.help);

    return Container(
      height: 62,
      decoration: BoxDecoration(
        color: PilemColors.bg.withValues(alpha: 0.92),
        border: const Border(bottom: BorderSide(color: PilemColors.border)),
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
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                InkWell(
                  onTap: onGoHome,
                  borderRadius: BorderRadius.circular(12),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      PilemBrandLogo(size: 34, radius: 10),
                      SizedBox(width: 10),
                      Text(
                        'Pilem',
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.4,
                          color: PilemColors.text,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                    child: Container(
                      padding: const EdgeInsets.all(5),
                      decoration: BoxDecoration(
                        color: PilemColors.surface.withValues(
                          alpha: PilemColors.buttonBackgroundOpacity,
                        ),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: PilemColors.borderStrong),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _DesktopCapsuleTab(
                            icon: isHome
                                ? Icons.home_rounded
                                : Icons.home_outlined,
                            label: 'Beranda',
                            active: isHome,
                            onTap: onGoHome,
                          ),
                          const SizedBox(width: 4),
                          _DesktopCapsuleTab(
                            icon: Icons.search_rounded,
                            label: 'Cari',
                            active: isSearch,
                            onTap: onOpenSearch,
                          ),
                          const SizedBox(width: 4),
                          _DesktopCapsuleTab(
                            icon: isLibrary
                                ? Icons.video_library_rounded
                                : Icons.video_library_outlined,
                            label: 'Perpustakaan',
                            active: isLibrary,
                            badgeCount: activeDownloads,
                            onTap: onOpenLibrary,
                          ),
                          const SizedBox(width: 4),
                          _DesktopCapsuleTab(
                            icon: isSettings
                                ? Icons.settings_rounded
                                : Icons.settings_outlined,
                            label: 'Pengaturan',
                            active: isSettings,
                            onTap: onOpenSettings,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const Spacer(),
                if (isDesktopPlatform) const _WindowControls(),
              ],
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

class _DesktopCapsuleTab extends StatelessWidget {
  const _DesktopCapsuleTab({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
    this.badgeCount = 0,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;
  final int badgeCount;

  @override
  Widget build(BuildContext context) {
    final fg = active ? PilemColors.text : PilemColors.textMuted;
    return Material(
      color: active
          ? PilemColors.accent.withValues(
              alpha: PilemColors.buttonBackgroundOpacity,
            )
          : Colors.transparent,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        hoverColor: active
            ? PilemColors.accentHover
            : Colors.white.withValues(alpha: 0.08),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 17, color: fg),
              const SizedBox(width: 7),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: fg,
                ),
              ),
              if (badgeCount > 0) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: active ? PilemColors.onAccent : PilemColors.accent,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '$badgeCount',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: active ? PilemColors.accent : PilemColors.onAccent,
                    ),
                  ),
                ),
              ],
            ],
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
      bottom: compact ? 88 : 16,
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

/// Popup sementara saat pengguna mengetuk tombol atau menu Unduhan.
Future<void> showDownloadOnGoingDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: PilemColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: PilemColors.border),
      ),
      title: const Row(
        children: [
          Icon(Icons.construction_rounded, color: PilemColors.accent, size: 22),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'Fitur Dalam Pengembangan',
              style: TextStyle(
                color: PilemColors.text,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
      content: const Text(
        'Fitur Unduhan saat ini masih dalam tahap perbaikan (on going) dan akan segera tersedia kembali.',
        style: TextStyle(
          color: PilemColors.textMuted,
          fontSize: 14,
          height: 1.45,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text(
            'Mengerti',
            style: TextStyle(
              color: PilemColors.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );
}
