/// Penandatanganan request MovieBox (§1.2 provider-notes.md).
///
/// Berisi implementasi MD5 dan HMAC-MD5 murni Dart (tanpa dependensi baru),
/// string kanonis, token client, tag build, serta info client / User-Agent
/// acak per instans.
///
/// PENTING — materi kunci HMAC TIDAK ditulis di repo ini (sesuai aturan
/// clean-room proyek: jangan hardcode kunci/token/kredensial). Kunci
/// disuntikkan lewat konstruktor [MovieBoxSigning] — di aplikasi nyata
/// dibaca dari variabel lingkungan `MOVIEBOX_HMAC_KEY_HEX` (hex) oleh
/// `realCatalogServiceProvider`. Tanpa kunci, tanda tangan tetap
/// terformat benar (`<ts>|2|<base64>`) tapi server akan menolaknya;
/// ini dicatat sebagai item terbuka di laporan implementasi.
library;

import 'dart:convert';
import 'dart:math';

// ---------------------------------------------------------------------------
// MD5 murni Dart (RFC 1321)
// ---------------------------------------------------------------------------

const List<int> _md5K = [
  0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a,
  0xa8304613, 0xfd469501, 0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be,
  0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821, 0xf61e2562, 0xc040b340,
  0x265e5a51, 0xe9b6c7aa, 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
  0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8,
  0x676f02d9, 0x8d2a4c8a, 0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c,
  0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70, 0x289b7ec6, 0xeaa127fa,
  0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
  0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92,
  0xffeff47d, 0x85845dd1, 0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1,
  0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391,
];

const List<int> _md5S = [
  7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
  5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
  4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
  6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
];

int _rotl32(int x, int n) => ((x << n) | (x >> (32 - n))) & 0xFFFFFFFF;

/// Digest MD5 dari [input] (16 byte).
List<int> md5Digest(List<int> input) {
  final padded = List<int>.from(input)..add(0x80);
  while (padded.length % 64 != 56) {
    padded.add(0);
  }
  final bitLen = input.length * 8;
  for (var i = 0; i < 8; i++) {
    padded.add((bitLen >> (8 * i)) & 0xFF);
  }

  var a0 = 0x67452301;
  var b0 = 0xefcdab89;
  var c0 = 0x98badcfe;
  var d0 = 0x10325476;

  for (var offset = 0; offset < padded.length; offset += 64) {
    final m = List<int>.generate(16, (i) {
      final j = offset + i * 4;
      return padded[j] |
          (padded[j + 1] << 8) |
          (padded[j + 2] << 16) |
          (padded[j + 3] << 24);
    });
    var a = a0;
    var b = b0;
    var c = c0;
    var d = d0;
    for (var i = 0; i < 64; i++) {
      int f;
      int g;
      if (i < 16) {
        f = (b & c) | ((~b) & d);
        g = i;
      } else if (i < 32) {
        f = (d & b) | ((~d) & c);
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        f = b ^ c ^ d;
        g = (3 * i + 5) % 16;
      } else {
        f = c ^ (b | (~d));
        g = (7 * i) % 16;
      }
      f = (f + a + _md5K[i] + m[g]) & 0xFFFFFFFF;
      a = d;
      d = c;
      c = b;
      b = (b + _rotl32(f, _md5S[i])) & 0xFFFFFFFF;
    }
    a0 = (a0 + a) & 0xFFFFFFFF;
    b0 = (b0 + b) & 0xFFFFFFFF;
    c0 = (c0 + c) & 0xFFFFFFFF;
    d0 = (d0 + d) & 0xFFFFFFFF;
  }

  final out = <int>[];
  for (final word in [a0, b0, c0, d0]) {
    for (var i = 0; i < 4; i++) {
      out.add((word >> (8 * i)) & 0xFF);
    }
  }
  return out;
}

/// MD5 heksadesimal (huruf kecil) dari byte [input].
String md5Hex(List<int> input) {
  return md5Digest(input)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
}

/// HMAC-MD5: [key] + [message] → 16 byte digest.
List<int> hmacMd5(List<int> key, List<int> message) {
  var keyBlock = key;
  if (keyBlock.length > 64) {
    keyBlock = md5Digest(keyBlock);
  }
  if (keyBlock.length < 64) {
    keyBlock = [...keyBlock, ...List<int>.filled(64 - keyBlock.length, 0)];
  }
  final ipad = List<int>.generate(64, (i) => keyBlock[i] ^ 0x36);
  final opad = List<int>.generate(64, (i) => keyBlock[i] ^ 0x5C);
  final inner = md5Digest([...ipad, ...message]);
  return md5Digest([...opad, ...inner]);
}

// ---------------------------------------------------------------------------
// Penandatanganan request
// ---------------------------------------------------------------------------

/// Sidik jari SHA-256 sertifikat APK stok + salt tag build (dari riset
/// target; ini sidik jari sertifikat publik, bukan kredensial).
const String _stockCertSha256 =
    '03d4b741632d136bc23e2de4c6adcdb7712f1980b619c183221801730bbd0410';
const String _buildTagSalt = 'oneroom';

/// Stempel tag build: `detik + milidetik 3 digit + "000" + angka acak 3 digit`.
String _buildTagStamp(int tsMs, int randPart) {
  final seconds = tsMs ~/ 1000;
  final millis = tsMs % 1000;
  return '$seconds${millis.toString().padLeft(3, '0')}000$randPart';
}

/// Tag build `<stempel>.<md5(cert + salt + stempel)>`.
String generateClientBuild(int tsMs, {int? randPart}) {
  final rand = randPart ?? Random().nextInt(1000);
  final stamp = _buildTagStamp(tsMs, rand);
  final hash = md5Hex(utf8.encode('$_stockCertSha256$_buildTagSalt$stamp'));
  return '$stamp.$hash';
}

/// Token client: `<ts_ms>,<md5(ts dibalik)>`.
String generateClientToken(int tsMs) {
  final tsStr = tsMs.toString();
  final reversed = tsStr.split('').reversed.join();
  return '$tsStr,${md5Hex(utf8.encode(reversed))}';
}

/// Query URL diurutkan alfabetis per kunci (untuk string kanonis).
String sortedQueryString(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.hasQuery) return '';
  final params = <String, List<String>>{};
  for (final entry in uri.queryParametersAll.entries) {
    params[entry.key] = entry.value;
  }
  final keys = params.keys.toList()..sort();
  final parts = <String>[];
  for (final key in keys) {
    for (final value in params[key]!) {
      parts.add('$key=$value');
    }
  }
  return parts.join('&');
}

/// String kanonis tanda tangan (7 baris): metode, Accept, Content-Type,
/// panjang badan, stempel waktu (ms), hash MD5 badan (dipotong 100 KB),
/// path + query terurut.
String buildCanonicalString({
  required String method,
  required String accept,
  required String contentType,
  required String url,
  required String? body,
  required int timestampMs,
}) {
  String canonicalUrl;
  final uri = Uri.tryParse(url);
  if (uri != null) {
    final query = sortedQueryString(url);
    canonicalUrl = query.isEmpty ? uri.path : '${uri.path}?$query';
  } else {
    canonicalUrl = url;
  }
  String bodyHash;
  String bodyLength;
  if (body != null) {
    final bytes = utf8.encode(body);
    bodyLength = bytes.length.toString();
    final truncated = bytes.length > 102400
        ? bytes.sublist(0, 102400)
        : bytes;
    bodyHash = md5Hex(truncated);
  } else {
    bodyHash = '';
    bodyLength = '';
  }
  return [
    method.toUpperCase(),
    accept,
    contentType,
    bodyLength,
    timestampMs.toString(),
    bodyHash,
    canonicalUrl,
  ].join('\n');
}

/// Tanda tangan `x-tr-signature`: `<ts>|2|<base64 HMAC-MD5(kanonis)>`.
String generateTrSignature({
  required String method,
  required String url,
  required String? body,
  required int timestampMs,
  required List<int> hmacKey,
}) {
  const accept = 'application/json';
  const contentType = 'application/json';
  final canonical = buildCanonicalString(
    method: method,
    accept: accept,
    contentType: contentType,
    url: url,
    body: body,
    timestampMs: timestampMs,
  );
  final mac = hmacMd5(hmacKey, utf8.encode(canonical));
  return '$timestampMs|2|${base64.encode(mac)}';
}

// ---------------------------------------------------------------------------
// Info client / User-Agent / IP (acak per instans)
// ---------------------------------------------------------------------------

String _randomHex(Random rng, int length) {
  const chars = '0123456789abcdef';
  return List.generate(length, (_) => chars[rng.nextInt(16)]).join();
}

String _randomUuid(Random rng) {
  return '${_randomHex(rng, 8)}-${_randomHex(rng, 4)}-${_randomHex(rng, 4)}'
      '-${_randomHex(rng, 4)}-${_randomHex(rng, 12)}';
}

/// Pasangan (User-Agent, x-client-info JSON) acak per instans client,
/// meniru aplikasi Android resmi.
({String userAgent, String clientInfo}) generateClientInfoAndUa({
  Random? random,
}) {
  final rng = random ?? Random();
  const androidVersions = [
    ('9', 'PQ3A.190605.03081104'),
    ('10', 'QP1A.191005.007.A3'),
    ('11', 'RP1A.200720.011'),
    ('12', 'S1B.220414.015'),
    ('13', 'TQ2A.230405.003'),
  ];
  const devices = [
    ('23078RKD5C', 'Redmi'),
    ('2201117TY', 'Redmi'),
    ('2201117TG', 'Redmi'),
    ('22101316G', 'Redmi'),
    ('21121210G', 'Redmi'),
    ('M2012K11AG', 'Redmi'),
    ('M2007J20CG', 'Redmi'),
  ];
  const versionCodes = [50020117, 50020118, 50020119, 50020120, 50020121];
  const networks = ['NETWORK_WIFI', 'NETWORK_MOBILE'];
  const timezones = [
    'Asia/Jakarta',
    'Asia/Singapore',
    'Asia/Makassar',
    'America/New_York',
    'Europe/London',
  ];

  final android = androidVersions[rng.nextInt(androidVersions.length)];
  final device = devices[rng.nextInt(devices.length)];
  final versionCode = versionCodes[rng.nextInt(versionCodes.length)];
  final network = networks[rng.nextInt(networks.length)];
  final timezone = timezones[rng.nextInt(timezones.length)];
  final gaid = _randomUuid(rng);
  final deviceId = _randomHex(rng, 32);

  final userAgent =
      'com.community.oneroom/$versionCode (Linux; U; Android ${android.$1}; '
      'en_US; ${device.$1}; Build/${android.$2}; Cronet/135.0.7012.3)';
  final clientInfo =
      '{"package_name":"com.community.oneroom","version_name":"4.0.01.0813.03",'
      '"version_code":$versionCode,"os":"android","os_version":"${android.$1}",'
      '"install_ch":"ps","device_id":"$deviceId","install_store":"ps",'
      '"gaid":"$gaid","brand":"${device.$2}","model":"${device.$1}",'
      '"system_language":"en","net":"$network","region":"ID",'
      '"timezone":"$timezone","sp_code":"51010","X-Play-Mode":"2"}';
  return (userAgent: userAgent, clientInfo: clientInfo);
}

/// Alamat IP acak dari prefix operator Indonesia / Asia Tenggara.
String randomSpoofedIp({Random? random}) {
  final rng = random ?? Random();
  const prefixes = [
    '36.72', '114.122', '180.244', '114.5', '112.215', '103.28',
    '118.200', '175.156', '202.67', '125.160',
  ];
  final prefix = prefixes[rng.nextInt(prefixes.length)];
  final c = 1 + rng.nextInt(253);
  final d = 1 + rng.nextInt(253);
  return '$prefix.$c.$d';
}

/// Bangun semua header bertanda-tangan untuk satu request MovieBox.
/// [clientInfo] adalah JSON info client instans; tag build disisipkan
/// ke dalamnya (field `X-Client-Build`) sekaligus sebagai header
/// `x-client-build`.
Map<String, String> buildSignedHeaders({
  required String method,
  required String url,
  required String? body,
  required String? authToken,
  required String userAgent,
  required String clientInfo,
  required String spoofedIp,
  required List<int> hmacKey,
  int? timestampMs,
}) {
  final ts =
      timestampMs ?? DateTime.now().millisecondsSinceEpoch;
  const accept = 'application/json';
  const contentType = 'application/json';
  final buildTag = generateClientBuild(ts);
  String infoWithTag = clientInfo;
  try {
    final parsed = jsonDecode(clientInfo) as Map<String, dynamic>;
    parsed['X-Client-Build'] = buildTag;
    infoWithTag = jsonEncode(parsed);
  } catch (_) {
    // Info client bukan JSON valid — pakai apa adanya.
  }
  final headers = <String, String>{
    'User-Agent': userAgent,
    'Accept': accept,
    'Content-Type': contentType,
    'Connection': 'keep-alive',
    'x-client-token': generateClientToken(ts),
    'x-tr-signature': generateTrSignature(
      method: method,
      url: url,
      body: body,
      timestampMs: ts,
      hmacKey: hmacKey,
    ),
    'x-client-build': buildTag,
    'x-client-info': infoWithTag,
    'x-client-status': '0',
    'x-forwarded-for': spoofedIp,
  };
  if (authToken != null && authToken.isNotEmpty) {
    headers['Authorization'] = 'Bearer $authToken';
  }
  return headers;
}
