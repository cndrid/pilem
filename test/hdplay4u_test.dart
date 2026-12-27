import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pilem/models/catalog.dart';
import 'package:pilem/services/hdplay4u_client.dart';

const _secret =
    'f7329be5140bfa12d1865b74cb5b39a310bf83344e86a977dce89065d549f926';

/// Bangun blob tersegel sintetis dengan algoritma yang sama seperti situs.
Map<String, dynamic> _seal(List<dynamic> patches, {int n = 42}) {
  const s = '0123456789abcdef';
  final c = sha256.convert(utf8.encode('$s$n')).toString();
  final key = sha256.convert(utf8.encode('$s:$n:$_secret')).bytes;
  final plain = utf8.encode(jsonEncode(patches));
  final cipher = List<int>.filled(plain.length, 0);
  for (var offset = 0; offset < plain.length; offset += 32) {
    final blockIndex = offset ~/ 32;
    final counter = [
      (blockIndex >> 24) & 0xff,
      (blockIndex >> 16) & 0xff,
      (blockIndex >> 8) & 0xff,
      blockIndex & 0xff,
    ];
    final keystream = sha256.convert([...key, ...counter]).bytes;
    for (var i = 0; i < 32 && offset + i < plain.length; i++) {
      cipher[offset + i] = plain[offset + i] ^ keystream[i];
    }
  }
  return {'v': 2, 's': s, 'c': c, 'm': 150000, 'b': base64Encode(cipher)};
}

String _sealValue(String url, String sealKey) {
  final seal = utf8.encode(sealKey);
  final raw = utf8.encode(url);
  final xored = List<int>.generate(
    raw.length,
    (i) => raw[i] ^ seal[i % seal.length],
  );
  return 'pa!~${base64UrlEncode(xored).replaceAll('=', '')}';
}

void main() {
  group('HdPlay4u unseal', () {
    test('lapis 1: proof-of-work + XOR membuka daftar patch', () {
      final patches = [
        [
          ['p', 'streams', 0, 'm3u8_url'],
          'https://cdn.example.com/master.m3u8',
        ],
        [
          ['p', 'rv'],
          ['a.example', 'b.example'],
        ],
      ];
      final k = _seal(patches);
      final opened = unsealHdPlay4uPatches({
        's': k['s'],
        'c': k['c'],
        'm': k['m'],
        'b': k['b'],
        'secret': _secret,
      });
      expect(opened.length, 2);
      expect(opened[0][1], 'https://cdn.example.com/master.m3u8');
    });

    test('lapis 2: pa!~ dibuka dengan seal key, nilai polos utuh', () {
      const seal = 'pa4u-stream-seal-v1';
      const url = 'https://motoko.vip/range/token.css';
      expect(unsealHdPlay4uValue(_sealValue(url, seal), seal), url);
      expect(unsealHdPlay4uValue(url, seal), url);
    });

    test('patch diterapkan ke __PA_PLAY__ termasuk unseal URL', () {
      const seal = 'pa4u-stream-seal-v1';
      final play = <String, dynamic>{
        'streams': [
          {'m3u8_url': ''},
        ],
      };
      applyHdPlay4uPatches(
        [
          [
            ['p', 'streams', 0, 'm3u8_url'],
            _sealValue('https://cdn.example.com/x.m3u8', seal),
          ],
        ],
        play: play,
        sealKey: seal,
      );
      expect(
        (play['streams'] as List).first['m3u8_url'],
        'https://cdn.example.com/x.m3u8',
      );
    });
  });

  group('HdPlay4u parsing', () {
    test('item API pencarian dipetakan ke Title', () {
      final title = hdPlay4uTitleFromItem({
        'imdb': 'tt4154756',
        'title': 'Avengers: Infinity War',
        'year': '2018',
        'media_type': 'movie',
        'poster': 'https://img.example.com/p.jpg',
        'backdrop': 'https://img.example.com/b.jpg',
        'runtime_minutes': 149,
        'quality': '1080p',
        'tmdb_id': 299536,
        'genres': ['Action', 'Adventure'],
      });
      expect(title, isNotNull);
      expect(title!.provider, 'hdplay4u');
      expect(title.subjectId, 'tt4154756');
      expect(title.mediaType, MediaType.movie);
      expect(title.releaseYear, 2018);
      expect(title.durationSeconds, 149 * 60);
      expect(title.genres, ['Action', 'Adventure']);
    });

    test('__PA_SERIES__ diparse jadi season/episode terurut', () {
      final seasons = parseHdPlay4uSeasons({
        'seasons': {
          '2': {
            'episodes': {
              '1': {'number': 1, 'title': 'S2E1', 'has': 1},
            },
          },
          '1': {
            'episodes': {
              '2': {'number': 2, 'title': 'S1E2', 'has': 1, 'runtime': 45},
              '1': {'number': 1, 'title': 'S1E1', 'has': 1},
              '3': {'number': 3, 'title': 'Belum ada', 'has': 0},
            },
          },
        },
      });
      expect(seasons.map((s) => s.number), [1, 2]);
      expect(seasons.first.episodes.map((e) => e.number), [1, 2]);
      expect(seasons.first.episodes.last.durationSeconds, 45 * 60);
    });

    test('extractWindowJson membaca objek bersarang dengan string', () {
      const html =
          '<script>window.__PA_PLAY__ = {"a":{"b":"}bukan akhir"},"c":1};'
          'window.__PA_SEAL_KEY__ = "x";</script>';
      final play = extractWindowJson(html, '__PA_PLAY__');
      expect(play?['c'], 1);
      expect((play?['a'] as Map)['b'], '}bukan akhir');
    });
  });

  group('HdPlay4uClient (mock HTTP)', () {
    Dio mockDio(Map<String, Object?> Function(RequestOptions) route) {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final result = route(options);
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: result['data'],
              ),
            );
          },
        ),
      );
      return dio;
    }

    test('search + resolveRelease end-to-end dengan segel sintetis', () async {
      const m3u8 = 'https://cdn.example.com/master.m3u8';
      final k = _seal([
        [
          ['p', 'streams', 0, 'm3u8_url'],
          _sealValue(m3u8, 'pa4u-stream-seal-v1'),
        ],
      ]);
      final playJson = jsonEncode({
        'item': {
          'imdb_id': 'tt4154756',
          'title': 'Avengers: Infinity War',
          'release_date': '2018-04-25',
        },
        'streams': [
          {
            'm3u8_url': '',
            'qualities': [
              {'slug': '480p', 'height': 480},
              {'slug': '720p', 'height': 720},
              {'slug': '1080p', 'height': 1080},
            ],
          },
        ],
        'k': k,
      });
      final client = HdPlay4uClient(
        dio: mockDio((options) {
          if (options.uri.path.contains('search.php')) {
            return {
              'data':
                  '{"items":[{"imdb":"tt4154756","title":"Avengers: Infinity War",'
                  '"year":"2018","media_type":"movie"}]}',
            };
          }
          return {
            'data':
                '<script>window.__PA_SEAL_KEY__ = "pa4u-stream-seal-v1";'
                'window.__PA_PLAY__ = $playJson;</script>',
          };
        }),
      );

      final results = await client.search('avengers');
      expect(results.single.provider, 'hdplay4u');

      final releases = await client.releases('tt4154756');
      expect(
        releases.map((r) => r.quality),
        [ReleaseQuality.p1080, ReleaseQuality.p720, ReleaseQuality.p480],
      );

      final resolved = await client.resolveRelease(releases.first);
      // Pemutaran lewat proxy loopback agar segmen ikut ber-Referer.
      expect(resolved.url, startsWith('http://127.0.0.1:'));
      expect(resolved.url, contains('/hls/'));
      expect(resolved.headers['Referer'], 'https://hdplay4u.net/');
      expect(resolved.headers['User-Agent'], hdPlay4uBrowserUserAgent);
      // Unduhan memakai URL langsung.
      final direct = await client.resolveRelease(
        releases.first,
        forDownload: true,
      );
      expect(direct.url, m3u8);
      await client.close();
    });
  });
}
