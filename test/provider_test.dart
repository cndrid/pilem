// Tes unit provider nyata Pilem M0 (MovieBox + 4KHDHub + TMDB +
// RealCatalogService).
//
// Semua HTTP dipalsukan lewat interceptor dio kustom — tes TIDAK
// memanggil jaringan nyata.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pilem/data/app_database.dart';
import 'package:pilem/data/repositories.dart';
import 'package:pilem/models/catalog.dart';
import 'package:pilem/services/fourkhdhub_client.dart';
import 'package:pilem/services/moviebox_client.dart';
import 'package:pilem/services/moviebox_signing.dart';
import 'package:pilem/services/provider_helpers.dart';
import 'package:pilem/services/real_catalog_service.dart';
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

  group('Batas kedaluwarsa token dari signCookie', () {
    String policyCookie(int epochSeconds) {
      final policyJson =
          '{"Statement":[{"Resource":"https://sacdn.example.com/dash/12345_0_0_1080_h265_518/*","Condition":{"DateLessThan":{"AWS:EpochTime":$epochSeconds}}}]}';
      final b64 = base64.encode(utf8.encode(policyJson));
      return 'CloudFront-Policy=$b64;CloudFront-Signature=abc;CloudFront-Key-Pair-Id=K123;';
    }

    test('CloudFront-Policy saja -> DateLessThan', () {
      expect(cloudFrontExpiryMs(policyCookie(1788879894)), 1788879894 * 1000);
      expect(signCookieExpiryMs(policyCookie(1788879894)), 1788879894 * 1000);
      expect(edgeCacheCookieExpiryMs(policyCookie(1788879894)), isNull);
    });

    test('Edge-Cache-Cookie saja -> t=', () {
      const dashCookie =
          'Edge-Cache-Cookie=urlprefix=aHR0cHM6Ly9zYmNkbjMuaGFrdW5heW1hdGF0YS5jb20vZGFzaC8zMjY0NzcyNTg4MzMzMTU3NDI0XzBfMF8xMDgwX2gyNjVfNTYwLw:sign=f1a522f7bf4c548c981ad6efa88925ad:t=1789908742';
      expect(edgeCacheCookieExpiryMs(dashCookie), 1789908742 * 1000);
      expect(signCookieExpiryMs(dashCookie), 1789908742 * 1000);
      expect(cloudFrontExpiryMs(dashCookie), isNull);
    });

    test('keduanya ada -> yang paling awal menang', () {
      final policyLebihAwal =
          '${policyCookie(1788879894)}Edge-Cache-Cookie=urlprefix=xxx:sign=yyy:t=1789908742';
      expect(signCookieExpiryMs(policyLebihAwal), 1788879894 * 1000);

      final edgeLebihAwal =
          '${policyCookie(1789908742)}Edge-Cache-Cookie=urlprefix=xxx:sign=yyy:t=1788879894';
      expect(signCookieExpiryMs(edgeLebihAwal), 1788879894 * 1000);
    });

    test('tidak ada expiry -> null', () {
      expect(signCookieExpiryMs(''), isNull);
      expect(signCookieExpiryMs('CloudFront-Signature=abc;'), isNull);
      expect(
        edgeCacheCookieExpiryMs('Edge-Cache-Cookie=urlprefix=xxx:sign=yyy'),
        isNull,
      );
      expect(signCookieExpiryMs('CloudFront-Policy=invalid!!'), isNull);
    });

    test('t= bukan angka diabaikan', () {
      expect(
        edgeCacheCookieExpiryMs(
          'Edge-Cache-Cookie=urlprefix=xxx:sign=yyy:t=abc',
        ),
        isNull,
      );
      expect(
        signCookieExpiryMs(
          'Edge-Cache-Cookie=urlprefix=xxx:sign=yyy:t=abc',
        ),
        isNull,
      );
    });
  });

  group('CDN tidak-dibatasi + deteksi pratinjau (VIP/mirror)', () {
    String cfCookie(String resource) {
      final policy = jsonEncode({
        'Statement': [
          {
            'Resource': resource,
            'Condition': {
              'DateLessThan': {'AWS:EpochTime': 1788879894},
            },
          },
        ],
      });
      return 'CloudFront-Policy=${base64.encode(utf8.encode(policy))};'
          'CloudFront-Signature=abc;';
    }

    String edgeCookie(String prefix) {
      return 'Edge-Cache-Cookie=urlprefix='
          '${base64Url.encode(utf8.encode(prefix))}:t=1788879894;';
    }

    test('playInfoManifestHost: CloudFront-Policy → host Resource', () {
      expect(
        playInfoManifestHost({
          'streams': [
            {
              'signCookie': cfCookie(
                'https://sacdn.hakunaymatata.com/dash/1_0_0_1080_h265_1/*',
              ),
            },
          ],
        }),
        'sacdn.hakunaymatata.com',
      );
    });

    test('playInfoManifestHost: Edge-Cache urlprefix → host prefix', () {
      expect(
        playInfoManifestHost({
          'data': {
            'streams': [
              {
                'signCookie': edgeCookie(
                  'https://edge.example.com/dash/1_0_0_1080_h265_1/',
                ),
              },
            ],
          },
        }),
        'edge.example.com',
      );
    });

    test('playInfoManifestHost: tanpa cookie → null', () {
      expect(playInfoManifestHost({'streams': []}), isNull);
      expect(
        playInfoManifestHost({
          'streams': [
            {'url': 'https://cdn.example.com/film.mp4'},
          ],
        }),
        isNull,
      );
    });

    test('isUnpacedDashHost: hanya sacdn.hakunaymatata.com', () {
      expect(isUnpacedDashHost('sacdn.hakunaymatata.com'), isTrue);
      expect(isUnpacedDashHost('sacdn.example.com'), isFalse);
      expect(isUnpacedDashHost('edge.example.com'), isFalse);
      expect(isUnpacedDashHost(null), isFalse);
    });

    test('isPreviewStreamUrl: hanya path /preview/', () {
      expect(
        isPreviewStreamUrl('https://cdn.example.com/preview/film.mp4'),
        isTrue,
      );
      expect(
        isPreviewStreamUrl('https://cdn.example.com/film.mp4'),
        isFalse,
      );
      expect(
        isPreviewStreamUrl('https://cdn.example.com/low/film.mp4'),
        isFalse,
      );
      expect(isPreviewStreamUrl(''), isFalse);
    });

    test('isPreviewDuration: < 80% durasi judul = pratinjau', () {
      expect(
        isPreviewDuration(streamSeconds: 900, titleSeconds: 6600),
        isTrue,
      );
      expect(
        isPreviewDuration(streamSeconds: 6600, titleSeconds: 6600),
        isFalse,
      );
      expect(
        isPreviewDuration(streamSeconds: 6000, titleSeconds: 6600),
        isFalse,
      );
      expect(
        isPreviewDuration(streamSeconds: null, titleSeconds: 6600),
        isFalse,
      );
      expect(
        isPreviewDuration(streamSeconds: 900, titleSeconds: null),
        isFalse,
      );
    });

    test('parseDurationSeconds: angka = detik, string = menit', () {
      expect(parseDurationSeconds(6600), 6600);
      expect(parseDurationSeconds('110'), 6600);
      expect(parseDurationSeconds('110m'), 6600);
      expect(parseDurationSeconds('0'), isNull);
      expect(parseDurationSeconds('0m'), isNull);
      expect(parseDurationSeconds(''), isNull);
      expect(parseDurationSeconds(null), isNull);
    });

    test('releaseToJson/fromJson: durationSeconds + isPreview', () {
      const release = Release(
        provider: 'moviebox',
        filename: 'Dune 1080p hevc',
        quality: ReleaseQuality.p1080,
        codec: 'hevc',
        sizeBytes: 312000000,
        isDash: true,
        resourceId: '9999',
        expiresAt: 1788879894000,
        durationSeconds: 900,
        isPreview: true,
        mirrors: [],
      );
      final restored = releaseFromJson(releaseToJson(release));
      expect(restored.durationSeconds, 900);
      expect(restored.isPreview, isTrue);
      expect(restored.filename, 'Dune 1080p hevc');
      // Cache lama tanpa field baru → default aman.
      final legacy = releaseFromJson({
        'provider': 'moviebox',
        'filename': 'Lama',
        'quality': '1080p',
        'mirrors': [],
      });
      expect(legacy.durationSeconds, isNull);
      expect(legacy.isPreview, isFalse);
    });
  });

  group('MovieBoxClient (mock HTTP)', () {
    String cfCookie(String resource) {
      final policy = jsonEncode({
        'Statement': [
          {
            'Resource': resource,
            'Condition': {
              'DateLessThan': {'AWS:EpochTime': 1788879894},
            },
          },
        ],
      });
      return 'CloudFront-Policy=${base64.encode(utf8.encode(policy))};'
          'CloudFront-Signature=abc;';
    }

    String edgeCookie(String prefix) {
      return 'Edge-Cache-Cookie=urlprefix='
          '${base64Url.encode(utf8.encode(prefix))}:t=1788879894;';
    }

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

    test('streams: gabung 3 sumber, urut resolusi, DASH dari cookie', () async {
      final client = MovieBoxClient(dio: _mockDio(_movieBoxRoute));
      final releases = await client.streams('123');
      // Detektor 2 + play-info 3 + resource 1 = 6 rilis.
      expect(releases.length, 6);
      expect(releases.first.quality, ReleaseQuality.p1080);
      final dash = releases.where((r) => r.isDash).toList();
      expect(dash.length, 3);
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
      // Rilis resource MP4 hanya bawa User-Agent.
      final mp4 = releases.firstWhere(
        (r) => r.filename.startsWith('Dune.2021'),
      );
      expect(mp4.isDash, isFalse);
      expect(mp4.mirrors.first.headers.containsKey('Cookie'), isFalse);
    });

    test('streams: play-info diminta dengan isVip=true', () async {
      final playInfoUris = <Uri>[];
      final dio = _mockDio((options) {
        if (options.uri.path.contains('play-info')) {
          playInfoUris.add(options.uri);
        }
        return _movieBoxRoute(options);
      });
      final client = MovieBoxClient(dio: dio);
      await client.streams('123');
      await client.streams('123', season: 1, episode: 2);
      expect(playInfoUris, isNotEmpty);
      for (final uri in playInfoUris) {
        expect(uri.queryParameters['isVip'], 'true');
      }
    });

    test('streams: play-info Edge-Cache dibalapkan ke host unpaced', () async {
      final dio = _mockDio((options) {
        final path = options.uri.path;
        if (path.contains('visitor-login')) {
          return {
            'data': {'token': _jwt(), 'uid': '123'},
          };
        }
        if (path.contains('play-info')) {
          // Host pertama (api6) mengembalikan Edge-Cache (pratinjau);
          // api5 mengembalikan CloudFront di CDN tidak-dibatasi.
          final unpaced = options.uri.host == 'api5.aoneroom.com';
          final cookie = unpaced
              ? cfCookie(
                  'https://sacdn.hakunaymatata.com/dash/12345_0_0_1080_h265_518/*',
                )
              : edgeCookie(
                  'https://edge.example.com/dash/12345_0_0_1080_h265_518/',
                );
          return {
            'data': {
              'title': 'Dune',
              'displayResolutions': '1080',
              'streams': [
                {
                  'id': '9999',
                  'format': 'MP4',
                  'codecName': 'hevc',
                  'size': '1500000000',
                  'resolutions': '1080',
                  'url': 'https://macdn.aoneroom.com/other/x.mp4',
                  'signCookie': cookie,
                },
              ],
            },
          };
        }
        return _movieBoxRoute(options);
      });
      final client = MovieBoxClient(dio: dio);
      final releases = await client.streams('123');
      final dash = releases.firstWhere((r) => r.isDash);
      expect(
        dash.mirrors.first.resolverUrl,
        'https://sacdn.hakunaymatata.com/dash/12345_0_0_1080_h265_518/index.mpd',
      );
    });

    test('streams: balapan tanpa host unpaced → pakai respons pertama',
        () async {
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
              'title': 'Dune',
              'displayResolutions': '1080',
              'streams': [
                {
                  'id': '9999',
                  'format': 'MP4',
                  'codecName': 'hevc',
                  'size': '1500000000',
                  'resolutions': '1080',
                  'url': 'https://macdn.aoneroom.com/other/x.mp4',
                  'signCookie': edgeCookie(
                    'https://edge.example.com/dash/12345_0_0_1080_h265_518/',
                  ),
                },
              ],
            },
          };
        }
        return _movieBoxRoute(options);
      });
      final client = MovieBoxClient(dio: dio);
      final releases = await client.streams('123');
      final dash = releases.firstWhere((r) => r.isDash);
      expect(
        dash.mirrors.first.resolverUrl,
        'https://edge.example.com/dash/12345_0_0_1080_h265_518/index.mpd',
      );
    });

    test('streams: pratinjau 1080p kalah dari mirror full 720p', () async {
      final dio = _mockDio((options) {
        final path = options.uri.path;
        if (path.contains('visitor-login')) {
          return {
            'data': {'token': _jwt(), 'uid': '123'},
          };
        }
        if (path.contains('/subject-api/get')) {
          return {
            'data': {
              'title': 'Dune',
              'duration': 6600,
              'resourceDetectors': [],
            },
          };
        }
        if (path.contains('play-info')) {
          return {
            'data': {
              'title': 'Dune',
              'displayResolutions': '1080,720',
              'streams': [
                {
                  'id': 'p1',
                  'format': 'MP4',
                  'codecName': 'hevc',
                  'size': '312000000',
                  'resolutions': '1080',
                  'duration': 900,
                  'url': 'https://cdn.example.com/film.mp4',
                  'signCookie': cfCookie(
                    'https://sacdn.example.com/dash/12345_0_0_1080_h265_518/*',
                  ),
                },
                {
                  'id': 'p2',
                  'format': 'MP4',
                  'codecName': 'hevc',
                  'size': '200000000',
                  'resolutions': '720',
                  'url': 'https://cdn.example.com/preview/film720.mp4',
                  'signCookie': cfCookie(
                    'https://sacdn.example.com/dash/12345_0_0_720_h265_518/*',
                  ),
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
        return _movieBoxRoute(options);
      });
      final client = MovieBoxClient(dio: dio);
      final releases = await client.streams('123');
      expect(releases.length, 3);
      // Default = mirror full 720p, bukan pratinjau 1080p.
      expect(releases.first.filename, 'Dune.2021.720p.WEB-DL.x264');
      expect(releases.first.isPreview, isFalse);
      expect(releases.first.isDash, isFalse);
      // Kedua stream play-info ditandai pratinjau (durasi + URL /preview/).
      final previews = releases.where((r) => r.isPreview).toList();
      expect(previews.length, 2);
      expect(
        previews.map((r) => r.quality).toSet(),
        {ReleaseQuality.p1080, ReleaseQuality.p720},
      );
      final preview1080 = previews.firstWhere(
        (r) => r.quality == ReleaseQuality.p1080,
      );
      expect(preview1080.durationSeconds, 900);
      // Pratinjau tetap ada di daftar (bisa dipilih manual), tapi di belakang.
      expect(releases.indexOf(preview1080), greaterThan(0));
      expect(releases.last.isPreview, isTrue);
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

    test('dedup failover per (provider, subjectId)', () async {
      final mb = MovieBoxClient(dio: _mockDio(_movieBoxRoute));
      final kh = FourKHdHubClient(
        dio: _mockDio((options) => {'data': _fourkSearchHtml}),
      );
      final service = serviceWith(movieBox: mb, fourkHub: kh);
      final results = await service.searchTitles('inception');
      // 2 dari MovieBox + 2 dari 4KHDHub = 4 entri berbeda.
      expect(results.length, 4);
      final keys = results
          .map((t) => '${t.provider}|${t.subjectId}')
          .toSet();
      expect(keys.length, 4);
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
      // login + detail + play-info + balapan 5 host + resource. Balapan
      // jalan karena fixture memakai manifest sacdn.example.com, bukan
      // CDN tidak-dibatasi (sacdn.hakunaymatata.com).
      expect(afterFirst, 9);

      final second = await service.getStreams('moviebox', '123');
      expect(second.length, first.length);
      expect(requests, afterFirst); // Tidak ada request baru.

      final refreshed = await service.refreshStreams('moviebox', '123');
      expect(refreshed.length, first.length);
      expect(requests, greaterThan(afterFirst)); // Lewati cache.
    });

    test('browse hanya dari MovieBox; preset mengurutkan sisi client',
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
                        'title': 'Film A',
                        'subjectType': 1,
                        'releaseDate': '2020',
                      },
                      {
                        'subjectId': '2',
                        'title': 'Serial B',
                        'subjectType': 2,
                        'releaseDate': '2022',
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
      expect(trending.length, 2);
      final seriesOnly = await service.browse(BrowsePreset.topRatedSeries);
      expect(seriesOnly.length, 1);
      expect(seriesOnly.first.mediaType, MediaType.series);
    });
  });
}
