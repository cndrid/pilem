/// State navigasi integrasi Pilem (M0).
///
/// Provider navigasi dasar ([navigationProvider], [searchQueryProvider],
/// [toastProvider], [activeProviderProvider]) tetap di `app_shell.dart`.
/// File ini hanya menambah state overlay yang tidak termasuk dalam
/// [PilemScreen] sidebar: detail judul yang sedang dibuka, pemutar yang
/// sedang aktif, preset Jelajah terpilih, dan apakah layar Cari sedang
/// tampil (submit dari kolom cari di header).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'models/catalog.dart';

/// Judul terpilih + posisi lanjut-menonton untuk [DetailScreen].
class DetailSelection {
  const DetailSelection({
    required this.title,
    this.resumePosition = Duration.zero,
    this.resumeSeason,
    this.resumeEpisode,
  });

  final Title title;
  final Duration resumePosition;

  /// Season/episode terakhir ditonton (serial saja), supaya detail
  /// membuka episode yang sama — bukan selalu episode pertama.
  final int? resumeSeason;
  final int? resumeEpisode;
}

class DetailSelectionNotifier extends Notifier<DetailSelection?> {
  @override
  DetailSelection? build() => null;

  void open(
    Title title,
    Duration resumePosition, {
    int? resumeSeason,
    int? resumeEpisode,
  }) {
    state = DetailSelection(
      title: title,
      resumePosition: resumePosition,
      resumeSeason: resumeSeason,
      resumeEpisode: resumeEpisode,
    );
  }

  void clear() => state = null;
}

/// Detail yang sedang dibuka (null = tidak ada detail terbuka).
final detailSelectionProvider =
    NotifierProvider<DetailSelectionNotifier, DetailSelection?>(
      DetailSelectionNotifier.new,
    );

class PlayerActiveNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void setActive(bool value) => state = value;
}

/// True selama layar Pemutar sedang tampil (route di atas shell).
final playerActiveProvider = NotifierProvider<PlayerActiveNotifier, bool>(
  PlayerActiveNotifier.new,
);

class BrowsePresetNotifier extends Notifier<BrowsePreset> {
  @override
  BrowsePreset build() => BrowsePreset.trending;

  void set(BrowsePreset preset) => state = preset;
}

/// Preset Jelajah yang dipilih dari Beranda (kartu Discover).
final browsePresetProvider =
    NotifierProvider<BrowsePresetNotifier, BrowsePreset>(
      BrowsePresetNotifier.new,
    );

class SearchOpenNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) => state = value;
}

/// True selama layar Cari sedang tampil (submit dari kolom cari header).
final searchOpenProvider = NotifierProvider<SearchOpenNotifier, bool>(
  SearchOpenNotifier.new,
);

class SearchMediaTypeFilterNotifier extends Notifier<MediaType?> {
  @override
  MediaType? build() => null;

  void set(MediaType? value) => state = value;
}

/// Filter tipe media aktif untuk layar Cari (null = Semua, movie = Film,
/// series = Serial).
final searchMediaTypeFilterProvider =
    NotifierProvider<SearchMediaTypeFilterNotifier, MediaType?>(
      SearchMediaTypeFilterNotifier.new,
    );

class CollectionSelectionNotifier extends Notifier<CatalogCollection?> {
  @override
  CatalogCollection? build() => null;

  void open(CatalogCollection collection) => state = collection;

  void clear() => state = null;
}

/// Katalog penuh ("Lihat semua") yang sedang dibuka (null = tidak terbuka).
final collectionSelectionProvider =
    NotifierProvider<CollectionSelectionNotifier, CatalogCollection?>(
      CollectionSelectionNotifier.new,
    );
