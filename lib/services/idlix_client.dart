/// Client provider IDLIX (tanpa server) Pilem.
///
/// IDLIX adalah situs streaming Indonesia (WordPress + tema dooplay di
/// `tv10.idlixku.com`). Provider ini memporting alur IdlixDownloader
/// (sandrocods/IdlixDownloader, dibaca sebagai referensi perilaku) ke Dart:
///
/// 1. Halaman film → `video_id` dari `meta#dooplay-ajax-counter`
///    (`data-postid`).
/// 2. POST `wp-admin/admin-ajax.php` (`action=doo_player_ajax`,
///    `type=movie`) → `embed_url` terenkripsi AES (format JSON CryptoJS:
///    `ct`/`iv`/`s`/`m`) + `key`. Frasa sandi diturunkan dari `key` + `m`
///    (lihat [idlixPassphraseFromKey]), kunci AES-256 diturunkan dengan
///    EVP_BytesToKey-MD5 (lihat [decryptIdlixEmbedUrl]).
/// 3. Hash embed → POST `jeniusplay.com/player/index.php?do=getVideo`
///    dua kali seperti referensi: dengan `X-Requested-With` untuk JSON
///    `videoSource` (playlist HLS `.m3u8`), tanpa header itu untuk
///    halaman pemutar berisi subtitle `.vtt` (`playerjsSubtitle`).
/// 4. Playlist master diurai menjadi rilis per varian resolusi +
///    satu rilis "Otomatis" (adaptif).
///
/// **Risiko Cloudflare (penting):** IdlixDownloader melewati Cloudflare
/// dengan impersonasi sidik jari TLS Chrome (curl_cffi). Dart/HTTP biasa
/// TIDAK bisa meniru sidik jari TLS, jadi request dari aplikasi bisa
/// ditolak Cloudflare (403) di perangkat nyata walaupun header-nya sudah
/// meniru browser. Semua HTTP client ini melewati satu titik,
/// [IdlixHttpFetcher], supaya nanti bisa diganti fetcher berbasis
/// WebView (yang memakai TLS browser sungguhan) tanpa mengubah logika
/// provider. Sampai terbukti di HP, perlakukan jalur ini sebagai
/// **belum terverifikasi live**.
///
/// **Cakupan:** film saja (referensi menghardcode `type=movie`); hasil
/// pencarian serial disaring keluar. Serial butuh halaman episode
/// dooplay (`/episodes/...`, `type=tv`, `nume=<indeks episode>`) —
/// struktur kode di sini disiapkan untuk itu, tapi belum diimplementasikan.
///
/// Rilis IDLIX adalah HLS adaptif, bukan file unduhan: `Release.isDash`
/// dipakai ulang dengan makna "stream adaptif" (pemutar media_kit/libmpv
/// memutar HLS; unduhan ditolak ramah seperti DASH di M0).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:pointycastle/export.dart' as pc;

import '../models/catalog.dart';
import 'provider_helpers.dart';

/// Kunci provider IDLIX di model/database.
const String idlixProviderKey = 'idlix';

/// User-Agent browser yang dipakai client IDLIX (meniru Chrome desktop,
/// sama seperti referensi IdlixDownloader).
const String idlixBrowserUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/127.0.0.0 Safari/537.36';

// ---------------------------------------------------------------------------
// Abstraksi HTTP (titik ganti WebView di masa depan)
// ---------------------------------------------------------------------------

/// Satu request HTTP provider IDLIX.
class IdlixHttpRequest {
  const IdlixHttpRequest({
    required this.method,
    required this.url,
    this.headers = const {},
    this.formBody,
  });

  /// 'GET' atau 'POST'.
  final String method;
  final Uri url;
  final Map<String, String> headers;

  /// Badan form `application/x-www-form-urlencoded` (POST saja).
  final Map<String, String>? formBody;
}

/// Respons HTTP mentah provider IDLIX.
class IdlixHttpResponse {
  const IdlixHttpResponse({required this.statusCode, required this.body});

  final int statusCode;
  final String body;
}

/// Fungsi pengambil HTTP IDLIX.
///
/// Implementasi bawaan memakai Dio (lihat [IdlixClient]). Bila Cloudflare
/// menolak HTTP biasa di perangkat, ganti dengan fetcher berbasis WebView
/// yang menjalankan request dari konteks browser sungguhan — logika
/// provider tidak perlu berubah.
typedef IdlixHttpFetcher = Future<IdlixHttpResponse> Function(
  IdlixHttpRequest request,
);

// ---------------------------------------------------------------------------
// Dekripsi embed_url (CryptoJS / OpenSSL EVP_BytesToKey-MD5)
// ---------------------------------------------------------------------------

/// Turunkan frasa sandi AES dari field `key` respons ajax dan field `m`
/// di dalam JSON `embed_url` (porting fungsi `dec` referensi).
///
/// `key` dipotong menjadi pasangan hex setiap 4 karakter mulai indeks 2;
/// `m` adalah base64 terbalik dari daftar indeks dipisah `|`. Frasa
/// sandi adalah gabungan teks literal `\xNN` per indeks — persis seperti
/// referensi (bukan byte hasil decode hex).
String idlixPassphraseFromKey(String key, String m) {
  final chunks = <String>[];
  for (var i = 2; i + 2 <= key.length; i += 4) {
    chunks.add(key.substring(i, i + 2));
  }
  final reversed = m.split('').reversed.join();
  final padded = reversed + '=' * ((4 - reversed.length % 4) % 4);
  String decoded;
  try {
    decoded = utf8.decode(base64Decode(padded));
  } catch (_) {
    return '';
  }
  final buffer = StringBuffer();
  for (final part in decoded.split('|')) {
    final index = int.tryParse(part.trim());
    if (index != null && index >= 0 && index < chunks.length) {
      buffer.write('\\x${chunks[index]}');
    }
  }
  return buffer.toString();
}

/// Dekripsi `embed_url` (string JSON CryptoJS `ct`/`iv`/`s`/`m`) dengan
/// field `key` dari respons ajax. Mengembalikan URL embed, atau null
/// bila format/dekripsi gagal.
///
/// Kunci AES-256 diturunkan ala OpenSSL EVP_BytesToKey dengan MD5:
/// `D1 = MD5(frasa + salt)`, `D2 = MD5(D1 + frasa + salt)`, kunci =
/// `D1|D2` (32 byte). Referensi merantai hasil akumulasi penuh, tapi
/// untuk 32 byte pertama hasilnya identik dengan EVP_BytesToKey standar.
/// IV diambil dari field `iv` (hex), bukan dari turunan.
String? decryptIdlixEmbedUrl(String embedUrlJson, String key) {
  try {
    final data = jsonDecode(embedUrlJson);
    if (data is! Map) return null;
    final ct = data['ct'];
    final ivHex = data['iv'];
    final saltHex = data['s'];
    final m = data['m'];
    if (ct is! String || ivHex is! String || saltHex is! String) {
      return null;
    }
    final passphrase = idlixPassphraseFromKey(key, m is String ? m : '');
    if (passphrase.isEmpty) return null;

    final salt = _hexToBytes(saltHex);
    final iv = _hexToBytes(ivHex);
    final cipherText = base64Decode(ct);
    if (salt == null || iv == null || iv.length != 16) return null;

    final passBytes = utf8.encode(passphrase);
    final md5 = pc.MD5Digest();
    Uint8List digest(List<int> input) => md5.process(Uint8List.fromList(input));
    var derived = digest([...passBytes, ...salt]);
    while (derived.length < 32) {
      derived = Uint8List.fromList([
        ...derived,
        ...digest([
          ...derived.sublist(derived.length - 16),
          ...passBytes,
          ...salt,
        ]),
      ]);
    }
    final aesKey = derived.sublist(0, 32);

    final cipher = pc.PaddedBlockCipherImpl(
      pc.PKCS7Padding(),
      pc.CBCBlockCipher(pc.AESEngine()),
    );
    cipher.init(
      false,
      pc.PaddedBlockCipherParameters(
        pc.ParametersWithIV(pc.KeyParameter(aesKey), iv),
        null,
      ),
    );
    final plain = cipher.process(Uint8List.fromList(cipherText));
    final text = utf8.decode(plain).trim();
    // Plaintext adalah nilai JSON (string URL berkuotasi) di referensi.
    final decoded = jsonDecode(text);
    if (decoded is String && decoded.isNotEmpty) return decoded;
    return text.isEmpty ? null : text;
  } catch (_) {
    return null;
  }
}

Uint8List? _hexToBytes(String hex) {
  final cleaned = hex.trim();
  if (cleaned.isEmpty || cleaned.length.isOdd) return null;
  final bytes = Uint8List(cleaned.length ~/ 2);
  for (var i = 0; i < bytes.length; i++) {
    final value = int.tryParse(cleaned.substring(i * 2, i * 2 + 2), radix: 16);
    if (value == null) return null;
    bytes[i] = value;
  }
  return bytes;
}

/// Ambil hash embed dari URL embed hasil dekripsi.
///
/// Bentuk yang dikenal referensi: path mengandung `/video/<hash>` atau
/// query `?data=<hash>` (nilai setelah `=` pertama).
String? idlixEmbedHash(String embedUrl) {
  final uri = Uri.tryParse(embedUrl.trim());
  if (uri == null) return null;
  final segments = uri.pathSegments;
  final videoIndex = segments.indexOf('video');
  if (videoIndex >= 0 && videoIndex + 1 < segments.length) {
    final hash = segments[videoIndex + 1].trim();
    if (hash.isNotEmpty) return hash;
  }
  if (uri.query.isNotEmpty) {
    final eq = uri.query.indexOf('=');
    if (eq >= 0 && eq + 1 < uri.query.length) {
      final hash = Uri.decodeQueryComponent(uri.query.substring(eq + 1))
          .split('&')
          .first
          .trim();
      if (hash.isNotEmpty) return hash;
    }
  }
  return null;
}

/// Normalisasi `videoSource` respons getVideo menjadi URL playlist
/// `.m3u8` (referensi mengganti ekstensi terakhir menjadi `.m3u8`).
String? idlixM3u8Url(String videoSource) {
  var source = videoSource.trim();
  if (source.isEmpty) return null;
  if (source.startsWith('//')) source = 'https:$source';
  final uri = Uri.tryParse(source);
  if (uri == null) return null;
  final resolved = uri.hasScheme
      ? uri
      : Uri.parse('https://jeniusplay.com').resolveUri(uri);
  final path = resolved.path;
  if (path.toLowerCase().endsWith('.m3u8')) return resolved.toString();
  final dot = path.lastIndexOf('.');
  final slash = path.lastIndexOf('/');
  final newPath = (dot > slash)
      ? '${path.substring(0, dot)}.m3u8'
      : '$path.m3u8';
  return resolved.replace(path: newPath).toString();
}

// ---------------------------------------------------------------------------
// Subtitle PlayerJS
// ---------------------------------------------------------------------------

/// Urai subtitle dari badan respons getVideo.
///
/// Respons memuat `var playerjsSubtitle = "...";` dengan format PlayerJS:
/// `[Bahasa]https://.../sub.vtt,[Bahasa2]https://.../sub2.vtt`, atau
/// satu URL polos. Bila tidak ada pasangan berlabel, URL https pertama
/// dipakai (perilaku referensi).
List<SubtitleTrack> parsePlayerJsSubtitles(String responseText) {
  final match = RegExp(
    r'var playerjsSubtitle = "(.*?)";',
    dotAll: true,
  ).firstMatch(responseText);
  if (match == null) return const [];
  final raw = match.group(1) ?? '';
  if (raw.trim().isEmpty) return const [];

  final tracks = <SubtitleTrack>[];
  final seen = <String>{};
  void addTrack(String name, String url) {
    final cleanUrl = url.trim();
    if (!cleanUrl.startsWith('http') || !seen.add(cleanUrl)) return;
    final label = name.trim().isEmpty ? 'Subtitle' : name.trim();
    tracks.add(
      SubtitleTrack(
        name: label,
        url: cleanUrl,
        language: _subtitleLanguageCode(label),
        format: SubtitleFormat.fromFileName(
          Uri.tryParse(cleanUrl)?.path ?? cleanUrl,
        ),
      ),
    );
  }

  final pairPattern = RegExp(r'\[([^\]]+)\]\s*(https?://[^,\s]+)');
  for (final pair in pairPattern.allMatches(raw)) {
    addTrack(pair.group(1) ?? '', pair.group(2) ?? '');
  }
  if (tracks.isEmpty) {
    final urlMatch = RegExp(r'https?://[^\s",]+').firstMatch(raw);
    if (urlMatch != null) addTrack('Subtitle', urlMatch.group(0)!);
  }
  return tracks;
}

/// Kode bahasa dari label subtitle PlayerJS. Label IDLIX lazimnya
/// "Indonesia"/"Bahasa Indonesia" yang tidak ada di peta bersama.
String? _subtitleLanguageCode(String label) {
  final lower = label.trim().toLowerCase();
  if (lower.contains('indonesia')) return 'id';
  return languageToCode(label);
}

// ---------------------------------------------------------------------------
// Playlist HLS
// ---------------------------------------------------------------------------

/// Satu varian resolusi dari playlist master HLS.
class IdlixVariant {
  const IdlixVariant({required this.url, this.height, this.bandwidth});

  /// URL playlist varian (absolut).
  final String url;

  /// Tinggi video (px) dari `RESOLUTION`, bila ada.
  final int? height;

  /// Bandwidth (bps) dari `BANDWIDTH`, bila ada.
  final int? bandwidth;
}

/// Urai varian dari playlist master HLS (`#EXT-X-STREAM-INF`).
/// URI relatif diselesaikan terhadap [masterUrl].
List<IdlixVariant> parseM3u8Variants(String playlist, Uri masterUrl) {
  final variants = <IdlixVariant>[];
  final lines = playlist.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (!line.startsWith('#EXT-X-STREAM-INF')) continue;
    int? height;
    int? bandwidth;
    final resolution = RegExp(r'RESOLUTION=\d+x(\d+)').firstMatch(line);
    if (resolution != null) {
      height = int.tryParse(resolution.group(1)!);
    }
    final bw = RegExp(r'BANDWIDTH=(\d+)').firstMatch(line);
    if (bw != null) bandwidth = int.tryParse(bw.group(1)!);
    // URI varian adalah baris non-komentar berikutnya.
    for (var j = i + 1; j < lines.length; j++) {
      final uriLine = lines[j].trim();
      if (uriLine.isEmpty || uriLine.startsWith('#')) continue;
      final resolved = masterUrl.resolve(uriLine).toString();
      variants.add(
        IdlixVariant(
          url: resolved,
          height: height ?? _heightFromUri(uriLine),
          bandwidth: bandwidth,
        ),
      );
      break;
    }
  }
  return variants;
}

int? _heightFromUri(String uri) {
  final match = RegExp(r'(2160|1440|1080|720|576|480|360|240)p?')
      .firstMatch(uri.toLowerCase());
  return match == null ? null : int.tryParse(match.group(1)!);
}

// ---------------------------------------------------------------------------
// Parse HTML dooplay (pencarian & detail)
// ---------------------------------------------------------------------------

String _cleanText(String raw) => raw.replaceAll(RegExp(r'\s+'), ' ').trim();

/// Buang akhiran tahun `" (YYYY)"` dari judul tampil.
String _stripTrailingYear(String title) {
  return title.replaceAll(RegExp(r'\s*\((?:19|20)\d{2}\)\s*$'), '').trim();
}

/// Path subjectId IDLIX dari href kartu, mis. `/movies/<slug>/`.
/// Mengembalikan null bila href bukan halaman film/serial dooplay.
String? _subjectPathFromHref(String href, Uri base) {
  final uri = base.resolve(href.trim());
  final path = uri.path;
  if (!path.contains('/movies/') && !path.contains('/tvseries/')) {
    return null;
  }
  return path.endsWith('/') ? path : '$path/';
}

/// Urai kartu hasil pencarian/featured dooplay menjadi [Title].
///
/// Struktur kartu mengikuti referensi (`article` berisi `a[href]`, `h3`,
/// `span` tahun, `img` poster) dengan fallback selector dooplay standar.
/// Serial (`/tvseries/`) disaring keluar — cakupan saat ini film saja.
/// **Belum terverifikasi live**: struktur HTML pencarian IDLIX bisa
/// berbeda; parser ini sengaja longgar (article + tautan /movies/).
List<Title> parseIdlixSearchHtml(String html, Uri base) {
  final doc = html_parser.parse(html);
  final titles = <Title>[];
  final seen = <String>{};
  for (final article in doc.querySelectorAll('article')) {
    String? subjectId;
    for (final anchor in article.querySelectorAll('a[href]')) {
      subjectId = _subjectPathFromHref(anchor.attributes['href'] ?? '', base);
      if (subjectId != null) break;
    }
    if (subjectId == null || subjectId.contains('/tvseries/')) continue;
    if (!seen.add(subjectId)) continue;

    var title = _cleanText(article.querySelector('h3')?.text ?? '');
    if (title.isEmpty) {
      title = _cleanText(
        article.querySelector('a[title]')?.attributes['title'] ?? '',
      );
    }
    if (title.isEmpty) continue;

    final img = article.querySelector('img');
    var poster = img?.attributes['src'] ?? img?.attributes['data-src'];
    if (poster != null && poster.trim().isNotEmpty) {
      poster = base.resolve(poster.trim()).toString();
    } else {
      poster = null;
    }

    int? year;
    for (final span in article.querySelectorAll('span')) {
      final found = extractYear(span.text);
      if (found.isNotEmpty) {
        year = int.tryParse(found);
        break;
      }
    }
    year ??= int.tryParse(extractYear(title));

    double? rating;
    final ratingText = article.querySelector('.rating')?.text;
    if (ratingText != null) {
      rating = double.tryParse(
        RegExp(r'\d+(?:\.\d+)?').firstMatch(ratingText)?.group(0) ?? '',
      );
    }

    titles.add(
      Title(
        provider: idlixProviderKey,
        subjectId: subjectId,
        mediaType: MediaType.movie,
        title: _stripTrailingYear(title),
        releaseYear: year,
        posterUrl: poster,
        imdbRating: rating,
      ),
    );
  }
  return titles;
}

/// Ambil `video_id` (post id WordPress) dari halaman film dooplay:
/// `meta#dooplay-ajax-counter[data-postid]` (referensi), dengan fallback
/// pola `data-postid="..."` di HTML mentah.
String? parseIdlixVideoId(String html) {
  final doc = html_parser.parse(html);
  final meta = doc.querySelector('meta#dooplay-ajax-counter');
  final fromMeta = meta?.attributes['data-postid']?.trim();
  if (fromMeta != null && fromMeta.isNotEmpty) return fromMeta;
  final match = RegExp(r'data-postid="(\d+)"').firstMatch(html);
  return match?.group(1);
}

/// Urai detail film dari halaman dooplay.
///
/// Selector mengikuti struktur dooplay standar + field yang dipakai
/// referensi (`meta[itemprop=name]`, `img[itemprop=image]`).
/// **Belum terverifikasi live** — semua field selain judul bersifat
/// best-effort dan boleh kosong.
TitleDetails parseIdlixDetailHtml(String html, String subjectId, Uri base) {
  final doc = html_parser.parse(html);

  String? metaContent(String selector) {
    final value = doc.querySelector(selector)?.attributes['content']?.trim();
    return (value == null || value.isEmpty) ? null : value;
  }

  var title =
      metaContent('meta[itemprop="name"]') ??
      _cleanText(doc.querySelector('h1')?.text ?? '');
  if (title.isEmpty) {
    title = metaContent('meta[property="og:title"]') ?? 'Unknown';
  }
  title = _stripTrailingYear(_cleanText(Uri.decodeFull(title)));

  var poster =
      doc.querySelector('img[itemprop="image"]')?.attributes['src'] ??
      metaContent('meta[itemprop="image"]') ??
      metaContent('meta[property="og:image"]');
  if (poster != null && poster.trim().isNotEmpty) {
    poster = base.resolve(poster.trim()).toString();
  } else {
    poster = null;
  }
  var backdrop = doc
      .querySelector('.backdrop img, img.backdrop')
      ?.attributes['src'];
  if (backdrop != null && backdrop.trim().isNotEmpty) {
    backdrop = base.resolve(backdrop.trim()).toString();
    if (backdrop == poster) backdrop = null;
  } else {
    backdrop = null;
  }

  String? overview;
  final paragraphs = doc
      .querySelectorAll('#info .wp-content p, .wp-content p')
      .map((p) => _cleanText(p.text))
      .where((t) => t.length > 20)
      .toList();
  if (paragraphs.isNotEmpty) {
    overview = paragraphs.take(3).join('\n\n');
  } else {
    overview = metaContent('meta[name="description"]');
  }

  final genres = doc
      .querySelectorAll('.sgeneros a')
      .map((a) => _cleanText(a.text))
      .where((g) => g.isNotEmpty)
      .toList();

  double? rating;
  final ratingText = _cleanText(
    doc.querySelector('[itemprop="ratingValue"]')?.text ?? '',
  );
  final ratingSource = ratingText.isNotEmpty
      ? ratingText
      : _cleanText(doc.querySelector('.dt_rating_vgs')?.text ?? '');
  if (ratingSource.isNotEmpty) {
    rating = double.tryParse(
      RegExp(r'\d+(?:\.\d+)?').firstMatch(ratingSource)?.group(0) ?? '',
    );
  }

  int? year;
  final dateText =
      metaContent('meta[itemprop="dateCreated"]') ??
      _cleanText(doc.querySelector('.date')?.text ?? '');
  year = int.tryParse(extractYear(dateText));
  year ??= int.tryParse(extractYear(title));

  final durationSeconds = _parseDurationSeconds(
    metaContent('meta[itemprop="duration"]') ??
        _cleanText(doc.querySelector('.runtime')?.text ?? ''),
  );

  return TitleDetails(
    title: Title(
      provider: idlixProviderKey,
      subjectId: subjectId,
      mediaType: subjectId.contains('/tvseries/')
          ? MediaType.series
          : MediaType.movie,
      title: title,
      releaseYear: year,
      overview: overview,
      posterUrl: poster,
      backdropUrl: backdrop,
      imdbRating: rating,
      durationSeconds: durationSeconds,
      genres: genres,
    ),
  );
}

/// Urai durasi dooplay: ISO8601 `PT1H52M`, `"1h 52m"`, `"112 min"`.
int? _parseDurationSeconds(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  final iso = RegExp(r'^PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?$')
      .firstMatch(text.toUpperCase());
  if (iso != null) {
    final h = int.tryParse(iso.group(1) ?? '') ?? 0;
    final m = int.tryParse(iso.group(2) ?? '') ?? 0;
    final s = int.tryParse(iso.group(3) ?? '') ?? 0;
    final total = h * 3600 + m * 60 + s;
    return total > 0 ? total : null;
  }
  final hm = RegExp(r'(\d+)\s*h(?:ours?)?\s*(\d+)?\s*m')
      .firstMatch(text.toLowerCase());
  if (hm != null) {
    final h = int.tryParse(hm.group(1)!) ?? 0;
    final m = int.tryParse(hm.group(2) ?? '') ?? 0;
    final total = h * 3600 + m * 60;
    return total > 0 ? total : null;
  }
  final minutes = RegExp(r'(\d+)\s*(?:min|menit)')
      .firstMatch(text.toLowerCase());
  if (minutes != null) {
    final m = int.tryParse(minutes.group(1)!) ?? 0;
    return m > 0 ? m * 60 : null;
  }
  return null;
}

// ---------------------------------------------------------------------------
// Client
// ---------------------------------------------------------------------------

/// Client provider IDLIX: pencarian, detail, stream HLS + subtitle.
///
/// Semua request melewati [IdlixHttpFetcher] (bawaan: Dio dengan header
/// meniru browser). Lihat catatan risiko Cloudflare di dokumentasi file.
class IdlixClient {
  IdlixClient({Dio? dio, IdlixHttpFetcher? fetcher, String? baseUrl})
    : _baseUrl = _normalizeBase(
        baseUrl ??
            Platform.environment['IDLIX_BASE_URL'] ??
            'https://tv10.idlixku.com/',
      ),
      _fetcher = fetcher ?? _dioFetcher(dio);

  final String _baseUrl;
  final IdlixHttpFetcher _fetcher;

  /// Base URL tanpa garis miring akhir.
  String get baseUrl => _baseUrl;

  Uri get _baseUri => Uri.parse('$_baseUrl/');

  // Cache halaman film terakhir (detail + streams berbagi HTML, 60 dtk,
  // pola yang sama dengan FourKHdHubClient).
  String? _cachedPageKey;
  DateTime? _cachedPageAt;
  String? _cachedPageHtml;

  // Subtitle hasil alur getVideo terakhir per subjectId, supaya
  // getSubtitles tidak mengulang alur embed.
  final Map<String, List<SubtitleTrack>> _subtitleCache = {};

  static String _normalizeBase(String raw) {
    final trimmed = raw.trim().replaceAll(RegExp(r'/+$'), '');
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null || parsed.scheme != 'https' || parsed.host.isEmpty) {
      throw const ProviderException(
        providerKey: idlixProviderKey,
        userMessage: 'Alamat IDLIX tidak valid.',
      );
    }
    return trimmed;
  }

  static IdlixHttpFetcher _dioFetcher(Dio? dio) {
    final client =
        dio ??
        Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 5),
            receiveTimeout: const Duration(seconds: 20),
            maxRedirects: 5,
            // Status non-2xx ditangani sendiri agar pesan error spesifik.
            validateStatus: (_) => true,
          ),
        );
    return (request) async {
      final response = await client.requestUri<String>(
        request.url,
        data: request.formBody,
        options: Options(
          method: request.method,
          headers: request.headers,
          responseType: ResponseType.plain,
          contentType: request.formBody == null
              ? null
              : Headers.formUrlEncodedContentType,
          validateStatus: (_) => true,
        ),
      );
      return IdlixHttpResponse(
        statusCode: response.statusCode ?? 0,
        body: response.data ?? '',
      );
    };
  }

  Map<String, String> _browserHeaders({String? referer}) => {
    'User-Agent': idlixBrowserUserAgent,
    'Accept':
        'text/html,application/xhtml+xml,application/xml;q=0.9,'
        'image/avif,image/webp,image/apng,*/*;q=0.8',
    'Accept-Language': 'en-US,en;q=0.9,id;q=0.8',
    'sec-ch-ua':
        '"Not)A;Brand";v="99", "Google Chrome";v="127", "Chromium";v="127"',
    'sec-ch-ua-mobile': '?0',
    'sec-ch-ua-platform': '"Windows"',
    'Upgrade-Insecure-Requests': '1',
    'Referer': referer ?? '$_baseUrl/',
  };

  ProviderException _statusException(int status, [Object? cause]) {
    final message = switch (status) {
      403 =>
        'IDLIX memblokir permintaan (HTTP 403, kemungkinan Cloudflare). '
            'Coba provider lain.',
      404 => 'Halaman IDLIX tidak ditemukan.',
      429 => 'IDLIX membatasi laju, coba lagi sebentar lagi.',
      >= 500 => 'Server IDLIX sedang bermasalah.',
      _ => 'Tidak bisa menjangkau IDLIX.',
    };
    return ProviderException(
      providerKey: idlixProviderKey,
      userMessage: message,
      cause: cause,
    );
  }

  Future<String> _fetch(IdlixHttpRequest request) async {
    IdlixHttpResponse response;
    try {
      response = await _fetcher(request);
    } on DioException catch (e) {
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.receiveTimeout) {
        throw const ProviderException(
          providerKey: idlixProviderKey,
          userMessage: 'IDLIX kehabisan waktu, coba lagi sebentar lagi.',
        );
      }
      final status = e.response?.statusCode;
      if (status != null) throw _statusException(status, e);
      throw ProviderException.noConnection(idlixProviderKey, e);
    } on ProviderException {
      rethrow;
    } catch (e) {
      throw ProviderException.unavailable(idlixProviderKey, e);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _statusException(response.statusCode);
    }
    return response.body;
  }

  Uri _pageUri(String subjectId) {
    final uri = _baseUri.resolve(subjectId.replaceAll(RegExp(r'^/+'), ''));
    if (uri.host != _baseUri.host) {
      throw const ProviderException(
        providerKey: idlixProviderKey,
        userMessage: 'Alamat IDLIX tidak valid.',
      );
    }
    return uri;
  }

  Future<String> _fetchMoviePage(String subjectId) async {
    final url = _pageUri(subjectId);
    final key = url.toString();
    final at = _cachedPageAt;
    if (_cachedPageKey == key &&
        at != null &&
        DateTime.now().difference(at) < const Duration(seconds: 60) &&
        _cachedPageHtml != null) {
      return _cachedPageHtml!;
    }
    final html = await _fetch(
      IdlixHttpRequest(method: 'GET', url: url, headers: _browserHeaders()),
    );
    _cachedPageKey = key;
    _cachedPageAt = DateTime.now();
    _cachedPageHtml = html;
    return html;
  }

  /// Health check: GET base URL harus 2xx.
  Future<void> healthCheck() async {
    await _fetch(
      IdlixHttpRequest(
        method: 'GET',
        url: _baseUri,
        headers: _browserHeaders(),
      ),
    );
  }

  /// Cari film di IDLIX (GET `?s=`; halaman > 1 lewat `/page/<n>/`,
  /// pola paginasi WordPress — belum terverifikasi live).
  Future<List<Title>> search(String query, {int page = 1}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final path = page <= 1 ? '' : 'page/$page/';
    final url = _baseUri.resolve(path).replace(queryParameters: {'s': trimmed});
    final html = await _fetch(
      IdlixHttpRequest(method: 'GET', url: url, headers: _browserHeaders()),
    );
    return parseIdlixSearchHtml(html, _baseUri);
  }

  /// Detail film dari halaman dooplay-nya.
  Future<TitleDetails> details(String subjectId) async {
    final html = await _fetchMoviePage(subjectId);
    return parseIdlixDetailHtml(html, subjectId, _baseUri);
  }

  /// Alur embed: halaman film → video_id → ajax → dekripsi → hash.
  Future<String> _resolveEmbedHash(String subjectId) async {
    final pageUrl = _pageUri(subjectId);
    final html = await _fetchMoviePage(subjectId);
    final videoId = parseIdlixVideoId(html);
    if (videoId == null) {
      throw const ProviderException(
        providerKey: idlixProviderKey,
        userMessage: 'Tidak menemukan pemutar IDLIX untuk judul ini.',
      );
    }

    final ajaxBody = await _fetch(
      IdlixHttpRequest(
        method: 'POST',
        url: _baseUri.resolve('wp-admin/admin-ajax.php'),
        headers: {
          ..._browserHeaders(referer: pageUrl.toString()),
          'X-Requested-With': 'XMLHttpRequest',
          'Accept': 'application/json, text/javascript, */*; q=0.01',
        },
        formBody: {
          'action': 'doo_player_ajax',
          'post': videoId,
          'nume': '1',
          'type': 'movie',
        },
      ),
    );

    Object? ajaxJson;
    try {
      ajaxJson = jsonDecode(ajaxBody);
    } catch (e) {
      throw ProviderException.unavailable(idlixProviderKey, e);
    }
    if (ajaxJson is! Map) {
      throw ProviderException.unavailable(idlixProviderKey);
    }
    final embedRaw = ajaxJson['embed_url'];
    final key = ajaxJson['key'];
    if (embedRaw == null || key is! String) {
      throw const ProviderException(
        providerKey: idlixProviderKey,
        userMessage: 'IDLIX tidak memberi tautan pemutar untuk judul ini.',
      );
    }
    final embedJson = embedRaw is String ? embedRaw : jsonEncode(embedRaw);
    final embedUrl = decryptIdlixEmbedUrl(embedJson, key);
    final hash = embedUrl == null ? null : idlixEmbedHash(embedUrl);
    if (hash == null) {
      throw const ProviderException(
        providerKey: idlixProviderKey,
        userMessage:
            'Gagal membuka tautan pemutar IDLIX, coba lagi sebentar lagi.',
      );
    }
    return hash;
  }

  /// POST getVideo ke jeniusplay.
  ///
  /// Dengan header `X-Requested-With` server membalas JSON
  /// (`videoSource`); tanpa header itu server membalas halaman pemutar
  /// yang memuat `var playerjsSubtitle` — dua panggilan terpisah persis
  /// seperti referensi IdlixDownloader.
  Future<String> _postGetVideo(String hash, {required bool xhr}) {
    return _fetch(
      IdlixHttpRequest(
        method: 'POST',
        url: Uri.parse('https://jeniusplay.com/player/index.php')
            .replace(queryParameters: {'data': hash, 'do': 'getVideo'}),
        headers: {
          'User-Agent': idlixBrowserUserAgent,
          if (xhr) 'X-Requested-With': 'XMLHttpRequest',
          'Accept': xhr ? 'application/json, text/javascript, */*; q=0.01' : 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'en-US,en;q=0.9,id;q=0.8',
          'Referer': '$_baseUrl/',
        },
        formBody: {'hash': hash, 'r': '$_baseUrl/'},
      ),
    );
  }

  /// Daftar rilis HLS untuk satu film: "Otomatis" (playlist master
  /// adaptif) + satu rilis per varian resolusi.
  ///
  /// Serial belum didukung (referensi `type=movie` saja) — melempar
  /// [ProviderException] ramah.
  Future<List<Release>> streams(
    String subjectId, {
    int season = 0,
    int episode = 0,
  }) async {
    if (subjectId.contains('/tvseries/') || season > 0 || episode > 0) {
      throw const ProviderException(
        providerKey: idlixProviderKey,
        userMessage: 'Serial dari IDLIX belum didukung, coba provider lain.',
      );
    }
    final hash = await _resolveEmbedHash(subjectId);
    // JSON videoSource + halaman pemutar (subtitle) paralel; subtitle
    // gagal tidak menggagalkan stream.
    final videoBodyFuture = _postGetVideo(hash, xhr: true);
    final subtitleBodyFuture = _postGetVideo(
      hash,
      xhr: false,
    ).then((body) => body, onError: (_) => '');
    final videoBody = await videoBodyFuture;
    _subtitleCache[subjectId] = parsePlayerJsSubtitles(
      await subtitleBodyFuture,
    );

    String? videoSource;
    try {
      final decoded = jsonDecode(videoBody);
      if (decoded is Map && decoded['videoSource'] is String) {
        videoSource = decoded['videoSource'] as String;
      }
    } catch (_) {
      // Ditangani di bawah sebagai tidak ada sumber.
    }
    final masterUrl = videoSource == null ? null : idlixM3u8Url(videoSource);
    if (masterUrl == null) {
      throw const ProviderException(
        providerKey: idlixProviderKey,
        userMessage: 'IDLIX tidak memberi sumber stream untuk judul ini.',
      );
    }

    final pageHtml = await _fetchMoviePage(subjectId);
    final title = parseIdlixDetailHtml(
      pageHtml,
      subjectId,
      _baseUri,
    ).title.title;
    final playHeaders = {
      'User-Agent': idlixBrowserUserAgent,
      'Referer': 'https://jeniusplay.com/',
    };

    Release makeRelease(String label, ReleaseQuality quality, String url) {
      return Release(
        provider: idlixProviderKey,
        filename: '$title $label',
        quality: quality,
        // HLS adaptif: pakai makna isDash ("stream adaptif, bukan file
        // unduhan") agar pemutar/unduhan memperlakukannya dengan benar.
        isDash: true,
        resourceId: hash,
        mirrors: [
          Mirror(
            label: 'IDLIX',
            resolverUrl: url,
            isDirect: true,
            headers: playHeaders,
          ),
        ],
      );
    }

    final releases = <Release>[
      makeRelease('Otomatis', ReleaseQuality.multi, masterUrl),
    ];

    // Varian resolusi dari playlist master (best-effort: bila playlist
    // gagal diambil, rilis Otomatis saja sudah cukup untuk memutar).
    try {
      final playlist = await _fetch(
        IdlixHttpRequest(
          method: 'GET',
          url: Uri.parse(masterUrl),
          headers: playHeaders,
        ),
      );
      final variants = parseM3u8Variants(playlist, Uri.parse(masterUrl))
        ..sort((a, b) => (b.height ?? 0).compareTo(a.height ?? 0));
      final seenHeights = <int>{};
      for (final variant in variants) {
        final height = variant.height;
        if (height == null || !seenHeights.add(height)) continue;
        releases.add(
          makeRelease(
            qualityLabel(height),
            qualityFromLabel(qualityLabel(height)),
            variant.url,
          ),
        );
      }
    } on ProviderException {
      // Playlist master tidak terbaca dari sini — pemutar tetap bisa
      // memutar URL master-nya langsung.
    }
    return releases;
  }

  /// Subtitle `.vtt` untuk satu film (dari halaman pemutar getVideo;
  /// hasil alur [streams] terakhir di-cache per judul).
  Future<List<SubtitleTrack>> subtitles(String subjectId) async {
    final cached = _subtitleCache[subjectId];
    if (cached != null) return cached;
    if (subjectId.contains('/tvseries/')) return const [];
    final hash = await _resolveEmbedHash(subjectId);
    final body = await _postGetVideo(hash, xhr: false);
    final tracks = parsePlayerJsSubtitles(body);
    _subtitleCache[subjectId] = tracks;
    return tracks;
  }
}
