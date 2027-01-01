/// Ekstraktor & proxy HTTP Range lokal untuk server **Hydrax** (`playhydrax.com`).
///
/// Hydrax menyajikan video MP4 lewat CDN Cloudflare (`*.sssrr.org`) dalam
/// potongan 2 MiB (`/sora/<size>/<token>`) yang tokennya dienkripsi memakai
/// AES-256-CTR atas path `/mp4/<md5_id>/<res_id>/<size>/<chunkSize>/<part>`
/// dengan kunci `hex(md5(digitArray(size)))`.
///
/// [HydraxStreamProxy] menyajikan berkas MP4 utuh di `http://127.0.0.1:<port>/...`
/// lengkap dengan dukungan `HEAD` dan `GET Range: bytes=...`, sehingga `mpv`
/// bisa memutar dan men-seek video Hydrax langsung tanpa peramban.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'moviebox_signing.dart';
import 'provider_helpers.dart';

const String _hydraxUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

// ---------------------------------------------------------------------------
// AES-256-CTR murni Dart (FIPS-197)
// ---------------------------------------------------------------------------

const List<int> _sbox = [
  0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
  0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
  0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
  0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
  0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
  0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
  0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
  0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
  0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
  0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
  0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
  0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
  0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
  0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
  0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
  0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
];

const List<int> _rcon = [
  0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36,
];

int _xtime(int a) => ((a << 1) ^ ((a & 0x80) != 0 ? 0x1b : 0)) & 0xff;

Uint8List _expandAes256Key(Uint8List key) {
  if (key.length != 32) {
    throw ArgumentError.value(key.length, 'key.length', 'Wajib 32 byte');
  }
  final expanded = Uint8List(240); // 15 round * 16 byte.
  expanded.setRange(0, 32, key);

  var bytesGenerated = 32;
  var rconIdx = 0;
  final temp = Uint8List(4);

  while (bytesGenerated < 240) {
    for (var i = 0; i < 4; i++) {
      temp[i] = expanded[bytesGenerated - 4 + i];
    }
    if (bytesGenerated % 32 == 0) {
      final t0 = temp[0];
      temp[0] = _sbox[temp[1]] ^ _rcon[rconIdx++];
      temp[1] = _sbox[temp[2]];
      temp[2] = _sbox[temp[3]];
      temp[3] = _sbox[t0];
    } else if (bytesGenerated % 32 == 16) {
      for (var i = 0; i < 4; i++) {
        temp[i] = _sbox[temp[i]];
      }
    }
    for (var i = 0; i < 4; i++) {
      expanded[bytesGenerated] = expanded[bytesGenerated - 32] ^ temp[i];
      bytesGenerated++;
    }
  }
  return expanded;
}

void _aes256EncryptBlock(
  Uint8List input,
  Uint8List output,
  Uint8List expandedKey,
) {
  final state = Uint8List.fromList(input);

  void addRoundKey(int round) {
    final base = round * 16;
    for (var i = 0; i < 16; i++) {
      state[i] ^= expandedKey[base + i];
    }
  }

  void subBytes() {
    for (var i = 0; i < 16; i++) {
      state[i] = _sbox[state[i]];
    }
  }

  void shiftRows() {
    var tmp = state[1];
    state[1] = state[5];
    state[5] = state[9];
    state[9] = state[13];
    state[13] = tmp;

    tmp = state[2];
    state[2] = state[10];
    state[10] = tmp;
    tmp = state[6];
    state[6] = state[14];
    state[14] = tmp;

    tmp = state[15];
    state[15] = state[11];
    state[11] = state[7];
    state[7] = state[3];
    state[3] = tmp;
  }

  void mixColumns() {
    for (var c = 0; c < 4; c++) {
      final col = c * 4;
      final a0 = state[col];
      final a1 = state[col + 1];
      final a2 = state[col + 2];
      final a3 = state[col + 3];
      final t = a0 ^ a1 ^ a2 ^ a3;
      state[col] = a0 ^ t ^ _xtime(a0 ^ a1);
      state[col + 1] = a1 ^ t ^ _xtime(a1 ^ a2);
      state[col + 2] = a2 ^ t ^ _xtime(a2 ^ a3);
      state[col + 3] = a3 ^ t ^ _xtime(a3 ^ a0);
    }
  }

  addRoundKey(0);
  for (var round = 1; round <= 13; round++) {
    subBytes();
    shiftRows();
    mixColumns();
    addRoundKey(round);
  }
  subBytes();
  shiftRows();
  addRoundKey(14);
  output.setRange(0, 16, state);
}

/// Enkripsi/dekripsi [data] dengan AES-256-CTR (128-bit counter big-endian).
Uint8List aes256CtrCrypt(Uint8List data, Uint8List key32, Uint8List iv16) {
  if (iv16.length != 16) {
    throw ArgumentError.value(iv16.length, 'iv16.length', 'Wajib 16 byte');
  }
  final expanded = _expandAes256Key(key32);
  final counter = Uint8List.fromList(iv16);
  final keystream = Uint8List(16);
  final out = Uint8List(data.length);

  for (var offset = 0; offset < data.length; offset += 16) {
    _aes256EncryptBlock(counter, keystream, expanded);
    final chunkLen = (data.length - offset) < 16 ? (data.length - offset) : 16;
    for (var i = 0; i < chunkLen; i++) {
      out[offset + i] = data[offset + i] ^ keystream[i];
    }
    for (var b = 15; b >= 0; b--) {
      if (counter[b] < 255) {
        counter[b]++;
        break;
      }
      counter[b] = 0;
    }
  }
  return out;
}

Uint8List _md5HexBytes(List<int> input) {
  final digest = md5Digest(input);
  final hex = digest.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return Uint8List.fromList(utf8.encode(hex));
}

/// Enkripsi path chunk `/mp4/<md5_id>/<res_id>/<size>/<chunkSize>/<part>`
/// menjadi token URL `/sora/<size>/<token>`.
///
/// Catatan protokol Hydrax (`_0x15b5ea` di `abyssplayer.stream.js`): saat kunci
/// berupa angka [size], input MD5 adalah array nilai digit `0..9`, bukan byte ASCII.
String encryptHydraxChunkToken(String path, int size) {
  final digitBytes = size.toString().codeUnits.map((c) => c - 0x30).toList();
  final key = _md5HexBytes(digitBytes);
  final iv = Uint8List.sublistView(key, 0, 16);
  final encrypted = aes256CtrCrypt(Uint8List.fromList(utf8.encode(path)), key, iv);
  final b1 = base64Encode(encrypted).replaceAll('=', '');
  return base64Encode(ascii.encode(b1)).replaceAll('=', '');
}

/// Bangun URL chunk MP4 Hydrax di Cloudflare CDN `sssrr.org`.
String buildHydraxChunkUrl({
  required String domain,
  required int md5Id,
  required int resId,
  required int size,
  required int chunkSize,
  required int part,
}) {
  final path = '/mp4/$md5Id/$resId/$size/$chunkSize/$part';
  final token = encryptHydraxChunkToken(path, size);
  return 'https://$domain/sora/$size/$token';
}

// ---------------------------------------------------------------------------
// Parser HTML embed playhydrax.com
// ---------------------------------------------------------------------------

/// Satu pilihan kualitas video MP4 dari halaman embed Hydrax.
class HydraxSource {
  const HydraxSource({
    required this.label,
    required this.resId,
    required this.size,
    required this.codec,
    required this.domain,
    this.fallbackDomains = const [],
  });

  final String label;
  final int resId;
  final int size;
  final String codec;
  final String domain;
  final List<String> fallbackDomains;
}

/// Hasil dekripsi `datas.media` dari HTML embed Hydrax.
class HydraxMediaInfo {
  const HydraxMediaInfo({
    required this.slug,
    required this.md5Id,
    required this.userId,
    required this.sources,
    required this.domains,
  });

  final String slug;
  final int md5Id;
  final int userId;
  final List<HydraxSource> sources;
  final List<String> domains;
}

/// Ekstrak dan dekripsi metadata sumber MP4 dari HTML `https://playhydrax.com/?v=...`.
HydraxMediaInfo? parseHydraxEmbedHtml(String html) {
  final match = RegExp(
    r'''const\s+datas\s*=\s*(['"])([A-Za-z0-9+/=_-]+)\1''',
  ).firstMatch(html);
  if (match == null) return null;
  final b64 = match.group(2)!;

  try {
    // Wajib Latin-1 agar persis dengan `atob()` JS pada string biner `media`.
    final outerJson = latin1.decode(base64Decode(b64));
    final outer = jsonDecode(outerJson);
    if (outer is! Map) return null;

    final slug = (outer['slug']?.toString() ?? '').trim();
    final md5IdRaw = outer['md5_id'];
    final userIdRaw = outer['user_id'];
    final media = outer['media'];
    final md5Id = md5IdRaw is int ? md5IdRaw : int.tryParse('$md5IdRaw');
    final userId = userIdRaw is int ? userIdRaw : int.tryParse('$userIdRaw');
    if (slug.isEmpty || md5Id == null || userId == null) return null;

    final dynamic mediaJson;
    if (media is Map) {
      mediaJson = media;
    } else if (media is String && media.isNotEmpty) {
      final cipherBytes = Uint8List.fromList(media.codeUnits);
      final key = _md5HexBytes(utf8.encode('$userId:$slug:$md5Id'));
      final iv = Uint8List.sublistView(key, 0, 16);
      final plainBytes = aes256CtrCrypt(cipherBytes, key, iv);
      mediaJson = jsonDecode(utf8.decode(plainBytes));
    } else {
      return null;
    }

    if (mediaJson is! Map) return null;
    final mp4 = mediaJson['mp4'];
    if (mp4 is! Map) return null;

    final rawDomains = mp4['domains'];
    final domains = <String>[];
    if (rawDomains is List) {
      for (final d in rawDomains) {
        final s = d?.toString().trim() ?? '';
        if (s.isNotEmpty && !domains.contains(s)) {
          domains.add(s);
        }
      }
    }
    if (domains.isEmpty) return null;

    final rawSources = mp4['sources'];
    if (rawSources is! List) return null;
    final parsedSources = <HydraxSource>[];
    for (final item in rawSources) {
      if (item is! Map) continue;
      if (item['status'] == false) continue;
      final label = (item['label']?.toString() ?? '').trim();
      final resId = item['res_id'] is int
          ? item['res_id'] as int
          : int.tryParse('${item['res_id']}');
      final size = item['size'] is int
          ? item['size'] as int
          : int.tryParse('${item['size']}');
      if (label.isEmpty || resId == null || size == null || size <= 0) {
        continue;
      }
      final codec = (item['codec']?.toString() ?? 'h264').trim();
      final sub = (item['sub']?.toString() ?? '').trim();
      final primaryDomain = sub.isEmpty
          ? domains.first
          : domains.firstWhere(
              (d) => d.contains(sub),
              orElse: () => domains.first,
            );
      final fallbacks = domains.where((d) => d != primaryDomain).toList();
      parsedSources.add(
        HydraxSource(
          label: label,
          resId: resId,
          size: size,
          codec: codec,
          domain: primaryDomain,
          fallbackDomains: fallbacks,
        ),
      );
    }

    if (parsedSources.isEmpty) return null;
    parsedSources.sort(
      (a, b) => resolutionValue(b.label).compareTo(resolutionValue(a.label)),
    );

    return HydraxMediaInfo(
      slug: slug,
      md5Id: md5Id,
      userId: userId,
      sources: parsedSources,
      domains: domains,
    );
  } catch (_) {
    return null;
  }
}

// ---------------------------------------------------------------------------
// Loopback HTTP Range proxy untuk pemutaran mulus di mpv / media_kit
// ---------------------------------------------------------------------------

/// Parameter sesi stream MP4 Hydrax aktif.
class HydraxStreamSession {
  const HydraxStreamSession({
    required this.md5Id,
    required this.resId,
    required this.size,
    required this.domain,
    this.fallbackDomains = const [],
    this.chunkSize = HydraxStreamProxy.defaultChunkSize,
  });

  final int md5Id;
  final int resId;
  final int size;
  final String domain;
  final List<String> fallbackDomains;
  final int chunkSize;
}

/// Proxy HTTP loopback (`http://127.0.0.1:<port>/hydrax/<id>.mp4`) yang
/// melayani permintaan `HEAD` dan `GET Range: bytes=...` dari `mpv` dengan
/// menerjemahkan byte offset menjadi chunk terenkripsi Hydrax `/sora/...`.
class HydraxStreamProxy {
  HydraxStreamProxy({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 30),
              headers: const {
                'User-Agent': _hydraxUserAgent,
                'Origin': 'https://playhydrax.com',
                'Referer': 'https://playhydrax.com/',
              },
              maxRedirects: 3,
            ),
          );

  static const int defaultChunkSize = 2 * 1024 * 1024;
  static const int _maxSessions = 12;
  static const int _maxCachedChunks = 10;
  static const int _prefetchAhead = 2;

  final Dio _dio;
  HttpServer? _server;
  Future<HttpServer>? _binding;
  int _nextId = 1;

  final LinkedHashMap<String, HydraxStreamSession> _sessions =
      LinkedHashMap<String, HydraxStreamSession>();
  final LinkedHashMap<String, Uint8List> _chunkCache =
      LinkedHashMap<String, Uint8List>();
  final Map<String, Future<Uint8List>> _inFlight = {};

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

  /// Daftarkan sesi Hydrax dan kembalikan URL HTTP loopback siap putar.
  Future<String> registerSession(HydraxStreamSession session) async {
    final server = await _ensureServer();
    final id = '${_nextId++}';
    _sessions[id] = session;
    while (_sessions.length > _maxSessions) {
      _sessions.remove(_sessions.keys.first);
    }
    return 'http://127.0.0.1:${server.port}/hydrax/$id.mp4';
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final res = req.response;
    res.bufferOutput = false;
    try {
      final m = RegExp(r'^/hydrax/(\d+)\.mp4$').firstMatch(req.uri.path);
      final session = m == null ? null : _sessions[m.group(1)!];
      if (session == null) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      if (req.method != 'GET' && req.method != 'HEAD') {
        res.statusCode = HttpStatus.methodNotAllowed;
        await res.close();
        return;
      }

      final totalSize = session.size;
      res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      res.headers.contentType = ContentType('video', 'mp4');

      var start = 0;
      var end = totalSize - 1;
      final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
      var hasRange = false;

      if (rangeHeader != null && rangeHeader.trim().isNotEmpty) {
        final rangeMatch = RegExp(
          r'bytes=(\d*)-(\d*)',
          caseSensitive: false,
        ).firstMatch(rangeHeader);
        if (rangeMatch == null) {
          res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$totalSize');
          await res.close();
          return;
        }
        final startStr = rangeMatch.group(1)!;
        final endStr = rangeMatch.group(2)!;
        if (startStr.isEmpty && endStr.isEmpty) {
          res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$totalSize');
          await res.close();
          return;
        }
        if (startStr.isEmpty) {
          final suffix = int.parse(endStr);
          start = suffix >= totalSize ? 0 : totalSize - suffix;
          end = totalSize - 1;
        } else {
          start = int.parse(startStr);
          end = endStr.isEmpty ? totalSize - 1 : int.parse(endStr);
        }
        if (start < 0 || start >= totalSize || end < start) {
          res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$totalSize');
          await res.close();
          return;
        }
        if (end >= totalSize) end = totalSize - 1;
        hasRange = true;
      }

      final contentLength = end - start + 1;
      res.contentLength = contentLength;
      if (hasRange) {
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$totalSize',
        );
      } else {
        res.statusCode = HttpStatus.ok;
      }

      if (req.method == 'HEAD') {
        await res.close();
        return;
      }

      final cs = session.chunkSize;
      final firstPart = start ~/ cs;
      final lastPart = end ~/ cs;
      final maxPart = (totalSize - 1) ~/ cs;

      for (var part = firstPart; part <= lastPart; part++) {
        // Sliding-window prefetch: selalu siapkan 2 chunk ke depan di setiap
        // batas 2 MiB agar pemutaran tidak tersendat di koneksi seluler.
        for (var ahead = 1; ahead <= _prefetchAhead; ahead++) {
          final nextPart = part + ahead;
          if (nextPart <= maxPart) {
            unawaited(_prefetchChunk(session, nextPart));
          }
        }
        final partBaseOffset = part * cs;
        final expectedPartLen = part == maxPart
            ? totalSize - partBaseOffset
            : cs;
        final sliceStart = start > partBaseOffset ? start - partBaseOffset : 0;
        final sliceEndExclusive = end < partBaseOffset + expectedPartLen - 1
            ? (end - partBaseOffset) + 1
            : expectedPartLen;

        if (sliceEndExclusive <= sliceStart) {
          break;
        }

        final written = await _writeChunkSlice(
          session: session,
          part: part,
          sliceStart: sliceStart,
          sliceEndExclusive: sliceEndExclusive,
          res: res,
        );
        if (!written) break;
      }
      await res.close();
    } catch (_) {
      try {
        await res.close();
      } catch (_) {}
    }
  }

  String _chunkKey(HydraxStreamSession session, int part) =>
      '${session.md5Id}|${session.resId}|${session.size}|$part';

  void _storeChunk(String key, Uint8List bytes) {
    _chunkCache.remove(key);
    _chunkCache[key] = bytes;
    while (_chunkCache.length > _maxCachedChunks) {
      _chunkCache.remove(_chunkCache.keys.first);
    }
  }

  Future<bool> _writeChunkSlice({
    required HydraxStreamSession session,
    required int part,
    required int sliceStart,
    required int sliceEndExclusive,
    required HttpResponse res,
  }) async {
    final key = _chunkKey(session, part);
    final cached = _chunkCache.remove(key);
    if (cached != null) {
      _chunkCache[key] = cached; // Refresh posisi LRU.
      return _emitSliceFromBuffer(cached, sliceStart, sliceEndExclusive, res);
    }
    final existing = _inFlight[key];
    if (existing != null) {
      final bytes = await existing;
      return _emitSliceFromBuffer(bytes, sliceStart, sliceEndExclusive, res);
    }

    // Chunk dingin yang langsung dibutuhkan mpv: alirkan byte seketika saat
    // paket jaringan tiba agar tidak perlu menunggu 2 MiB selesai 100%.
    final completer = Completer<Uint8List>();
    completer.future.ignore();
    _inFlight[key] = completer.future;
    try {
      final streamed = await _streamChunkFromCdn(
        session: session,
        part: part,
        sliceStart: sliceStart,
        sliceEndExclusive: sliceEndExclusive,
        res: res,
      );
      _storeChunk(key, streamed.fullBytes);
      if (!completer.isCompleted) {
        completer.complete(streamed.fullBytes);
      }
      return streamed.wroteAny;
    } catch (e, st) {
      if (!completer.isCompleted) {
        completer.completeError(e, st);
      }
      rethrow;
    } finally {
      _inFlight.remove(key);
    }
  }

  bool _emitSliceFromBuffer(
    Uint8List chunkBytes,
    int sliceStart,
    int sliceEndExclusive,
    HttpResponse res,
  ) {
    final clampedEnd = sliceEndExclusive < chunkBytes.length
        ? sliceEndExclusive
        : chunkBytes.length;
    if (clampedEnd <= sliceStart || sliceStart >= chunkBytes.length) {
      return false;
    }
    res.add(Uint8List.sublistView(chunkBytes, sliceStart, clampedEnd));
    return true;
  }

  Future<void> _prefetchChunk(HydraxStreamSession session, int part) async {
    try {
      await _getChunk(session, part);
    } catch (_) {}
  }

  Future<Uint8List> _getChunk(HydraxStreamSession session, int part) {
    final key = _chunkKey(session, part);
    final cached = _chunkCache.remove(key);
    if (cached != null) {
      _chunkCache[key] = cached; // Refresh posisi LRU.
      return Future<Uint8List>.value(cached);
    }
    final existing = _inFlight[key];
    if (existing != null) return existing;

    final future = _fetchChunkFromCdn(session, part).then((bytes) {
      _storeChunk(key, bytes);
      return bytes;
    }).whenComplete(() {
      _inFlight.remove(key);
    });
    _inFlight[key] = future;
    return future;
  }

  List<String> _candidateDomains(HydraxStreamSession session) {
    final domains = <String>[
      session.domain,
      ...session.fallbackDomains.where((d) => d != session.domain),
    ];
    // Bila hanya ada satu domain, izinkan satu kali coba ulang cepat.
    if (domains.length == 1) {
      domains.add(session.domain);
    }
    return domains;
  }

  Future<({Uint8List fullBytes, bool wroteAny})> _streamChunkFromCdn({
    required HydraxStreamSession session,
    required int part,
    required int sliceStart,
    required int sliceEndExclusive,
    required HttpResponse res,
  }) async {
    Object? lastError;
    for (final domain in _candidateDomains(session)) {
      final url = buildHydraxChunkUrl(
        domain: domain,
        md5Id: session.md5Id,
        resId: session.resId,
        size: session.size,
        chunkSize: session.chunkSize,
        part: part,
      );
      var emittedToClient = false;
      try {
        final response = await _dio.get<dynamic>(
          url,
          options: Options(
            responseType: ResponseType.stream,
            headers: const {
              'User-Agent': _hydraxUserAgent,
              'Origin': 'https://playhydrax.com',
              'Referer': 'https://playhydrax.com/',
            },
          ),
        );
        final data = response.data;
        if (data is ResponseBody) {
          final builder = BytesBuilder(copy: false);
          var offset = 0;
          await for (final packet in data.stream) {
            if (packet.isEmpty) continue;
            builder.add(packet);
            final packetStart = offset;
            final packetEnd = offset + packet.length;
            offset = packetEnd;
            if (packetEnd > sliceStart && packetStart < sliceEndExclusive) {
              final localStart = sliceStart > packetStart
                  ? sliceStart - packetStart
                  : 0;
              final localEnd = sliceEndExclusive < packetEnd
                  ? sliceEndExclusive - packetStart
                  : packet.length;
              if (localEnd > localStart) {
                emittedToClient = true;
                res.add(Uint8List.sublistView(packet, localStart, localEnd));
              }
            }
          }
          final full = builder.takeBytes();
          if (full.isNotEmpty) {
            return (fullBytes: full, wroteAny: emittedToClient);
          }
        } else if (data is List<int> && data.isNotEmpty) {
          final full = data is Uint8List ? data : Uint8List.fromList(data);
          final wrote = _emitSliceFromBuffer(
            full,
            sliceStart,
            sliceEndExclusive,
            res,
          );
          return (fullBytes: full, wroteAny: wrote);
        }
      } catch (e) {
        if (emittedToClient) {
          // Sebagian byte sudah terkirim ke klien: jangan coba ulang domain
          // lain di tengah respons yang sama agar byte tidak korup.
          rethrow;
        }
        lastError = e;
      }
    }
    throw lastError ??
        const HttpException('Gagal mengambil potongan video Hydrax dari CDN.');
  }

  Future<Uint8List> _fetchChunkFromCdn(
    HydraxStreamSession session,
    int part,
  ) async {
    Object? lastError;
    for (final domain in _candidateDomains(session)) {
      final url = buildHydraxChunkUrl(
        domain: domain,
        md5Id: session.md5Id,
        resId: session.resId,
        size: session.size,
        chunkSize: session.chunkSize,
        part: part,
      );
      try {
        final response = await _dio.get<List<int>>(
          url,
          options: Options(
            responseType: ResponseType.bytes,
            headers: const {
              'User-Agent': _hydraxUserAgent,
              'Origin': 'https://playhydrax.com',
              'Referer': 'https://playhydrax.com/',
            },
          ),
        );
        final data = response.data;
        if (data != null && data.isNotEmpty) {
          return data is Uint8List ? data : Uint8List.fromList(data);
        }
      } catch (e) {
        lastError = e;
      }
    }
    throw lastError ??
        const HttpException('Gagal mengambil potongan video Hydrax dari CDN.');
  }

  /// Tutup server proxy loopback dan bersihkan cache memori.
  Future<void> close() async {
    _sessions.clear();
    _chunkCache.clear();
    _inFlight.clear();
    final srv = _server ?? await _binding;
    _server = null;
    _binding = null;
    await srv?.close(force: true);
  }
}
