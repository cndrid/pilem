// Tes unit provider nyata Pilem M0 (MovieBox + HDPlay4u + TMDB +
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
import 'package:pilem/services/hdplay4u_client.dart';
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
          final headersMap = result['headers'] as Map<String, List<String>>?;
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
          handler.reject(DioException(requestOptions: options, error: e));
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

const String _hdPlay4uSearchJson =
    '{"items":[{"imdb":"tt1375666","title":"Inception","year":"2010",'
    '"media_type":"movie","poster":"https://img.example.com/inception.jpg",'
    '"quality":"1080p"},{"imdb":"tt0903747","title":"Breaking Bad",'
    '"year":"2008","media_type":"series",'
    '"poster":"https://img.example.com/bb.jpg","quality":"1080p"}]}';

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
            'url': 'https://macdn.aoneroom.com/other/2026/10/10/80da52722ee7de7a4303290af6783424.mp4',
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
            'resourceLink': 'https://source.example/Inception-480P-h265',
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
      expect(md5Hex(utf8.encode('abc')), '900150983cd24fb0d6963f7d28e17f72');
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
      expect(
        cleanMovieboxTitle('[Dub] [1080p] Solo Leveling'),
        'Solo Leveling',
      );
      expect(cleanMovieboxTitle('Inception (2010)'), 'Inception (2010)');
      expect(cleanMovieboxTitle("Movie Name (Director's Cut)"), 'Movie Name');
      expect(cleanMovieboxTitle('Dune [2021]'), 'Dune');
      expect(cleanMovieboxTitle('Movie - Hindi Dub'), 'Movie');
      expect(cleanMovieboxTitle('Breaking Bad S01'), 'Breaking Bad');
      expect(cleanMovieboxTitle('Dark Season 2'), 'Dark');
      expect(cleanMovieboxTitle('Interstellar_1080P'), 'Interstellar');
      expect(cleanMovieboxTitle('Interstellar'), 'Interstellar');
    });

    test('bersihkan penanda season/episode + subtitle + kualitas', () {
      expect(
        cleanDisplayTitle('VisionQuest S01 - EP01 No Strings'),
        'VisionQuest',
      );
      expect(
        cleanDisplayTitle('Dexter: Resurrection S01 - EP01 A Beating Heart...'),
        'Dexter: Resurrection',
      );
      expect(
        cleanDisplayTitle('Dexter: Resurrection S01E01'),
        'Dexter: Resurrection',
      );
      expect(cleanDisplayTitle('Wednesday Season 1 Episode 1'), 'Wednesday');
      expect(
        cleanDisplayTitle('#Zombie Sagashitemasu Episode 1 Subtitle Indonesia'),
        'Zombie Sagashitemasu',
      );
      expect(cleanDisplayTitle('Judul Film Sub Indo'), 'Judul Film');
      expect(cleanDisplayTitle('Judul Film 1080p WEB-DL'), 'Judul Film');
      expect(cleanDisplayTitle('Judul Film [720p] HDRip'), 'Judul Film');
      expect(cleanDisplayTitle('Serial Bagus EP12'), 'Serial Bagus');
      expect(cleanDisplayTitle('Serial Bagus E12'), 'Serial Bagus');
    });

    test('judul sah berangka/titik dua tidak diubah', () {
      expect(cleanDisplayTitle('Dexter: Resurrection'), 'Dexter: Resurrection');
      expect(cleanDisplayTitle('1917'), '1917');
      expect(cleanDisplayTitle('Se7en'), 'Se7en');
      expect(cleanDisplayTitle('Blade Runner 2049'), 'Blade Runner 2049');
      expect(cleanDisplayTitle('The End'), 'The End');
    });

    test('kueri subtitle bersih tanpa tahun kurung', () {
      expect(
        subtitleSearchQuery('VisionQuest S01 - EP01 No Strings'),
        'VisionQuest',
      );
      expect(subtitleSearchQuery('Inception (2010)'), 'Inception');
      expect(
        subtitleSearchQuery(
          '#Zombie Sagashitemasu Episode 1 Subtitle Indonesia',
        ),
        'Zombie Sagashitemasu',
      );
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
      expect(
        resolveDashManifestFromPolicy('CloudFront-Policy=invalid!!'),
        isNull,
      );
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

    test(
      'browse & detail: ekstrak backdropUrl, rating, dan genre string',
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
      },
    );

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

    test('streams: gabung 3 sumber, non-DASH dulu lalu DASH, urut resolusi', () async {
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
                  'url': 'https://macdn.aoneroom.com/other/2026/09/01/9a0461bc39da389663bf3dbb17091d3f.mp4',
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
      final tmdb = TmdbClient(dio: dio, apiKeyProvider: () async => null);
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
          provider: 'hdplay4u',
          subjectId: '/movie/x',
          mediaType: MediaType.movie,
          title: 'Dune',
        ),
      );
      final enriched = await tmdb.enrich(details);
      expect(enriched.details.title.title, 'Dune');
    });

    test('enrichTitleImages: poster/backdrop TMDB diprioritaskan', () async {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'results': [
                    {
                      'id': 42,
                      'release_date': '2026-01-01',
                      'poster_path': '/poster.jpg',
                      'backdrop_path': '/backdrop.jpg',
                    },
                  ],
                },
              ),
            );
          },
        ),
      );
      final tmdb = TmdbClient(
        dio: dio,
        apiKeyProvider: () async => 'kunci-uji',
      );
      const title = Title(
        provider: 'pusatfilm21',
        subjectId: 'x',
        mediaType: MediaType.movie,
        title: 'Harusnya Horror',
        releaseYear: 2026,
        posterUrl: 'https://provider.example/poster-rusak.jpg',
      );
      final enriched = await tmdb.enrichTitleImages(title);
      expect(enriched.posterUrl, 'https://image.tmdb.org/t/p/w500/poster.jpg');
      expect(
        enriched.backdropUrl,
        'https://image.tmdb.org/t/p/w1280/backdrop.jpg',
      );
      expect(enriched.provider, 'pusatfilm21');
    });

    test(
      'enrichTitleImages tanpa kunci: gambar provider dipertahankan',
      () async {
        final tmdb = TmdbClient(apiKeyProvider: () async => null);
        const title = Title(
          provider: 'samehadaku',
          subjectId: 'y',
          mediaType: MediaType.series,
          title: 'Anime Contoh',
          posterUrl: 'https://provider.example/p.jpg',
        );
        final enriched = await tmdb.enrichTitleImages(title);
        expect(enriched.posterUrl, 'https://provider.example/p.jpg');
        expect(enriched.backdropUrl, isNull);
      },
    );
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
      required HdPlay4uClient hdPlay4u,
    }) {
      return RealCatalogService(
        movieBox: movieBox,
        hdPlay4u: hdPlay4u,
        tmdb: TmdbClient(apiKeyProvider: () async => null),
        cache: CacheRepository(db),
        db: db,
      );
    }

    test('failover: MovieBox gagal → hasil HDPlay4u tetap dipakai', () async {
      final failingMb = MovieBoxClient(
        dio: _mockDio((options) => throw _connectionError(options)),
      );
      final kh = HdPlay4uClient(
        dio: _mockDio((options) => {'data': _hdPlay4uSearchJson}),
      );
      final service = serviceWith(movieBox: failingMb, hdPlay4u: kh);
      final results = await service.searchTitles('inception');
      expect(results.length, 2);
      expect(results.every((t) => t.provider == 'hdplay4u'), isTrue);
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
          provider: 'hdplay4u',
          filename: 'Film 4K Remux',
          quality: ReleaseQuality.fourK,
          sizeBytes: 20 * 1024 * 1024 * 1024,
        ),
        const Release(
          provider: 'hdplay4u',
          filename: 'Film 1080p Berat',
          quality: ReleaseQuality.p1080,
          sizeBytes: 8 * 1024 * 1024 * 1024,
        ),
        const Release(
          provider: 'hdplay4u',
          filename: 'Film 1080p Ringan',
          quality: ReleaseQuality.p1080,
          sizeBytes: 2 * 1024 * 1024 * 1024,
        ),
        const Release(
          provider: 'hdplay4u',
          filename: 'Film 720p',
          quality: ReleaseQuality.p720,
          sizeBytes: 1 * 1024 * 1024 * 1024,
        ),
      ];
      // Default HDPlay4u 720p agar stream cepat mulai; 1080p manual.
      expect(pickPreferredRelease(khReleases)?.filename, 'Film 720p');
      expect(
        pickPreferredRelease([khReleases.first, khReleases[1]])?.quality,
        ReleaseQuality.p1080,
      );

      final sortedSubs = sortSubtitlesPreferIndonesian(const [
        SubtitleTrack(name: 'Spanish', url: 'https://s/es.srt', language: 'es'),
        SubtitleTrack(name: 'English', url: 'https://s/en.srt', language: 'en'),
        SubtitleTrack(
          name: 'Indonesian',
          url: 'https://s/id.srt',
          language: 'id',
        ),
      ]);
      expect(sortedSubs.map((s) => s.language).toList(), ['id', 'en', 'es']);
    });

    test('pencarian terpadu: film Indonesia dari MovieBox, film luar dari HDPlay4u, fallback MovieBox', () async {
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
      final kh = HdPlay4uClient(
        dio: _mockDio((options) => {'data': _hdPlay4uSearchJson}),
      );
      final service = serviceWith(movieBox: mb, hdPlay4u: kh);
      final results = await service.searchTitles('film');
      // 1 Indo (MovieBox) + 2 Luar (HDPlay4u, didedup terhadap MovieBox) + 1 fallback MovieBox.
      // Urutan akhir menurut relevansi terhadap query 'film': judul yang
      // mengandung kata 'film' paling atas, sisanya urutan gabungan provider.
      expect(results.length, 4);
      expect(results[0].title, 'Rare Foreign Film');
      expect(results[0].provider, 'moviebox');
      expect(results[1].title, 'Agak Laen');
      expect(results[1].provider, 'moviebox');
      expect(results[2].title, 'Inception');
      expect(results[2].provider, 'hdplay4u');
      expect(results[3].title, 'Breaking Bad');
      expect(results[3].provider, 'hdplay4u');
    });

    test('kedua provider gagal → ProviderException ramah', () async {
      final failingMb = MovieBoxClient(
        dio: _mockDio((options) => throw _connectionError(options)),
      );
      final failingKh = HdPlay4uClient(
        dio: _mockDio((options) => throw _connectionError(options)),
      );
      final service = serviceWith(movieBox: failingMb, hdPlay4u: failingKh);
      await expectLater(
        service.searchTitles('inception'),
        throwsA(isA<ProviderException>()),
      );
    });

    test(
      'TTL cache stream: panggilan kedua dari cache, refresh memanggil ulang',
      () async {
        var requests = 0;
        final mb = MovieBoxClient(
          dio: _mockDio((options) {
            requests++;
            return _movieBoxRoute(options);
          }),
        );
        final kh = HdPlay4uClient(
          dio: _mockDio((options) => {'data': _hdPlay4uSearchJson}),
        );
        final service = serviceWith(movieBox: mb, hdPlay4u: kh);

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
      },
    );

    test('browse terpadu: gabungkan film Indonesia MovieBox + rilisan luar HDPlay4u', () async {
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
      final kh = HdPlay4uClient(
        dio: _mockDio((options) => {'data': _hdPlay4uSearchJson}),
      );
      final service = serviceWith(movieBox: mb, hdPlay4u: kh);
      final trending = await service.browse(BrowsePreset.trending);
      // Pengabdi Setan 2 (MovieBox Indo) + Inception & Breaking Bad (HDPlay4u).
      expect(trending.length, 3);
      expect(
        trending.any(
          (t) => t.title == 'Pengabdi Setan 2' && t.provider == 'moviebox',
        ),
        isTrue,
      );
      expect(
        trending.any((t) => t.title == 'Inception' && t.provider == 'hdplay4u'),
        isTrue,
      );
      expect(
        trending.any(
          (t) => t.title == 'Breaking Bad' && t.provider == 'hdplay4u',
        ),
        isTrue,
      );
      final seriesOnly = await service.browse(BrowsePreset.topRatedSeries);
      expect(seriesOnly.length, 1);
      expect(seriesOnly.first.mediaType, MediaType.series);
    });

    test('getSubtitles HDPlay4u mengambil subtitle Indonesia dari MovieBox (gagal tetap aman)', () async {
      final mb = MovieBoxClient(dio: _mockDio(_movieBoxRoute));
      final kh = HdPlay4uClient(
        dio: _mockDio((options) => {'data': _hdPlay4uSearchJson}),
      );
      final service = serviceWith(movieBox: mb, hdPlay4u: kh);
      final subs = await service.getSubtitles(
        'hdplay4u',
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
      final fallbackService = serviceWith(movieBox: failingMb, hdPlay4u: kh);
      final emptySubs = await fallbackService.getSubtitles(
        'hdplay4u',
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

    test(
      'SubSourceClient tanpa API key tetap mencari lewat perantara Pilem',
      () async {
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
      },
    );

    test(
      'SubSourceClient kueri memakai judul bersih, season dari episode',
      () async {
        String? capturedQuery;
        final client = SubSourceClient(
          dio: _mockDio((options) {
            if (options.uri.path.contains('/movies/search')) {
              capturedQuery = options.queryParameters['q']?.toString();
            }
            return {};
          }),
          apiKeyProvider: () async => '',
        );
        await client.searchSubtitles(
          title: 'VisionQuest S01 - EP01 No Strings',
          season: 1,
          episode: 6,
          language: 'indonesian',
        );
        expect(capturedQuery, 'VisionQuest');
      },
    );

    test(
      'SubSourceClient + RealCatalogService fallback unduh & ekstrak .zip',
      () async {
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
        final kh = HdPlay4uClient(
          dio: _mockDio((options) => {'data': _hdPlay4uSearchJson}),
        );
        final service = RealCatalogService(
          movieBox: failingMb,
          hdPlay4u: kh,
          tmdb: TmdbClient(apiKeyProvider: () async => null),
          subSource: subSource,
          cache: CacheRepository(db),
          db: db,
        );

        final subs = await service.getSubtitles(
          'hdplay4u',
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
      },
    );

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
              final lang =
                  options.queryParameters['language']?.toString() ?? '';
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
        hdPlay4u: HdPlay4uClient(
          dio: _mockDio((options) => {'data': _hdPlay4uSearchJson}),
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
              final movieId =
                  options.queryParameters['movieId']?.toString() ?? '';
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

    test(
      'normalizePusatFilmBaseUrl & parser listing/detail/kotakajaib/streamtape',
      () {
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
      },
    );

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
              final html = sourceCalls == 0
                  ? kotakEmbedHtmlV1
                  : kotakEmbedHtmlV2;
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
          return {
            'data': jsonEncode({'u': 'https://streamtape.net/e/ka987xyz'}),
          };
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
      final kh = HdPlay4uClient(
        dio: _mockDio((options) => {'data': _hdPlay4uSearchJson}),
      );
      final pf = PusatFilmClient(dio: pfDio);

      final service = RealCatalogService(
        movieBox: mb,
        hdPlay4u: kh,
        pusatFilm: pf,
        tmdb: TmdbClient(apiKeyProvider: () async => null),
        cache: CacheRepository(db),
        db: db,
      );

      final searchResults = await service.searchTitles('agak');
      // Agak Laen dari PusatFilm21 (ganti MovieBox), Siksa Kubur fallback MovieBox Indo,
      // Inception + Breaking Bad dari HDPlay4u.
      final agak = searchResults.firstWhere((t) => t.title == 'Agak Laen');
      expect(agak.provider, 'pusatfilm21');
      expect(
        searchResults.any(
          (t) => t.title == 'Siksa Kubur' && t.provider == 'moviebox',
        ),
        isTrue,
      );
      expect(
        searchResults.any(
          (t) => t.title == 'Inception' && t.provider == 'hdplay4u',
        ),
        isTrue,
      );

      final browseResults = await service.browse(BrowsePreset.trending);
      expect(
        browseResults.any(
          (t) => t.title == 'Agak Laen' && t.provider == 'pusatfilm21',
        ),
        isTrue,
      );
      expect(
        browseResults.any(
          (t) => t.title == 'Agak Laen' && t.provider == 'moviebox',
        ),
        isFalse,
      );
      expect(
        browseResults.any(
          (t) => t.title == 'Inception' && t.provider == 'hdplay4u',
        ),
        isTrue,
      );

      final pfStreams = await service.getStreams(
        'pusatfilm21',
        'agak-laen-2024',
      );
      expect(pfStreams.length, 1);
      final source1 = await service.resolvePlaybackSource(pfStreams.first);
      final source2 = await service.resolvePlaybackSource(pfStreams.first);
      expect(source1.url, startsWith('https://streamtape.net/get_video'));
      expect(source2.url, source1.url);
      expect(pfStreamtapeCalls, 2); // Tidak boleh di-cache antar Play.

      // Subtitle PusatFilm21 aman (tidak melempar ProviderException.notFound).
      final subs = await service.getSubtitles(
        'pusatfilm21',
        'agak-laen-2024',
        '',
      );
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
          'domains': [
            'sub360.sssrr.org',
            'sub720.sssrr.org',
            'sub1080.sssrr.org',
          ],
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
      final tok = encryptHydraxChunkToken(
        '/mp4/23125751/4/1523862830/2097152/0',
        1523862830,
      );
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

    test(
      'parseHydraxEmbedHtml dekripsi Latin-1 & urutkan resolusi tertinggi dulu',
      () {
        final html = buildMockHydraxHtml(
          slug: 'QCjKgO5H1g',
          md5Id: 23125751,
          userId: 13733,
        );
        final info = parseHydraxEmbedHtml(html);
        expect(info, isNotNull);
        expect(info!.slug, 'QCjKgO5H1g');
        expect(info.md5Id, 23125751);
        expect(info.sources.map((s) => s.label).toList(), [
          '1080p',
          '720p',
          '360p',
        ]);
        expect(info.sources[0].domain, 'sub1080.sssrr.org');
        expect(info.sources[0].size, 2000000);
        expect(info.sources[1].domain, 'sub720.sssrr.org');
        expect(parseHydraxEmbedHtml('<html>invalid</html>'), isNull);
      },
    );

    test(
      'HydraxStreamProxy melayani HEAD & GET Range lintas batas chunk',
      () async {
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
      },
    );

    test(
      'HydraxStreamProxy mengalirkan ResponseBody & sliding-window prefetch lintas 4 chunk',
      () async {
        const chunkSize = 16;
        final fullPayload = Uint8List.fromList(
          List.generate(60, (i) => (33 + i) % 256),
        );
        final hits = <int, int>{};
        final partUrls = <String, int>{
          for (var p = 0; p < 4; p++)
            buildHydraxChunkUrl(
              domain: 'cdn1.sssrr.org',
              md5Id: 222,
              resId: 7,
              size: fullPayload.length,
              chunkSize: chunkSize,
              part: p,
            ): p,
        };

        final cdnDio = Dio();
        cdnDio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              final part = partUrls[options.uri.toString()];
              if (part == null) {
                handler.reject(_connectionError(options));
                return;
              }
              hits[part] = (hits[part] ?? 0) + 1;
              final start = part * chunkSize;
              final end = (start + chunkSize).clamp(0, fullPayload.length);
              final bytes = fullPayload.sublist(start, end);
              if (options.responseType == ResponseType.stream) {
                final mid = bytes.length ~/ 2;
                handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 200,
                    data: ResponseBody(
                      Stream<Uint8List>.fromIterable([
                        bytes.sublist(0, mid),
                        bytes.sublist(mid),
                      ]),
                      200,
                    ),
                  ),
                );
              } else {
                handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 200,
                    data: bytes,
                  ),
                );
              }
            },
          ),
        );

        final proxy = HydraxStreamProxy(dio: cdnDio);
        addTearDown(proxy.close);

        final localUrl = await proxy.registerSession(
          HydraxStreamSession(
            md5Id: 222,
            resId: 7,
            size: fullPayload.length,
            domain: 'cdn1.sssrr.org',
            chunkSize: chunkSize,
          ),
        );

        final client = HttpClient();
        addTearDown(() => client.close(force: true));

        final req = await client.openUrl('GET', Uri.parse(localUrl));
        req.headers.set('Range', 'bytes=0-');
        final res = await req.close();
        expect(res.statusCode, 206);
        final received = <int>[];
        await for (final chunk in res) {
          received.addAll(chunk);
        }
        expect(received, fullPayload);
        // Setiap chunk (0..3) hanya diambil tepat 1x (deduplikasi + cache).
        for (var p = 0; p < 4; p++) {
          expect(hits[p], 1);
        }
      },
    );

    test(
      'PusatFilmClient memprioritaskan Hydrax di atas Streamtape saat tersedia',
      () async {
        final hydraxHtml = buildMockHydraxHtml(
          slug: 'QCjKgO5H1g',
          md5Id: 999,
          userId: 42,
        );
        final dio = _mockDio((options) {
          if (options.uri.path == '/movie/agak-laen-2024') {
            return {
              'data': '<h1>Agak Laen (2024)</h1><iframe src="https://kotakajaib.me/embed/ka777"></iframe>',
            };
          }
          if (options.uri.host == 'kotakajaib.me' &&
              options.uri.path == '/embed/ka777') {
            return {
              'data': '<div data-token="tok-h"><button data-p="streamtape-1080"></button><button data-p="hydrax"></button></div>',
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
        expect(
          releases.last.quality,
          ReleaseQuality.p480,
        ); // 360p -> p480 bucket

        final resolved = await client.resolveRelease(releases.first);
        expect(resolved.server, 'hydrax');
        expect(resolved.url, startsWith('http://127.0.0.1:'));
        expect(resolved.url, endsWith('.mp4'));
      },
    );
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
    final shEpisodeBloggerHtml =
        '''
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

    test(
      'normalizeSamehadakuBaseUrl & parser listing/detail/streams/blogger',
      () {
        expect(
          normalizeSamehadakuBaseUrl(' samehadaku.org/ '),
          'https://samehadaku.org',
        );
        expect(
          normalizeSamehadakuSlug(
            'https://samehadaku.li/anime/black-clover-2nd-season/',
          ),
          'black-clover-2nd-season',
        );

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
      },
    );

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
      expect(blResolved.url, contains('googlevideo.com/videoplayback'));
    });

    test('RealCatalogService merutekan anime ke Samehadaku (tanpa duplikat HDPlay4u)', () async {
      final db = await _openTestDb();
      addTearDown(db.close);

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
      final kh = HdPlay4uClient(
        dio: _mockDio((options) => {'data': _hdPlay4uSearchJson}),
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
        hdPlay4u: kh,
        pusatFilm: pf,
        samehadaku: sh,
        tmdb: TmdbClient(apiKeyProvider: () async => null),
        cache: CacheRepository(db),
        db: db,
      );

      final results = await service.searchTitles('black clover');
      final bc = results
          .where((t) => t.title == 'Black Clover 2nd Season')
          .toList();
      expect(bc.length, 1);
      expect(bc.first.provider, 'samehadaku');
      // Film luar non-anime (Inception) tetap memakai HDPlay4u.
      expect(
        results.any((t) => t.title == 'Inception' && t.provider == 'hdplay4u'),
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
      final kh = HdPlay4uClient(
        dio: _mockDio((options) {
          khBrowseCalls++;
          return {'data': _hdPlay4uSearchJson};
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
        hdPlay4u: kh,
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
      final fastKh = HdPlay4uClient(
        dio: _mockDio((options) => {'data': _hdPlay4uSearchJson}),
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
        hdPlay4u: fastKh,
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

Uint8List _buildTestZipEntries(
  List<(String fileName, List<int> content)> items,
) {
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
