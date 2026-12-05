import 'package:drift/drift.dart';

/// Semua 19 tabel dari `replica/schema.sql` sebagai kelas Drift.
///
/// Nama tabel dan kolom SAMA dengan schema.sql (waktu = INTEGER epoch ms).
/// CHECK constraint SQL tidak diulang di sini — penegakannya ada di logika
/// aplikasi/repository; yang dijaga di sini adalah nama, tipe, kunci,
/// dan relasi (ON DELETE CASCADE / SET NULL).
///
/// Nama data class Drift sengaja dibedakan dari model katalog
/// (`lib/models/catalog.dart`) lewat `@DataClassName` supaya tidak bentrok
/// (`Title`, `Season`, `Episode`, `Release`, `Mirror`, `AudioTrack`).

// ---------------------------------------------------------------------------
// M0 — providers
// ---------------------------------------------------------------------------

@DataClassName('ProviderRow')
class Providers extends Table {
  @override
  String get tableName => 'providers';

  TextColumn get providerKey => text()();
  TextColumn get displayName => text()();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => {providerKey};
}

// ---------------------------------------------------------------------------
// M0 — titles (cache katalog / detail judul)
// ---------------------------------------------------------------------------

@DataClassName('CachedTitle')
class Titles extends Table {
  @override
  String get tableName => 'titles';

  IntColumn get id => integer().autoIncrement()();
  TextColumn get provider => text()();
  TextColumn get subjectId => text()();
  TextColumn get mediaType => text()();
  TextColumn get title => text()();
  TextColumn get originalTitle => text().nullable()();
  IntColumn get releaseYear => integer().nullable()();
  TextColumn get overview => text().nullable()();
  TextColumn get tagline => text().nullable()();
  TextColumn get posterUrl => text().nullable()();
  TextColumn get backdropUrl => text().nullable()();
  RealColumn get imdbRating => real().nullable()();
  IntColumn get durationSeconds => integer().nullable()();
  IntColumn get seasonCount => integer().nullable()();
  TextColumn get genres => text().nullable()();
  TextColumn get director => text().nullable()();
  TextColumn get cast => text().nullable()();
  TextColumn get qualityBadges => text().nullable()();
  IntColumn get tmdbId => integer().nullable()();
  RealColumn get trendingScore => real().nullable()();
  RealColumn get popularity => real().nullable()();
  TextColumn get browsePreset => text().nullable()();
  IntColumn get fetchedAt => integer()();
  IntColumn get expiresAt => integer().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {provider, subjectId},
  ];
}

// ---------------------------------------------------------------------------
// M0 — tmdb_metadata (cache metadata TMDB)
// ---------------------------------------------------------------------------

@DataClassName('TmdbMetadataEntry')
class TmdbMetadata extends Table {
  @override
  String get tableName => 'tmdb_metadata';

  IntColumn get id => integer().autoIncrement()();
  IntColumn get tmdbId => integer()();
  TextColumn get mediaType => text()();
  TextColumn get title => text()();
  TextColumn get originalTitle => text().nullable()();
  TextColumn get overview => text().nullable()();
  TextColumn get posterPath => text().nullable()();
  TextColumn get backdropPath => text().nullable()();
  TextColumn get releaseDate => text().nullable()();
  RealColumn get voteAverage => real().nullable()();
  TextColumn get genres => text().nullable()();
  TextColumn get rawJson => text().nullable()();
  IntColumn get fetchedAt => integer()();
  IntColumn get expiresAt => integer().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {tmdbId, mediaType},
  ];
}

// ---------------------------------------------------------------------------
// M0 — seasons
// ---------------------------------------------------------------------------

@DataClassName('CachedSeason')
class Seasons extends Table {
  @override
  String get tableName => 'seasons';

  @override
  List<String> get customConstraints => const [
    'FOREIGN KEY (title_id) REFERENCES titles (id) ON DELETE CASCADE',
  ];

  IntColumn get id => integer().autoIncrement()();
  IntColumn get titleId => integer()();
  IntColumn get number => integer()();
  TextColumn get name => text().nullable()();
  TextColumn get overview => text().nullable()();
  IntColumn get episodeCount => integer().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {titleId, number},
  ];
}

// ---------------------------------------------------------------------------
// M0 — episodes
// ---------------------------------------------------------------------------

@DataClassName('CachedEpisode')
class Episodes extends Table {
  @override
  String get tableName => 'episodes';

  @override
  List<String> get customConstraints => const [
    'FOREIGN KEY (season_id) REFERENCES seasons (id) ON DELETE CASCADE',
    'FOREIGN KEY (title_id) REFERENCES titles (id) ON DELETE CASCADE',
  ];

  IntColumn get id => integer().autoIncrement()();
  IntColumn get seasonId => integer()();
  IntColumn get titleId => integer()();
  IntColumn get number => integer()();
  TextColumn get title => text().nullable()();
  TextColumn get overview => text().nullable()();
  IntColumn get durationSeconds => integer().nullable()();
  TextColumn get stillUrl => text().nullable()();
  TextColumn get airDate => text().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {seasonId, number},
  ];
}

// ---------------------------------------------------------------------------
// M0 — audio_tracks
// ---------------------------------------------------------------------------

@DataClassName('CachedAudioTrack')
class AudioTracks extends Table {
  @override
  String get tableName => 'audio_tracks';

  @override
  List<String> get customConstraints => const [
    'FOREIGN KEY (title_id) REFERENCES titles (id) ON DELETE CASCADE',
  ];

  IntColumn get id => integer().autoIncrement()();
  IntColumn get titleId => integer()();
  TextColumn get subjectId => text()();
  TextColumn get language => text()();
  TextColumn get label => text()();
  BoolColumn get isDefault => boolean().withDefault(const Constant(false))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {titleId, subjectId, language},
  ];
}

// ---------------------------------------------------------------------------
// M0 — releases
// ---------------------------------------------------------------------------

@DataClassName('CachedRelease')
class Releases extends Table {
  @override
  String get tableName => 'releases';

  @override
  List<String> get customConstraints => const [
    'FOREIGN KEY (title_id) REFERENCES titles (id) ON DELETE CASCADE',
    'FOREIGN KEY (episode_id) REFERENCES episodes (id) ON DELETE SET NULL',
  ];

  IntColumn get id => integer().autoIncrement()();
  IntColumn get titleId => integer()();
  IntColumn get episodeId => integer().nullable()();
  TextColumn get provider => text()();
  TextColumn get filename => text()();
  TextColumn get quality => text().nullable()();
  TextColumn get codec => text().nullable()();
  TextColumn get language => text().nullable()();
  IntColumn get sizeBytes => integer().nullable()();
  BoolColumn get isDash => boolean().withDefault(const Constant(false))();
  IntColumn get seasonNumber => integer().nullable()();
  IntColumn get episodeNumber => integer().nullable()();
  TextColumn get resourceId => text().nullable()();
  IntColumn get fetchedAt => integer()();
  IntColumn get expiresAt => integer().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {provider, resourceId, filename},
  ];
}

// ---------------------------------------------------------------------------
// M0 — mirrors
// ---------------------------------------------------------------------------

@DataClassName('CachedMirror')
class Mirrors extends Table {
  @override
  String get tableName => 'mirrors';

  @override
  List<String> get customConstraints => const [
    'FOREIGN KEY (release_id) REFERENCES releases (id) ON DELETE CASCADE',
  ];

  IntColumn get id => integer().autoIncrement()();
  IntColumn get releaseId => integer()();
  TextColumn get label => text()();
  TextColumn get resolverUrl => text()();
  BoolColumn get isDirect => boolean().withDefault(const Constant(false))();
  TextColumn get headers => text().nullable()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
}

// ---------------------------------------------------------------------------
// M0 — subtitles
// ---------------------------------------------------------------------------

class Subtitles extends Table {
  @override
  String get tableName => 'subtitles';

  @override
  List<String> get customConstraints => const [
    'FOREIGN KEY (release_id) REFERENCES releases (id) ON DELETE CASCADE',
    'FOREIGN KEY (title_id) REFERENCES titles (id) ON DELETE CASCADE',
    'FOREIGN KEY (episode_id) REFERENCES episodes (id) ON DELETE SET NULL',
  ];

  IntColumn get id => integer().autoIncrement()();
  IntColumn get releaseId => integer().nullable()();
  IntColumn get titleId => integer()();
  IntColumn get episodeId => integer().nullable()();
  TextColumn get language => text().nullable()();
  TextColumn get name => text()();
  TextColumn get url => text()();
  TextColumn get format => text().nullable()();
  TextColumn get localPath => text().nullable()();
  TextColumn get cacheKey => text()();
  IntColumn get fetchedAt => integer()();
  IntColumn get expiresAt => integer().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
}

// ---------------------------------------------------------------------------
// M0 — favorites
// ---------------------------------------------------------------------------

class Favorites extends Table {
  @override
  String get tableName => 'favorites';

  @override
  List<String> get customConstraints => const [
    'FOREIGN KEY (title_id) REFERENCES titles (id) ON DELETE SET NULL',
  ];

  IntColumn get id => integer().autoIncrement()();
  TextColumn get provider => text()();
  TextColumn get subjectId => text()();
  IntColumn get titleId => integer().nullable()();
  TextColumn get title => text()();
  TextColumn get coverUrl => text().nullable()();
  TextColumn get mediaType => text()();
  IntColumn get releaseYear => integer().nullable()();
  IntColumn get addedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {provider, subjectId},
  ];
}

// ---------------------------------------------------------------------------
// M0 — watch_history
// ---------------------------------------------------------------------------

@DataClassName('WatchHistoryEntry')
class WatchHistory extends Table {
  @override
  String get tableName => 'watch_history';

  @override
  List<String> get customConstraints => const [
    'FOREIGN KEY (title_id) REFERENCES titles (id) ON DELETE SET NULL',
    'FOREIGN KEY (episode_id) REFERENCES episodes (id) ON DELETE SET NULL',
  ];

  IntColumn get id => integer().autoIncrement()();
  TextColumn get provider => text()();
  TextColumn get subjectId => text()();
  IntColumn get titleId => integer().nullable()();
  IntColumn get episodeId => integer().nullable()();
  TextColumn get title => text()();
  TextColumn get coverUrl => text().nullable()();
  TextColumn get mediaType => text()();
  IntColumn get releaseYear => integer().nullable()();
  IntColumn get seasonNumber => integer().withDefault(const Constant(0))();
  IntColumn get episodeNumber => integer().withDefault(const Constant(0))();
  IntColumn get progressSeconds => integer().withDefault(const Constant(0))();
  IntColumn get durationSeconds => integer().nullable()();
  BoolColumn get completed => boolean().withDefault(const Constant(false))();
  TextColumn get lastStreamFilename => text().nullable()();
  IntColumn get lastWatchedAt => integer()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {provider, subjectId, seasonNumber, episodeNumber},
  ];
}

// ---------------------------------------------------------------------------
// M0 — downloads
// ---------------------------------------------------------------------------

class Downloads extends Table {
  @override
  String get tableName => 'downloads';

  @override
  List<String> get customConstraints => const [
    'FOREIGN KEY (title_id) REFERENCES titles (id) ON DELETE SET NULL',
    'FOREIGN KEY (episode_id) REFERENCES episodes (id) ON DELETE SET NULL',
    'FOREIGN KEY (release_id) REFERENCES releases (id) ON DELETE SET NULL',
  ];

  IntColumn get id => integer().autoIncrement()();
  IntColumn get titleId => integer().nullable()();
  IntColumn get episodeId => integer().nullable()();
  IntColumn get releaseId => integer().nullable()();
  TextColumn get batchId => text().nullable()();
  TextColumn get provider => text()();
  TextColumn get subjectId => text()();
  TextColumn get title => text()();
  TextColumn get filename => text()();
  TextColumn get destinationPath => text()();
  TextColumn get tempPath => text()();
  TextColumn get status => text().withDefault(const Constant('queued'))();
  RealColumn get progress => real().withDefault(const Constant(0.0))();
  IntColumn get downloadedBytes => integer().withDefault(const Constant(0))();
  IntColumn get totalBytes => integer().nullable()();
  IntColumn get bytesPerSecond => integer().nullable()();
  IntColumn get attempt => integer().withDefault(const Constant(0))();
  TextColumn get errorCode => text().nullable()();
  TextColumn get errorMessage => text().nullable()();
  TextColumn get etag => text().nullable()();
  TextColumn get lastModified => text().nullable()();
  TextColumn get subtitleLocalPath => text().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
  IntColumn get completedAt => integer().nullable()();
}

// ---------------------------------------------------------------------------
// M0 — settings (key-value)
// ---------------------------------------------------------------------------

class Settings extends Table {
  @override
  String get tableName => 'settings';

  TextColumn get key => text()();
  TextColumn get value => text()();
  TextColumn get valueType => text().withDefault(const Constant('string'))();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => {key};
}

// ---------------------------------------------------------------------------
// M0 — cache_entries
// ---------------------------------------------------------------------------

class CacheEntries extends Table {
  @override
  String get tableName => 'cache_entries';

  IntColumn get id => integer().autoIncrement()();
  TextColumn get namespace => text()();
  TextColumn get cacheKey => text()();
  TextColumn get payload => text()();
  IntColumn get createdAt => integer()();
  IntColumn get expiresAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {namespace, cacheKey},
  ];
}

// ---------------------------------------------------------------------------
// M0 — notifications (jejak toast)
// ---------------------------------------------------------------------------

@DataClassName('NotificationRow')
class Notifications extends Table {
  @override
  String get tableName => 'notifications';

  @override
  List<String> get customConstraints => const [
    'FOREIGN KEY (related_download_id) REFERENCES downloads (id) ON DELETE SET NULL',
  ];

  IntColumn get id => integer().autoIncrement()();
  TextColumn get kind => text()();
  TextColumn get title => text()();
  TextColumn get message => text()();
  IntColumn get relatedDownloadId => integer().nullable()();
  BoolColumn get isRead => boolean().withDefault(const Constant(false))();
  IntColumn get createdAt => integer()();
  IntColumn get expiresAt => integer().nullable()();
}

// ---------------------------------------------------------------------------
// M1 — tv_playlists
// ---------------------------------------------------------------------------

class TvPlaylists extends Table {
  @override
  String get tableName => 'tv_playlists';

  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  TextColumn get sourceType => text()();
  TextColumn get source => text().unique()();
  IntColumn get sizeBytes => integer().nullable()();
  IntColumn get channelCount => integer().withDefault(const Constant(0))();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  IntColumn get lastLoadedAt => integer().nullable()();
  TextColumn get lastError => text().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
}

// ---------------------------------------------------------------------------
// M1 — tv_channels
// ---------------------------------------------------------------------------

class TvChannels extends Table {
  @override
  String get tableName => 'tv_channels';

  @override
  List<String> get customConstraints => const [
    'FOREIGN KEY (playlist_id) REFERENCES tv_playlists (id) ON DELETE CASCADE',
  ];

  IntColumn get id => integer().autoIncrement()();
  IntColumn get playlistId => integer()();
  TextColumn get tvgId => text().nullable()();
  TextColumn get name => text()();
  TextColumn get logoUrl => text().nullable()();
  TextColumn get groupTitle => text().nullable()();
  TextColumn get streamUrl => text().unique()();
  TextColumn get epgId => text().nullable()();
  TextColumn get epgUrl => text().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
}

// ---------------------------------------------------------------------------
// M1 — addons (Stremio)
// ---------------------------------------------------------------------------

class Addons extends Table {
  @override
  String get tableName => 'addons';

  IntColumn get id => integer().autoIncrement()();
  TextColumn get manifestUrl => text().unique()();
  TextColumn get name => text()();
  TextColumn get version => text().nullable()();
  TextColumn get description => text().nullable()();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  BoolColumn get isCore => boolean().withDefault(const Constant(false))();
  BoolColumn get providesCatalog =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get providesMeta => boolean().withDefault(const Constant(false))();
  BoolColumn get providesStream =>
      boolean().withDefault(const Constant(false))();
  TextColumn get idPrefixes => text().nullable()();
  TextColumn get types => text().nullable()();
  TextColumn get logoUrl => text().nullable()();
  TextColumn get backgroundUrl => text().nullable()();
  IntColumn get installedAt => integer()();
  IntColumn get updatedAt => integer()();
}

// ---------------------------------------------------------------------------
// M1 — addon_catalogs
// ---------------------------------------------------------------------------

class AddonCatalogs extends Table {
  @override
  String get tableName => 'addon_catalogs';

  @override
  List<String> get customConstraints => const [
    'FOREIGN KEY (addon_id) REFERENCES addons (id) ON DELETE CASCADE',
  ];

  IntColumn get id => integer().autoIncrement()();
  IntColumn get addonId => integer()();
  TextColumn get catalogType => text()();
  TextColumn get catalogId => text()();
  TextColumn get name => text().nullable()();
  TextColumn get extra => text().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {addonId, catalogId},
  ];
}
