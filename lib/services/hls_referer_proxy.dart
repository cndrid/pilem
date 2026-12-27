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

class _HlsSession {
  const _HlsSession(this.headers);
  final Map<String, String> headers;
}

/// Server proxy HLS di `127.0.0.1` port acak.
///
/// Satu sesi = satu stream terdaftar beserta header wajibnya. Sesi disimpan
/// LRU (maks [_maxSessions]) agar URL hasil resolve yang masih di-cache
/// tetap valid untuk ganti kualitas/reconnect/resume, dan pemutaran
/// berurutan memakai server yang sama tanpa bocor port.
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
  static final RegExp _fullStartRangePattern = RegExp(r'^bytes=0-\s*$');

  final HttpClient Function() _clientFactory;
  HttpClient? _sharedClient;
  HttpServer? _server;
  Future<HttpServer>? _binding;
  int _nextId = 1;

  final LinkedHashMap<String, _HlsSession> _sessions =
      LinkedHashMap<String, _HlsSession>();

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
    final client = _ensureClient();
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

      final upstreamReq = await client.openUrl(req.method, upstream);
      upstreamReq.followRedirects = true;
      upstreamReq.maxRedirects = 5;
      for (final entry in session.headers.entries) {
        upstreamReq.headers.set(entry.key, entry.value);
      }
      // Minta respons tanpa gzip dari upstream agar Content-Length asli
      // selalu tersedia (Cloudflare sering menggzip segmen ber-ekstensi palsu
      // .css/.html/.js menjadi chunked tanpa Content-Length, membuat FFmpeg
      // mengira EOF adalah putus koneksi lalu mengirim Range 416).
      upstreamReq.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      // FFmpeg/libmpv selalu mengirim `Range: bytes=0-` untuk probe awal
      // maupun playlist HLS. Jangan teruskan `bytes=0-` sebagai partial range
      // agar playlist selalu terbaca utuh (200 OK) dan tetap ditulis ulang;
      // hanya teruskan byte-range spesifik (mis. seek atau sub-range segmen).
      final range = req.headers.value(HttpHeaders.rangeHeader)?.trim();
      final isFullStartRange =
          range == null ||
          range.isEmpty ||
          _fullStartRangePattern.hasMatch(range);
      if (!isFullStartRange) {
        upstreamReq.headers.set(HttpHeaders.rangeHeader, range);
      }
      final upstreamRes = await upstreamReq.close();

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
    _sharedClient?.close(force: true);
    _sharedClient = null;
    final srv = _server ?? await _binding;
    _server = null;
    _binding = null;
    await srv?.close(force: true);
  }
}
