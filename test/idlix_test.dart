// Tes unit provider IDLIX (tanpa server) Pilem.
//
// Semua HTTP dipalsukan lewat [IdlixHttpFetcher] — tes TIDAK memanggil
// jaringan nyata (host IDLIX/jeniusplay terblokir dari sandbox dan
// perilaku Cloudflare hanya bisa dibuktikan di perangkat Pak).
//
// Fixture dekripsi AES dibuat independen dari implementasi Dart:
// frasa sandi diturunkan dengan logika `dec` referensi, kunci
// EVP_BytesToKey-MD5 dihitung dengan Python hashlib, ciphertext dibuat
// OpenSSL `enc -aes-256-cbc`. Plaintext-nya:
//   "https://jeniusplay.com/video/AbC123xYz" (string JSON berkuotasi)
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show OrderingTerm;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pilem/data/app_database.dart';
import 'package:pilem/data/repositories.dart';
import 'package:pilem/models/catalog.dart';
import 'package:pilem/services/fourkhdhub_client.dart';
import 'package:pilem/services/idlix_client.dart';
import 'package:pilem/services/moviebox_client.dart';
import 'package:pilem/services/real_catalog_service.dart';
import 'package:pilem/services/tmdb_client.dart';
import 'package:sqlite3/open.dart';

// ---------------------------------------------------------------------------
// Fixture
// ---------------------------------------------------------------------------

const _ajaxKey = 'xx1axx2bxx3cxx4dxx5exx6fxx7axx8b';
const _embedUrlJson =
    '{"ct": "AZ7BB0d/D+oJjagVC9qFE5rYPm4dICA7W2FY8+rcJN/4EeasuDqRuzLJ9j6KhjN+", '
    '"iv": "0f1e2d3c4b5a69788796a5b4c3d2e1f0", '
    '"s": "0123456789abcdef", "m": "==wN8VDfywHM"}';

const _searchHtml = '''
<html><body>
<div id="archive-content">
  <article class="item movies">
    <div class="poster"><a href="https://tv10.idlixku.com/movies/agak-laen/">
      <img src="https://image.tmdb.org/t/p/w342/agak-laen.jpg" alt="Agak Laen">
    </a><span class="rating">7.4</span></div>
    <div class="data"><h3><a href="https://tv10.idlixku.com/movies/agak-laen/">Agak Laen</a></h3>
    <span>Feb. 01, 2024</span></div>
  </article>
  <article class="item tvshows">
    <div class="poster"><a href="https://tv10.idlixku.com/tvseries/gadis-kretek/">
      <img src="https://image.tmdb.org/t/p/w342/gadis.jpg">
    </a></div>
    <div class="data"><h3><a href="https://tv10.idlixku.com/tvseries/gadis-kretek/">Gadis Kretek</a></h3>
    <span>2023</span></div>
  </article>
  <article class="item movies">
    <div class="poster"><a href="/movies/agak-laen/">
      <img src="/poster-duplikat.jpg">
    </a></div>
    <div class="data"><h3><a href="/movies/agak-laen/">Agak Laen (duplikat)</a></h3>
    <span>2024</span></div>
  </article>
  <article class="item movies">
    <div class="poster"><a href="https://tv10.idlixku.com/movies/siksa-kubur-2024/">
      <img data-src="https://image.tmdb.org/t/p/w342/siksa.jpg">
    </a></div>
    <div class="data"><h3><a href="https://tv10.idlixku.com/movies/siksa-kubur-2024/">Siksa Kubur (2024)</a></h3>
    <span>Apr. 11, 2024</span></div>
  </article>
</div>
</body></html>
''';

const _detailHtml = '''
<html><head>
<meta itemprop="name" content="Agak Laen">
<meta itemprop="image" content="https://image.tmdb.org/t/p/w500/agak-laen.jpg">
<meta itemprop="dateCreated" content="2024-02-01">
<meta itemprop="duration" content="PT1H59M">
<meta id="dooplay-ajax-counter" data-postid="12345">
</head><body>
<div id="info">
  <div class="wp-content">
    <p>Empat sekawan penjaga rumah hantu di pasar malam berusaha membuat
    wahana mereka kembali ramai setelah seorang pengunjung meninggal
    karena serangan jantung.</p>
  </div>
  <div class="sgeneros"><a href="/genre/comedy/">Comedy</a>
  <a href="/genre/horror/">Horror</a></div>
  <span itemprop="ratingValue">7.4</span>
  <span class="date">Feb. 01, 2024</span>
  <span class="runtime">1h 59m</span>
</div>
</body></html>
''';

const _masterPlaylist = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=854x480
480/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=4500000,RESOLUTION=1920x1080
1080/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720
https://cdn.example.com/hls/AbC123xYz/720/index.m3u8
''';

const _playerPageHtml = '''
<html><body><script>
var playerjsSubtitle = "[Indonesia]https://cdn.example.com/subs/id.vtt,[English]https://cdn.example.com/subs/en.vtt";
</script></body></html>
''';

/// Fetcher palsu yang meniru alur IDLIX + jeniusplay dari fixture.
IdlixHttpFetcher _fakeIdlixFetcher({
  void Function(IdlixHttpRequest request)? onRequest,
}) {
  return (request) async {
    onRequest?.call(request);
    final url = request.url;
    if (url.host == 'tv10.idlixku.com' &&
        url.queryParameters.containsKey('s')) {
      return const IdlixHttpResponse(statusCode: 200, body: _searchHtml);
    }
    if (url.host == 'tv10.idlixku.com' && url.path == '/movies/agak-laen/') {
      return const IdlixHttpResponse(statusCode: 200, body: _detailHtml);
    }
    if (url.path.endsWith('/wp-admin/admin-ajax.php')) {
      expect(request.formBody?['action'], 'doo_player_ajax');
      expect(request.formBody?['post'], '12345');
      expect(request.formBody?['type'], 'movie');
      return IdlixHttpResponse(
        statusCode: 200,
        body: jsonEncode({'embed_url': _embedUrlJson, 'key': _ajaxKey}),
      );
    }
    if (url.host == 'jeniusplay.com') {
      expect(url.queryParameters['data'], 'AbC123xYz');
      expect(request.formBody?['hash'], 'AbC123xYz');
      if (request.headers.containsKey('X-Requested-With')) {
        return IdlixHttpResponse(
          statusCode: 200,
          body: jsonEncode({
            'videoSource': 'https://cdn.example.com/hls/AbC123xYz/playlist.txt',
          }),
        );
      }
      return const IdlixHttpResponse(statusCode: 200, body: _playerPageHtml);
    }
    if (url.host == 'cdn.example.com' && url.path.endsWith('/playlist.m3u8')) {
      return const IdlixHttpResponse(statusCode: 200, body: _masterPlaylist);
    }
    return const IdlixHttpResponse(statusCode: 404, body: 'not found');
  };
}

void main() {
  if (Platform.isLinux) {
    open.overrideFor(OperatingSystem.linux, () {
      try {
        return DynamicLibrary.open('libsqlite3.so.0');
      } on ArgumentError {
        return DynamicLibrary.open('libsqlite3.so');
      }
    });
  }

  group('Dekripsi embed_url', () {
    test('frasa sandi diturunkan dari key + m (logika dec referensi)', () {
      expect(
        idlixPassphraseFromKey(_ajaxKey, '==wN8VDfywHM'),
        r'\x1a\x3c\x6f\x8b',
      );
    });

    test('AES-256-CBC EVP_BytesToKey-MD5 membuka fixture OpenSSL', () {
      expect(
        decryptIdlixEmbedUrl(_embedUrlJson, _ajaxKey),
        'https://jeniusplay.com/video/AbC123xYz',
      );
    });

    test('key salah / format rusak → null, bukan exception', () {
      expect(decryptIdlixEmbedUrl(_embedUrlJson, 'xx00xx00'), isNull);
      expect(decryptIdlixEmbedUrl('bukan json', _ajaxKey), isNull);
      expect(decryptIdlixEmbedUrl('{"ct":"x"}', _ajaxKey), isNull);
    });

    test('hash embed dari path /video/ dan query', () {
      expect(
        idlixEmbedHash('https://jeniusplay.com/video/AbC123xYz'),
        'AbC123xYz',
      );
      expect(
        idlixEmbedHash('https://jeniusplay.com/player?data=HashLain99'),
        'HashLain99',
      );
      expect(idlixEmbedHash('https://jeniusplay.com/'), isNull);
    });

    test('videoSource dinormalisasi menjadi .m3u8', () {
      expect(
        idlixM3u8Url('https://cdn.example.com/hls/x/playlist.txt'),
        'https://cdn.example.com/hls/x/playlist.m3u8',
      );
      expect(
        idlixM3u8Url('https://cdn.example.com/hls/x/index.m3u8'),
        'https://cdn.example.com/hls/x/index.m3u8',
      );
      expect(idlixM3u8Url(''), isNull);
    });
  });

  group('Subtitle PlayerJS', () {
    test('pasangan [Bahasa]url diurai + kode bahasa', () {
      final tracks = parsePlayerJsSubtitles(_playerPageHtml);
      expect(tracks.length, 2);
      expect(tracks[0].name, 'Indonesia');
      expect(tracks[0].language, 'id');
      expect(tracks[0].format, SubtitleFormat.vtt);
      expect(tracks[1].name, 'English');
      expect(tracks[1].language, 'en');
    });

    test('URL polos tanpa label tetap diambil (perilaku referensi)', () {
      final tracks = parsePlayerJsSubtitles(
        'var playerjsSubtitle = "https://cdn.example.com/subs/id.vtt";',
      );
      expect(tracks.length, 1);
      expect(tracks.first.url, 'https://cdn.example.com/subs/id.vtt');
    });

    test('tidak ada playerjsSubtitle → kosong', () {
      expect(parsePlayerJsSubtitles('<html></html>'), isEmpty);
      expect(parsePlayerJsSubtitles('var playerjsSubtitle = "";'), isEmpty);
    });
  });

  group('Playlist HLS', () {
    test('varian diurai, URI relatif diselesaikan', () {
      final variants = parseM3u8Variants(
        _masterPlaylist,
        Uri.parse('https://cdn.example.com/hls/AbC123xYz/playlist.m3u8'),
      );
      expect(variants.length, 3);
      final byHeight = {for (final v in variants) v.height: v};
      expect(
        byHeight[1080]?.url,
        'https://cdn.example.com/hls/AbC123xYz/1080/index.m3u8',
      );
      expect(byHeight[1080]?.bandwidth, 4500000);
      expect(
        byHeight[720]?.url,
        'https://cdn.example.com/hls/AbC123xYz/720/index.m3u8',
      );
      expect(byHeight[480]?.bandwidth, 800000);
    });
  });

  group('Parse HTML dooplay', () {
    test('pencarian: film saja, dedup, field kartu terisi', () {
      final titles = parseIdlixSearchHtml(
        _searchHtml,
        Uri.parse('https://tv10.idlixku.com/'),
      );
      expect(titles.length, 2);
      expect(titles[0].provider, 'idlix');
      expect(titles[0].subjectId, '/movies/agak-laen/');
      expect(titles[0].title, 'Agak Laen');
      expect(titles[0].releaseYear, 2024);
      expect(titles[0].imdbRating, 7.4);
      expect(
        titles[0].posterUrl,
        'https://image.tmdb.org/t/p/w342/agak-laen.jpg',
      );
      expect(titles[1].subjectId, '/movies/siksa-kubur-2024/');
      expect(titles[1].title, 'Siksa Kubur');
      expect(titles[1].posterUrl, 'https://image.tmdb.org/t/p/w342/siksa.jpg');
    });

    test('detail: judul, sinopsis, genre, rating, tahun, durasi', () {
      final details = parseIdlixDetailHtml(
        _detailHtml,
        '/movies/agak-laen/',
        Uri.parse('https://tv10.idlixku.com/'),
      );
      expect(details.title.title, 'Agak Laen');
      expect(details.title.mediaType, MediaType.movie);
      expect(details.title.releaseYear, 2024);
      expect(details.title.imdbRating, 7.4);
      expect(details.title.durationSeconds, 7140);
      expect(details.title.genres, ['Comedy', 'Horror']);
      expect(details.title.overview, contains('rumah hantu'));
      expect(
        details.title.posterUrl,
        'https://image.tmdb.org/t/p/w500/agak-laen.jpg',
      );
    });

    test('video_id dari dooplay-ajax-counter', () {
      expect(parseIdlixVideoId(_detailHtml), '12345');
      expect(parseIdlixVideoId('<html></html>'), isNull);
    });
  });

  group('IdlixClient (fetcher palsu)', () {
    test('search memakai ?s= dan paginasi /page/<n>/', () async {
      final urls = <Uri>[];
      final client = IdlixClient(
        fetcher: _fakeIdlixFetcher(onRequest: (r) => urls.add(r.url)),
      );
      final page1 = await client.search('agak laen');
      expect(page1.length, 2);
      expect(urls.last.queryParameters['s'], 'agak laen');
      await client.search('agak laen', page: 2);
      expect(urls.last.path, '/page/2/');
    });

    test('streams: Otomatis + varian resolusi + subtitle ter-cache', () async {
      final client = IdlixClient(fetcher: _fakeIdlixFetcher());
      final releases = await client.streams('/movies/agak-laen/');
      expect(releases.length, 4);
      expect(releases[0].quality, ReleaseQuality.multi);
      expect(releases[0].filename, 'Agak Laen Otomatis');
      expect(
        releases[0].mirrors.first.resolverUrl,
        'https://cdn.example.com/hls/AbC123xYz/playlist.m3u8',
      );
      expect(releases[1].quality, ReleaseQuality.p1080);
      expect(releases[2].quality, ReleaseQuality.p720);
      expect(releases[3].quality, ReleaseQuality.p480);
      expect(
        releases[1].mirrors.first.resolverUrl,
        'https://cdn.example.com/hls/AbC123xYz/1080/index.m3u8',
      );
      for (final release in releases) {
        expect(release.provider, 'idlix');
        expect(release.isDash, isTrue);
        expect(release.resourceId, 'AbC123xYz');
        expect(
          release.mirrors.first.headers['Referer'],
          'https://jeniusplay.com/',
        );
      }
      final subtitles = await client.subtitles('/movies/agak-laen/');
      expect(subtitles.length, 2);
      expect(subtitles.first.language, 'id');
    });

    test('serial → ProviderException ramah, bukan crash', () async {
      final client = IdlixClient(fetcher: _fakeIdlixFetcher());
      await expectLater(
        client.streams('/tvseries/gadis-kretek/'),
        throwsA(
          isA<ProviderException>().having(
            (e) => e.userMessage,
            'userMessage',
            contains('belum didukung'),
          ),
        ),
      );
    });

    test('403 → pesan Cloudflare yang jelas', () async {
      final client = IdlixClient(
        fetcher: (request) async =>
            const IdlixHttpResponse(statusCode: 403, body: 'blocked'),
      );
      await expectLater(
        client.search('agak laen'),
        throwsA(
          isA<ProviderException>().having(
            (e) => e.userMessage,
            'userMessage',
            contains('Cloudflare'),
          ),
        ),
      );
    });
  });

  group('RealCatalogService + IDLIX (failover)', () {
    late AppDatabase db;

    setUp(() async {
      db = AppDatabase.forTest(NativeDatabase.memory());
      await db.customSelect('SELECT 1').get();
    });

    tearDown(() async {
      await db.close();
    });

    Dio failingDio() {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.connectionError,
              ),
            );
          },
        ),
      );
      return dio;
    }

    test('MovieBox + 4KHDHub gagal → hasil IDLIX tetap dipakai', () async {
      final service = RealCatalogService(
        movieBox: MovieBoxClient(dio: failingDio()),
        fourkHub: FourKHdHubClient(dio: failingDio()),
        idlix: IdlixClient(fetcher: _fakeIdlixFetcher()),
        tmdb: TmdbClient(apiKeyProvider: () async => null),
        cache: CacheRepository(db),
        db: db,
      );
      final results = await service.searchTitles('agak laen');
      expect(results.length, 2);
      expect(results.every((t) => t.provider == 'idlix'), isTrue);

      final details = await service.getTitleDetails(
        'idlix',
        '/movies/agak-laen/',
      );
      expect(details.title.title, 'Agak Laen');

      final releases = await service.getStreams('idlix', '/movies/agak-laen/');
      expect(releases.first.quality, ReleaseQuality.multi);

      final subtitles = await service.getSubtitles(
        'idlix',
        '/movies/agak-laen/',
        releases.first.resourceId!,
      );
      expect(subtitles.length, 2);

      final source = await service.resolvePlaybackSource(releases[1]);
      expect(
        source.url,
        'https://cdn.example.com/hls/AbC123xYz/1080/index.m3u8',
      );
      expect(source.isDash, isTrue);
      expect(source.maxHeight, isNull);
    });

    test('migrasi v1→v2 menyisipkan provider IDLIX', () async {
      // Simulasikan instalasi lama: DB sudah ada tanpa baris idlix dan
      // user_version masih 1, lalu dibuka ulang (onUpgrade berjalan).
      final dir = await Directory.systemTemp.createTemp('pilem_migrasi_');
      final file = File('${dir.path}/pilem.db');
      try {
        var legacy = AppDatabase.forTest(NativeDatabase(file));
        await legacy.customSelect('SELECT 1').get();
        await legacy.customStatement(
          "DELETE FROM providers WHERE provider_key = 'idlix'",
        );
        await legacy.customStatement(
          'UPDATE providers SET sort_order = sort_order - 1 '
          'WHERE sort_order >= 3',
        );
        await legacy.customStatement('PRAGMA user_version = 1');
        await legacy.close();

        final upgraded = AppDatabase.forTest(NativeDatabase(file));
        final rows = await (upgraded.select(
          upgraded.providers,
        )..orderBy([(t) => OrderingTerm.asc(t.sortOrder)])).get();
        expect(rows.length, 7);
        expect(rows[2].providerKey, 'idlix');
        expect(rows[2].enabled, isTrue);
        expect(rows[3].providerKey, 'dramachi');
        await upgraded.close();
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });
}
