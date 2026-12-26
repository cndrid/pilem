// Tes unit provider nyata Pilem M0 (MovieBox + 4KHDHub + TMDB +
// RealCatalogService).
//
// Semua HTTP dipalsukan lewat interceptor dio kustom — tes TIDAK
// memanggil jaringan nyata.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pilem/data/app_database.dart';
import 'package:pilem/data/repositories.dart';
import 'package:pilem/models/catalog.dart';
import 'package:pilem/services/fourkhdhub_client.dart';
import 'package:pilem/services/hydrax_stream_proxy.dart';
import 'package:pilem/services/moviebox_client.dart';
import 'package:pilem/services/moviebox_signing.dart';
import 'package:pilem/services/provider_helpers.dart';
import 'package:pilem/services/pusatfilm_client.dart';
import 'package:pilem/services/real_catalog_service.dart';
import 'package:pilem/services/samehadaku_client.dart';
import 'package:pilem/services/subsource_client.dart';
import 'package:pilem/services/tmdb_client.dart';
import 'package:sqlite3/open.dart';

// ---------------------------------------------------------------------------
// Mock dio
// ---------------------------------------------------------------------------

typedef _Route = Map<String, Object?> Function(RequestOptions options);

/// Dio dengan interceptor yang memalsukan respons dari [route].
/// Route mengembalikan {'status': int, 'data': Object?, 'headers': Map}.
/// Route boleh melempar [DioException] untuk memalsukan kegagalan jaringan.
Dio _mockDio(_Route route) {
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        try {
          final result = route(options);
          final status = (result['status'] as int?) ?? 200;
          final headersMap =
              result['headers'] as Map<String, List<String>>?;
          final headers = headersMap == null
              ? Headers()
              : Headers.fromMap(headersMap);
          final data = result['data'];
          if (data is List<int>) {
            handler.resolve(
              Response<List<int>>(
                requestOptions: options,
                statusCode: status,
                data: data,
                headers: headers,
              ),
            );
          } else {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: status,
                data: data,
                headers: headers,
              ),
            );
          }
        } on DioException catch (e) {
          handler.reject(e);
        } catch (e) {
          handler.reject(
            DioException(requestOptions: options, error: e),
          );
        }
      },
    ),
  );
  return dio;
}

DioException _connectionError(RequestOptions options) {
  return DioException(
    requestOptions: options,
    type: DioExceptionType.connectionError,
    error: 'mock connection failed',
  );
}

/// JWT palsu dengan klaim exp jauh di masa depan.
String _jwt({int exp = 1893456000, String uid = '123'}) {
  final payload = base64Url.encode(
    utf8.encode(jsonEncode({'userId': uid, 'exp': exp})),
  );
  return 'eyJhbGciOiJIUzI1NiJ9.$payload.signature';
}

const String _fourkSearchHtml = '''
<html><body>
<a class="movie-card" href="/movie/inception-2010"><img src="https://img.example.com/inception.jpg"><span class="movie-card-title">Inception</span><span class="movie-card-meta">2010 • Movie</span></a>
<a class="movie-card" href="/series/breaking-bad-series-2008"><img src="https://img.example.com/bb.jpg"><span class="movie-card-title">Breaking Bad</span><span class="movie-card-meta">2008 • S5</span></a>
</body></html>
''';

const String _fourkDetailsHtml = '''
<html><head>
<meta property="og:title" content="Inception (2010)">
<meta property="og:image" content="https://img.example.com/poster.jpg">
<meta name="description" content="A thief steals secrets.">
</head><body>
<h1>Inception (2010)</h1>
<div class="content-section"><p class="mt-4">A thief who steals secrets.</p></div>
<span class="movie-tagline">Your mind is the scene of the crime.</span>
<span class="imdb-score">8.8</span>
<div class="metadata-item"><span class="metadata-label">Release:</span><span class="metadata-value">2010-07-16</span></div>
<div class="metadata-item"><span class="metadata-label">Director:</span><span class="metadata-value">Christopher Nolan</span></div>
<div class="badge-outline"><a href="#">Action</a><a href="#">Sci-Fi</a><a href="#">Comedy</a></div>
</body></html>
''';

const String _fourkReleasesHtml = '''
<html><body>
<div class="download-item">
  <span class="file-title">Inception.2010.1080p.BluRay.x265.Hindi.English</span>
  <span class="badge-size">2.4 GB</span>
  <a href="https://hubcloud.example/drive/abc">HubCloud</a>
  <a href="https://cdn.example.com/inception.mkv">Direct</a>
</div>
<div class="download-item">
  <span class="file-title">Inception.2010.720p.WEB-DL.x264</span>
  <span class="badge-size">1.1 GB</span>
  <a href="https://cdn.example.com/inception720.mkv">Direct</a>
</div>
</body></html>
''';

const String _fourkEpisodesHtml = '''
<html><body><div id="episodes">
<div class="episode-download-item"><span class="episode-file-title">Show.S01E01.1080p.WEB.x264</span><span class="badge-size">800 MB</span><a href="https://cdn.example.com/s01e01.mkv">Direct</a></div>
<div class="episode-download-item"><span class="episode-file-title">Show.S01E02.1080p.WEB.x264</span><span class="badge-size">800 MB</span><a href="https://cdn.example.com/s01e02.mkv">Direct</a></div>
</div></body></html>
''';

/// Route MovieBox palsu: login + cari + detail + play-info + resource.
Map<String, Object?> _movieBoxRoute(RequestOptions options) {
  final path = options.uri.path;
  if (path.contains('visitor-login')) {
    return {
      'data': {'token': _jwt(), 'uid': '123'},
    };
  }
  if (path.contains('search/v2')) {
    return {
      'data': {
        'results': [
          {
            'subjects': [
              {
                'subjectId': 12345,
                'title': 'Inception',
                'subjectType': 1,
                'releaseDate': '2010-07-16',
                'cover': {'url': 'https://example.com/cover.jpg'},
                'season': 0,
              },
              {
                'subjectId': '67890',
                'title': 'Breaking Bad',
                'subjectType': 2,
                'releaseDate': '2008',
                'cover': {'url': 'https://example.com/bb.jpg'},
                'season': 5,
              },
            ],
          },
        ],
      },
    };
  }
  if (path.contains('play-info')) {
    final policyJson =
        '{"Statement":[{"Resource":"https://sacdn.example.com/dash/12345_0_0_1080_h265_518/*","Condition":{"DateLessThan":{"AWS:EpochTime":1788879894}}}]}';
    final b64 = base64.encode(utf8.encode(policyJson));
    final cookie =
        'CloudFront-Policy=$b64;CloudFront-Signature=abc;CloudFront-Key-Pair-Id=K123;';
    return {
      'data': {
        'title': 'Dune',
        'displayResolutions': '480,720,1080',
        'streams': [
          {
            'id': '9999',
            'format': 'MP4',
            'codecName': 'hevc',
            'size': '1500000000',
            'resolutions': '1080,720,480',
            'url':
                'https://macdn.aoneroom.com/other/2026/10/10/80da52722ee7de7a4303290af6783424.mp4',
            'signCookie': cookie,
          },
        ],
      },
    };
  }
  if (path.contains('resource/v2')) {
    return {
      'data': {
        'list': [
          {
            'fileName': 'Dune.2021.720p.WEB-DL.x264',
            'resolution': 720,
            'codecName': 'x264',
            'size': '1200000000',
            'se': 0,
            'ep': 0,
            'resourceId': 'res1',
            'resourceLink': 'https://cdn.example.com/dune720.mp4',
            'uploadBy': 'WEB',
          },
        ],
      },
    };
  }
  if (path.contains('season-info')) {
    return {
      'data': {
        'seasons': [
          {'se': 1, 'maxEp': 2},
        ],
      },
    };
  }
  if (path.contains('get-ext-captions')) {
    return {
      'data': {
        'extCaptions': [
          {
            'url': 'https://sub.example.com/en.srt',
            'lanName': 'English',
            'size': 1234,
          },
          {
            'url': 'https://sub.example.com/id.srt',
            'lanName': 'Indonesian',
            'size': 999,
          },
          {
            'url': 'https://sub.example.com/tiny.srt',
            'lanName': 'Tiny',
            'size': 10,
          },
          {
            'url': 'https://sub.example.com/bad.srt',
            'lanName': 'in',
            'size': 50,
          },
          {
            'url': 'https://sub.example.com/aa348f2541d13ffe.srt',
            'lanName': 'Broken',
            'size': 5000,
          },
          {
            'url': 'https://sub.example.com/en.srt',
            'lanName': 'English',
            'size': 1234,
          },
        ],
      },
    };
  }
  if (path.contains('/subject-api/get')) {
    return {
      'data': {
        'title': 'Dune',
        'resourceDetectors': [
          {
            'downloadUrl': 'https://cdn.example.com/a.mp4?sign=x',
            'resolutionList': [
              {
                'resourceId': 'r480',
                'se': 0,
                'ep': 0,
                'resolution': 480,
                'size': '537628837',
                'uploadBy': 'up',
                'resourceLink': 'https://cdn.example.com/a.mp4?sign=x',
              },
            ],
          },
          {
            'downloadUrl': 'https://cdn.example.com/b.mp4?sign=y',
            'firstSize': '675055348',
            'resourceId': 'single',
            'codecName': 'hevc',
            'resourceLink':
                'https://source.example/Inception-480P-h265',
          },
        ],
      },
    };
  }
  if (path.contains('/subject-api/resource')) {
    return {
      'data': {'list': []},
    };
  }
  throw _connectionError(options);
}

Future<AppDatabase> _openTestDb() async {
  final db = AppDatabase.forTest(NativeDatabase.memory());
  await db.customSelect('SELECT 1').get();
  return db;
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

  group('MD5 / HMAC-MD5 murni Dart', () {
    test('vektor MD5 standar', () {
      expect(md5Hex(utf8.encode('')), 'd41d8cd98f00b204e9800998ecf8427e');
      expect(
        md5Hex(utf8.encode('abc')),
        '900150983cd24fb0d6963f7d28e17f72',
      );
      expect(
        md5Hex(utf8.encode('The quick brown fox jumps over the lazy dog')),
        '9e107d9d372bb6826bd81d3542a419d6',
      );
    });

    test('vektor HMAC-MD5 RFC 2202 (kunci "Jefe")', () {
      final mac = hmacMd5(
        utf8.encode('Jefe'),
        utf8.encode('what do ya want for nothing?'),
      );
      expect(
        mac.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        '750c783e6ab0b503eaa86e310a5db738',
      );
    });

    test('token client + tanda tangan terformat benar', () {
      const ts = 1700000000000;
      final token = generateClientToken(ts);
      final parts = token.split(',');
      expect(parts[0], '1700000000000');
      expect(parts[1].length, 32);
      final sig = generateTrSignature(
        method: 'GET',
        url: 'https://api.example.com/path?tab=1&page=2',
        body: null,
        timestampMs: ts,
        hmacKey: utf8.encode('kunci-uji'),
      );
      final sigParts = sig.split('|');
      expect(sigParts.length, 3);
      expect(sigParts[0], '1700000000000');
      expect(sigParts[1], '2');
      expect(sigParts[2].isNotEmpty, isTrue);
      // Query diurutkan alfabetis di string kanonis.
      expect(
        sortedQueryString('https://api.example.com/e?b=2&a=1&c=3'),
        'a=1&b=2&c=3',
      );
    });

    test('info client + UA meniru aplikasi Android', () {
      final info = generateClientInfoAndUa();
      expect(info.userAgent.contains('com.community.oneroom/500201'), isTrue);
      expect(info.userAgent.contains('Cronet/135.0.7012.3'), isTrue);
      final parsed = jsonDecode(info.clientInfo) as Map<String, dynamic>;
      expect(parsed['package_name'], 'com.community.oneroom');
      expect(parsed['sp_code'], '51010');
      expect(parsed['region'], 'ID');
      expect(randomSpoofedIp().split('.').length, 4);
    });
  });

  group('Pembersih judul + bahasa', () {
    test('bersihkan tag, dub, season, resolusi; tahun dipertahankan', () {
      expect(cleanMovieboxTitle('[Dub] Attack on Titan'), 'Attack on Titan');
      expect(cleanMovieboxTitle('[Dub] [1080p] Solo Leveling'), 'Solo Leveling');
      expect(cleanMovieboxTitle('Inception (2010)'), 'Inception (2010)');
      expect(
        cleanMovieboxTitle("Movie Name (Director's Cut)"),
        'Movie Name',
      );
      expect(cleanMovieboxTitle('Dune [2021]'), 'Dune');
      expect(cleanMovieboxTitle('Movie - Hindi Dub'), 'Movie');
      expect(cleanMovieboxTitle('Breaking Bad S01'), 'Breaking Bad');
      expect(cleanMovieboxTitle('Dark Season 2'), 'Dark');
      expect(
        cleanMovieboxTitle('Interstellar_1080P'),
        'Interstellar',
      );
      expect(cleanMovieboxTitle('Interstellar'), 'Interstellar');
    });

    test('pemetaan bahasa ke kode ISO', () {
      expect(languageToCode('English'), 'en');
      expect(languageToCode('Hindi'), 'hi');
      expect(languageToCode('Indonesian'), 'id');
      expect(languageToCode('Bahasa'), 'id');
      expect(languageToCode('Klingon'), isNull);
    });
  });

  group('Manifest DASH dari signCookie', () {
    test('CloudFront-Policy → URL .mpd + expiry DateLessThan', () {
      const policyJson =
          '{"Statement":[{"Resource":"https://sacdn.hakunaymatata.com/dash/4179386086617137184_0_0_1080_h265_518/*","Condition":{"DateLessThan":{"AWS:EpochTime":1788879894}}}]}';
      final b64 = base64.encode(utf8.encode(policyJson));
      final cookie =
          'CloudFront-Policy=$b64;CloudFront-Signature=abc;CloudFront-Key-Pair-Id=KMHN1LQ1HEUPL;';
      expect(
        resolveDashManifestFromPolicy(cookie),
        'https://sacdn.hakunaymatata.com/dash/4179386086617137184_0_0_1080_h265_518/index.mpd',
      );
      expect(cloudFrontExpiryMs(cookie), 1788879894 * 1000);
    });

    test('Edge-Cache-Cookie dash dipakai, HLS ditolak', () {
      const dashCookie =
          'Edge-Cache-Cookie=urlprefix=aHR0cHM6Ly9zYmNkbjMuaGFrdW5heW1hdGF0YS5jb20vZGFzaC8zMjY0NzcyNTg4MzMzMTU3NDI0XzBfMF8xMDgwX2gyNjVfNTYwLw:sign=f1a522f7bf4c548c981ad6efa88925ad:t=1789908742';
      expect(
        resolveDashManifestFromPolicy(dashCookie),
        'https://sbcdn3.hakunaymatata.com/dash/3264772588333157424_0_0_1080_h265_560/index.mpd',
      );
      const hlsCookie =
          'Edge-Cache-Cookie=urlprefix=aHR0cHM6Ly9zYmNkbjMuaGFrdW5heW1hdGF0YS5jb20vaGxzLzUyODM0MjAzNzkzODAzMzU1NzYtMS0xLTcyMC05NDYv:sign=9d668fe770e7d41d067f80422544d47e:t=1791308037';
      expect(resolveDashManifestFromPolicy(hlsCookie), isNull);
      expect(resolveDashManifestFromPolicy('CloudFront-Policy=invalid!!'), isNull);
    });

    test('deteksi klip pengumuman', () {
      expect(
        isDeprecationNoticeUrl(
          'https://macdn.aoneroom.com/other/2026/10/10/80da52722ee7de7a4303290af6783424.mp4',
        ),
        isTrue,
      );
      expect(
        isDeprecationNoticeUrl('https://cdn.example.com/notice.mp4'),
        isTrue,
      );
      expect(
        isDeprecationNoticeUrl(
          'https://cdn.example.com/resource/movie.mp4?sign=abc',
        ),
        isFalse,
      );
    });
  });

  group('MovieBoxClient (mock HTTP)', () {
    test('normalisasi respons cari: tipe, tahun, poster, season', () async {
      final client = MovieBoxClient(dio: _mockDio(_movieBoxRoute));
      final results = await client.search('inception');
      expect(results.length, 2);
      expect(results[0].subjectId, '12345');
      expect(results[0].title, 'Inception');
      expect(results[0].mediaType, MediaType.movie);
      expect(results[0].releaseYear, 2010);
      expect(results[0].posterUrl, 'https://example.com/cover.jpg');
      expect(results[1].mediaType, MediaType.series);
      expect(results[1].seasonCount, 5);
      expect(results[0].provider, 'moviebox');
    });

    test('browse & detail: ekstrak backdropUrl, rating, dan genre string',
        () async {
      final dio = _mockDio((options) {
        if (options.uri.path.contains('visitor-login')) {
          return {
            'data': {'token': _jwt(), 'uid': '123'},
          };
        }
        if (options.uri.path.contains('tab-operating')) {
          return {
            'data': {
              'items': [
                {
                  'banner': {
                    'banners': [
                      {
                        'image': {'url': '//cdn.example.com/banner.jpg'},
                        'subject': {
                          'subjectId': '777',
                          'title': 'Film Nusantara',
                          'subjectType': 1,
                          'releaseDate': '2025-02-01',
                          'cover': {'url': '//cdn.example.com/poster.jpg'},
                          'imdbRatingValue': 8.4,
                          'genre': 'Drama, Petualangan',
                        },
                      },
                    ],
                  },
                },
              ],
            },
          };
        }
        return _movieBoxRoute(options);
      });
      final client = MovieBoxClient(dio: dio);
      final feed = await client.browse();
      expect(feed.length, 1);
      expect(feed.first.posterUrl, 'https://cdn.example.com/poster.jpg');
      expect(feed.first.backdropUrl, 'https://cdn.example.com/banner.jpg');
      expect(feed.first.imdbRating, 8.4);
      expect(feed.first.genres, ['Drama', 'Petualangan']);
    });

    test('sesi pengunjung dipakai ulang (satu kali login)', () async {
      var logins = 0;
      final dio = _mockDio((options) {
        if (options.uri.path.contains('visitor-login')) logins++;
        return _movieBoxRoute(options);
      });
      final client = MovieBoxClient(dio: dio);
      await client.search('inception');
      await client.search('dune');
      expect(logins, 1);
    });

    test('streams: gabung 3 sumber, non-DASH dulu lalu DASH, urut resolusi',
        () async {
      final client = MovieBoxClient(dio: _mockDio(_movieBoxRoute));
      final releases = await client.streams('123');
      // Detektor 2 + play-info 3 + resource 1 = 6 rilis; non-DASH didahulukan.
      expect(releases.length, 6);
      expect(releases.take(3).every((r) => !r.isDash), isTrue);
      expect(releases.skip(3).every((r) => r.isDash), isTrue);
      expect(releases.first.isDash, isFalse);
      expect(releases.first.quality, ReleaseQuality.p720);
      final dash = releases.where((r) => r.isDash).toList();
      expect(dash.length, 3);
      expect(dash.first.quality, ReleaseQuality.p1080);
      expect(
        dash.first.mirrors.first.resolverUrl,
        'https://sacdn.example.com/dash/12345_0_0_1080_h265_518/index.mpd',
      );
      expect(dash.first.expiresAt, 1788879894 * 1000);
      expect(
        dash.first.mirrors.first.headers['Referer'],
        movieBoxStreamReferer,
      );
      expect(
        dash.first.mirrors.first.headers['Cookie'],
        contains('CloudFront-Policy='),
      );
      // Ukuran resolusi di bawah tertinggi adalah estimasi (< ukuran penuh).
      final sizes = dash.map((r) => r.sizeBytes).toList();
      expect(sizes[0], 1500000000);
      expect(sizes[1]! < sizes[0]!, isTrue);
      // Rilis resource MP4 langsung dan hanya bawa User-Agent.
      final mp4 = releases.firstWhere(
        (r) => r.filename.startsWith('Dune.2021'),
      );
      expect(mp4.isDash, isFalse);
      expect(mp4.mirrors.first.isDirect, isTrue);
      expect(mp4.mirrors.first.headers['User-Agent'], client.userAgent);
      expect(mp4.mirrors.first.headers.containsKey('Cookie'), isFalse);
    });

    test('streams kosong + hanya klip pengumuman → error ramah', () async {
      final dio = _mockDio((options) {
        final path = options.uri.path;
        if (path.contains('visitor-login')) {
          return {
            'data': {'token': _jwt(), 'uid': '123'},
          };
        }
        if (path.contains('play-info')) {
          return {
            'data': {
              'title': 'Notice Only',
              'streams': [
                {
                  'id': '1',
                  'format': 'MP4',
                  'codecName': 'h264',
                  'resolutions': '480',
                  'url':
                      'https://macdn.aoneroom.com/other/2026/09/01/9a0461bc39da389663bf3dbb17091d3f.mp4',
                  'signCookie': '',
                },
              ],
            },
          };
        }
        if (path.contains('resource/v2')) {
          return {
            'data': {'list': []},
          };
        }
        if (path.contains('/subject-api/get')) {
          return {
            'data': {'title': 'Notice Only'},
          };
        }
        throw _connectionError(options);
      });
      final client = MovieBoxClient(dio: dio);
      await expectLater(
        client.streams('999'),
        throwsA(
          isA<ProviderException>().having(
            (e) => e.userMessage,
            'userMessage',
            contains('klip pengumuman'),
          ),
        ),
      );
    });

    test('subtitle: saring ukuran/nama/URL rusak + dedup URL', () async {
      final client = MovieBoxClient(dio: _mockDio(_movieBoxRoute));
      final tracks = await client.subtitles('123', 'res1');
      expect(tracks.map((t) => t.name).toList(), ['English', 'Indonesian']);
      expect(tracks.first.format, SubtitleFormat.srt);
      expect(tracks.first.language, 'en');
    });
  });

  group('FourKHdHubClient (mock HTTP + parse statis)', () {
    test('normalisasi respons cari: kartu, tipe, tahun, poster', () {
      final results = FourKHdHubClient.parseSearchHtml(
        'https://4khdhub.one/',
        _fourkSearchHtml,
      );
      expect(results.length, 2);
      expect(results[0].title, 'Inception');
      expect(results[0].subjectId, '/movie/inception-2010');
      expect(results[0].mediaType, MediaType.movie);
      expect(results[0].releaseYear, 2010);
      expect(results[0].posterUrl, 'https://img.example.com/inception.jpg');
      expect(results[1].mediaType, MediaType.series);
      expect(results[1].seasonCount, 5);
    });

    test('parseSearchHtml: dukung data-src lazy-load dan URL poster relatif',
        () {
      const html = '''
      <html><body>
      <a class="movie-card" href="/movie/garuda-2025">
        <img src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7" data-src="/wp-content/uploads/garuda.jpg">
        <span class="movie-card-title">Garuda</span>
        <span class="movie-card-meta">2025 • Movie</span>
      </a>
      </body></html>
      ''';
      final results = FourKHdHubClient.parseSearchHtml(
        'https://4khdhub.one/',
        html,
      );
      expect(results.length, 1);
      expect(
        results.first.posterUrl,
        'https://4khdhub.one/wp-content/uploads/garuda.jpg',
      );
    });

    test('cari lewat client (mock HTML)', () async {
      final dio = _mockDio((options) {
        expect(options.uri.queryParameters['s'], 'inception');
        return {'data': _fourkSearchHtml};
      });
      final client = FourKHdHubClient(dio: dio);
      final results = await client.search('inception');
      expect(results.length, 2);
    });

    test('detail dari HTML: judul, tahun, sinopsis, genre, rating', () {
      final details = FourKHdHubClient.parseDetailsHtml(
        '/movie/inception-2010',
        _fourkDetailsHtml,
      );
      expect(details.title.title, 'Inception');
      expect(details.title.releaseYear, 2010);
      expect(details.title.overview, 'A thief who steals secrets.');
      expect(details.title.imdbRating, 8.8);
      expect(details.title.posterUrl, 'https://img.example.com/poster.jpg');
      expect(details.title.genres, ['Action', 'Sci-Fi', 'Comedy']);
      expect(details.audioTracks, isEmpty);
    });

    test('parsing kualitas/codec/ukuran dari nama file', () {
      expect(
        FourKHdHubClient.detectQuality(
          'Inception (2010) 4K UHD BluRay REMUX',
        ),
        '2160p',
      );
      expect(
        FourKHdHubClient.detectQuality('Show.S01E01.FHD.1080p.mkv'),
        '1080p',
      );
      expect(FourKHdHubClient.detectQuality('Film.720p.HD.x264'), '720p');
      expect(FourKHdHubClient.detectQuality('Old.Show.480p.SD'), '480p');
      expect(
        FourKHdHubClient.detectQuality('Unknown.Release.Title'),
        isNull,
      );
      expect(
        FourKHdHubClient.detectCodec('Movie.2160p.HDR.x265'),
        'H.265',
      );
      expect(FourKHdHubClient.detectCodec('Movie.AV1.WEB-DL'), 'AV1');
      expect(FourKHdHubClient.detectCodec('Movie.REMUX.2160p'), 'REMUX');
      expect(
        FourKHdHubClient.detectLanguage(
          'Film.1080p.Hindi.English.x264',
        ),
        'Hindi, English',
      );
      expect(
        FourKHdHubClient.detectLanguage('Film.Dual.Audio.720p'),
        'Dual Audio',
      );
      expect(parseSizeBytes('1.2 GB'), (1.2 * 1073741824).toInt());
      expect(parseSizeBytes('850 MB'), 850 * 1048576);
      expect(parseSizeBytes('800 KB'), 800 * 1024);
      expect(parseSizeBytes('2.4 GB'), (2.4 * 1073741824).toInt());
      expect(FourKHdHubClient.parseSeasonEpisode('Show.S01E02.1080p'), (1, 2));
      expect(
        FourKHdHubClient.parseSeasonEpisode('Movie.2021.1080p'),
        isNull,
      );
    });

    test('rilis film dari HTML: urut resolusi, ukuran badge, mirror', () {
      final releases = FourKHdHubClient.parseReleasesHtml(
        _fourkReleasesHtml,
        0,
        0,
      );
      expect(releases.length, 2);
      expect(releases.first.quality, ReleaseQuality.p1080);
      expect(releases.first.codec, 'H.265');
      expect(releases.first.sizeBytes, (2.4 * 1073741824).toInt());
      expect(releases.first.mirrors.length, 2);
      expect(releases.first.mirrors.first.isDirect, isFalse); // hubcloud
      expect(releases.last.mirrors.first.isDirect, isTrue);
      expect(releases.last.quality, ReleaseQuality.p720);
    });

    test('rilis serial disaring per season/episode', () {
      final ep1 = FourKHdHubClient.parseReleasesHtml(
        _fourkEpisodesHtml,
        1,
        1,
      );
      expect(ep1.length, 1);
      expect(ep1.first.episodeNumber, 1);
      final ep2 = FourKHdHubClient.parseReleasesHtml(
        _fourkEpisodesHtml,
        1,
        2,
      );
      expect(ep2.length, 1);
      expect(ep2.first.episodeNumber, 2);
      final details = FourKHdHubClient.parseDetailsHtml(
        '/series/show-series-2020',
        '<html><body><h1>Show (2020)</h1>$_fourkEpisodesHtml</body></html>',
      );
      expect(details.seasons.length, 1);
      expect(details.seasons.first.episodes.length, 2);
    });

    test('skor kandidat: Putar vs Unduh berbeda', () {
      expect(
        FourKHdHubClient.scoreCandidate(
          'https://pixel.hubcloud.ist/?id=123',
          'Download [Server : 10Gbps]',
        ),
        0,
      );
      expect(
        FourKHdHubClient.scoreCandidate(
          'https://worker.sub.workers.dev/file.mkv',
          'Cloudflare',
        ),
        4,
      );
      expect(
        FourKHdHubClient.scoreCandidate(
          'https://worker.sub.workers.dev/file.mkv',
          'Cloudflare',
          forDownload: true,
        ),
        0,
      );
      expect(
        FourKHdHubClient.scoreCandidate(
          'https://storage.googleapis.com/bucket/file.mkv',
          'Storage',
        ),
        1,
      );
      expect(
        FourKHdHubClient.scoreCandidate(
          'https://pixeldrain.com/api/file/abc?download',
          'PixelDrain',
        ),
        2,
      );
      expect(
        FourKHdHubClient.scoreCandidate(
          'https://unknown-mirror.org/file.mkv',
          'Unknown',
        ),
        4,
      );
    });

    test('validasi URL putar: tolak loopback/privat/zip/login', () {
      expect(
        FourKHdHubClient.validatePlaybackUrl(
          'https://cdn.example.com/0:/Game of Thrones/Game.of.Thrones.S01E01.[1080p].mkv',
        ),
        startsWith('https://cdn.example.com/0:/Game%20of%20Thrones/'),
      );
      expect(
        FourKHdHubClient.validatePlaybackUrl('http://insecure.com/f.mkv'),
        isNull,
      );
      expect(
        FourKHdHubClient.validatePlaybackUrl('https://localhost/f.mkv'),
        isNull,
      );
      expect(
        FourKHdHubClient.validatePlaybackUrl('https://127.0.0.1/f.mkv'),
        isNull,
      );
      expect(
        FourKHdHubClient.validatePlaybackUrl('https://192.168.1.100/f.mkv'),
        isNull,
      );
      expect(
        FourKHdHubClient.validatePlaybackUrl(
          'https://example.com/archive.zip',
        ),
        isNull,
      );
      expect(
        FourKHdHubClient.validatePlaybackUrl(
          'https://example.com/login.php',
        ),
        isNull,
      );
    });

    test('decode GreenMotors: base64→base64→ROT13→base64→JSON→base64', () {
      const payload =
          'Y214WE0xWjNZbXRhVUdwMmIxQldObFo2ZFRCeFZVOXRRbmxxYVV0UU9XRndla2w1YjNveGFYRlVPV3h3YkRWM2IxVkpka3RRT1dKdk1qRjViMVJUYUUxVVNXeExVRGgyV1ZCWGFWWjNZblpNU0hWR1dsUkJWa2RIVFZweVIzbHBUVk54V0c1NlYxVkNSMU51UkcxSmFreHRRVVZ4ZVdOV1JtRlBlRzlKU1RKTWJVRkNjbnBCYUVwaGVYbHZlWGswU25vMWVISktXbTFIZDFaMmMwUTlQUT09';
      expect(
        FourKHdHubClient.decodeGreenMotorsPayload(payload),
        'https://hubcloud.ist/drive/sssrvrzv1fwrssv',
      );
      const snippet =
          '''<script>function s(e,t,i){}s('o','TEST_PAYLOAD_ABC123',180000);</script>''';
      expect(
        FourKHdHubClient.extractGreenMotorsPayload(snippet),
        'TEST_PAYLOAD_ABC123',
      );
    });

    test('subtitle 4KHDHub selalu kosong (tidak ada logika di target)', () async {
      final client = FourKHdHubClient(
        dio: _mockDio((_) => {'data': _fourkDetailsHtml}),
      );
      expect(await client.subtitles('/movie/x', 'r1'), isEmpty);
    });

    test('resolveRelease: mirror langsung + preflight 206 → dipakai', () async {
      final dio = _mockDio((options) {
        return {
          'status': 206,
          'data': <int>[0, 1, 2, 3],
          'headers': {
            'content-type': ['video/mp4'],
          },
        };
      });
      final client = FourKHdHubClient(dio: dio);
      final release = Release(
        provider: '4khdhub',
        filename: 'Inception.2010.1080p.BluRay.x265',
        quality: ReleaseQuality.p1080,
        codec: 'H.265',
        mirrors: const [
          Mirror(
            label: 'Direct',
            resolverUrl: 'https://cdn.example.com/inception.mkv',
            isDirect: true,
          ),
        ],
      );
      final resolved = await client.resolveRelease(release);
      expect(resolved.url, 'https://cdn.example.com/inception.mkv');
      expect(resolved.headers['Referer'], 'https://4khdhub.one');
      expect(
        resolved.headers['User-Agent'],
        fourKBrowserUserAgent,
      );
    });

    test('resolveRelease: HubCloud → kandidat PixelDrain → preflight', () async {
      final dio = _mockDio((options) {
        final url = options.uri.toString();
        if (url.startsWith('https://hubcloud.example/drive/')) {
          return {
            'data':
                '<html><body><a id="download" href="https://resolver.example/dl">Download</a></body></html>',
          };
        }
        if (url.startsWith('https://resolver.example/dl')) {
          return {
            'data':
                '<html><body><a href="https://pixel.hubcloud.example/file.mkv">10Gbps Server</a>'
                '<a href="https://pixeldrain.com/u/abc123">PixelDrain</a></body></html>',
          };
        }
        return {
          'status': 206,
          'data': <int>[0, 1, 2, 3],
          'headers': {
            'content-type': ['video/mp4'],
          },
        };
      });
      final client = FourKHdHubClient(dio: dio);
      final release = Release(
        provider: '4khdhub',
        filename: 'Inception.2010.1080p.BluRay.x265',
        quality: ReleaseQuality.p1080,
        mirrors: const [
          Mirror(
            label: 'HubCloud',
            resolverUrl: 'https://hubcloud.example/drive/abc',
            isDirect: false,
          ),
        ],
      );
      final resolved = await client.resolveRelease(release);
      expect(
        resolved.url,
        'https://pixel.hubcloud.example/file.mkv',
      );
    });

    test('resolveRelease: preflight HTML "token expired" → error ramah', () async {
      final dio = _mockDio((options) {
        return {
          'status': 200,
          'data': utf8.encode('Token expired, generate link again'),
          'headers': {
            'content-type': ['text/html'],
          },
        };
      });
      final client = FourKHdHubClient(dio: dio);
      final release = Release(
        provider: '4khdhub',
        filename: 'Inception.2010.1080p',
        quality: ReleaseQuality.p1080,
        mirrors: const [
          Mirror(
            label: 'Direct',
            resolverUrl: 'https://cdn.example.com/inception.mkv',
            isDirect: true,
          ),
        ],
      );
      await expectLater(
        client.resolveRelease(release),
        throwsA(isA<ProviderException>()),
      );
    });

    test(
      'resolveRelease: race paralel mirror cepat menang + cache 5 menit',
      () async {
        var preflightFastCalls = 0;
        final dio = Dio();
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) async {
              final url = options.uri.toString();
              if (url == 'https://slow.example/video.mkv') {
                await Future<void>.delayed(const Duration(milliseconds: 600));
                return handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 206,
                    data: <int>[0, 1, 2],
                    headers: Headers.fromMap({
                      'content-type': ['video/x-matroska'],
                    }),
                  ),
                );
              }
              if (url == 'https://cdn.r2.dev/video.mkv') {
                preflightFastCalls++;
                return handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 206,
                    data: <int>[0, 1, 2],
                    headers: Headers.fromMap({
                      'content-type': ['video/x-matroska'],
                    }),
                  ),
                );
              }
              return handler.reject(
                DioException(requestOptions: options),
              );
            },
          ),
        );
        final client = FourKHdHubClient(dio: dio);
        const release = Release(
          provider: '4khdhub',
          filename: 'Fast.Movie.2025.1080p',
          quality: ReleaseQuality.p1080,
          mirrors: [
            Mirror(
              label: 'Slow Mirror',
              resolverUrl: 'https://slow.example/video.mkv',
              isDirect: true,
            ),
            Mirror(
              label: 'PixelDrain',
              resolverUrl: 'https://cdn.r2.dev/video.mkv',
              isDirect: true,
            ),
          ],
        );

        final sw = Stopwatch()..start();
        final resolved = await client.resolveRelease(release);
        sw.stop();
        expect(resolved.url, 'https://cdn.r2.dev/video.mkv');
        expect(sw.elapsedMilliseconds, lessThan(450));
        expect(preflightFastCalls, 1);

        // Panggilan kedua memakai cache 5 menit (tidak menyentuh jaringan lagi).
        final cached = await client.resolveRelease(release);
        expect(cached.url, 'https://cdn.r2.dev/video.mkv');
        expect(preflightFastCalls, 1);

        // Setelah cache dibersihkan, panggilan berikutnya menguji ulang mirror.
        client.clearResolveCache();
        await client.resolveRelease(release);
        expect(preflightFastCalls, 2);
      },
    );
  });

  group('TmdbClient', () {
    test('tanpa kunci: enrichment dilewati diam-diam, tanpa error', () async {
      var called = false;
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            called = true;
            handler.reject(DioException(requestOptions: options));
          },
        ),
      );
      final tmdb = TmdbClient(
        dio: dio,
        apiKeyProvider: () async => null,
      );
      const details = TitleDetails(
        title: Title(
          provider: 'moviebox',
          subjectId: '1',
          mediaType: MediaType.movie,
          title: 'Inception',
        ),
      );
      final enriched = await tmdb.enrich(details);
      expect(enriched.details.title.title, 'Inception');
      expect(enriched.tmdbId, isNull);
      expect(called, isFalse);
    });

    test('kunci kosong (string blank) juga dilewati diam-diam', () async {
      final tmdb = TmdbClient(apiKeyProvider: () async => '   ');
      const details = TitleDetails(
        title: Title(
          provider: '4khdhub',
          subjectId: '/movie/x',
          mediaType: MediaType.movie,
          title: 'Dune',
        ),
      );
      final enriched = await tmdb.enrich(details);
      expect(enriched.details.title.title, 'Dune');
    });
  });

  group('RealCatalogService (failover + cache)', () {
    late AppDatabase db;

    setUp(() async {
      db = await _openTestDb();
    });

    tearDown(() async {
      await db.close();
    });

    RealCatalogService serviceWith({
      required MovieBoxClient movieBox,
      required FourKHdHubClient fourkHub,
    }) {
      return RealCatalogService(
        movieBox: movieBox,
        fourkHub: fourkHub,
        tmdb: TmdbClient(apiKeyProvider: () async => null),
        cache: CacheRepository(db),
        db: db,
      );
    }

    test('failover: MovieBox gagal → hasil 4KHDHub tetap dipakai', () async {
      final failingMb = MovieBoxClient(
        dio: _mockDio((options) => throw _connectionError(options)),
      );
      final kh = FourKHdHubClient(
        dio: _mockDio((options) => {'data': _fourkSearchHtml}),
      );
      final service = serviceWith(movieBox: failingMb, fourkHub: kh);
      final results = await service.searchTitles('inception');
      expect(results.length, 2);
      expect(results.every((t) => t.provider == '4khdhub'), isTrue);
      // Kegagalan dicatat di providers.last_error.
      final rows = await db.select(db.providers).get();
      final mbRow = rows.firstWhere((r) => r.providerKey == 'moviebox');
      expect(mbRow.lastError, isNotNull);
    });

    test('routing & helper terpadu: isIndonesianTitle, pickPreferredRelease, sortSubtitlesPreferIndonesian', () {
      const indoCountry = Title(
        provider: 'moviebox',
        subjectId: 'id-1',
        mediaType: MediaType.movie,
        title: 'Pengabdi Setan',
        country: 'Indonesia',
      );
      const indoGenre = Title(
        provider: 'moviebox',
        subjectId: 'id-2',
        mediaType: MediaType.movie,
        title: 'Agak Laen',
        genres: ['Comedy', 'Indonesia'],
      );
      const foreign = Title(
        provider: 'moviebox',
        subjectId: 'us-1',
        mediaType: MediaType.movie,
        title: 'Inception',
        country: 'United States',
        genres: ['Action'],
      );
      expect(isIndonesianTitle(indoCountry), isTrue);
      expect(isIndonesianTitle(indoGenre), isTrue);
      expect(isIndonesianTitle(foreign), isFalse);

      final mbReleases = [
        const Release(
          provider: 'moviebox',
          filename: 'Film 1080p',
          quality: ReleaseQuality.p1080,
          isDash: false,
        ),
        const Release(
          provider: 'moviebox',
          filename: 'Film 480p DASH',
          quality: ReleaseQuality.p480,
          isDash: true,
        ),
        const Release(
          provider: 'moviebox',
          filename: 'Film 480p MP4',
          quality: ReleaseQuality.p480,
          isDash: false,
        ),
      ];
      expect(pickPreferredRelease(mbReleases)?.filename, 'Film 480p MP4');

      final khReleases = [
        const Release(
          provider: '4khdhub',
          filename: 'Film 4K Remux',
          quality: ReleaseQuality.fourK,
          sizeBytes: 20 * 1024 * 1024 * 1024,
        ),
        const Release(
          provider: '4khdhub',
          filename: 'Film 1080p Berat',
          quality: ReleaseQuality.p1080,
          sizeBytes: 8 * 1024 * 1024 * 1024,
        ),
        const Release(
          provider: '4khdhub',
          filename: 'Film 1080p Ringan',
          quality: ReleaseQuality.p1080,
          sizeBytes: 2 * 1024 * 1024 * 1024,
        ),
        const Release(
          provider: '4khdhub',
          filename: 'Film 720p',
          quality: ReleaseQuality.p720,
          sizeBytes: 1 * 1024 * 1024 * 1024,
        ),
      ];
      expect(
        pickPreferredRelease(khReleases)?.filename,
        'Film 1080p Ringan',
      );
      expect(
        pickPreferredRelease([khReleases.first, khReleases.last])?.quality,
        ReleaseQuality.p720,
      );

      final sortedSubs = sortSubtitlesPreferIndonesian(const [
        SubtitleTrack(name: 'Spanish', url: 'https://s/es.srt', language: 'es'),
        SubtitleTrack(name: 'English', url: 'https://s/en.srt', language: 'en'),
        SubtitleTrack(name: 'Indonesian', url: 'https://s/id.srt', language: 'id'),
      ]);
      expect(sortedSubs.map((s) => s.language).toList(), ['id', 'en', 'es']);
    });

    test('pencarian terpadu: film Indonesia dari MovieBox, film luar dari 4KHDHub, fallback MovieBox', () async {
      final mb = MovieBoxClient(
        dio: _mockDio((options) {
          if (options.uri.path.contains('visitor-login')) {
            return {
              'data': {'token': _jwt(), 'uid': '123'},
            };
          }
          if (options.uri.path.contains('search/v2')) {
            return {
              'data': {
                'results': [
                  {
                    'subjects': [
                      {
                        'subjectId': '12345',
                        'title': 'Inception',
                        'subjectType': 1,
                        'releaseDate': '2010-07-16',
                        'countryName': 'United States',
                        'cover': {'url': 'https://example.com/cover.jpg'},
                      },
                      {
                        'subjectId': '67890',
                        'title': 'Breaking Bad',
                        'subjectType': 2,
                        'releaseDate': '2008',
                        'countryName': 'United States',
                        'cover': {'url': 'https://example.com/bb.jpg'},
                      },
                      {
                        'subjectId': '99901',
                        'title': 'Agak Laen',
                        'subjectType': 1,
                        'releaseDate': '2024',
                        'countryName': 'Indonesia',
                        'cover': {'url': 'https://example.com/agak.jpg'},
                      },
                      {
                        'subjectId': '99902',
                        'title': 'Rare Foreign Film',
                        'subjectType': 1,
                        'releaseDate': '2023',
                        'countryName': 'Japan',
                      },
                    ],
                  },
                ],
              },
            };
          }
          return _movieBoxRoute(options);
        }),
      );
      final kh = FourKHdHubClient(
        dio: _mockDio((options) => {'data': _fourkSearchHtml}),
      );
      final service = serviceWith(movieBox: mb, fourkHub: kh);
      final results = await service.searchTitles('film');
      // 1 Indo (MovieBox) + 2 Luar (4KHDHub, didedup terhadap MovieBox) + 1 fallback MovieBox.
      // Urutan akhir menurut relevansi terhadap query 'film': judul yang
      // mengandung kata 'film' paling atas, sisanya urutan gabungan provider.
      expect(results.length, 4);
      expect(results[0].title, 'Rare Foreign Film');
      expect(results[0].provider, 'moviebox');
      expect(results[1].title, 'Agak Laen');
      expect(results[1].provider, 'moviebox');
      expect(results[2].title, 'Inception');
      expect(results[2].provider, '4khdhub');
      expect(results[3].title, 'Breaking Bad');
      expect(results[3].provider, '4khdhub');
    });

    test('kedua provider gagal → ProviderException ramah', () async {
      final failingMb = MovieBoxClient(
        dio: _mockDio((options) => throw _connectionError(options)),
      );
      final failingKh = FourKHdHubClient(
        dio: _mockDio((options) => throw _connectionError(options)),
      );
      final service = serviceWith(
        movieBox: failingMb,
        fourkHub: failingKh,
      );
      await expectLater(
        service.searchTitles('inception'),
        throwsA(isA<ProviderException>()),
      );
    });

    test('TTL cache stream: panggilan kedua dari cache, refresh memanggil ulang',
        () async {
      var requests = 0;
      final mb = MovieBoxClient(
        dio: _mockDio((options) {
          requests++;
          return _movieBoxRoute(options);
        }),
      );
      final kh = FourKHdHubClient(
        dio: _mockDio((options) => {'data': _fourkSearchHtml}),
      );
      final service = serviceWith(movieBox: mb, fourkHub: kh);

      final first = await service.getStreams('moviebox', '123');
      expect(first.length, 6);
      final afterFirst = requests;
      expect(afterFirst, 4); // login + detail + play-info + resource.

      final second = await service.getStreams('moviebox', '123');
      expect(second.length, first.length);
      expect(requests, afterFirst); // Tidak ada request baru.

      final refreshed = await service.refreshStreams('moviebox', '123');
      expect(refreshed.length, first.length);
      expect(requests, greaterThan(afterFirst)); // Lewati cache.
    });

    test('browse terpadu: gabungkan film Indonesia MovieBox + rilisan luar 4KHDHub',
        () async {
      final mb = MovieBoxClient(
        dio: _mockDio((options) {
          if (options.uri.path.contains('visitor-login')) {
            return {
              'data': {'token': _jwt(), 'uid': '123'},
            };
          }
          if (options.uri.path.contains('tab-operating')) {
            return {
              'data': {
                'items': [
                  {
                    'subjects': [
                      {
                        'subjectId': '1',
                        'title': 'Pengabdi Setan 2',
                        'subjectType': 1,
                        'releaseDate': '2022',
                        'countryName': 'Indonesia',
                      },
                      {
                        'subjectId': '2',
                        'title': 'Inception',
                        'subjectType': 1,
                        'releaseDate': '2010',
                        'countryName': 'United States',
                      },
                    ],
                  },
                ],
              },
            };
          }
          throw _connectionError(options);
        }),
      );
      final kh = FourKHdHubClient(
        dio: _mockDio((options) => {'data': _fourkSearchHtml}),
      );
      final service = serviceWith(movieBox: mb, fourkHub: kh);
      final trending = await service.browse(BrowsePreset.trending);
      // Pengabdi Setan 2 (MovieBox Indo) + Inception & Breaking Bad (4KHDHub).
      expect(trending.length, 3);
      expect(trending.any((t) => t.title == 'Pengabdi Setan 2' && t.provider == 'moviebox'), isTrue);
      expect(trending.any((t) => t.title == 'Inception' && t.provider == '4khdhub'), isTrue);
      expect(trending.any((t) => t.title == 'Breaking Bad' && t.provider == '4khdhub'), isTrue);
      final seriesOnly = await service.browse(BrowsePreset.topRatedSeries);
      expect(seriesOnly.length, 1);
      expect(seriesOnly.first.mediaType, MediaType.series);
    });

    test('getSubtitles 4KHDHub mengambil subtitle Indonesia dari MovieBox (gagal tetap aman)',
        () async {
      final mb = MovieBoxClient(dio: _mockDio(_movieBoxRoute));
      final kh = FourKHdHubClient(
        dio: _mockDio((options) => {'data': _fourkSearchHtml}),
      );
      final service = serviceWith(movieBox: mb, fourkHub: kh);
      final subs = await service.getSubtitles(
        '4khdhub',
        '/movie/inception-2010',
        '',
        title: 'Inception',
        releaseYear: 2010,
      );
      expect(subs.map((s) => s.name).toList(), ['Indonesian', 'English']);

      // Bila MovieBox gagal, tetap kembalikan list kosong tanpa melempar.
      final failingMb = MovieBoxClient(
        dio: _mockDio((options) => throw _connectionError(options)),
      );
      final fallbackService = serviceWith(movieBox: failingMb, fourkHub: kh);
      final emptySubs = await fallbackService.getSubtitles(
        '4khdhub',
        '/movie/other-2024',
        '',
        title: 'Other',
        releaseYear: 2024,
      );
      expect(emptySubs, isEmpty);
    });
  });

  group('SubSourceClient & extractSubtitleFromZip', () {
    test('extractSubtitleFromZip dukung stored, deflate, dan teks mentah', () {
      const srtText = '1\n00:00:01,000 --> 00:00:02,000\nHalo Dunia\n';
      final rawBytes = Uint8List.fromList(utf8.encode(srtText));

      final storedZip = _buildTestZip(
        fileName: 'Inception.2010.srt',
        content: rawBytes,
        deflate: false,
      );
      final storedOut = extractSubtitleFromZip(storedZip);
      expect(storedOut, isNotNull);
      expect(storedOut!.fileName, 'Inception.2010.srt');
      expect(utf8.decode(storedOut.bytes), srtText);

      final deflateZip = _buildTestZip(
        fileName: 'Inception.2010.id.srt',
        content: rawBytes,
        deflate: true,
      );
      final deflateOut = extractSubtitleFromZip(deflateZip);
      expect(deflateOut, isNotNull);
      expect(deflateOut!.fileName, 'Inception.2010.id.srt');
      expect(utf8.decode(deflateOut.bytes), srtText);

      final plainOut = extractSubtitleFromZip(rawBytes);
      expect(plainOut, isNotNull);
      expect(utf8.decode(plainOut!.bytes), srtText);
    });

    test('SubSourceClient tanpa API key tetap mencari lewat perantara Pilem', () async {
      var calls = 0;
      final client = SubSourceClient(
        dio: _mockDio((options) {
          calls++;
          return {};
        }),
        apiKeyProvider: () async => '',
      );
      final results = await client.searchSubtitles(title: 'Inception');
      expect(results, isEmpty);
      expect(calls, greaterThan(0));
      expect(await client.hasApiKey(), isTrue);
    });

    test('SubSourceClient + RealCatalogService fallback unduh & ekstrak .zip', () async {
      const srtText = '1\n00:00:01,000 --> 00:00:03,000\nSubSource Indo\n';
      final zipBytes = _buildTestZip(
        fileName: 'Rare.2024.id.srt',
        content: Uint8List.fromList(utf8.encode(srtText)),
        deflate: true,
      );

      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final path = options.uri.path;
            if (path.contains('/movies/search')) {
              expect(options.headers['X-API-Key'], 'test-sub-key');
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'data': [
                      {
                        'movieId': 777,
                        'title': 'Rare Film',
                        'year': 2024,
                        'type': 'movie',
                      },
                    ],
                  },
                ),
              );
              return;
            }
            if (path.endsWith('/subtitles')) {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'data': [
                      {
                        'subtitleId': 9001,
                        'language': 'indonesian',
                        'releaseName': 'Rare.2024.1080p.WEB-DL',
                        'downloadCount': 500,
                      },
                    ],
                  },
                ),
              );
              return;
            }
            if (path.endsWith('/subtitles/9001/download')) {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: zipBytes,
                ),
              );
              return;
            }
            handler.reject(_connectionError(options));
          },
        ),
      );

      final tempDir = Directory.systemTemp.createTempSync('pilem_ss_test_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final subSource = SubSourceClient(
        dio: dio,
        apiKeyProvider: () async => 'test-sub-key',
        cacheDirProvider: () async => tempDir,
      );

      final db = await _openTestDb();
      addTearDown(db.close);
      final failingMb = MovieBoxClient(
        dio: _mockDio((options) => throw _connectionError(options)),
      );
      final kh = FourKHdHubClient(
        dio: _mockDio((options) => {'data': _fourkSearchHtml}),
      );
      final service = RealCatalogService(
        movieBox: failingMb,
        fourkHub: kh,
        tmdb: TmdbClient(apiKeyProvider: () async => null),
        subSource: subSource,
        cache: CacheRepository(db),
        db: db,
      );

      final subs = await service.getSubtitles(
        '4khdhub',
        '/movie/rare-2024',
        '',
        title: 'Rare Film',
        releaseYear: 2024,
      );
      // getSubtitles saat Play tidak otomatis memuat SubSource — pengguna
      // memilihnya sendiri dari menu Unduh Subtitle di pemutar.
      expect(subs, isEmpty);

      final pfSubs = await service.getSubtitles(
        'pusatfilm21',
        'rare-2024',
        '',
        title: 'Rare Film',
        releaseYear: 2024,
      );
      expect(pfSubs, isEmpty);

      final manualSubs = await service.searchOnlineSubtitles(
        query: 'Rare Film',
        language: 'indonesian',
      );
      expect(manualSubs.length, 1);
      expect(manualSubs.first.url, 'subsource://9001');
      expect(manualSubs.first.language, 'id');

      final prepared = await service.prepareSubtitle(manualSubs.first);
      expect(prepared.localPath, isNotNull);
      final file = File(prepared.localPath!);
      expect(file.existsSync(), isTrue);
      expect(file.readAsStringSync(), srtText);
    });

    test('SubSourceClient explicit language & RealCatalogService.searchOnlineSubtitles', () async {
      final requestedLangs = <String>[];
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final path = options.uri.path;
            if (path.contains('/movies/search')) {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'data': [
                      {'movieId': 555, 'title': 'Tantara', 'type': 'tv'},
                    ],
                  },
                ),
              );
              return;
            }
            if (path.endsWith('/subtitles')) {
              final lang = options.queryParameters['language']?.toString() ?? '';
              requestedLangs.add(lang);
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: lang == 'french'
                      ? {'data': []}
                      : {
                          'data': [
                            {
                              'subtitleId': 8801,
                              'language': lang,
                              'releaseName': 'Tantara.S01E01.WEB.H264.id',
                              'downloadCount': 99,
                            },
                          ],
                        },
                ),
              );
              return;
            }
            handler.reject(_connectionError(options));
          },
        ),
      );

      final subSource = SubSourceClient(
        dio: dio,
        apiKeyProvider: () async => 'sub-key-123',
      );
      final db = await _openTestDb();
      addTearDown(db.close);
      final service = RealCatalogService(
        movieBox: MovieBoxClient(dio: _mockDio(_movieBoxRoute)),
        fourkHub: FourKHdHubClient(
          dio: _mockDio((options) => {'data': _fourkSearchHtml}),
        ),
        tmdb: TmdbClient(apiKeyProvider: () async => null),
        subSource: subSource,
        cache: CacheRepository(db),
        db: db,
      );

      expect(await service.hasOnlineSubtitleSearch(), isTrue);

      // Bahasa eksplisit kosong tidak boleh diam-diam fallback ke English.
      final fr = await service.searchOnlineSubtitles(
        query: 'Tantara',
        language: 'french',
        season: 1,
        episode: 1,
      );
      expect(fr, isEmpty);
      expect(requestedLangs, ['french']);

      final idSubs = await service.searchOnlineSubtitles(
        query: 'Tantara',
        language: 'indonesian',
        season: 1,
        episode: 1,
      );
      expect(idSubs.length, 1);
      expect(idSubs.first.name, 'Tantara.S01E01.WEB.H264.id');
      expect(idSubs.first.url, 'subsource://8801');
    });

    test('SubSourceClient multi-season memilih movieId sesuai season & tidak jatuh ke S1', () async {
      final requestedMovieIds = <String>[];
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final path = options.uri.path;
            if (path.contains('/movies/search')) {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'data': [
                      {
                        'movieId': 131629,
                        'title': 'Tokyo Revengers',
                        'type': 'tvseries',
                        'releaseYear': 2021,
                        'season': 1,
                      },
                      {
                        'movieId': 135437,
                        'title': 'Tokyo Revengers',
                        'type': 'tvseries',
                        'releaseYear': 2021,
                        'season': 2,
                      },
                      {
                        'movieId': 135438,
                        'title': 'Tokyo Revengers',
                        'type': 'tvseries',
                        'releaseYear': 2021,
                        'season': 3,
                      },
                      {
                        'movieId': 163385,
                        'title': 'Tokyo Revengers',
                        'type': 'tvseries',
                        'releaseYear': 2021,
                        'season': 4,
                      },
                    ],
                  },
                ),
              );
              return;
            }
            if (path.endsWith('/subtitles')) {
              final movieId = options.queryParameters['movieId']?.toString() ?? '';
              requestedMovieIds.add(movieId);
              final List<Map<String, dynamic>> payload;
              if (movieId == '135438') {
                payload = [
                  {
                    'subtitleId': 3234483,
                    'language': 'indonesian',
                    'releaseInfo': ['Tokyo.Revengers.S03E01-10.DSNP.WEB'],
                    'downloadCount': 900,
                  },
                  {
                    'subtitleId': 3239048,
                    'language': 'indonesian',
                    'releaseInfo': ['Tokyo.Revengers.S03E11.Nothing.Is.Left'],
                    'downloadCount': 120,
                  },
                  {
                    'subtitleId': 3244464,
                    'language': 'indonesian',
                    'releaseInfo': ['Tokyo.Revengers.S03E12.Paradise.Lost'],
                    'downloadCount': 400,
                  },
                ];
              } else if (movieId == '163385') {
                payload = const [];
              } else {
                payload = [
                  {
                    'subtitleId': 2579572,
                    'language': 'indonesian',
                    'releaseInfo': ['Tokyo.Revengers.S01.Web-DL.Complete'],
                    'downloadCount': 2000,
                  },
                ];
              }
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {'data': payload},
                ),
              );
              return;
            }
            handler.reject(_connectionError(options));
          },
        ),
      );

      final client = SubSourceClient(
        dio: dio,
        apiKeyProvider: () async => 'test-sub-key',
      );

      // Cari S3 E11 -> wajib pilih movieId 135438 & urutkan S03E11 paling atas.
      final s3e11 = await client.searchSubtitles(
        title: 'Tokyo Revengers',
        season: 3,
        episode: 11,
        language: 'indonesian',
      );
      expect(requestedMovieIds.last, '135438');
      expect(s3e11, isNotEmpty);
      expect(s3e11.first.url, 'subsource://3239048');
      expect(s3e11.first.name, 'Tokyo.Revengers.S03E11.Nothing.Is.Left');

      // Judul ala Samehadaku "Tokyo Revengers Season 3" dgn seasonNumber=1 tetap pilih S3.
      final animeS3 = await client.searchSubtitles(
        title: 'Tokyo Revengers Season 3',
        season: 1,
        episode: 11,
        language: 'indonesian',
      );
      expect(requestedMovieIds.last, '135438');
      expect(animeS3.first.url, 'subsource://3239048');

      // Cari S4 E11 saat S4 kosong -> kembali kosong, JANGAN jatuh ke S1.
      final s4e11 = await client.searchSubtitles(
        title: 'Tokyo Revengers',
        season: 4,
        episode: 11,
        language: 'indonesian',
      );
      expect(requestedMovieIds.last, '163385');
      expect(s4e11, isEmpty);
    });

    test('extractSubtitleFromZip & cache downloadSubtitle pisahkan episode di season pack', () async {
      final packSxxExx = _buildTestZipEntries([
        ('Tokyo.Revengers.S04E01.srt', utf8.encode('ep1')),
        ('Tokyo.Revengers.S04E11.srt', utf8.encode('ep11')),
      ]);
      final pickedS04E11 = extractSubtitleFromZip(
        packSxxExx,
        season: 4,
        episode: 11,
      );
      expect(pickedS04E11, isNotNull);
      expect(pickedS04E11!.fileName, 'Tokyo.Revengers.S04E11.srt');
      expect(utf8.decode(pickedS04E11.bytes), 'ep11');

      final packNumeric = _buildTestZipEntries([
        ('01.srt', utf8.encode('num-ep1')),
        ('11.srt', utf8.encode('num-ep11')),
      ]);
      final pickedNum = extractSubtitleFromZip(
        packNumeric,
        season: 4,
        episode: 11,
      );
      expect(pickedNum, isNotNull);
      expect(pickedNum!.fileName, '11.srt');
      expect(utf8.decode(pickedNum.bytes), 'num-ep11');

      var downloadCalls = 0;
      final dio = _mockDio((options) {
        if (options.uri.path.endsWith('/subtitles/7777/download')) {
          downloadCalls++;
          return {'data': packSxxExx};
        }
        throw _connectionError(options);
      });
      final tempDir = Directory.systemTemp.createTempSync('pilem_ss_pack_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final client = SubSourceClient(
        dio: dio,
        apiKeyProvider: () async => 'test-key',
        cacheDirProvider: () async => tempDir,
      );
      const track = SubtitleTrack(
        name: 'Tokyo Revengers S04',
        url: 'subsource://7777',
        language: 'id',
        format: SubtitleFormat.srt,
      );

      final ep1 = await client.downloadSubtitle(track, season: 4, episode: 1);
      final ep11 = await client.downloadSubtitle(track, season: 4, episode: 11);
      expect(downloadCalls, 2);
      expect(ep1.localPath, endsWith('subsource_7777_s4e1.srt'));
      expect(ep11.localPath, endsWith('subsource_7777_s4e11.srt'));
      expect(File(ep1.localPath!).readAsStringSync(), 'ep1');
      expect(File(ep11.localPath!).readAsStringSync(), 'ep11');
    });
  });

  group('PusatFilmClient & integrasi katalog Indonesia', () {
    const pfListingHtml = '''
<html><body>
  <article class="movie-item">
    <a href="/movie/agak-laen-2024">
      <img data-src="https://image.tmdb.org/t/p/w500/agaklaen.jpg" alt="Poster Agak Laen" />
    </a>
    <h2><a href="https://new1.pusatfilm21info.com/movie/agak-laen-2024/">Nonton Film Agak Laen (2024) Sub Indo</a></h2>
  </article>
  <article class="movie-item">
    <a href="/movie/inception-2010">
      <img src="https://image.tmdb.org/t/p/w500/inception-pf.jpg" />
      <h3>Inception</h3>
    </a>
  </article>
</body></html>
''';

    const pfDetailsHtml = '''
<html>
<head>
  <meta property="og:image" content="https://image.tmdb.org/t/p/w780/agaklaen-og.jpg" />
</head>
<body>
  <h1>Agak Laen (2024)</h1>
  <div class="genres">
    <a href="/genre/comedy">Komedi</a>
    <a href="/genre/horror">Horor</a>
  </div>
  <div class="country">
    <a href="/country/indonesia">Indonesia</a>
  </div>
  <div class="sinopsis">Empat sekawan mengelola rumah hantu pasar malam agar laku.</div>
  <iframe src="https://kotakajaib.me/embed/ka987xyz?autoplay=true&amp;source=pusatfilm21new"></iframe>
</body>
</html>
''';

    const kotakEmbedHtmlV1 = '''
<html><body>
  <div id="player" data-token="tok-stale-111">
    <button data-p="vikingfile-1080">VikingFile 1080p</button>
    <button data-p="streamtape">Streamtape</button>
    <button data-p="hydrax">Hydrax</button>
  </div>
</body></html>
''';

    const kotakEmbedHtmlV2 = '''
<html><body>
  <div id="player" data-token="tok-fresh-222">
    <button data-p="streamtape">Streamtape</button>
    <button data-p="gdriveplayer">GDrivePlayer</button>
  </div>
</body></html>
''';

    const streamtapeHtml = '''
<html><body>
<div id="robotlink" style="display:none">placeholder</div>
<script>
document.getElementById('norobotlink').innerHTML = "//streamtape.net/get_video" + ''+ ('abcdid=decoy&token=bad').substring(2).substring(1);
document.getElementById('robotlink').innerHTML = "//streamtape.net/get_video" + ''+ ('XYZ?id=agak99&expires=999999&ip=1.2.3.4&token=st_ok_777').substring(3).substring(0);
</script>
</body></html>
''';

    test('normalizePusatFilmBaseUrl & parser listing/detail/kotakajaib/streamtape', () {
      expect(
        normalizePusatFilmBaseUrl('  pusatfilm21.example.com/  '),
        'https://pusatfilm21.example.com',
      );
      expect(normalizePusatFilmBaseUrl('   '), isNull);

      final listed = parsePusatFilmListingHtml(
        pfListingHtml,
        baseUrl: 'https://new1.pusatfilm21info.com',
      );
      expect(listed.length, 2);
      expect(listed[0].provider, 'pusatfilm21');
      expect(listed[0].subjectId, 'agak-laen-2024');
      expect(listed[0].title, 'Agak Laen (2024)');
      expect(listed[0].releaseYear, 2024);
      expect(
        listed[0].posterUrl,
        'https://image.tmdb.org/t/p/w500/agaklaen.jpg',
      );

      final parsed = parsePusatFilmDetailsHtml(
        pfDetailsHtml,
        slug: '/movie/agak-laen-2024/',
        baseUrl: 'https://new1.pusatfilm21info.com',
      );
      expect(parsed.title.title, 'Agak Laen');
      expect(parsed.title.releaseYear, 2024);
      expect(parsed.title.country, 'Indonesia');
      expect(parsed.title.genres, ['Komedi', 'Horor']);
      expect(parsed.title.overview, contains('rumah hantu'));
      expect(parsed.embedId, 'ka987xyz');

      final embed = parseKotakAjaibEmbedHtml(
        kotakEmbedHtmlV1,
        embedId: 'ka987xyz',
      );
      expect(embed.token, 'tok-stale-111');
      expect(embed.servers, ['vikingfile-1080', 'streamtape', 'hydrax']);

      final extracted = extractStreamtapeVideoUrl(streamtapeHtml);
      expect(
        extracted,
        'https://streamtape.net/get_video?id=agak99&expires=999999&ip=1.2.3.4&token=st_ok_777',
      );

      // Uji HTML SSR Next.js nyata dari PusatFilm21 (badge di dalam <a> + komentar <!-- --> di <p>).
      const nextJsListingHtml = '''
<a class="group block" href="/movie/agak-laen-menyala-pantiku-2025">
  <div>
    <img alt="Agak Laen: Menyala Pantiku!" src="https://image.tmdb.org/t/p/original/fPJ9.jpg" />
    <span>Film</span><span>web-dl</span><span>★ <!-- -->7.7</span>
  </div>
  <p class="mt-2">Agak Laen: Menyala Pantiku!<!-- --> (2025)</p>
</a>
''';
      final nextJsListed = parsePusatFilmListingHtml(
        nextJsListingHtml,
        baseUrl: 'https://new2.pusatfilm21info.com',
      );
      expect(nextJsListed.length, 1);
      expect(nextJsListed.first.subjectId, 'agak-laen-menyala-pantiku-2025');
      expect(nextJsListed.first.title, 'Agak Laen: Menyala Pantiku! (2025)');
      expect(nextJsListed.first.releaseYear, 2025);
      expect(
        nextJsListed.first.posterUrl,
        'https://image.tmdb.org/t/p/original/fPJ9.jpg',
      );

      // Uji <h1> dengan span "Nonton film sub Indo" + <img alt="Agak Laen">.
      const nextJsDetailHtml = '''
<html><body>
  <h1 class="mb-4"><span class="block">Nonton film sub Indo</span><img alt="Agak Laen" src="https://image.tmdb.org/t/p/w1280/logo.png"/></h1>
  <iframe src="https://kotakajaib.me/embed/3GmwBxlJB2pcRdA"></iframe>
</body></html>
''';
      final nextJsDetail = parsePusatFilmDetailsHtml(
        nextJsDetailHtml,
        slug: 'agak-laen-2024',
        baseUrl: 'https://new2.pusatfilm21info.com',
      );
      expect(nextJsDetail.title.title, 'Agak Laen');
      expect(nextJsDetail.embedId, '3GmwBxlJB2pcRdA');

      // Uji pola asli Streamtape saat prefix dipotong menjadi get_vid + eo...
      const splitGetVidHtml = '''
<script>
document.getElementById('robotlink').innerHTML = '//streamtape.net/get_vid'+ ('xcdeo?id=eoXQO8xyL4IY3q3&expires=1797411071&ip=ABC&token=vdtZCF3pwXy_').substring(2).substring(1);
</script>
''';
      expect(
        extractStreamtapeVideoUrl(splitGetVidHtml),
        'https://streamtape.net/get_video?id=eoXQO8xyL4IY3q3&expires=1797411071&ip=ABC&token=vdtZCF3pwXy_',
      );

      // Uji tepat pola ganda substring(3).substring(1) dari roadmap:
      const doubleSubHtml = '''
<script>
document.getElementById('robotlink').innerHTML = "//streamtape.net/get_video" + ''+ ('abcd?id=1&token=ok123').substring(3).substring(1);
</script>
''';
      expect(
        extractStreamtapeVideoUrl(doubleSubHtml),
        'https://streamtape.net/get_video?id=1&token=ok123',
      );
      expect(extractStreamtapeVideoUrl('<html>no video here</html>'), isNull);
    });

    test('baseUrlProvider dinamis, retry 403 token basi, dan tanpa cache MP4 Streamtape', () async {
      var activeDomain = 'https://mirror1.pusatfilm.example';
      var sourceCalls = 0;
      var streamtapeCalls = 0;
      final requestedUrls = <String>[];
      String? embedRefererSent;

      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final url = options.uri.toString();
            requestedUrls.add(url);

            if (options.uri.path == '/search') {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: pfListingHtml,
                ),
              );
              return;
            }
            if (options.uri.path == '/movie/agak-laen-2024') {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: pfDetailsHtml,
                ),
              );
              return;
            }
            if (options.uri.host == 'kotakajaib.me' &&
                options.uri.path == '/embed/ka987xyz') {
              embedRefererSent = options.headers['Referer']?.toString();
              final html = sourceCalls == 0 ? kotakEmbedHtmlV1 : kotakEmbedHtmlV2;
              handler.resolve(
                Response(requestOptions: options, statusCode: 200, data: html),
              );
              return;
            }
            if (options.uri.host == 'kotakajaib.me' &&
                options.uri.path == '/embed/ka987xyz/source/streamtape') {
              sourceCalls++;
              final token = options.uri.queryParameters['t'];
              if (token == 'tok-stale-111') {
                handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 403,
                    data: '{"error":"forbidden"}',
                  ),
                );
                return;
              }
              expect(token, 'tok-fresh-222');
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: jsonEncode({'u': 'https://streamtape.net/e/ka987xyz'}),
                ),
              );
              return;
            }
            if (options.uri.host == 'streamtape.net' &&
                options.uri.path == '/e/ka987xyz') {
              streamtapeCalls++;
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: streamtapeHtml,
                ),
              );
              return;
            }
            handler.reject(_connectionError(options));
          },
        ),
      );

      final client = PusatFilmClient(
        dio: dio,
        baseUrlProvider: () async => activeDomain,
      );

      final searchResults = await client.search('Agak Laen');
      expect(searchResults.length, 2);
      expect(
        requestedUrls.first,
        startsWith('https://mirror1.pusatfilm.example/search?q=Agak+Laen'),
      );

      // Ganti domain runtime tanpa rebuild client.
      activeDomain = 'https://mirror2.pusatfilm.example';
      final releases = await client.streams('agak-laen-2024');
      expect(releases.length, 1);
      expect(releases.first.provider, 'pusatfilm21');
      expect(
        embedRefererSent,
        'https://mirror2.pusatfilm.example/movie/agak-laen-2024',
      );

      // Panggil resolveRelease: harus retry 403 ke KotakAjaib 1x untuk token segar,
      // lalu mengekstrak MP4 langsung dari Streamtape.
      final resolved1 = await client.resolveRelease(releases.first);
      expect(
        resolved1.url,
        'https://streamtape.net/get_video?id=agak99&expires=999999&ip=1.2.3.4&token=st_ok_777',
      );
      expect(resolved1.headers['Referer'], 'https://streamtape.net/');
      expect(resolved1.headers['User-Agent'], pusatFilmBrowserUserAgent);
      expect(sourceCalls, 2);
      expect(streamtapeCalls, 1);

      // Panggil resolveRelease lagi: TIDAK BOLEH pakai cache Streamtape (token terikat IP).
      await client.resolveRelease(releases.first);
      expect(streamtapeCalls, 2);
    });

    test('RealCatalogService: routing film Indo ke PusatFilm21 (ganti MovieBox) & fallback aman', () async {
      final db = await _openTestDb();
      addTearDown(db.close);

      var pfStreamtapeCalls = 0;
      final pfDio = _mockDio((options) {
        if (options.uri.path == '/search' || options.uri.path == '/') {
          return {
            'data': '''
<html><body>
  <article class="movie-item">
    <a href="/movie/agak-laen-2024">
      <img src="https://image.tmdb.org/t/p/w500/agaklaen.jpg" />
      <h2>Agak Laen</h2>
    </a>
  </article>
</body></html>
''',
          };
        }
        if (options.uri.path == '/movie/agak-laen-2024') {
          return {'data': pfDetailsHtml};
        }
        if (options.uri.path == '/embed/ka987xyz') {
          return {'data': kotakEmbedHtmlV2};
        }
        if (options.uri.path == '/embed/ka987xyz/source/streamtape') {
          return {'data': jsonEncode({'u': 'https://streamtape.net/e/ka987xyz'})};
        }
        if (options.uri.host == 'streamtape.net') {
          pfStreamtapeCalls++;
          return {'data': streamtapeHtml};
        }
        throw _connectionError(options);
      });

      final mb = MovieBoxClient(
        dio: _mockDio((options) {
          if (options.uri.path.contains('visitor-login')) {
            return {
              'data': {'token': _jwt(), 'uid': '123'},
            };
          }
          if (options.uri.path.contains('search/v2')) {
            return {
              'data': {
                'results': [
                  {
                    'subjects': [
                      {
                        'subjectId': 'mb-agak',
                        'title': 'Agak Laen',
                        'subjectType': 1,
                        'releaseDate': '2024',
                        'countryName': 'Indonesia',
                      },
                      {
                        'subjectId': 'mb-siksa',
                        'title': 'Siksa Kubur',
                        'subjectType': 1,
                        'releaseDate': '2024',
                        'countryName': 'Indonesia',
                      },
                    ],
                  },
                ],
              },
            };
          }
          if (options.uri.path.contains('tab-operating')) {
            return {
              'data': {
                'items': [
                  {
                    'subjects': [
                      {
                        'subjectId': 'mb-agak',
                        'title': 'Agak Laen',
                        'subjectType': 1,
                        'releaseDate': '2024',
                        'countryName': 'Indonesia',
                      },
                    ],
                  },
                ],
              },
            };
          }
          return _movieBoxRoute(options);
        }),
      );
      final kh = FourKHdHubClient(
        dio: _mockDio((options) => {'data': _fourkSearchHtml}),
      );
      final pf = PusatFilmClient(dio: pfDio);

      final service = RealCatalogService(
        movieBox: mb,
        fourkHub: kh,
        pusatFilm: pf,
        tmdb: TmdbClient(apiKeyProvider: () async => null),
        cache: CacheRepository(db),
        db: db,
      );

      final searchResults = await service.searchTitles('agak');
      // Agak Laen dari PusatFilm21 (ganti MovieBox), Siksa Kubur fallback MovieBox Indo,
      // Inception + Breaking Bad dari 4KHDHub.
      final agak = searchResults.firstWhere((t) => t.title == 'Agak Laen');
      expect(agak.provider, 'pusatfilm21');
      expect(
        searchResults.any((t) => t.title == 'Siksa Kubur' && t.provider == 'moviebox'),
        isTrue,
      );
      expect(
        searchResults.any((t) => t.title == 'Inception' && t.provider == '4khdhub'),
        isTrue,
      );

      final browseResults = await service.browse(BrowsePreset.trending);
      expect(
        browseResults.any((t) => t.title == 'Agak Laen' && t.provider == 'pusatfilm21'),
        isTrue,
      );
      expect(
        browseResults.any((t) => t.title == 'Agak Laen' && t.provider == 'moviebox'),
        isFalse,
      );
      expect(
        browseResults.any((t) => t.title == 'Inception' && t.provider == '4khdhub'),
        isTrue,
      );

      final pfStreams = await service.getStreams('pusatfilm21', 'agak-laen-2024');
      expect(pfStreams.length, 1);
      final source1 = await service.resolvePlaybackSource(pfStreams.first);
      final source2 = await service.resolvePlaybackSource(pfStreams.first);
      expect(source1.url, startsWith('https://streamtape.net/get_video'));
      expect(source2.url, source1.url);
      expect(pfStreamtapeCalls, 2); // Tidak boleh di-cache antar Play.

      // Subtitle PusatFilm21 aman (tidak melempar ProviderException.notFound).
      final subs = await service.getSubtitles('pusatfilm21', 'agak-laen-2024', '');
      expect(subs, isEmpty);
    });
  });

  group('Hydrax (AES-256-CTR + parser + local Range proxy)', () {
    String buildMockHydraxHtml({
      required String slug,
      required int md5Id,
      required int userId,
    }) {
      final innerMedia = jsonEncode({
        'mp4': {
          'sources': [
            {
              'label': '360p',
              'res_id': 2,
              'size': 500000,
              'codec': 'h264',
              'status': true,
              'sub': 'sub360',
            },
            {
              'label': '1080p',
              'res_id': 5,
              'size': 2000000,
              'codec': 'h264',
              'status': true,
              'sub': 'sub1080',
            },
            {
              'label': '720p',
              'res_id': 4,
              'size': 1200000,
              'codec': 'h264',
              'status': true,
              'sub': 'sub720',
            },
          ],
          'domains': ['sub360.sssrr.org', 'sub720.sssrr.org', 'sub1080.sssrr.org'],
        },
      });
      final keyHex = md5Digest(utf8.encode('$userId:$slug:$md5Id'))
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      final key = Uint8List.fromList(utf8.encode(keyHex));
      final iv = Uint8List.sublistView(key, 0, 16);
      final cipherBytes = aes256CtrCrypt(
        Uint8List.fromList(utf8.encode(innerMedia)),
        key,
        iv,
      );
      final outerJson = jsonEncode({
        'slug': slug,
        'md5_id': md5Id,
        'user_id': userId,
        'media': String.fromCharCodes(cipherBytes),
      });
      final b64 = base64Encode(latin1.encode(outerJson));
      return '<html><body><script>const datas = "$b64";</script></body></html>';
    }

    test('aes256CtrCrypt round-trip & encryptHydraxChunkToken', () {
      final key = Uint8List.fromList(List.generate(32, (i) => i + 1));
      final iv = Uint8List.fromList(List.generate(16, (i) => 100 + i));
      final plain = Uint8List.fromList(
        utf8.encode('Data video MP4 Hydrax lebih dari 1 blok AES!'),
      );
      final cipher = aes256CtrCrypt(plain, key, iv);
      expect(cipher, isNot(plain));
      expect(aes256CtrCrypt(cipher, key, iv), plain);

      // Pastikan token chunk tidak mengandung '=' dan memakai kunci digit-array
      // (hasil beda dari ASCII digit).
      final tok = encryptHydraxChunkToken('/mp4/23125751/4/1523862830/2097152/0', 1523862830);
      expect(tok, isNotEmpty);
      expect(tok.contains('='), isFalse);
      final url = buildHydraxChunkUrl(
        domain: 'wx2otmghi24.sssrr.org',
        md5Id: 23125751,
        resId: 4,
        size: 1523862830,
        chunkSize: 2097152,
        part: 0,
      );
      expect(url, 'https://wx2otmghi24.sssrr.org/sora/1523862830/$tok');
    });

    test('parseHydraxEmbedHtml dekripsi Latin-1 & urutkan resolusi tertinggi dulu', () {
      final html = buildMockHydraxHtml(
        slug: 'QCjKgO5H1g',
        md5Id: 23125751,
        userId: 13733,
      );
      final info = parseHydraxEmbedHtml(html);
      expect(info, isNotNull);
      expect(info!.slug, 'QCjKgO5H1g');
      expect(info.md5Id, 23125751);
      expect(info.sources.map((s) => s.label).toList(), ['1080p', '720p', '360p']);
      expect(info.sources[0].domain, 'sub1080.sssrr.org');
      expect(info.sources[0].size, 2000000);
      expect(info.sources[1].domain, 'sub720.sssrr.org');
      expect(parseHydraxEmbedHtml('<html>invalid</html>'), isNull);
    });

    test('HydraxStreamProxy melayani HEAD & GET Range lintas batas chunk', () async {
      final fullPayload = Uint8List.fromList(
        List.generate(28, (i) => (65 + i) % 256),
      );
      final part0Url = buildHydraxChunkUrl(
        domain: 'cdn1.sssrr.org',
        md5Id: 111,
        resId: 4,
        size: 28,
        chunkSize: 16,
        part: 0,
      );
      final part1Url = buildHydraxChunkUrl(
        domain: 'cdn1.sssrr.org',
        md5Id: 111,
        resId: 4,
        size: 28,
        chunkSize: 16,
        part: 1,
      );

      final cdnDio = Dio();
      cdnDio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final u = options.uri.toString();
            if (u == part0Url) {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: fullPayload.sublist(0, 16),
                ),
              );
              return;
            }
            if (u == part1Url) {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: fullPayload.sublist(16),
                ),
              );
              return;
            }
            handler.reject(_connectionError(options));
          },
        ),
      );

      final proxy = HydraxStreamProxy(dio: cdnDio);
      addTearDown(proxy.close);

      final localUrl = await proxy.registerSession(
        const HydraxStreamSession(
          md5Id: 111,
          resId: 4,
          size: 28,
          domain: 'cdn1.sssrr.org',
          chunkSize: 16,
        ),
      );

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      final headReq = await client.openUrl('HEAD', Uri.parse(localUrl));
      final headRes = await headReq.close();
      expect(headRes.statusCode, 200);
      expect(headRes.contentLength, 28);
      expect(headRes.headers.value('accept-ranges'), 'bytes');

      final getReq = await client.openUrl('GET', Uri.parse(localUrl));
      getReq.headers.set('Range', 'bytes=10-21');
      final getRes = await getReq.close();
      expect(getRes.statusCode, 206);
      expect(getRes.headers.value('content-range'), 'bytes 10-21/28');
      final received = <int>[];
      await for (final chunk in getRes) {
        received.addAll(chunk);
      }
      expect(received, fullPayload.sublist(10, 22));
    });

    test('PusatFilmClient memprioritaskan Hydrax di atas Streamtape saat tersedia', () async {
      final hydraxHtml = buildMockHydraxHtml(
        slug: 'QCjKgO5H1g',
        md5Id: 999,
        userId: 42,
      );
      final dio = _mockDio((options) {
        if (options.uri.path == '/movie/agak-laen-2024') {
          return {
            'data':
                '<h1>Agak Laen (2024)</h1><iframe src="https://kotakajaib.me/embed/ka777"></iframe>',
          };
        }
        if (options.uri.host == 'kotakajaib.me' &&
            options.uri.path == '/embed/ka777') {
          return {
            'data':
                '<div data-token="tok-h"><button data-p="streamtape-1080"></button><button data-p="hydrax"></button></div>',
          };
        }
        if (options.uri.host == 'kotakajaib.me' &&
            options.uri.path == '/embed/ka777/source/hydrax') {
          return {
            'data': jsonEncode({'u': 'https://playhydrax.com/?v=QCjKgO5H1g'}),
          };
        }
        if (options.uri.host == 'playhydrax.com') {
          return {'data': hydraxHtml};
        }
        throw _connectionError(options);
      });

      final client = PusatFilmClient(dio: dio);
      addTearDown(client.close);

      final releases = await client.streams('agak-laen-2024');
      expect(releases.length, 3);
      expect(releases.first.filename, contains('Hydrax 1080p'));
      expect(releases.first.quality, ReleaseQuality.p1080);
      expect(releases.first.sizeBytes, 2000000);
      expect(releases.last.quality, ReleaseQuality.p480); // 360p -> p480 bucket

      final resolved = await client.resolveRelease(releases.first);
      expect(resolved.server, 'hydrax');
      expect(resolved.url, startsWith('http://127.0.0.1:'));
      expect(resolved.url, endsWith('.mp4'));
    });
  });

  group('SamehadakuClient & integrasi katalog anime', () {
    const shListingHtml = '''
<html><body>
  <article class="bs">
    <div class="bsx">
      <a href="https://samehadaku.li/anime/black-clover-2nd-season/" title="Black Clover 2nd Season">
        <div class="limit">
          <div class="typez TV">TV</div>
          <img src="https://i1.wp.com/samehadaku.li/wp-content/uploads/bc2.jpg" />
        </div>
        <div class="tt">Black Clover 2nd Season</div>
      </a>
    </div>
  </article>
  <article class="bs">
    <div class="bsx">
      <a href="https://samehadaku.li/anime/ansatsu-kyoushitsu-movie/" title="Ansatsu Kyoushitsu Movie">
        <div class="limit">
          <div class="typez Movie">Movie</div>
          <img data-src="https://i1.wp.com/samehadaku.li/wp-content/uploads/ansatsu.jpg" />
        </div>
      </a>
    </div>
  </article>
</body></html>
''';

    const shSeriesDetailHtml = '''
<html>
<head><meta property="og:image" content="https://i1.wp.com/samehadaku.li/wp-content/uploads/bc2-og.jpg" /></head>
<body>
  <div class="rating"><div class="rating-prc"><div class="rtp"><div class="rtb"><span style="width:87.2%"></span></div></div></div></div>
  <div class="infox">
    <h1 class="entry-title">Black Clover 2nd Season</h1>
    <span class="alter">Black Clover Season 2</span>
    <div class="spe">
      <span><b>Released:</b> 2026</span>
      <span><b>Type:</b> TV</span>
    </div>
    <div class="genxed">
      <a href="/genres/action/">Action</a>
      <a href="/genres/fantasy/">Fantasy</a>
    </div>
  </div>
  <div class="bixbox synp">
    <div class="entry-content" itemprop="description"><p>Asta dan Yuno melanjutkan pertarungan melawan Kerajaan Spade.</p></div>
  </div>
  <div class="eplister">
    <div class="ephead"><div class="eph-num">Ep</div><div class="eph-date">Release Date</div></div>
    <ul>
      <li><a href="https://samehadaku.li/black-clover-2nd-season-ep-2/"><div class="epl-num">2</div><div class="epl-title">Episode 2</div><div class="epl-date">December 12, 2026</div></a></li>
      <li><a href="https://samehadaku.li/black-clover-2nd-season-ep-1/"><div class="epl-num">1</div><div class="epl-title">Episode 1</div><div class="epl-date">December 5, 2026</div></a></li>
    </ul>
  </div>
</body>
</html>
''';

    const shEpisodePixelHtml = '''
<html><body>
  <div class="soraurlx"><strong>480p</strong>
    <a href="https://gofile.io/d/abc">Gofile</a>
    <a href="https://pixeldrain.com/u/pd480id">PixelDrain</a>
  </div>
  <div class="soraurlx"><strong>1080p</strong>
    <a href="https://pixeldrain.com/u/pd1080id">PixelDrain</a>
  </div>
  <div class="soraurlx"><strong>720p</strong>
    <a href="https://pixeldrain.com/u/pd720id">PixelDrain</a>
  </div>
</body></html>
''';

    final bloggerIframeEncoded = base64Encode(
      utf8.encode(
        '<iframe src="https://draft.blogger.com/video.g?token=AD6v5testToken"></iframe>',
      ),
    );
    final shEpisodeBloggerHtml = '''
<html><body>
  <select class="mirror">
    <option value="$bloggerIframeEncoded">HD 720p</option>
  </select>
</body></html>
''';

    const bloggerPageHtml = '''
<script>
var VIDEO_CONFIG = [[&quot;https://rr3---sn-demo.googlevideo.com/videoplayback?expire=9999&amp;itag=22&amp;mime=video%2Fmp4&quot;]];
</script>
''';

    test('normalizeSamehadakuBaseUrl & parser listing/detail/streams/blogger', () {
      expect(
        normalizeSamehadakuBaseUrl(' samehadaku.org/ '),
        'https://samehadaku.org',
      );
      expect(normalizeSamehadakuSlug('https://samehadaku.li/anime/black-clover-2nd-season/'), 'black-clover-2nd-season');

      final items = parseSamehadakuListingHtml(
        shListingHtml,
        baseUrl: 'https://samehadaku.li',
      );
      expect(items.length, 2);
      expect(items[0].provider, 'samehadaku');
      expect(items[0].mediaType, MediaType.series);
      expect(items[0].genres, ['Anime']);
      expect(items[1].mediaType, MediaType.movie);

      final parsed = parseSamehadakuDetailsHtml(
        shSeriesDetailHtml,
        slug: 'black-clover-2nd-season',
        baseUrl: 'https://samehadaku.li',
      );
      expect(parsed.details.title.title, 'Black Clover 2nd Season');
      expect(parsed.details.title.originalTitle, 'Black Clover Season 2');
      expect(parsed.details.title.releaseYear, 2026);
      expect(parsed.details.title.imdbRating, 8.72);
      expect(parsed.details.title.genres, ['Anime', 'Action', 'Fantasy']);
      expect(parsed.details.seasons.length, 1);
      // Harus diurutkan ascending (1, lalu 2).
      expect(parsed.episodeLinks.map((e) => e.number).toList(), [1, 2]);
      expect(
        parsed.details.seasons.first.episodes.map((e) => e.number).toList(),
        [1, 2],
      );

      final pdReleases = parseSamehadakuEpisodeStreamsHtml(
        shEpisodePixelHtml,
        title: 'Black Clover 2nd Season',
        seasonNumber: 1,
        episodeNumber: 2,
      );
      expect(pdReleases.length, 3);
      expect(pdReleases[0].quality, ReleaseQuality.p1080);
      expect(
        pdReleases[0].mirrors.first.resolverUrl,
        'https://pixeldrain.com/api/file/pd1080id',
      );
      expect(pdReleases[0].mirrors.first.isDirect, isTrue);

      final blReleases = parseSamehadakuEpisodeStreamsHtml(
        shEpisodeBloggerHtml,
        title: 'Black Clover 2nd Season',
        seasonNumber: 1,
        episodeNumber: 1,
      );
      expect(blReleases.length, 1);
      expect(blReleases.first.quality, ReleaseQuality.p720);
      expect(
        blReleases.first.mirrors.first.resolverUrl,
        startsWith('samehadaku-blogger://'),
      );

      expect(
        extractBloggerVideoUrl(bloggerPageHtml),
        'https://rr3---sn-demo.googlevideo.com/videoplayback?expire=9999&itag=22&mime=video%2Fmp4',
      );
    });

    test('SamehadakuClient search, streams, PixelDrain & Blogger resolve, dan domain dinamis', () async {
      var activeDomain = 'https://mirror1.samehadaku.example';
      final requestedUrls = <String>[];

      final client = SamehadakuClient(
        baseUrlProvider: () async => activeDomain,
        dio: _mockDio((options) {
          requestedUrls.add(options.uri.toString());
          if (options.uri.queryParameters['s'] == 'black clover') {
            return {'data': shListingHtml};
          }
          if (options.uri.path == '/anime/black-clover-2nd-season/') {
            return {'data': shSeriesDetailHtml};
          }
          if (options.uri.path == '/black-clover-2nd-season-ep-2/') {
            return {'data': shEpisodePixelHtml};
          }
          if (options.uri.path == '/black-clover-2nd-season-ep-1/') {
            return {'data': shEpisodeBloggerHtml};
          }
          if (options.uri.host == 'draft.blogger.com') {
            return {'data': bloggerPageHtml};
          }
          throw _connectionError(options);
        }),
      );

      final res = await client.search('black clover');
      expect(res.length, 2);
      expect(
        requestedUrls.first,
        startsWith('https://mirror1.samehadaku.example/?s=black+clover'),
      );

      activeDomain = 'https://mirror2.samehadaku.example';
      final ep2Releases = await client.streams(
        'black-clover-2nd-season',
        season: 1,
        episode: 2,
      );
      final pdResolved = await client.resolveRelease(ep2Releases.first);
      expect(pdResolved.url, 'https://pixeldrain.com/api/file/pd1080id');

      final ep1Releases = await client.streams(
        'black-clover-2nd-season',
        season: 1,
        episode: 1,
      );
      final blResolved = await client.resolveRelease(ep1Releases.first);
      expect(
        blResolved.url,
        contains('googlevideo.com/videoplayback'),
      );
    });

    test('RealCatalogService merutekan anime ke Samehadaku (tanpa duplikat 4KHDHub)', () async {
      final db = await _openTestDb();
      addTearDown(db.close);

      final mb = MovieBoxClient(
        dio: _mockDio((options) {
          if (options.uri.path.contains('visitor-login')) {
            return {'data': {'token': _jwt(), 'uid': '123'}};
          }
          if (options.uri.path.contains('search/v2')) {
            return {
              'data': {
                'results': [
                  {
                    'subjects': [
                      {
                        'subjectId': 'mb-bc',
                        'title': 'Black Clover 2nd Season',
                        'subjectType': 2,
                        'releaseDate': '2026',
                        'countryName': 'Japan',
                      },
                    ],
                  },
                ],
              },
            };
          }
          return _movieBoxRoute(options);
        }),
      );
      final kh = FourKHdHubClient(
        dio: _mockDio((options) => {'data': _fourkSearchHtml}),
      );
      final pf = PusatFilmClient(
        dio: _mockDio((options) {
          if (options.uri.path == '/search') {
            return {'data': '<html><body></body></html>'};
          }
          throw _connectionError(options);
        }),
      );
      addTearDown(pf.close);
      final sh = SamehadakuClient(
        dio: _mockDio((options) {
          if (options.uri.queryParameters.containsKey('s')) {
            return {'data': shListingHtml};
          }
          if (options.uri.path == '/anime/black-clover-2nd-season/') {
            return {'data': shSeriesDetailHtml};
          }
          if (options.uri.path == '/black-clover-2nd-season-ep-2/') {
            return {'data': shEpisodePixelHtml};
          }
          throw _connectionError(options);
        }),
      );

      final service = RealCatalogService(
        movieBox: mb,
        fourkHub: kh,
        pusatFilm: pf,
        samehadaku: sh,
        tmdb: TmdbClient(apiKeyProvider: () async => null),
        cache: CacheRepository(db),
        db: db,
      );

      final results = await service.searchTitles('black clover');
      final bc = results.where((t) => t.title == 'Black Clover 2nd Season').toList();
      expect(bc.length, 1);
      expect(bc.first.provider, 'samehadaku');
      // Film luar non-anime (Inception) tetap memakai 4KHDHub.
      expect(
        results.any((t) => t.title == 'Inception' && t.provider == '4khdhub'),
        isTrue,
      );

      final shStreams = await service.getStreams(
        'samehadaku',
        'black-clover-2nd-season',
        season: 1,
        episode: 2,
      );
      final pb = await service.resolvePlaybackSource(shStreams.first);
      expect(pb.url, 'https://pixeldrain.com/api/file/pd1080id');
      expect(
        await service.getSubtitles('samehadaku', 'black-clover-2nd-season', ''),
        isEmpty,
      );
    });

    test('browse() mendeduplikasi panggilan paralel lintas preset menjadi 1 fetch per provider', () async {
      var pfBrowseCalls = 0;
      var khBrowseCalls = 0;
      final pf = PusatFilmClient(
        baseUrl: 'https://new2.pusatfilm21info.com',
        dio: _mockDio((options) {
          pfBrowseCalls++;
          return {'data': _pfDedupHtml};
        }),
      );
      final kh = FourKHdHubClient(
        dio: _mockDio((options) {
          khBrowseCalls++;
          return {'data': _fourkSearchHtml};
        }),
      );
      final mb = MovieBoxClient(
        dio: _mockDio((options) => throw _connectionError(options)),
      );
      final db = await _openTestDb();
      addTearDown(db.close);
      await (db.update(db.providers)
            ..where((t) => t.providerKey.isIn(['samehadaku', 'moviebox'])))
          .write(const ProvidersCompanion(enabled: Value(false)));

      final service = RealCatalogService(
        movieBox: mb,
        fourkHub: kh,
        pusatFilm: pf,
        tmdb: TmdbClient(apiKeyProvider: () async => null),
        cache: CacheRepository(db),
        db: db,
      );

      final all = await Future.wait([
        service.browse(BrowsePreset.trending),
        service.browse(BrowsePreset.latestReleases),
        service.browse(BrowsePreset.topRatedSeries),
      ]);
      expect(pfBrowseCalls, 1);
      expect(khBrowseCalls, 1);
      expect(all[0], isNotEmpty);
      expect(all[1], isNotEmpty);
      expect(all[2].every((t) => t.mediaType == MediaType.series), isTrue);
    });

    test('listingTimeout membatasi keterlambatan provider lambat tanpa memblokir hasil cepat', () async {
      final fastKh = FourKHdHubClient(
        dio: _mockDio((options) => {'data': _fourkSearchHtml}),
      );
      final slowMbDio = Dio();
      slowMbDio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            await Future<void>.delayed(const Duration(milliseconds: 500));
            handler.reject(_connectionError(options));
          },
        ),
      );
      final mb = MovieBoxClient(dio: slowMbDio);
      final db = await _openTestDb();
      addTearDown(db.close);
      await (db.update(db.providers)
            ..where((t) => t.providerKey.isIn(['pusatfilm21', 'samehadaku'])))
          .write(const ProvidersCompanion(enabled: Value(false)));

      final service = RealCatalogService(
        movieBox: mb,
        fourkHub: fastKh,
        tmdb: TmdbClient(apiKeyProvider: () async => null),
        cache: CacheRepository(db),
        db: db,
        providerTimeout: const Duration(seconds: 5),
        listingTimeout: const Duration(milliseconds: 80),
      );

      final sw = Stopwatch()..start();
      final results = await service.searchTitles('Inception');
      sw.stop();

      expect(results, isNotEmpty);
      expect(sw.elapsedMilliseconds, lessThan(400));
    });
  });
}

const String _pfDedupHtml = '''
<html><body>
  <article class="movie-item">
    <a href="/movie/agak-laen-2024">
      <img src="https://image.tmdb.org/t/p/w500/agaklaen.jpg" />
      <h3>Agak Laen (2024)</h3>
    </a>
  </article>
</body></html>
''';

Uint8List _buildTestZipEntries(List<(String fileName, List<int> content)> items) {
  final localHeaders = BytesBuilder();
  final centralDirectory = BytesBuilder();
  void writeU16(BytesBuilder b, int v) {
    final bd = ByteData(2)..setUint16(0, v, Endian.little);
    b.add(bd.buffer.asUint8List());
  }

  void writeU32(BytesBuilder b, int v) {
    final bd = ByteData(4)..setUint32(0, v, Endian.little);
    b.add(bd.buffer.asUint8List());
  }

  for (final (fileName, content) in items) {
    final nameBytes = utf8.encode(fileName);
    final raw = Uint8List.fromList(content);
    final payload = Uint8List.fromList(ZLibEncoder(raw: true).convert(raw));
    final localOffset = localHeaders.length;

    writeU32(localHeaders, 0x04034b50);
    writeU16(localHeaders, 20);
    writeU16(localHeaders, 0);
    writeU16(localHeaders, 8);
    writeU16(localHeaders, 0);
    writeU16(localHeaders, 0);
    writeU32(localHeaders, 0);
    writeU32(localHeaders, payload.length);
    writeU32(localHeaders, raw.length);
    writeU16(localHeaders, nameBytes.length);
    writeU16(localHeaders, 0);
    localHeaders.add(nameBytes);
    localHeaders.add(payload);

    writeU32(centralDirectory, 0x02014b50);
    writeU16(centralDirectory, 20);
    writeU16(centralDirectory, 20);
    writeU16(centralDirectory, 0);
    writeU16(centralDirectory, 8);
    writeU16(centralDirectory, 0);
    writeU16(centralDirectory, 0);
    writeU32(centralDirectory, 0);
    writeU32(centralDirectory, payload.length);
    writeU32(centralDirectory, raw.length);
    writeU16(centralDirectory, nameBytes.length);
    writeU16(centralDirectory, 0);
    writeU16(centralDirectory, 0);
    writeU16(centralDirectory, 0);
    writeU16(centralDirectory, 0);
    writeU32(centralDirectory, 0);
    writeU32(centralDirectory, localOffset);
    centralDirectory.add(nameBytes);
  }

  final cdOffset = localHeaders.length;
  final eocd = BytesBuilder();
  writeU32(eocd, 0x06054b50);
  writeU16(eocd, 0);
  writeU16(eocd, 0);
  writeU16(eocd, items.length);
  writeU16(eocd, items.length);
  writeU32(eocd, centralDirectory.length);
  writeU32(eocd, cdOffset);
  writeU16(eocd, 0);

  return Uint8List.fromList([
    ...localHeaders.toBytes(),
    ...centralDirectory.toBytes(),
    ...eocd.toBytes(),
  ]);
}

Uint8List _buildTestZip({
  required String fileName,
  required Uint8List content,
  required bool deflate,
}) {
  final nameBytes = utf8.encode(fileName);
  final payload = deflate
      ? Uint8List.fromList(ZLibEncoder(raw: true).convert(content))
      : content;
  final method = deflate ? 8 : 0;

  final localHeader = BytesBuilder();
  void writeU16(BytesBuilder b, int v) {
    final bd = ByteData(2)..setUint16(0, v, Endian.little);
    b.add(bd.buffer.asUint8List());
  }

  void writeU32(BytesBuilder b, int v) {
    final bd = ByteData(4)..setUint32(0, v, Endian.little);
    b.add(bd.buffer.asUint8List());
  }

  writeU32(localHeader, 0x04034b50);
  writeU16(localHeader, 20);
  writeU16(localHeader, 0);
  writeU16(localHeader, method);
  writeU16(localHeader, 0);
  writeU16(localHeader, 0);
  writeU32(localHeader, 0);
  writeU32(localHeader, payload.length);
  writeU32(localHeader, content.length);
  writeU16(localHeader, nameBytes.length);
  writeU16(localHeader, 0);
  localHeader.add(nameBytes);
  localHeader.add(payload);

  final cdOffset = localHeader.length;
  final cd = BytesBuilder();
  writeU32(cd, 0x02014b50);
  writeU16(cd, 20);
  writeU16(cd, 20);
  writeU16(cd, 0);
  writeU16(cd, method);
  writeU16(cd, 0);
  writeU16(cd, 0);
  writeU32(cd, 0);
  writeU32(cd, payload.length);
  writeU32(cd, content.length);
  writeU16(cd, nameBytes.length);
  writeU16(cd, 0);
  writeU16(cd, 0);
  writeU16(cd, 0);
  writeU16(cd, 0);
  writeU32(cd, 0);
  writeU32(cd, 0);
  cd.add(nameBytes);

  final eocd = BytesBuilder();
  writeU32(eocd, 0x06054b50);
  writeU16(eocd, 0);
  writeU16(eocd, 0);
  writeU16(eocd, 1);
  writeU16(eocd, 1);
  writeU32(eocd, cd.length);
  writeU32(eocd, cdOffset);
  writeU16(eocd, 0);

  return Uint8List.fromList([
    ...localHeader.toBytes(),
    ...cd.toBytes(),
    ...eocd.toBytes(),
  ]);
}
