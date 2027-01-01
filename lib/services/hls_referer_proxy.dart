/// Proxy HLS loopback yang menyuntikkan header wajib (Referer + User-Agent)
/// ke **semua** permintaan upstream: playlist master, playlist varian/audio,
/// dan segmen.
///
/// Latar: CDN HDPlay4u menolak segmen tanpa `Referer: https://hdplay4u.net/`
/// (302 ke google.com). Header yang diteruskan lewat
/// `media_kit.Media(httpHeaders:)` tidak terbukti sampai ke subrequest HLS
/// mpv/ffmpeg di Android — pemutaran berhenti di buffering sejak awal.
/// Dengan proxy ini mpv hanya bicara ke `http://127.0.0.1:<port>/hls/...`;
/// proxy yang mengambil upstream lengkap dengan header, dan menulis ulang
/// semua URI di playlist (varian, `EXT-X-MEDIA` audio/subtitle,
/// `EXT-X-KEY`/`EXT-X-MAP`, baris segmen) menjadi URL proxy.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Tulis ulang semua URI di playlist HLS [body] menjadi URL proxy.
///
/// [base] adalah URL final playlist (setelah redirect) untuk menyelesaikan
/// URI relatif. [proxify] mengubah URL upstream absolut menjadi URL proxy.
/// URI `data:` dan baris kosong dibiarkan.
String rewriteHlsPlaylist(
  String body,
  Uri base,
  String Function(Uri upstream) proxify,
) {
  final uriAttr = RegExp(r'URI="([^"]*)"|URI=([^,\s]+)');
  final lines = body.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trimRight();
    if (line.isEmpty) {
      lines[i] = line;
      continue;
    }
    if (line.startsWith('#')) {
      lines[i] = line.replaceAllMapped(uriAttr, (match) {
        final raw = match.group(1) ?? match.group(2) ?? '';
        if (raw.isEmpty || raw.startsWith('data:')) return match.group(0)!;
        final quoted = match.group(1) != null;
        final proxied = proxify(base.resolve(raw));
        return quoted ? 'URI="$proxied"' : 'URI=$proxied';
      });
    } else if (line.startsWith('data:')) {
      lines[i] = line;
    } else {
      lines[i] = proxify(base.resolve(line));
    }
  }
  return lines.join('\n');
}

/// Ekstrak urutan URI segmen dari playlist media HLS (yang berisi `#EXTINF:`).
List<Uri> extractHlsMediaSegments(String body, Uri base) {
  if (!body.contains('#EXTINF:')) return const [];
  final segments = <Uri>[];
  for (final rawLine in body.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#') || line.startsWith('data:')) {
      continue;
    }
    segments.add(base.resolve(line));
  }
  return segments;
}

class _HlsSession {
  _HlsSession(this.headers);
  final Map<String, String> headers;

  /// Peta URL segmen -> daftar 1..N segmen berikutnya untuk prefetch paralel.
  final Map<String, List<Uri>> nextSegments = {};
}

/// Server proxy HLS di `127.0.0.1` port acak.
///
/// Satu sesi = satu stream terdaftar beserta header wajibnya. Sesi disimpan
/// LRU (maks [_maxSessions]) agar URL hasil resolve yang masih di-cache
/// tetap valid untuk ganti kualitas/reconnect/resume, dan pemutaran
/// berurutan memakai server yang sama tanpa bocor port.
///
/// Untuk mencegah jeda antar-segmen di jaringan seluler, proxy mencatat urutan
/// segmen saat menulis ulang playlist varian dan mem-prefetch [_prefetchAhead]
/// segmen berikutnya ke cache memori LRU terbatas ([_maxSegmentCacheBytes]).
class HlsRefererProxy {
  HlsRefererProxy({HttpClient Function()? clientFactory})
    : _clientFactory = clientFactory ?? _defaultClient;

  /// Hormati proxy dari environment bila ada (mis. sandbox pengujian);
  /// di perangkat pengguna tidak ada env proxy sehingga koneksi direct.
  static HttpClient _defaultClient() => HttpClient()
    ..findProxy = HttpClient.findProxyFromEnvironment
    ..connectionTimeout = const Duration(seconds: 12)
    ..idleTimeout = const Duration(seconds: 20)
    ..maxConnectionsPerHost = 8;

  static const int _maxSessions = 16;
  static const int _maxPlaylistBytes = 8 * 1024 * 1024;
  static const int _maxCacheableSegmentBytes = 8 * 1024 * 1024;
  static const int _maxCachedSegments = 8;
  static const int _maxSegmentCacheBytes = 24 * 1024 * 1024;
  static const int _prefetchAhead = 2;
  static const int _maxUpstreamRetries = 1;
  static final RegExp _fullStartRangePattern = RegExp(r'^bytes=0-\s*$');

  final HttpClient Function() _clientFactory;
  HttpClient? _sharedClient;
  HttpServer? _server;
  Future<HttpServer>? _binding;
  int _nextId = 1;

  final LinkedHashMap<String, _HlsSession> _sessions =
      LinkedHashMap<String, _HlsSession>();
  final LinkedHashMap<String, Uint8List> _segmentCache =
      LinkedHashMap<String, Uint8List>();
  int _segmentCacheBytes = 0;
  final Map<String, Future<Uint8List?>> _inFlightPrefetch = {};

  HttpClient _ensureClient() => _sharedClient ??= _clientFactory();

  Future<HttpServer> _ensureServer() async {
    final existing = _server;
    if (existing != null) return existing;
    return _binding ??= () async {
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _server = srv;
      srv.listen(_handleRequest, onError: (_) {});
      return srv;
    }();
  }

  String _proxyUrl(int port, String sessionId, Uri upstream) {
    final token = base64UrlEncode(utf8.encode(upstream.toString()))
        .replaceAll('=', '');
    return 'http://127.0.0.1:$port/hls/$sessionId/$token';
  }

  String _segmentKey(String sessionId, Uri upstream) =>
      '$sessionId|${upstream.toString()}';

  void _storeSegment(String key, Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > _maxCacheableSegmentBytes) return;
    final old = _segmentCache.remove(key);
    if (old != null) _segmentCacheBytes -= old.length;
    _segmentCache[key] = bytes;
    _segmentCacheBytes += bytes.length;
    while (_segmentCache.length > _maxCachedSegments ||
        _segmentCacheBytes > _maxSegmentCacheBytes) {
      final oldestKey = _segmentCache.keys.first;
      final removed = _segmentCache.remove(oldestKey);
      if (removed != null) _segmentCacheBytes -= removed.length;
    }
  }

  void _recordSegmentSequence(_HlsSession session, List<Uri> segments) {
    if (segments.length < 2) return;
    for (var i = 0; i < segments.length; i++) {
      final upcoming = <Uri>[];
      for (var ahead = 1; ahead <= _prefetchAhead; ahead++) {
        if (i + ahead < segments.length) {
          upcoming.add(segments[i + ahead]);
        }
      }
      if (upcoming.isNotEmpty) {
        session.nextSegments[segments[i].toString()] = upcoming;
      }
    }
  }

  void _triggerPrefetch(String sessionId, _HlsSession session, Uri current) {
    final upcoming = session.nextSegments[current.toString()];
    if (upcoming == null || upcoming.isEmpty) return;
    for (final nextUri in upcoming) {
      unawaited(_prefetchSegment(sessionId, session, nextUri));
    }
  }

  Future<Uint8List?> _prefetchSegment(
    String sessionId,
    _HlsSession session,
    Uri upstream,
  ) {
    final key = _segmentKey(sessionId, upstream);
    if (_segmentCache.containsKey(key)) {
      return Future<Uint8List?>.value(_segmentCache[key]);
    }
    final existing = _inFlightPrefetch[key];
    if (existing != null) return existing;

    final future = () async {
      try {
        final upstreamRes = await _openUpstream(
          method: 'GET',
          upstream: upstream,
          headers: session.headers,
          range: null,
        );
        if (upstreamRes.statusCode != HttpStatus.ok) {
          await upstreamRes.drain<void>();
          return null;
        }
        final builder = BytesBuilder(copy: false);
        var tooLarge = false;
        await for (final chunk in upstreamRes) {
          if (builder.length + chunk.length > _maxCacheableSegmentBytes) {
            tooLarge = true;
            break;
          }
          builder.add(chunk);
        }
        if (tooLarge || builder.isEmpty) return null;
        final bytes = builder.takeBytes();
        final head = latin1.decode(
          bytes.take(32).toList(),
          allowInvalid: true,
        ).trimLeft();
        if (head.startsWith('#EXTM3U') || head.startsWith('WEBVTT')) {
          return null;
        }
        _storeSegment(key, bytes);
        return bytes;
      } catch (_) {
        return null;
      }
    }().whenComplete(() {
      _inFlightPrefetch.remove(key);
    });
    _inFlightPrefetch[key] = future;
    return future;
  }

  Future<HttpClientResponse> _openUpstream({
    required String method,
    required Uri upstream,
    required Map<String, String> headers,
    required String? range,
  }) async {
    final client = _ensureClient();
    Object? lastError;
    for (var attempt = 0; attempt <= _maxUpstreamRetries; attempt++) {
      try {
        final upstreamReq = await client.openUrl(method, upstream);
        upstreamReq.followRedirects = true;
        upstreamReq.maxRedirects = 5;
        for (final entry in headers.entries) {
          upstreamReq.headers.set(entry.key, entry.value);
        }
        // Minta respons tanpa gzip dari upstream agar Content-Length asli
        // selalu tersedia (Cloudflare sering menggzip segmen ber-ekstensi palsu
        // .css/.html/.js menjadi chunked tanpa Content-Length, membuat FFmpeg
        // mengira EOF adalah putus koneksi lalu mengirim Range 416).
        upstreamReq.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        if (range != null && range.isNotEmpty) {
          upstreamReq.headers.set(HttpHeaders.rangeHeader, range);
        }
        final upstreamRes = await upstreamReq.close();
        if (upstreamRes.statusCode >= 500 &&
            upstreamRes.statusCode < 600 &&
            attempt < _maxUpstreamRetries) {
          await upstreamRes.drain<void>();
          await Future<void>.delayed(const Duration(milliseconds: 250));
          continue;
        }
        return upstreamRes;
      } catch (e) {
        lastError = e;
        if (attempt < _maxUpstreamRetries) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          continue;
        }
      }
    }
    throw lastError ?? const HttpException('Gagal menghubungi upstream HLS.');
  }

  /// Daftarkan stream HLS [upstreamUrl] + [headers] wajibnya, kembalikan
  /// URL proxy loopback siap diberikan ke mpv.
  Future<String> register(
    String upstreamUrl, {
    required Map<String, String> headers,
  }) async {
    final server = await _ensureServer();
    final id = '${_nextId++}';
    _sessions[id] = _HlsSession(Map.unmodifiable(headers));
    while (_sessions.length > _maxSessions) {
      _sessions.remove(_sessions.keys.first);
    }
    return _proxyUrl(server.port, id, Uri.parse(upstreamUrl));
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final res = req.response;
    res.bufferOutput = false;
    try {
      final match = RegExp(
        r'^/hls/(\d+)/([A-Za-z0-9_-]+)$',
      ).firstMatch(req.uri.path);
      final session = match == null ? null : _sessions[match.group(1)!];
      if (match == null || session == null) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      if (req.method != 'GET' && req.method != 'HEAD') {
        res.statusCode = HttpStatus.methodNotAllowed;
        await res.close();
        return;
      }
      // Segarkan posisi LRU sesi yang sedang diputar.
      final sessionId = match.group(1)!;
      _sessions.remove(sessionId);
      _sessions[sessionId] = session;

      var token = match.group(2)!;
      while (token.length % 4 != 0) {
        token += '=';
      }
      final upstream = Uri.parse(utf8.decode(base64Url.decode(token)));

      // FFmpeg/libmpv selalu mengirim `Range: bytes=0-` untuk probe awal
      // maupun playlist HLS. Jangan teruskan `bytes=0-` sebagai partial range
      // agar playlist selalu terbaca utuh (200 OK) dan tetap ditulis ulang;
      // hanya teruskan byte-range spesifik (mis. seek atau sub-range segmen).
      final range = req.headers.value(HttpHeaders.rangeHeader)?.trim();
      final isFullStartRange =
          range == null ||
          range.isEmpty ||
          _fullStartRangePattern.hasMatch(range);

      // Layani langsung dari cache/prefetch bila tersedia (GET utuh).
      if (req.method == 'GET' && isFullStartRange) {
        final segKey = _segmentKey(sessionId, upstream);
        Uint8List? cached = _segmentCache.remove(segKey);
        if (cached != null) {
          _segmentCache[segKey] = cached;
        } else {
          final inFlight = _inFlightPrefetch[segKey];
          if (inFlight != null) {
            cached = await inFlight;
          }
        }
        if (cached != null) {
          _triggerPrefetch(sessionId, session, upstream);
          res.statusCode = HttpStatus.ok;
          res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          res.headers.contentType = ContentType('video', 'mp2t');
          res.contentLength = cached.length;
          res.add(cached);
          await res.close();
          return;
        }
      }

      // Segera picu prefetch segmen berikutnya sementara segmen aktif diunduh.
      if (req.method == 'GET' && isFullStartRange) {
        _triggerPrefetch(sessionId, session, upstream);
      }

      final upstreamRes = await _openUpstream(
        method: req.method,
        upstream: upstream,
        headers: session.headers,
        range: isFullStartRange ? null : range,
      );

      // URL final setelah rantai redirect = basis URI relatif playlist.
      var finalUrl = upstream;
      for (final redirect in upstreamRes.redirects) {
        finalUrl = finalUrl.resolve(redirect.location.toString());
      }

      res.statusCode = upstreamRes.statusCode;
      res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      final contentRange = upstreamRes.headers.value(
        HttpHeaders.contentRangeHeader,
      );
      if (contentRange != null) {
        res.headers.set(HttpHeaders.contentRangeHeader, contentRange);
      }

      if (req.method == 'HEAD' ||
          upstreamRes.statusCode < 200 ||
          upstreamRes.statusCode >= 300) {
        if (req.method == 'HEAD') {
          if (upstreamRes.contentLength >= 0) {
            res.contentLength = upstreamRes.contentLength;
          }
          await upstreamRes.drain<void>();
        } else {
          // Jangan tulis Content-Length upstream jika body-nya di-drain;
          // kirim Content-Length: 0 agar klien (FFmpeg/mpv) tidak menggantung
          // menunggu byte body error yang tidak pernah dikirim.
          res.contentLength = 0;
          await upstreamRes.drain<void>();
        }
        await res.close();
        return;
      }

      // Intip awal body: playlist (#EXTM3U) ditulis ulang URI-nya,
      // sisanya (segmen TS/fMP4, kunci, subtitle) dialirkan apa adanya.
      final iterator = StreamIterator<List<int>>(upstreamRes);
      try {
        List<int>? firstChunk;
        if (await iterator.moveNext()) {
          firstChunk = iterator.current;
        }
        final head = firstChunk == null
            ? ''
            : latin1.decode(
                firstChunk.take(64).toList(),
                allowInvalid: true,
              );
        final trimmedHead = head.trimLeft();
        final isPlaylist = isFullStartRange && trimmedHead.startsWith('#EXTM3U');

        if (isPlaylist) {
          final bytes = <int>[...?firstChunk];
          while (await iterator.moveNext()) {
            bytes.addAll(iterator.current);
            if (bytes.length > _maxPlaylistBytes) break;
          }
          final body = utf8.decode(bytes, allowMalformed: true);
          _recordSegmentSequence(
            session,
            extractHlsMediaSegments(body, finalUrl),
          );
          final port = _server!.port;
          final rewritten = rewriteHlsPlaylist(
            body,
            finalUrl,
            (uri) => _proxyUrl(port, sessionId, uri),
          );
          final out = utf8.encode(rewritten);
          // Panjang playlist berubah setelah ditulis ulang: wajib 200 OK tanpa
          // Content-Range lama agar FFmpeg/mpv tidak memotong playlist.
          res.statusCode = HttpStatus.ok;
          res.headers.removeAll(HttpHeaders.contentRangeHeader);
          res.headers.contentType = ContentType(
            'application',
            'vnd.apple.mpegurl',
            charset: 'utf-8',
          );
          res.contentLength = out.length;
          res.add(out);
          await res.close();
          return;
        }

        if (trimmedHead.startsWith('WEBVTT')) {
          // Buffer subtitle WebVTT utuh agar Content-Length selalu pasti
          // (walaupun upstream mengirim chunked) sehingga FFmpeg tidak
          // mencoba reconnect di EOF.
          final vttBytes = <int>[...?firstChunk];
          while (await iterator.moveNext()) {
            vttBytes.addAll(iterator.current);
            if (vttBytes.length > _maxPlaylistBytes) break;
          }
          res.statusCode = HttpStatus.ok;
          res.headers.removeAll(HttpHeaders.contentRangeHeader);
          res.headers.contentType = ContentType('text', 'vtt', charset: 'utf-8');
          res.contentLength = vttBytes.length;
          res.add(vttBytes);
          await res.close();
          return;
        }

        res.headers.contentType = ContentType('video', 'mp2t');
        if (upstreamRes.contentLength >= 0) {
          res.contentLength = upstreamRes.contentLength;
        }
        if (firstChunk != null && firstChunk.isNotEmpty) {
          res.add(firstChunk);
        }
        while (await iterator.moveNext()) {
          res.add(iterator.current);
        }
        await res.close();
      } finally {
        unawaited(iterator.cancel());
      }
    } catch (_) {
      try {
        res.statusCode = HttpStatus.badGateway;
        await res.close();
      } catch (_) {}
    }
  }

  /// Tutup server proxy dan bersihkan sesi.
  Future<void> close() async {
    _sessions.clear();
    _segmentCache.clear();
    _segmentCacheBytes = 0;
    _inFlightPrefetch.clear();
    _sharedClient?.close(force: true);
    _sharedClient = null;
    final srv = _server ?? await _binding;
    _server = null;
    _binding = null;
    await srv?.close(force: true);
  }
}
