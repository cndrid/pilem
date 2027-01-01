import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pilem/models/catalog.dart';
import 'package:pilem/services/hls_referer_proxy.dart';
import 'package:pilem/services/provider_helpers.dart';

void main() {
  group('rewriteHlsPlaylist', () {
    String proxify(Uri uri) => 'http://127.0.0.1:9/hls/1${uri.path}';

    test('master: varian, audio, subtitle, iframe ditulis ulang', () {
      const master = '#EXTM3U\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="English",'
          'LANGUAGE="en",URI="/range/audio-en.css"\n'
          '#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Indonesia",'
          'URI="subs/id.m3u8"\n'
          '#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=50000,URI="iframes.m3u8"\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=1400000,RESOLUTION=1280x538\n'
          '/range/variant720.html\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1910x804\n'
          'https://cdn2.example.com/range/variant1080.html\n';
      final out = rewriteHlsPlaylist(
        master,
        Uri.parse('https://motoko.vip/range/master.css'),
        proxify,
      );
      expect(out, contains('URI="http://127.0.0.1:9/hls/1/range/audio-en.css"'));
      expect(out, contains('URI="http://127.0.0.1:9/hls/1/range/subs/id.m3u8"'));
      expect(out, contains('URI="http://127.0.0.1:9/hls/1/range/iframes.m3u8"'));
      expect(out, contains('\nhttp://127.0.0.1:9/hls/1/range/variant720.html\n'));
      expect(
        out,
        contains('\nhttp://127.0.0.1:9/hls/1/range/variant1080.html\n'),
      );
      expect(out, isNot(contains('motoko.vip')));
      expect(out, isNot(contains('cdn2.example.com')));
    });

    test('varian: segmen relatif/absolut, KEY, MAP; data: dibiarkan', () {
      const variant = '#EXTM3U\n'
          '#EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x1234\n'
          '#EXT-X-MAP:URI="init.mp4"\n'
          '#EXTINF:4.0,\n'
          'seg1.jpg\n'
          '#EXTINF:4.0,\n'
          '/range/seg2.js\n'
          '#EXTINF:4.0,\n'
          'data:text/plain;base64,AAAA\n'
          '#EXT-X-ENDLIST\n';
      final out = rewriteHlsPlaylist(
        variant,
        Uri.parse('https://motoko.vip/range/variant.html'),
        proxify,
      );
      expect(out, contains('URI="http://127.0.0.1:9/hls/1/range/key.bin"'));
      expect(out, contains('URI="http://127.0.0.1:9/hls/1/range/init.mp4"'));
      expect(out, contains('\nhttp://127.0.0.1:9/hls/1/range/seg1.jpg\n'));
      expect(out, contains('\nhttp://127.0.0.1:9/hls/1/range/seg2.js\n'));
      expect(out, contains('data:text/plain;base64,AAAA'));
    });
  });

  group('HlsRefererProxy (upstream mock)', () {
    late HttpServer upstream;
    late HlsRefererProxy proxy;
    final seenReferers = <String?>[];
    final seenRanges = <String?>[];
    final seenAcceptEncodings = <String?>[];

    setUp(() async {
      seenReferers.clear();
      seenRanges.clear();
      seenAcceptEncodings.clear();
      upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        seenReferers.add(req.headers.value('referer'));
        seenRanges.add(req.headers.value('range'));
        seenAcceptEncodings.add(req.headers.value('accept-encoding'));
        final res = req.response;
        // Tiru CDN HDPlay4u: tanpa Referer situs -> 302 ke google.com.
        if (req.headers.value('referer') != 'https://hdplay4u.net/') {
          res.statusCode = HttpStatus.found;
          res.headers.set('location', 'https://www.google.com/');
          await res.close();
          return;
        }
        switch (req.uri.path) {
          case '/range/master.css':
            res.write('#EXTM3U\n'
                '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="English",'
                'URI="/range/audio.css"\n'
                '#EXT-X-STREAM-INF:BANDWIDTH=1400000\n'
                '/range/variant.html\n');
          case '/range/variant.html':
          case '/range/audio.css':
            res.write('#EXTM3U\n#EXTINF:4.0,\n/range/seg1.jpg\n'
                '#EXT-X-ENDLIST\n');
          case '/range/seg1.jpg':
            final bytes = List<int>.generate(1000, (i) => i % 251);
            final range = req.headers.value('range');
            if (range == 'bytes=100-199') {
              res.statusCode = HttpStatus.partialContent;
              res.headers.set('content-range', 'bytes 100-199/1000');
              res.add(bytes.sublist(100, 200));
            } else {
              res.add(bytes);
            }
          case '/range/sub.css':
            // Tiru CDN Cloudflare: WebVTT ber-ekstensi palsu tanpa Content-Length.
            res.headers.contentType = ContentType('text', 'css');
            res.write('WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHalo\n');
          case '/range/err416.css':
            res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            final errBody = utf8.encode('Range Not Satisfiable');
            res.contentLength = errBody.length;
            res.add(errBody);
          default:
            res.statusCode = HttpStatus.notFound;
        }
        await res.close();
      });
      proxy = HlsRefererProxy();
    });

    tearDown(() async {
      await proxy.close();
      await upstream.close(force: true);
    });

    Future<String> fetchText(String url) async {
      final client = HttpClient();
      try {
        final req = await client.getUrl(Uri.parse(url));
        final res = await req.close();
        expect(res.statusCode, 200);
        return await res.transform(utf8.decoder).join();
      } finally {
        client.close(force: true);
      }
    }

    test('master -> varian -> segmen tanpa Referer dari klien', () async {
      final masterUrl = await proxy.register(
        'http://127.0.0.1:${upstream.port}/range/master.css',
        headers: const {
          'Referer': 'https://hdplay4u.net/',
          'User-Agent': 'Mozilla/5.0',
        },
      );
      expect(masterUrl, startsWith('http://127.0.0.1:'));
      expect(masterUrl, contains('/hls/'));

      final master = await fetchText(masterUrl);
      expect(master, isNot(contains('/range/variant.html\n')));
      final variantUrl = master
          .split('\n')
          .firstWhere((l) => l.startsWith('http://127.0.0.1:'));
      final audioUrl = RegExp(r'URI="([^"]+)"').firstMatch(master)!.group(1)!;

      final variant = await fetchText(variantUrl);
      final segmentUrl = variant
          .split('\n')
          .firstWhere((l) => l.startsWith('http://127.0.0.1:'));
      await fetchText(audioUrl);

      final client = HttpClient();
      try {
        final req = await client.getUrl(Uri.parse(segmentUrl));
        final res = await req.close();
        expect(res.statusCode, 200);
        expect(res.headers.contentType?.mimeType, 'video/mp2t');
        final bytes = await res.fold<List<int>>([], (a, b) => a..addAll(b));
        expect(bytes.length, 1000);

        // Range diteruskan ke upstream.
        final rangeReq = await client.getUrl(Uri.parse(segmentUrl));
        rangeReq.headers.set('range', 'bytes=100-199');
        final rangeRes = await rangeReq.close();
        expect(rangeRes.statusCode, HttpStatus.partialContent);
        expect(
          rangeRes.headers.value('content-range'),
          'bytes 100-199/1000',
        );
        final rangeBytes = await rangeRes.fold<List<int>>(
          [],
          (a, b) => a..addAll(b),
        );
        expect(rangeBytes.length, 100);
      } finally {
        client.close(force: true);
      }

      // Semua permintaan upstream membawa Referer wajib.
      expect(seenReferers, isNotEmpty);
      expect(seenReferers.every((r) => r == 'https://hdplay4u.net/'), isTrue);
      expect(seenRanges, contains('bytes=100-199'));
    });

    test('playlist dengan Range: bytes=0- (gaya FFmpeg/mpv) tetap ditulis ulang 200 OK', () async {
      final masterUrl = await proxy.register(
        'http://127.0.0.1:${upstream.port}/range/master.css',
        headers: const {
          'Referer': 'https://hdplay4u.net/',
          'User-Agent': 'Mozilla/5.0',
        },
      );
      final client = HttpClient();
      try {
        final req = await client.getUrl(Uri.parse(masterUrl));
        req.headers.set('range', 'bytes=0-');
        final res = await req.close();
        expect(res.statusCode, HttpStatus.ok);
        expect(res.headers.contentType?.mimeType, 'application/vnd.apple.mpegurl');
        expect(res.headers.value('content-range'), isNull);
        final master = await res.transform(utf8.decoder).join();
        expect(master, contains('http://127.0.0.1:'));
        expect(master, isNot(contains('\n/range/variant.html\n')));

        final variantUrl = master
            .split('\n')
            .firstWhere((l) => l.startsWith('http://127.0.0.1:'));
        final vReq = await client.getUrl(Uri.parse(variantUrl));
        vReq.headers.set('range', 'bytes=0-');
        final vRes = await vReq.close();
        expect(vRes.statusCode, HttpStatus.ok);
        expect(vRes.headers.contentType?.mimeType, 'application/vnd.apple.mpegurl');
        final variant = await vRes.transform(utf8.decoder).join();
        expect(variant, contains('http://127.0.0.1:'));
        expect(variant, isNot(contains('\n/range/seg1.jpg\n')));
      } finally {
        client.close(force: true);
      }
      // `Range: bytes=0-` tidak diteruskan ke upstream.
      expect(seenRanges, isNot(contains('bytes=0-')));
    });

    test('WebVTT chunked dikirim dengan Content-Length pasti & 416 tidak menggantung', () async {
      final subUrl = await proxy.register(
        'http://127.0.0.1:${upstream.port}/range/sub.css',
        headers: const {'Referer': 'https://hdplay4u.net/'},
      );
      final errUrl = await proxy.register(
        'http://127.0.0.1:${upstream.port}/range/err416.css',
        headers: const {'Referer': 'https://hdplay4u.net/'},
      );
      final client = HttpClient();
      try {
        final subRes = await (await client.getUrl(Uri.parse(subUrl))).close();
        expect(subRes.statusCode, HttpStatus.ok);
        expect(subRes.headers.contentType?.mimeType, 'text/vtt');
        final subBody = await subRes.fold<List<int>>([], (a, b) => a..addAll(b));
        expect(subRes.contentLength, subBody.length);
        expect(utf8.decode(subBody), startsWith('WEBVTT'));

        final errRes = await (await client.getUrl(Uri.parse(errUrl))).close();
        expect(errRes.statusCode, HttpStatus.requestedRangeNotSatisfiable);
        expect(errRes.contentLength, 0);
        await errRes.drain<void>();
      } finally {
        client.close(force: true);
      }
      expect(seenAcceptEncodings.every((v) => v == 'identity'), isTrue);
    });

    test('sesi tidak dikenal -> 404', () async {
      final url = await proxy.register(
        'http://127.0.0.1:${upstream.port}/range/master.css',
        headers: const {'Referer': 'https://hdplay4u.net/'},
      );
      final bogus = url.replaceFirst(RegExp(r'/hls/\d+/'), '/hls/999/');
      final client = HttpClient();
      try {
        final res = await (await client.getUrl(Uri.parse(bogus))).close();
        expect(res.statusCode, HttpStatus.notFound);
        await res.drain<void>();
      } finally {
        client.close(force: true);
      }
    });
  });

  group('kualitas default HDPlay4u & PusatFilm21', () {
    test('pickPreferredRelease memilih 720p, bukan 1080p untuk HDPlay4u dan PusatFilm21', () {
      for (final provider in const ['hdplay4u', 'pusatfilm21']) {
        final releases = [
          Release(
            provider: provider,
            filename: 'Film 1080p',
            quality: ReleaseQuality.p1080,
          ),
          Release(
            provider: provider,
            filename: 'Film 720p',
            quality: ReleaseQuality.p720,
          ),
          Release(
            provider: provider,
            filename: 'Film 480p',
            quality: ReleaseQuality.p480,
          ),
        ];
        expect(pickPreferredRelease(releases)?.quality, ReleaseQuality.p720);
        // Tanpa 720p, fallback 1080p.
        expect(
          pickPreferredRelease([releases.first, releases.last])?.quality,
          ReleaseQuality.p1080,
        );
      }
    });
  });

  group('HlsRefererProxy prefetch & retry', () {
    test('mem-prefetch 2 segmen berikutnya dan retry 1x saat upstream 503', () async {
      final hits = <String, int>{};
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      upstream.listen((req) async {
        final path = req.uri.path;
        hits[path] = (hits[path] ?? 0) + 1;
        final res = req.response;
        switch (path) {
          case '/v.m3u8':
            res.write('#EXTM3U\n'
                '#EXTINF:4.0,\n/s1.ts\n'
                '#EXTINF:4.0,\n/s2.ts\n'
                '#EXTINF:4.0,\n/s3.ts\n'
                '#EXT-X-ENDLIST\n');
          case '/s1.ts':
            // Gagal 503 sekali, lalu sukses pada percobaan retry internal.
            if (hits[path] == 1) {
              res.statusCode = HttpStatus.serviceUnavailable;
              res.write('busy');
            } else {
              res.add(List<int>.filled(64, 1));
            }
          case '/s2.ts':
            res.add(List<int>.filled(64, 2));
          case '/s3.ts':
            res.add(List<int>.filled(64, 3));
          default:
            res.statusCode = HttpStatus.notFound;
        }
        await res.close();
      });

      final proxy = HlsRefererProxy();
      addTearDown(proxy.close);
      final variantUrl = await proxy.register(
        'http://127.0.0.1:${upstream.port}/v.m3u8',
        headers: const {'Referer': 'https://hdplay4u.net/'},
      );

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final vRes = await (await client.getUrl(Uri.parse(variantUrl))).close();
      final vBody = await vRes.transform(utf8.decoder).join();
      final segUrls = vBody
          .split('\n')
          .where((l) => l.startsWith('http://127.0.0.1:'))
          .toList();
      expect(segUrls.length, 3);

      // Minta segmen 1: harus retry 503 sekali, lalu otomatis prefetch s2 & s3.
      final s1Res = await (await client.getUrl(Uri.parse(segUrls[0]))).close();
      expect(s1Res.statusCode, HttpStatus.ok);
      final s1Bytes = await s1Res.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(s1Bytes, List<int>.filled(64, 1));
      expect(hits['/s1.ts'], 2);

      // Beri waktu singkat untuk prefetch paralel s2 & s3 selesai.
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(hits['/s2.ts'], 1);
      expect(hits['/s3.ts'], 1);

      // Minta s2 & s3 lewat proxy: harus dilayani dari cache tanpa hit upstream lagi.
      final s2Res = await (await client.getUrl(Uri.parse(segUrls[1]))).close();
      final s2Bytes = await s2Res.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(s2Bytes, List<int>.filled(64, 2));

      final s3Res = await (await client.getUrl(Uri.parse(segUrls[2]))).close();
      final s3Bytes = await s3Res.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(s3Bytes, List<int>.filled(64, 3));

      expect(hits['/s2.ts'], 1);
      expect(hits['/s3.ts'], 1);
    });
  });
}
