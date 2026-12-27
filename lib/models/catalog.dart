/// Model katalog internal Pilem + kontrak layanan [CatalogService].
///
/// Model-model ini adalah hasil normalisasi dari semua provider (M0:
/// MovieBox + HDPlay4u). UI tidak pernah memakai respons mentah provider —
/// selalu lewat model di file ini. **Jangan ubah nama kelas/field** tanpa
/// koordinasi dengan semua worker: file ini dipakai worker provider, UI,
/// pemutar, dan unduhan.
///
/// Aturan turunan "sedang ditonton" (PRD §5.5, schema.sql):
/// belum selesai + progres >= 30 detik + durasi diketahui (> 0) +
/// progres < 90% durasi. Lihat [isContinueWatching].
library;

/// Jenis media sebuah judul.
enum MediaType {
  movie,
  series;

  /// Nilai yang disimpan di kolom `media_type` database ('movie'/'series').
  String get dbValue => name;

  static MediaType fromDbValue(String value) {
    return MediaType.values.firstWhere(
      (e) => e.dbValue == value,
      orElse: () => MediaType.movie,
    );
  }

  /// Label tampil Bahasa Indonesia.
  String get label => switch (this) {
    MediaType.movie => 'Film',
    MediaType.series => 'Serial',
  };
}

/// Satu judul katalog (film atau serial) dari satu provider.
///
/// Identitas judul adalah pasangan ([provider], [subjectId]).
class Title {
  const Title({
    required this.provider,
    required this.subjectId,
    required this.mediaType,
    required this.title,
    this.originalTitle,
    this.releaseYear,
    this.overview,
    this.posterUrl,
    this.backdropUrl,
    this.imdbRating,
    this.durationSeconds,
    this.genres = const [],
    this.qualityBadges = const [],
    this.tmdbId,
    this.seasonCount,
    this.country,
  });

  /// Kunci provider sumber, mis. 'moviebox' atau 'hdplay4u'.
  final String provider;

  /// Id judul di provider (string).
  final String subjectId;

  final MediaType mediaType;

  /// Judul tampil.
  final String title;

  final String? originalTitle;
  final int? releaseYear;
  final String? overview;
  final String? posterUrl;
  final String? backdropUrl;

  /// Rating IMDb 0–10, bila diketahui.
  final double? imdbRating;

  /// Durasi dalam detik (film) atau durasi rata-rata episode (serial).
  final int? durationSeconds;

  /// Daftar genre, mis. ['Drama', 'Aksi'].
  final List<String> genres;

  /// Lencana kualitas, mis. ['HDR', 'ATMOS', 'HEVC'].
  final List<String> qualityBadges;

  /// Id TMDB bila diketahui (enrichment, opsional).
  final int? tmdbId;

  /// Jumlah season (serial saja).
  final int? seasonCount;

  /// Negara asal judul, mis. 'Indonesia', bila diketahui dari provider.
  final String? country;

  @override
  bool operator ==(Object other) {
    return other is Title &&
        other.provider == provider &&
        other.subjectId == subjectId;
  }

  @override
  int get hashCode => Object.hash(provider, subjectId);
}

/// Satu season dari sebuah serial. Season 0 = Specials.
class Season {
  const Season({required this.number, this.name, this.episodes = const []});

  final int number;
  final String? name;
  final List<Episode> episodes;

  /// Label tampil, mis. 'Season 1' atau 'Specials'.
  String get label => number == 0 ? 'Specials' : 'Season $number';
}

/// Satu episode dalam sebuah season.
class Episode {
  const Episode({
    required this.number,
    this.title,
    this.overview,
    this.durationSeconds,
    this.stillUrl,
    this.airDate,
  });

  final int number;
  final String? title;
  final String? overview;
  final int? durationSeconds;

  /// URL gambar cuplikan episode, bila ada.
  final String? stillUrl;

  /// Tanggal tayang 'YYYY-MM-DD' apa adanya dari provider, bila ada.
  final String? airDate;
}

/// Satu pilihan bahasa/dubbing sebuah judul.
///
/// Memilih dub = membuka detail dengan [subjectId] yang berbeda.
class AudioTrack {
  const AudioTrack({
    required this.subjectId,
    required this.language,
    required this.label,
    this.isDefault = false,
  });

  /// Id detail untuk trek audio ini.
  final String subjectId;

  /// Kode bahasa, mis. 'en', 'id', 'hi'.
  final String language;

  /// Label tampil, mis. 'English', 'Hindi Dub'.
  final String label;
  final bool isDefault;
}

/// Detail lengkap sebuah judul: metadata + season/episode + trek audio.
class TitleDetails {
  const TitleDetails({
    required this.title,
    this.seasons = const [],
    this.audioTracks = const [],
  });

  final Title title;
  final List<Season> seasons;
  final List<AudioTrack> audioTracks;
}

/// Kualitas sebuah rilis/stream.
enum ReleaseQuality {
  fourK,
  p1080,
  p720,
  p480,
  multi,
  unknown;

  /// Nilai yang disimpan di kolom `quality` database.
  String get dbValue => switch (this) {
    ReleaseQuality.fourK => '4K',
    ReleaseQuality.p1080 => '1080p',
    ReleaseQuality.p720 => '720p',
    ReleaseQuality.p480 => '480p',
    ReleaseQuality.multi => 'multi',
    ReleaseQuality.unknown => 'unknown',
  };

  /// Label tampil.
  String get label => dbValue;

  static ReleaseQuality fromDbValue(String? value) {
    return ReleaseQuality.values.firstWhere(
      (e) => e.dbValue == value,
      orElse: () => ReleaseQuality.unknown,
    );
  }
}

/// Satu rilis/stream yang bisa diputar/diunduh ("Judul 1080p HEVC").
///
/// Untuk film, [seasonNumber] dan [episodeNumber] null; untuk serial terisi.
class Release {
  const Release({
    required this.provider,
    required this.filename,
    this.quality = ReleaseQuality.unknown,
    this.codec,
    this.sizeBytes,
    this.isDash = false,
    this.seasonNumber,
    this.episodeNumber,
    this.resourceId,
    this.expiresAt,
    this.mirrors = const [],
  });

  final String provider;

  /// Nama tampil rilis, mis. 'Judul 1080p HEVC'.
  final String filename;
  final ReleaseQuality quality;

  /// Codec, mis. 'HEVC', 'AV1', 'x264'.
  final String? codec;

  /// Ukuran file dalam byte, bila diketahui.
  final int? sizeBytes;

  /// true bila stream DASH (.mpd, multi-kualitas). Pemutaran DASH bisa;
  /// unduhan DASH ditunda (M0 hanya mengunduh MP4 langsung).
  final bool isDash;
  final int? seasonNumber;
  final int? episodeNumber;

  /// Id resource di provider (untuk cache subtitle).
  final String? resourceId;

  /// Kapan token CDN rilis ini kedaluwarsa (epoch ms), bila diketahui.
  final int? expiresAt;

  final List<Mirror> mirrors;
}

/// Satu mirror/sumber pemutar untuk sebuah rilis.
class Mirror {
  const Mirror({
    required this.label,
    required this.resolverUrl,
    this.isDirect = false,
    this.headers = const {},
  });

  /// Label mirror tampil.
  final String label;

  /// URL resolver / URL stream.
  final String resolverUrl;

  /// true bila URL sudah berupa URL stream langsung (bukan resolver).
  final bool isDirect;

  /// Header/cookie HTTP yang harus diteruskan ke pemutar/unduhan.
  final Map<String, String> headers;
}

/// Format file subtitle.
enum SubtitleFormat {
  srt,
  vtt,
  sub,
  ass,
  ssa,
  unknown;

  String get dbValue => name;

  static SubtitleFormat fromDbValue(String? value) {
    return SubtitleFormat.values.firstWhere(
      (e) => e.dbValue == value,
      orElse: () => SubtitleFormat.unknown,
    );
  }

  static SubtitleFormat fromFileName(String fileName) {
    final lower = fileName.toLowerCase();
    for (final format in SubtitleFormat.values) {
      if (format == SubtitleFormat.unknown) continue;
      if (lower.endsWith('.${format.name}')) return format;
    }
    return SubtitleFormat.unknown;
  }
}

/// Satu trek subtitle untuk sebuah judul/episode.
class SubtitleTrack {
  const SubtitleTrack({
    required this.name,
    required this.url,
    this.language,
    this.format = SubtitleFormat.unknown,
    this.localPath,
  });

  /// Nama tampil subtitle (biasanya mengandung bahasa).
  final String name;

  /// URL remote subtitle.
  final String url;

  /// Bahasa bila bisa diparsing dari [name].
  final String? language;
  final SubtitleFormat format;

  /// Path file subtitle yang sudah diunduh ke cache lokal, bila ada.
  final String? localPath;
}

/// Sumber putar final yang diteruskan ke pemutar internal.
///
/// Bersifat sementara per sesi putar dan TIDAK disimpan di database.
class PlaybackSource {
  const PlaybackSource({
    required this.url,
    this.headers = const {},
    this.subtitles = const [],
    this.selectedSubtitle,
    this.maxHeight,
    this.isDash = false,
    required this.title,
    this.seasonNumber,
    this.episodeNumber,
    this.resumePosition = Duration.zero,
    this.availableReleases = const [],
    this.activeRelease,
  });

  /// URL stream final (sudah ter-resolve dari mirror terpilih).
  final String url;

  /// Header/cookie CDN yang harus diteruskan ke pemutar.
  final Map<String, String> headers;

  /// Semua subtitle yang tersedia untuk stream ini.
  final List<SubtitleTrack> subtitles;

  /// Subtitle yang dipilih pengguna (null = tanpa subtitle).
  final SubtitleTrack? selectedSubtitle;

  /// Batas tinggi video untuk stream DASH (null = tanpa batas).
  final int? maxHeight;
  final bool isDash;

  /// Judul yang diputar (untuk riwayat + judul layar pemutar).
  final Title title;
  final int? seasonNumber;
  final int? episodeNumber;

  /// Posisi lanjut-menonton (nol bila mulai dari awal).
  final Duration resumePosition;

  /// Daftar rilis/kualitas yang tersedia untuk judul/episode ini agar pemutar
  /// dapat berpindah resolusi secara langsung saat video sedang berjalan.
  final List<Release> availableReleases;

  /// Rilis yang sedang aktif diputar (bila berasal dari daftar rilis).
  final Release? activeRelease;
}

/// Preset katalog kurasi di layar Jelajah (PRD §5.1).
enum BrowsePreset {
  trending,
  topRatedSeries,
  topRatedAllTime,
  topRatedRecent,
  latestReleases,
  mostWatched;

  /// Label tampil Bahasa Indonesia.
  String get label => switch (this) {
    BrowsePreset.trending => 'Sedang Tren',
    BrowsePreset.topRatedSeries => 'Serial Rating Tertinggi',
    BrowsePreset.topRatedAllTime => 'Rating Tertinggi Sepanjang Masa',
    BrowsePreset.topRatedRecent => 'Rating Tertinggi Terbaru',
    BrowsePreset.latestReleases => 'Rilisan Terbaru',
    BrowsePreset.mostWatched => 'Paling Banyak Ditonton',
  };
}

/// Definisi satu katalog / rak kurasi di Beranda dan halaman penuh "Lihat semua".
class CatalogCollection {
  const CatalogCollection({
    required this.id,
    required this.title,
    this.subtitle,
    this.genre,
    this.industry,
    this.tag,
    this.mediaType,
    this.preset,
    this.providerFilter,
    this.curatedQueries = const [],
  });

  final String id;
  final String title;
  final String? subtitle;

  /// Slug genre HDPlay4u (mis. `comedy`, `horror`, `action`, `science-fiction`).
  final String? genre;

  /// Filter industri (mis. `korean`, `hollywood`).
  final String? industry;

  /// Filter tag (mis. `netflix`).
  final String? tag;

  /// Filter jenis media opsional (`movie` / `series`).
  final MediaType? mediaType;

  /// Preset browse dasar (untuk rak Tren / Terbaru / Serial).
  final BrowsePreset? preset;

  /// Filter domain provider khusus (`pusatfilm21` untuk Indonesia, `samehadaku` untuk Anime).
  final String? providerFilter;

  /// Daftar kata kunci waralaba/judul kurasi (mis. Marvel).
  final List<String> curatedQueries;
}

/// Error dari provider katalog/stream.
///
/// [userMessage] SELALU berbahasa Indonesia yang ramah — inilah yang
/// ditampilkan ke pengguna (toast / ErrorState), bukan dump teknis.
/// Detail teknis (bila ada) disimpan di [cause] untuk log saja.
class ProviderException implements Exception {
  const ProviderException({
    required this.providerKey,
    required this.userMessage,
    this.cause,
  });

  /// Kunci provider sumber error, mis. 'moviebox'.
  final String providerKey;

  /// Pesan ramah Bahasa Indonesia untuk pengguna.
  final String userMessage;

  /// Detail teknis untuk log (jangan tampilkan ke pengguna).
  final Object? cause;

  factory ProviderException.busy(String providerKey, [Object? cause]) {
    return ProviderException(
      providerKey: providerKey,
      userMessage: 'Provider sedang sibuk, coba lagi sebentar lagi.',
      cause: cause,
    );
  }

  factory ProviderException.unavailable(String providerKey, [Object? cause]) {
    return ProviderException(
      providerKey: providerKey,
      userMessage: 'Provider tidak merespons, coba provider lain.',
      cause: cause,
    );
  }

  factory ProviderException.expiredToken(String providerKey, [Object? cause]) {
    return ProviderException(
      providerKey: providerKey,
      userMessage: 'Tautan stream kedaluwarsa, segarkan dan coba lagi.',
      cause: cause,
    );
  }

  factory ProviderException.notFound(String providerKey, [Object? cause]) {
    return ProviderException(
      providerKey: providerKey,
      userMessage: 'Judul ini sudah tidak tersedia di provider.',
      cause: cause,
    );
  }

  factory ProviderException.noConnection(String providerKey, [Object? cause]) {
    return ProviderException(
      providerKey: providerKey,
      userMessage:
          'Tidak ada koneksi internet. Yang tersimpan lokal tetap bisa dibuka.',
      cause: cause,
    );
  }

  @override
  String toString() => 'ProviderException($providerKey): $userMessage';
}

/// Kontrak layanan katalog — satu interface yang diimplementasikan tiap
/// provider dan dipakai UI lewat Riverpod.
///
/// UI tidak pernah memanggil HTTP provider langsung. Implementasi nyata
/// (worker provider) menggantikan [FakeCatalogService] lewat
/// `catalogServiceProvider`. Semua method melempar [ProviderException]
/// dengan pesan ramah bila gagal (bukan exception mentah).
abstract class CatalogService {
  /// Cari judul di provider aktif. Hasil dipaginasi; [page] mulai dari 1.
  Future<List<Title>> searchTitles(String query, {int page = 1});

  /// Ambil katalog kurasi per preset (layar Jelajah).
  Future<List<Title>> browse(BrowsePreset preset);

  /// Muat ulang katalog beranda secara paksa (lewati cache memori & DB).
  Future<List<Title>> refreshBrowse(BrowsePreset preset) => browse(preset);

  /// Ambil isi satu katalog kurasi / genre secara berhalaman (`page` mulai
  /// dari 1). Dipakai untuk baris Beranda maupun halaman penuh "Lihat semua".
  Future<List<Title>> fetchCollection(
    CatalogCollection collection, {
    int page = 1,
  }) async {
    if (page > 1) return const [];
    return browse(collection.preset ?? BrowsePreset.trending);
  }

  /// Ambil daftar judul yang benar-benar mirip dengan [title] (berdasarkan
  /// waralaba, genre, domain anime/wilayah, dan tipe media).
  Future<List<Title>> getSimilarTitles(Title title, {int limit = 10}) async {
    final feed = await browse(BrowsePreset.trending);
    return feed
        .where(
          (t) =>
              !(t.provider == title.provider && t.subjectId == title.subjectId),
        )
        .take(limit)
        .toList();
  }

  /// Ambil detail lengkap judul. [audioId] memilih dub (subject_id lain).
  Future<TitleDetails> getTitleDetails(
    String provider,
    String subjectId, {
    String? audioId,
  });

  /// Ambil daftar rilis/stream per film/episode + audio terpilih.
  Future<List<Release>> getStreams(
    String provider,
    String subjectId, {
    int? season,
    int? episode,
    String? audioId,
  });

  /// Muat ulang daftar stream, lewati cache (ambil token CDN baru).
  Future<List<Release>> refreshStreams(
    String provider,
    String subjectId, {
    int? season,
    int? episode,
    String? audioId,
  });

  /// Ambil daftar subtitle untuk satu rilis.
  Future<List<SubtitleTrack>> getSubtitles(
    String provider,
    String subjectId,
    String resourceId, {
    String? title,
    int? releaseYear,
    int? season,
    int? episode,
  });

  /// Pilih mirror + kualitas + subtitle menjadi sumber putar final.
  Future<PlaybackSource> resolvePlaybackSource(
    Release release, {
    ReleaseQuality? quality,
    SubtitleTrack? subtitle,
  });

  /// Siapkan trek subtitle sebelum dipasang ke pemutar (mis. unduh &
  /// ekstrak arsip `.zip` SubSource ke file lokal). Default mengembalikan
  /// [track] apa adanya.
  Future<SubtitleTrack> prepareSubtitle(
    SubtitleTrack track, {
    int? season,
    int? episode,
  }) async => track;

  /// Apakah pencarian subtitle online (SubSource) siap dipakai (API key terisi).
  Future<bool> hasOnlineSubtitleSearch() async => false;

  /// Cari subtitle online (SubSource) secara manual dari pemutar berdasarkan
  /// kata kunci [query] dan bahasa [language] (mis. `'indonesian'`, `'english'`).
  Future<List<SubtitleTrack>> searchOnlineSubtitles({
    required String query,
    String language = 'indonesian',
    int? releaseYear,
    int? season,
    int? episode,
  }) async => const [];
}

/// Aturan turunan "sedang ditonton" (deck Lanjutkan Menonton, PRD §5.5):
/// belum selesai + progres >= 30 detik + durasi diketahui (> 0) +
/// progres < 90% durasi.
///
/// Sama dengan kondisi WHERE di view `v_continue_watching` (schema.sql).
bool isContinueWatching({
  required bool completed,
  required int progressSeconds,
  required int? durationSeconds,
}) {
  if (completed) return false;
  if (progressSeconds < 30) return false;
  if (durationSeconds == null || durationSeconds <= 0) return false;
  return progressSeconds < 0.9 * durationSeconds;
}

/// Apakah sebuah tontonan dianggap selesai: progres mencapai 90% durasi
/// atau mencapai akhir (EOF). [progressSeconds] dan [durationSeconds]
/// dalam detik.
bool isWatchedCompleted({
  required int progressSeconds,
  required int? durationSeconds,
}) {
  if (durationSeconds == null || durationSeconds <= 0) return false;
  return progressSeconds >= 0.9 * durationSeconds;
}
