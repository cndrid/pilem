/// Client PusatFilm21 — provider film Indonesia di Pilem.
///
/// Mengikuti 7 langkah integrasi:
/// 1. Base URL dapat diganti lewat Settings (`pusatfilm_base_url`) atau
///    environment/dart-define (`PUSATFILM_BASE_URL`), default
///    `https://new1.pusatfilm21info.com`.
/// 2. Pencarian (`GET /search?q=<judul>`) & beranda (`GET /`) mem-parse
///    tautan `/movie/<slug>` beserta judul dan poster TMDB.
/// 3. Detail (`GET /movie/<slug>`) mem-parse metadata + ID embed KotakAjaib
///    (`kotakajaib.me/embed/<id>`).
/// 4. Halaman embed (`GET https://kotakajaib.me/embed/<id>?autoplay=true&source=pusatfilm21new`)
///    dengan `Referer` halaman film, mengambil `data-token` & `data-p`.
/// 5. Ambil URL server (`GET https://kotakajaib.me/embed/<id>/source/<server>?t=<token>`)
///    dengan retry 1x saat `403` (token basi).
/// 6. Ekstrak MP4 langsung dari Streamtape (`innerHTML = "//streamtape.net/get_video"
///    + ...substring(a).substring(b)`) tanpa cache jangka panjang (token IP-bound).
library;

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import '../models/catalog.dart';
import 'hydrax_stream_proxy.dart';
import 'provider_helpers.dart';

const String pusatFilmProviderKey = 'pusatfilm21';
const String pusatFilmBaseUrlSettingKey = 'pusatfilm_base_url';
const String defaultPusatFilmBaseUrl = 'https://new3.pusatfilm21info.com';
const String defaultKotakAjaibBaseUrl = 'https://kotakajaib.me';
const String pusatFilmBrowserUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

const String _dartDefinePusatFilmBaseUrl = String.fromEnvironment(
  'PUSATFILM_BASE_URL',
);

/// Normalisasi URL dasar PusatFilm21 (tambahkan `https://` bila tanpa skema,
/// validasi host, dan hapus garis miring akhir). Mengembalikan `null` bila
/// kosong atau tidak valid.
String? normalizePusatFilmBaseUrl(String? raw) {
  if (raw == null) return null;
  var trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  if (!trimmed.contains('://')) {
    trimmed = 'https://$trimmed';
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return null;
  }
  final normalized = uri.replace(
    path: uri.path.replaceAll(RegExp(r'/+$'), ''),
    query: null,
    fragment: null,
  );
  return normalized.toString().replaceAll(RegExp(r'/+$'), '');
}

/// Pilih URL dasar efektif: [override] -> `--dart-define=PUSATFILM_BASE_URL`
/// -> `Platform.environment['PUSATFILM_BASE_URL']` -> [defaultPusatFilmBaseUrl].
String effectivePusatFilmBaseUrl([String? override]) {
  return normalizePusatFilmBaseUrl(override) ??
      normalizePusatFilmBaseUrl(_dartDefinePusatFilmBaseUrl) ??
      normalizePusatFilmBaseUrl(Platform.environment['PUSATFILM_BASE_URL']) ??
      defaultPusatFilmBaseUrl;
}

/// Normalisasi URL/path/slug film PusatFilm21 menjadi slug polos, mis.
/// `https://new1.pusatfilm21info.com/movie/agak-laen-2024/` -> `'agak-laen-2024'`.
String normalizePusatFilmSlug(String raw) {
  var value = raw.trim();
  if (value.isEmpty) return '';
  final parsed = Uri.tryParse(value);
  if (parsed != null && parsed.path.isNotEmpty) {
    value = parsed.path;
  }
  value = value.replaceAll(RegExp(r'^/+|/+$'), '');
  if (value.startsWith('movie/')) {
    value = value.substring('movie/'.length);
  } else {
    final movieIdx = value.indexOf('/movie/');
    if (movieIdx >= 0) {
      value = value.substring(movieIdx + '/movie/'.length);
    }
  }
  value = value.replaceAll(RegExp(r'^/+|/+$'), '');
  final slashIdx = value.indexOf('/');
  if (slashIdx > 0) {
    value = value.substring(0, slashIdx);
  }
  return value;
}

/// Ambil tahun rilis 4 digit di akhir slug (`judul-2024` -> `2024`).
int? extractYearFromSlug(String slug) {
  final match = RegExp(r'-((?:19|20)\d{2})$').firstMatch(slug.trim());
  if (match == null) return null;
  return int.tryParse(match.group(1)!);
}

/// Ubah slug menjadi judul tampil yang rapi (`agak-laen-2024` -> `'Agak Laen'`).
String slugToDisplayTitle(String slug) {
  final cleaned = slug
      .trim()
      .replaceFirst(RegExp(r'-(?:19|20)\d{2}$'), '')
      .replaceAll(RegExp(r'[-_]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (cleaned.isEmpty) return slug;
  return cleaned
      .split(' ')
      .map((word) {
        if (word.isEmpty) return word;
        return word[0].toUpperCase() + word.substring(1);
      })
      .join(' ');
}

/// Petakan nama tombol server KotakAjaib (`data-p`) ke [ReleaseQuality].
ReleaseQuality pusatFilmQualityForServer(String server) {
  final lower = server.trim().toLowerCase();
  if (lower.contains('2160') || lower.contains('4k')) {
    return ReleaseQuality.fourK;
  }
  if (lower.contains('1080')) return ReleaseQuality.p1080;
  if (lower.contains('720')) return ReleaseQuality.p720;
  if (lower.contains('480') || lower.contains('360')) {
    return ReleaseQuality.p480;
  }
  return ReleaseQuality.p720;
}

/// Format label tampil ramah untuk server KotakAjaib.
String formatPusatFilmServerLabel(String server) {
  final trimmed = server.trim();
  if (trimmed.isEmpty) return 'Stream';
  final parts = trimmed.split('-');
  final hostRaw = parts.first.toLowerCase();
  final hostLabel = switch (hostRaw) {
    'streamtape' => 'Streamtape',
    'vikingfile' => 'VikingFile',
    'hydrax' => 'Hydrax',
    'gdriveplayer' => 'GDrivePlayer',
    _ => hostRaw[0].toUpperCase() + hostRaw.substring(1),
  };
  if (parts.length == 1) return hostLabel;
  final suffix = parts.sublist(1).join(' ');
  final resMatch = RegExp(r'^\d{3,4}$').firstMatch(suffix);
  if (resMatch != null) {
    return '$hostLabel ${suffix}p';
  }
  return '$hostLabel $suffix';
}

/// Data tombol & token dari halaman embed KotakAjaib.
class KotakAjaibEmbedData {
  const KotakAjaibEmbedData({
    required this.embedId,
    required this.token,
    required this.servers,
  });

  final String embedId;
  final String token;
  final List<String> servers;
}

/// Hasil parse halaman detail `/movie/<slug>`.
class PusatFilmDetailsParsed {
  const PusatFilmDetailsParsed({required this.title, this.embedId});

  final Title title;
  final String? embedId;
}

/// Hasil resolve stream akhir PusatFilm21 (MP4 langsung + header pemutaran).
class PusatFilmResolved {
  const PusatFilmResolved({
    required this.url,
    required this.headers,
    required this.server,
    required this.label,
  });

  final String url;
  final Map<String, String> headers;
  final String server;
  final String label;
}

// ---------------------------------------------------------------------------
// Parser HTML/JS murni (top-level untuk unit test langsung)
// ---------------------------------------------------------------------------

String _decodeHtmlEntities(String input) {
  if (!input.contains('&')) return input;
  var out = input
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&ndash;', '–')
      .replaceAll('&mdash;', '—');
  out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
    final code = int.tryParse(m.group(1)!);
    return code == null ? m.group(0)! : String.fromCharCode(code);
  });
  out = out.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
    final code = int.tryParse(m.group(1)!, radix: 16);
    return code == null ? m.group(0)! : String.fromCharCode(code);
  });
  return out;
}

String _stripTags(String html) {
  return _decodeHtmlEntities(
    html
        .replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '')
        .replaceAll(
          RegExp(r'<script\b[^>]*>.*?</script>', dotAll: true, caseSensitive: false),
          ' ',
        )
        .replaceAll(
          RegExp(r'<style\b[^>]*>.*?</style>', dotAll: true, caseSensitive: false),
          ' ',
        )
        .replaceAll(RegExp(r'<[^>]+>'), ' '),
  ).replaceAll(RegExp(r'\s+'), ' ').trim();
}

String? _attrValue(String tag, String attrName) {
  final pattern = RegExp(
    '(?:^|\\s)${RegExp.escape(attrName)}\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\'|([^\\s>]+))',
    caseSensitive: false,
  );
  final match = pattern.firstMatch(tag);
  if (match == null) return null;
  final raw = match.group(1) ?? match.group(2) ?? match.group(3);
  if (raw == null) return null;
  return _decodeHtmlEntities(raw).trim();
}

String? _resolveImageUrl(String? raw, Uri base) {
  if (raw == null) return null;
  var candidate = raw.trim();
  if (candidate.isEmpty || candidate.startsWith('data:image')) return null;
  if (candidate.contains(',') && candidate.contains(' ')) {
    // Ambil kandidat pertama dari srcset.
    candidate = candidate.split(',').first.trim().split(RegExp(r'\s+')).first;
  }
  if (candidate.isEmpty || candidate.startsWith('data:image')) return null;
  if (candidate.startsWith('//')) return 'https:$candidate';
  return base.resolve(candidate).toString();
}

String? _extractPosterFromHtml(String fragment, Uri base) {
  for (final imgMatch in RegExp(
    r'<img\b[^>]*>',
    caseSensitive: false,
  ).allMatches(fragment)) {
    final tag = imgMatch.group(0)!;
    for (final attr in const [
      'data-src',
      'data-lazy-src',
      'data-original',
      'src',
      'srcset',
    ]) {
      final resolved = _resolveImageUrl(_attrValue(tag, attr), base);
      if (resolved != null) return resolved;
    }
  }
  return null;
}

String _cleanListingTitle(String raw) {
  var title = _decodeHtmlEntities(raw).replaceAll(RegExp(r'\s+'), ' ').trim();
  title = title.replaceFirst(
    RegExp(r'^(?:Nonton(?:\s+Film)?|Streaming)\s+', caseSensitive: false),
    '',
  );
  title = title.replaceFirst(
    RegExp(
      r'(?:^|\s+)(?:Sub\s+Indo(?:nesia)?|Subtitle\s+Indonesia)(?:\s+Gratis)?.*$',
      caseSensitive: false,
    ),
    '',
  );
  title = title.replaceFirst(
    RegExp(r'\s*[-–|]\s*PusatFilm\d*.*$', caseSensitive: false),
    '',
  );
  return cleanDisplayTitle(title.trim());
}

String? _metaContent(String html, String propertyOrName) {
  final escaped = RegExp.escape(propertyOrName);
  final m1 = RegExp(
    '<meta\\b[^>]*(?:property|name)\\s*=\\s*["\']$escaped["\'][^>]*content\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\')[^>]*>',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(html);
  if (m1 != null) {
    final val = (m1.group(1) ?? m1.group(2) ?? '').trim();
    return val.isEmpty ? null : _decodeHtmlEntities(val);
  }
  final m2 = RegExp(
    '<meta\\b[^>]*content\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\')[^>]*(?:property|name)\\s*=\\s*["\']$escaped["\'][^>]*>',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(html);
  if (m2 != null) {
    final val = (m2.group(1) ?? m2.group(2) ?? '').trim();
    return val.isEmpty ? null : _decodeHtmlEntities(val);
  }
  return null;
}

String _extractCardContext(String html, int anchorStart, int anchorEnd) {
  final lookbackStart = (anchorStart - 900).clamp(0, html.length);
  final lookaheadEnd = (anchorEnd + 900).clamp(0, html.length);
  final prefix = html.substring(lookbackStart, anchorStart);
  final suffix = html.substring(anchorEnd, lookaheadEnd);

  final openCardMatches = RegExp(
    r'''<(?:article|li|div)\b[^>]*(?:class\s*=\s*["'][^"']*(?:card|item|movie|film|post|grid|thumb|box)[^"']*["']|itemtype)''',
    caseSensitive: false,
  ).allMatches(prefix).toList();
  final cardStart = openCardMatches.isNotEmpty
      ? lookbackStart + openCardMatches.last.start
      : (anchorStart - 250).clamp(0, html.length);

  final closeTagMatch = RegExp(
    r'</(?:article|li)>',
    caseSensitive: false,
  ).firstMatch(suffix);
  final cardEnd = closeTagMatch != null
      ? anchorEnd + closeTagMatch.end
      : lookaheadEnd;

  return html.substring(cardStart, cardEnd.clamp(cardStart, html.length));
}

/// Parse daftar film dari HTML pencarian (`/search?q=...`) maupun beranda (`/`).
List<Title> parsePusatFilmListingHtml(
  String html, {
  required String baseUrl,
}) {
  final base = Uri.parse(baseUrl);
  final anchorRe = RegExp(
    r'''<a\b[^>]*href\s*=\s*(?:"([^"]*?/movie/[^"#?]+/?[^"]*)"|'([^']*?/movie/[^'#?]+/?[^']*)')[^>]*>(.*?)</a>''',
    caseSensitive: false,
    dotAll: true,
  );

  final bySlug = <String, Title>{};
  final titlePriority = <String, int>{};
  final order = <String>[];

  for (final match in anchorRe.allMatches(html)) {
    final rawHref = (match.group(1) ?? match.group(2) ?? '').trim();
    final slug = normalizePusatFilmSlug(rawHref);
    if (slug.isEmpty) continue;

    final anchorTag = match.group(0)!;
    final anchorInner = match.group(3) ?? '';
    final contextHtml = _extractCardContext(html, match.start, match.end);

    final headingMatch = RegExp(
      r'<h[1-5]\b[^>]*>(.*?)</h[1-5]>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(anchorInner);
    final paragraphMatch = RegExp(
      r'<p\b[^>]*>(.*?)</p>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(anchorInner);
    final cardHeadingMatch =
        headingMatch ??
        RegExp(
          r'<h[2-5]\b[^>]*>(.*?)</h[2-5]>',
          caseSensitive: false,
          dotAll: true,
        ).firstMatch(contextHtml);

    final imgAltMatch = RegExp(
      r'''<img\b[^>]*alt\s*=\s*(?:"([^"]*)"|'([^']*)')''',
      caseSensitive: false,
    ).firstMatch(anchorInner);

    // Urutkan sumber judul berdasarkan kualitasnya agar judul kartu Next.js
    // (<p> atau <img alt>) tidak tertimpa teks badge (Film, web-dl, rating).
    var rawTitle =
        (headingMatch != null ? _stripTags(headingMatch.group(1)!) : '')
            .trim();
    var priority = 0;
    if (rawTitle.isNotEmpty) {
      priority = 5;
    }
    if (rawTitle.isEmpty && paragraphMatch != null) {
      rawTitle = _stripTags(paragraphMatch.group(1)!);
      if (rawTitle.isNotEmpty) priority = 4;
    }
    if (rawTitle.isEmpty &&
        !RegExp(r'<(?:img|span)\b', caseSensitive: false)
            .hasMatch(anchorInner)) {
      rawTitle = _stripTags(anchorInner);
      if (rawTitle.isNotEmpty) priority = 4;
    }
    if (rawTitle.isEmpty) {
      rawTitle = _attrValue(anchorTag, 'title') ?? '';
      if (rawTitle.isNotEmpty) priority = 4;
    }
    if (rawTitle.isEmpty && imgAltMatch != null) {
      rawTitle = (imgAltMatch.group(1) ?? imgAltMatch.group(2) ?? '').trim();
      if (rawTitle.isNotEmpty) priority = 3;
    }
    if (rawTitle.isEmpty && cardHeadingMatch != null) {
      rawTitle = _stripTags(cardHeadingMatch.group(1)!);
      if (rawTitle.isNotEmpty) priority = 2;
    }
    if (rawTitle.isEmpty) {
      rawTitle = _stripTags(anchorInner);
      if (rawTitle.isNotEmpty) priority = 1;
    }
    var titleText = _cleanListingTitle(rawTitle);
    if (titleText.isEmpty) {
      titleText = slugToDisplayTitle(slug);
      priority = 0;
    }

    final posterUrl =
        _extractPosterFromHtml(anchorInner, base) ??
        _extractPosterFromHtml(contextHtml, base);

    final year =
        extractYearFromSlug(slug) ??
        int.tryParse(extractYear('$rawTitle ${_stripTags(contextHtml)}'));

    final existing = bySlug[slug];
    if (existing == null) {
      order.add(slug);
      titlePriority[slug] = priority;
      bySlug[slug] = Title(
        provider: pusatFilmProviderKey,
        subjectId: slug,
        mediaType: MediaType.movie,
        title: titleText,
        originalTitle: rawTitle.trim() == titleText ? null : rawTitle.trim(),
        releaseYear: year,
        posterUrl: posterUrl,
      );
    } else {
      final prevPriority = titlePriority[slug] ?? 0;
      final useNewTitle = priority > prevPriority;
      if (useNewTitle) {
        titlePriority[slug] = priority;
      }
      bySlug[slug] = Title(
        provider: pusatFilmProviderKey,
        subjectId: slug,
        mediaType: MediaType.movie,
        title: useNewTitle ? titleText : existing.title,
        releaseYear: existing.releaseYear ?? year,
        posterUrl: existing.posterUrl ?? posterUrl,
      );
    }
  }

  return order.map((slug) => bySlug[slug]!).toList();
}

/// Parse halaman detail `/movie/<slug>` (judul, tahun, sinopsis, poster, embed ID).
PusatFilmDetailsParsed parsePusatFilmDetailsHtml(
  String html, {
  required String slug,
  required String baseUrl,
}) {
  final normalizedSlug = normalizePusatFilmSlug(slug);
  final base = Uri.parse(baseUrl);

  final h1Match = RegExp(
    r'<h1\b[^>]*>(.*?)</h1>',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(html);
  var rawTitle = h1Match == null ? null : _stripTags(h1Match.group(1)!);
  if (h1Match != null) {
    final h1ImgAlt = RegExp(
      r'''<img\b[^>]*alt\s*=\s*(?:"([^"]*)"|'([^']*)')''',
      caseSensitive: false,
    ).firstMatch(h1Match.group(1)!);
    final altText = (h1ImgAlt?.group(1) ?? h1ImgAlt?.group(2) ?? '').trim();
    if (altText.isNotEmpty) {
      rawTitle = altText;
    }
  }
  if (rawTitle == null || _cleanListingTitle(rawTitle).isEmpty) {
    rawTitle = _metaContent(html, 'og:title');
  }
  if (rawTitle == null || rawTitle.isEmpty) {
    final titleTag = RegExp(
      r'<title\b[^>]*>(.*?)</title>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(html);
    if (titleTag != null) {
      rawTitle = _stripTags(titleTag.group(1)!);
    }
  }

  var displayTitle = rawTitle == null ? '' : _cleanListingTitle(rawTitle);
  displayTitle = displayTitle
      .replaceFirst(RegExp(r'\s*\((?:19|20)\d{2}\)\s*$'), '')
      .trim();
  if (displayTitle.isEmpty) {
    displayTitle = slugToDisplayTitle(normalizedSlug);
  }

  final year =
      extractYearFromSlug(normalizedSlug) ??
      (rawTitle == null ? null : int.tryParse(extractYear(rawTitle))) ??
      int.tryParse(extractYear(_metaContent(html, 'og:title') ?? ''));

  String? overview;
  for (final pattern in [
    RegExp(
      r'''<(?:div|p|section)\b[^>]*(?:class|id)\s*=\s*["'][^"']*(?:sinopsis|synopsis|entry-content|movie-desc|description)[^"']*["'][^>]*>(.*?)</(?:div|p|section)>''',
      caseSensitive: false,
      dotAll: true,
    ),
    RegExp(
      r'''<[^>]*itemprop\s*=\s*["']description["'][^>]*>(.*?)</[^>]+>''',
      caseSensitive: false,
      dotAll: true,
    ),
  ]) {
    final m = pattern.firstMatch(html);
    if (m != null) {
      final candidate = _stripTags(m.group(1)!);
      if (candidate.length >= 20) {
        overview = candidate;
        break;
      }
    }
  }
  overview ??= _metaContent(html, 'og:description');
  overview ??= _metaContent(html, 'description');

  String? posterUrl = _resolveImageUrl(_metaContent(html, 'og:image'), base);
  if (posterUrl == null) {
    final tmdbPoster = RegExp(
      r'''https?://image\.tmdb\.org/t/p/[^"'\s<>]+''',
      caseSensitive: false,
    ).firstMatch(html);
    if (tmdbPoster != null) {
      posterUrl = tmdbPoster.group(0);
    }
  }
  posterUrl ??= _extractPosterFromHtml(html, base);

  final genres = <String>[];
  final seenGenres = <String>{};
  for (final gm in RegExp(
    r'''<a\b[^>]*href\s*=\s*["'][^"']*/genre/[^"']*["'][^>]*>(.*?)</a>''',
    caseSensitive: false,
    dotAll: true,
  ).allMatches(html)) {
    final g = _stripTags(gm.group(1)!);
    if (g.isNotEmpty && seenGenres.add(g.toLowerCase())) {
      genres.add(g);
    }
  }

  String? country;
  final countryLinks = RegExp(
    r'''<a\b[^>]*href\s*=\s*["'][^"']*/country/[^"']*["'][^>]*>(.*?)</a>''',
    caseSensitive: false,
    dotAll: true,
  ).allMatches(html).map((m) => _stripTags(m.group(1)!)).where((s) => s.isNotEmpty).toList();
  if (countryLinks.isNotEmpty) {
    country = countryLinks.join(', ');
  } else {
    final countryText = RegExp(
      r'(?:Negara|Country)\s*:\s*([^<\n\r]+)',
      caseSensitive: false,
    ).firstMatch(_stripTags(html));
    if (countryText != null) {
      country = countryText.group(1)!.trim();
    }
  }

  double? rating;
  final ratingMatch = RegExp(
    r'(?:IMDb|Rating)\s*[:/]?\s*(\d(?:\.\d)?)',
    caseSensitive: false,
  ).firstMatch(_stripTags(html));
  if (ratingMatch != null) {
    final parsed = double.tryParse(ratingMatch.group(1)!);
    if (parsed != null && parsed > 0 && parsed <= 10) {
      rating = parsed;
    }
  }

  final embedMatch = RegExp(
    r'kotakajaib\.me/embed/([A-Za-z0-9_-]+)',
    caseSensitive: false,
  ).firstMatch(html);

  return PusatFilmDetailsParsed(
    title: Title(
      provider: pusatFilmProviderKey,
      subjectId: normalizedSlug,
      mediaType: MediaType.movie,
      title: displayTitle,
      originalTitle:
          rawTitle == null || rawTitle.trim() == displayTitle
              ? null
              : rawTitle.trim(),
      releaseYear: year,
      overview: overview,
      posterUrl: posterUrl,
      imdbRating: rating,
      genres: genres,
      country: country,
    ),
    embedId: embedMatch?.group(1),
  );
}

/// Parse `data-token` dan daftar tombol `data-p` dari halaman embed KotakAjaib.
KotakAjaibEmbedData parseKotakAjaibEmbedHtml(
  String html, {
  required String embedId,
}) {
  final tokenMatch = RegExp(
    r'''data-token\s*=\s*(?:"([^"]+)"|'([^']+)')''',
    caseSensitive: false,
  ).firstMatch(html);
  final token = (tokenMatch?.group(1) ?? tokenMatch?.group(2) ?? '').trim();

  final servers = <String>[];
  final seen = <String>{};
  for (final m in RegExp(
    r'''data-p\s*=\s*(?:"([^"]+)"|'([^']+)')''',
    caseSensitive: false,
  ).allMatches(html)) {
    final server = (m.group(1) ?? m.group(2) ?? '').trim();
    if (server.isNotEmpty && seen.add(server)) {
      servers.add(server);
    }
  }

  return KotakAjaibEmbedData(
    embedId: embedId,
    token: token,
    servers: servers,
  );
}

/// Ekstrak URL MP4 langsung dari HTML embed Streamtape.
///
/// Mencari pola JS seperti:
/// `innerHTML = "//streamtape.net/get_video" + ''+ ('xnftbid=...&token=...').substring(3).substring(1)`
/// dan merangkai `https://streamtape.net/get_video` + hasil `.substring(...)`.
String? extractStreamtapeVideoUrl(
  String html, {
  String embedHost = 'streamtape.net',
}) {
  final linePattern = RegExp(
    r'''(?:getElementById\(\s*['"]([^'"]+)['"]\s*\)\s*\.\s*)?innerHTML\s*=\s*(['"])((?:https?:)?//[^'"]*get_v[^'"]*|/get_v[^'"]*)\2(?:\s*\+\s*(?:['"]['"]\s*\+\s*)?|\s*\+\s*)\(?\s*(['"])([^'"]+)\4\s*\)?((?:\s*\.\s*substring\(\s*\d+(?:\s*,\s*\d+)?\s*\))+)''',
    caseSensitive: false,
  );

  final subArgRe = RegExp(r'\.\s*substring\(\s*(\d+)(?:\s*,\s*(\d+))?\s*\)');
  String? fallbackCandidate;
  String? preferredCandidate;

  for (final match in linePattern.allMatches(html)) {
    final elementId = (match.group(1) ?? '').toLowerCase();
    final prefixRaw = match.group(3)!;
    var tokenPart = match.group(5)!;
    final subChain = match.group(6)!;

    for (final sub in subArgRe.allMatches(subChain)) {
      final start = int.parse(sub.group(1)!);
      final end = sub.group(2) == null ? null : int.parse(sub.group(2)!);
      if (start >= tokenPart.length) {
        tokenPart = '';
        break;
      }
      if (end != null) {
        final clampedEnd = end.clamp(start, tokenPart.length);
        tokenPart = tokenPart.substring(start, clampedEnd);
      } else {
        tokenPart = tokenPart.substring(start);
      }
    }

    if (tokenPart.isEmpty || !tokenPart.contains('token=')) {
      continue;
    }

    final prefix = switch (prefixRaw) {
      _ when prefixRaw.startsWith('//') => 'https:$prefixRaw',
      _ when prefixRaw.startsWith('/') => 'https://$embedHost$prefixRaw',
      _ => prefixRaw,
    };
    final fullUrl = '$prefix$tokenPart';
    if (Uri.tryParse(fullUrl) == null || !fullUrl.contains('get_video')) {
      continue;
    }

    fallbackCandidate = fullUrl;
    if (elementId == 'robotlink' || elementId.contains('ideoolink')) {
      preferredCandidate = fullUrl;
    }
  }

  return preferredCandidate ?? fallbackCandidate;
}

// ---------------------------------------------------------------------------
// DNS-over-HTTPS (DoH) resolver untuk melewati pemblokiran DNS ISP
// ---------------------------------------------------------------------------

final Map<String, ({InternetAddress address, DateTime expiresAt})>
_dohDnsCache = {};
final Map<String, Future<InternetAddress?>> _dohInFlight = {};
final HttpClient _dohHttpClient = HttpClient()
  ..connectionTimeout = const Duration(seconds: 2)
  ..idleTimeout = const Duration(seconds: 30);

Future<InternetAddress?> _resolveViaDoh(String host) {
  final now = DateTime.now();
  final cached = _dohDnsCache[host];
  if (cached != null && now.isBefore(cached.expiresAt)) {
    return Future.value(cached.address);
  }
  final existing = _dohInFlight[host];
  if (existing != null) return existing;

  final future = _fetchDohAddress(host);
  _dohInFlight[host] = future;
  return future.whenComplete(() => _dohInFlight.remove(host));
}

Future<InternetAddress?> _fetchDohAddress(String host) async {
  for (final endpoint in [
    'https://1.1.1.1/dns-query?name=${Uri.encodeQueryComponent(host)}&type=A',
    'https://1.0.0.1/dns-query?name=${Uri.encodeQueryComponent(host)}&type=A',
  ]) {
    try {
      final req = await _dohHttpClient
          .getUrl(Uri.parse(endpoint))
          .timeout(const Duration(seconds: 2));
      req.headers.set('Accept', 'application/dns-json');
      final res = await req.close().timeout(const Duration(seconds: 2));
      if (res.statusCode != 200) {
        await res.drain<void>().catchError((_) {});
        continue;
      }
      final body = await res.transform(utf8.decoder).join();
      final json = jsonDecode(body);
      if (json is! Map) continue;
      final answers = json['Answer'];
      if (answers is! List) continue;
      for (final item in answers) {
        if (item is Map && item['type'] == 1 && item['data'] is String) {
          final parsed = InternetAddress.tryParse(item['data'] as String);
          if (parsed != null) {
            _dohDnsCache[host] = (
              address: parsed,
              expiresAt: DateTime.now().add(const Duration(minutes: 30)),
            );
            return parsed;
          }
        }
      }
    } catch (_) {
      // Coba endpoint DoH berikutnya.
    }
  }
  return null;
}

/// Buat instance [Dio] untuk PusatFilm21 dengan dukungan DoH (Cloudflare
/// 1.1.1.1 / 1.0.0.1) agar domain yang diblokir DNS ISP tetap bisa diakses langsung.
Dio createPusatFilmDio() {
  final dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 15),
      headers: {'User-Agent': pusatFilmBrowserUserAgent},
      maxRedirects: 5,
    ),
  );
  dio.httpClientAdapter = IOHttpClientAdapter(
    createHttpClient: () {
      final client = HttpClient();
      client.connectionTimeout = const Duration(seconds: 10);
      client.idleTimeout = const Duration(seconds: 30);
      client.maxConnectionsPerHost = 6;
      client.connectionFactory =
          (Uri uri, String? proxyHost, int? proxyPort) async {
            final host = uri.host;
            final port = uri.port;
            if (proxyHost == null &&
                InternetAddress.tryParse(host) == null &&
                host != 'localhost') {
              final dohIp = await _resolveViaDoh(host);
              if (dohIp != null) {
                final task = await Socket.startConnect(dohIp, port);
                if (uri.scheme == 'https') {
                  return ConnectionTask.fromSocket(
                    task.socket.then(
                      (socket) => SecureSocket.secure(socket, host: host),
                    ),
                    task.cancel,
                  );
                }
                return task;
              }
            }
            final task = await Socket.startConnect(host, port);
            if (uri.scheme == 'https') {
              return ConnectionTask.fromSocket(
                task.socket.then(
                  (socket) => SecureSocket.secure(socket, host: host),
                ),
                task.cancel,
              );
            }
            return task;
          };
      return client;
    },
  );
  return dio;
}

// ---------------------------------------------------------------------------
// Client jaringan PusatFilm21
// ---------------------------------------------------------------------------

class PusatFilmClient {
  PusatFilmClient({
    Dio? dio,
    String? baseUrl,
    Future<String?> Function()? baseUrlProvider,
    String kotakAjaibBaseUrl = defaultKotakAjaibBaseUrl,
    HydraxStreamProxy? hydraxProxy,
  }) : _dio = dio ?? createPusatFilmDio(),
       _explicitBaseUrl = normalizePusatFilmBaseUrl(baseUrl),
       _baseUrlProvider = baseUrlProvider, // ignore: prefer_initializing_formals
       _kotakAjaibBaseUrl =
           normalizePusatFilmBaseUrl(kotakAjaibBaseUrl) ??
           defaultKotakAjaibBaseUrl,
       _hydraxProxy = hydraxProxy; // ignore: prefer_initializing_formals

  final Dio _dio;
  final String? _explicitBaseUrl;
  final Future<String?> Function()? _baseUrlProvider;
  final String _kotakAjaibBaseUrl;
  HydraxStreamProxy? _hydraxProxy;

  HydraxStreamProxy get _proxy =>
      _hydraxProxy ??= HydraxStreamProxy(dio: _dio);

  Future<void> close() async {
    await _hydraxProxy?.close();
    _hydraxProxy = null;
  }

  // Cache singkat HTML halaman detail (60 detik) dan rilis Hydrax (3 menit)
  // supaya klik Putar sesaat setelah membuka detail tidak mengulang hop.
  // URL MP4 Streamtape TIDAK pernah di-cache di sini.
  String? _cachedDetailKey;
  DateTime? _cachedDetailAt;
  String? _cachedDetailHtml;
  final Map<String, ({List<Release> releases, DateTime expiresAt})>
  _cachedHydraxStreams = {};

  void clearCache() {
    _cachedDetailKey = null;
    _cachedDetailAt = null;
    _cachedDetailHtml = null;
    _cachedHydraxStreams.clear();
  }

  Future<String> resolveBaseUrl() async {
    if (_explicitBaseUrl != null) return _explicitBaseUrl;
    final fromSettings = await _baseUrlProvider?.call();
    return effectivePusatFilmBaseUrl(fromSettings);
  }

  Future<String> _getHtml(
    String url, {
    Map<String, String>? headers,
  }) async {
    try {
      final response = await _dio.get<String>(
        url,
        options: Options(
          responseType: ResponseType.plain,
          headers: {
            'User-Agent': pusatFilmBrowserUserAgent,
            'Accept':
                'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
            ...?headers,
          },
        ),
      );
      return response.data ?? '';
    } on DioException catch (e) {
      throw ProviderException.unavailable(pusatFilmProviderKey, e);
    }
  }

  Future<String> _fetchDetailHtml(String slug, String baseUrl) async {
    final cacheKey = '$baseUrl|$slug';
    final cachedAt = _cachedDetailAt;
    if (_cachedDetailKey == cacheKey &&
        cachedAt != null &&
        _cachedDetailHtml != null &&
        DateTime.now().difference(cachedAt) < const Duration(seconds: 60)) {
      return _cachedDetailHtml!;
    }
    final movieUrl = '$baseUrl/movie/$slug';
    final html = await _getHtml(movieUrl, headers: {'Referer': '$baseUrl/'});
    _cachedDetailKey = cacheKey;
    _cachedDetailAt = DateTime.now();
    _cachedDetailHtml = html;
    return html;
  }

  /// Cari film di PusatFilm21 (`GET /search?q=<judul>`).
  Future<List<Title>> search(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final baseUrl = await resolveBaseUrl();
    final url = '$baseUrl/search?q=${Uri.encodeQueryComponent(trimmed)}';
    final html = await _getHtml(url, headers: {'Referer': '$baseUrl/'});
    return parsePusatFilmListingHtml(html, baseUrl: baseUrl);
  }

  /// Ambil daftar film beranda (`GET /`).
  Future<List<Title>> browse() async {
    final baseUrl = await resolveBaseUrl();
    final html = await _getHtml('$baseUrl/');
    return parsePusatFilmListingHtml(html, baseUrl: baseUrl);
  }

  /// Ambil metadata detail film (`GET /movie/<slug>`).
  Future<TitleDetails> details(String subjectId) async {
    final slug = normalizePusatFilmSlug(subjectId);
    if (slug.isEmpty) {
      throw ProviderException.notFound(pusatFilmProviderKey);
    }
    final baseUrl = await resolveBaseUrl();
    final html = await _fetchDetailHtml(slug, baseUrl);
    final parsed = parsePusatFilmDetailsHtml(
      html,
      slug: slug,
      baseUrl: baseUrl,
    );
    return TitleDetails(title: parsed.title);
  }

  String _kotakEmbedUrl(String embedId) =>
      '$_kotakAjaibBaseUrl/embed/$embedId?autoplay=true&source=pusatfilm21new';

  Future<KotakAjaibEmbedData> _fetchKotakAjaibEmbed(
    String embedId, {
    required String movieReferer,
  }) async {
    final html = await _getHtml(
      _kotakEmbedUrl(embedId),
      headers: {'Referer': movieReferer},
    );
    return parseKotakAjaibEmbedHtml(html, embedId: embedId);
  }

  /// Ambil daftar rilis server KotakAjaib: prioritaskan **Hydrax** (CDN
  /// Cloudflare cepat), dengan **Streamtape** sebagai cadangan bila Hydrax
  /// tidak tersedia atau gagal diurai.
  Future<List<Release>> streams(String subjectId) async {
    final slug = normalizePusatFilmSlug(subjectId);
    if (slug.isEmpty) {
      throw ProviderException.notFound(pusatFilmProviderKey);
    }
    final baseUrl = await resolveBaseUrl();
    final cacheKey = '$baseUrl|$slug';
    final cachedHydrax = _cachedHydraxStreams[cacheKey];
    if (cachedHydrax != null &&
        DateTime.now().isBefore(cachedHydrax.expiresAt)) {
      return cachedHydrax.releases;
    }
    final movieUrl = '$baseUrl/movie/$slug';
    final detailHtml = await _fetchDetailHtml(slug, baseUrl);
    final parsed = parsePusatFilmDetailsHtml(
      detailHtml,
      slug: slug,
      baseUrl: baseUrl,
    );
    final embedId = parsed.embedId;
    if (embedId == null || embedId.isEmpty) {
      throw const ProviderException(
        providerKey: pusatFilmProviderKey,
        userMessage: 'Embed player KotakAjaib tidak ditemukan di PusatFilm21.',
      );
    }

    final embed = await _fetchKotakAjaibEmbed(embedId, movieReferer: movieUrl);

    // Prioritas 1: server Hydrax (lebih cepat via Cloudflare CDN).
    final hydraxServer = embed.servers
        .where((s) => s.toLowerCase().contains('hydrax'))
        .firstOrNull;
    if (hydraxServer != null) {
      try {
        final hydraxEmbedUrl = await _requestServerEmbedUrlWithRetry(
          embedId: embedId,
          server: hydraxServer,
          token: embed.token,
          movieReferer: movieUrl,
        );
        final hydraxHtml = await _getHtml(
          hydraxEmbedUrl,
          headers: {'Referer': '$_kotakAjaibBaseUrl/'},
        );
        final info = parseHydraxEmbedHtml(hydraxHtml);
        if (info != null && info.sources.isNotEmpty) {
          final releases = info.sources.map((src) {
            final label = 'Hydrax ${src.label}';
            return Release(
              provider: pusatFilmProviderKey,
              filename: '${parsed.title.title} ($label)',
              quality: pusatFilmQualityForServer(src.label),
              codec: src.codec.toUpperCase(),
              sizeBytes: src.size,
              isDash: false,
              resourceId: '$embedId|$hydraxServer|${src.resId}',
              mirrors: [
                Mirror(
                  label: label,
                  resolverUrl: 'hydrax://${info.md5Id}/${src.resId}/${src.size}',
                  isDirect: false,
                  headers: {
                    'X-Hydrax-Domain': src.domain,
                    if (src.fallbackDomains.isNotEmpty)
                      'X-Hydrax-Domains': src.fallbackDomains.join(','),
                    'X-PusatFilm-Referer': movieUrl,
                  },
                ),
              ],
            );
          }).toList();
          _cachedHydraxStreams[cacheKey] = (
            releases: releases,
            expiresAt: DateTime.now().add(const Duration(minutes: 3)),
          );
          return releases;
        }
      } catch (_) {
        // Hydrax gagal -> lanjut fallback Streamtape di bawah.
      }
    }

    // Prioritas 2: cadangan server Streamtape.
    final streamtapeServers = embed.servers
        .where((s) => s.toLowerCase().contains('streamtape'))
        .toList();
    if (streamtapeServers.isEmpty) {
      throw const ProviderException(
        providerKey: pusatFilmProviderKey,
        userMessage:
            'Server Hydrax maupun Streamtape tidak tersedia untuk film ini di PusatFilm21.',
      );
    }

    return streamtapeServers.map((server) {
      final label = formatPusatFilmServerLabel(server);
      return Release(
        provider: pusatFilmProviderKey,
        filename: '${parsed.title.title} ($label)',
        quality: pusatFilmQualityForServer(server),
        isDash: false,
        resourceId: '$embedId|$server',
        mirrors: [
          Mirror(
            label: label,
            resolverUrl: 'kotakajaib://$embedId/$server',
            isDirect: false,
            headers: {
              'X-PusatFilm-Referer': movieUrl,
              if (embed.token.isNotEmpty) 'X-KotakAjaib-Token': embed.token,
            },
          ),
        ],
      );
    }).toList();
  }

  Future<String> _requestServerEmbedUrlWithRetry({
    required String embedId,
    required String server,
    required String token,
    required String movieReferer,
  }) async {
    var currentToken = token.trim();
    if (currentToken.isEmpty) {
      final embed = await _fetchKotakAjaibEmbed(
        embedId,
        movieReferer: movieReferer,
      );
      currentToken = embed.token;
    }
    try {
      return await _requestServerEmbedUrl(
        embedId: embedId,
        server: server,
        token: currentToken,
      );
    } on _StaleKotakAjaibTokenException {
      final freshEmbed = await _fetchKotakAjaibEmbed(
        embedId,
        movieReferer: movieReferer,
      );
      if (freshEmbed.token.isEmpty) {
        throw const ProviderException(
          providerKey: pusatFilmProviderKey,
          userMessage: 'Token KotakAjaib kedaluwarsa dan gagal diperbarui.',
        );
      }
      try {
        return await _requestServerEmbedUrl(
          embedId: embedId,
          server: server,
          token: freshEmbed.token,
        );
      } on _StaleKotakAjaibTokenException {
        throw const ProviderException(
          providerKey: pusatFilmProviderKey,
          userMessage: 'Token KotakAjaib ditolak (403) setelah percobaan ulang.',
        );
      }
    } on FormatException catch (e) {
      throw ProviderException(
        providerKey: pusatFilmProviderKey,
        userMessage: 'Respons JSON KotakAjaib tidak valid.',
        cause: e,
      );
    }
  }

  Future<String> _requestServerEmbedUrl({
    required String embedId,
    required String server,
    required String token,
  }) async {
    final url =
        '$_kotakAjaibBaseUrl/embed/$embedId/source/$server'
        '?t=${Uri.encodeQueryComponent(token)}';
    final response = await _dio.get<dynamic>(
      url,
      options: Options(
        responseType: ResponseType.plain,
        validateStatus: (status) => status != null && status < 500,
        headers: {
          'User-Agent': pusatFilmBrowserUserAgent,
          'Referer': _kotakEmbedUrl(embedId),
          'X-Requested-With': 'XMLHttpRequest',
          'Accept': 'application/json, text/plain, */*',
        },
      ),
    );
    if (response.statusCode == 403) {
      throw const _StaleKotakAjaibTokenException();
    }
    if ((response.statusCode ?? 500) >= 400) {
      throw ProviderException(
        providerKey: pusatFilmProviderKey,
        userMessage:
            'KotakAjaib menolak permintaan server (${response.statusCode}).',
      );
    }
    final raw = response.data;
    final dynamic decoded = raw is String ? jsonDecode(raw) : raw;
    if (decoded is Map && decoded['u'] is String) {
      final u = (decoded['u'] as String).trim();
      if (u.isNotEmpty) {
        return u.startsWith('//') ? 'https:$u' : u;
      }
    }
    throw const ProviderException(
      providerKey: pusatFilmProviderKey,
      userMessage: 'Respons server KotakAjaib tidak berisi URL stream.',
    );
  }

  /// Resolve rilis PusatFilm21 menjadi URL stream siap putar (proxy Range lokal
  /// untuk **Hydrax** atau URL MP4 langsung **Streamtape**).
  Future<PusatFilmResolved> resolveRelease(Release release) async {
    if (release.mirrors.isEmpty) {
      throw const ProviderException(
        providerKey: pusatFilmProviderKey,
        userMessage: 'Rilis PusatFilm21 tidak memiliki mirror.',
      );
    }
    final mirror = release.mirrors.first;
    final uri = Uri.tryParse(mirror.resolverUrl);
    if (uri == null) {
      throw const ProviderException(
        providerKey: pusatFilmProviderKey,
        userMessage: 'Format mirror PusatFilm21 tidak dikenali.',
      );
    }

    if (uri.scheme == 'hydrax') {
      final md5Id = int.tryParse(uri.host);
      final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      final resId = segments.isNotEmpty ? int.tryParse(segments[0]) : null;
      final size = segments.length >= 2 ? int.tryParse(segments[1]) : null;
      final domain = (mirror.headers['X-Hydrax-Domain'] ?? '').trim();
      final fallbackRaw = mirror.headers['X-Hydrax-Domains'] ?? '';
      final fallbackDomains = fallbackRaw
          .split(',')
          .map((d) => d.trim())
          .where((d) => d.isNotEmpty)
          .toList();
      if (md5Id == null ||
          resId == null ||
          size == null ||
          size <= 0 ||
          domain.isEmpty) {
        throw const ProviderException(
          providerKey: pusatFilmProviderKey,
          userMessage: 'Metadata stream Hydrax tidak lengkap.',
        );
      }
      final proxyUrl = await _proxy.registerSession(
        HydraxStreamSession(
          md5Id: md5Id,
          resId: resId,
          size: size,
          domain: domain,
          fallbackDomains: fallbackDomains,
        ),
      );
      return PusatFilmResolved(
        url: proxyUrl,
        headers: const {},
        server: 'hydrax',
        label: mirror.label,
      );
    }

    if (uri.scheme != 'kotakajaib' || uri.host.isEmpty) {
      throw const ProviderException(
        providerKey: pusatFilmProviderKey,
        userMessage: 'Format mirror PusatFilm21 tidak dikenali.',
      );
    }
    final embedId = uri.host;
    final server = uri.path.replaceFirst(RegExp(r'^/+'), '');
    if (server.isEmpty) {
      throw const ProviderException(
        providerKey: pusatFilmProviderKey,
        userMessage: 'Nama server KotakAjaib kosong.',
      );
    }

    final movieReferer =
        mirror.headers['X-PusatFilm-Referer'] ?? '${await resolveBaseUrl()}/';
    final streamtapeEmbedUrl = await _requestServerEmbedUrlWithRetry(
      embedId: embedId,
      server: server,
      token: mirror.headers['X-KotakAjaib-Token'] ?? '',
      movieReferer: movieReferer,
    );

    final embedHost = Uri.tryParse(streamtapeEmbedUrl)?.host;
    final effectiveHost = (embedHost != null && embedHost.isNotEmpty)
        ? embedHost
        : 'streamtape.net';

    final streamtapeHtml = await _getHtml(
      streamtapeEmbedUrl,
      headers: {'Referer': '$_kotakAjaibBaseUrl/'},
    );
    final mp4Url = extractStreamtapeVideoUrl(
      streamtapeHtml,
      embedHost: effectiveHost,
    );
    if (mp4Url == null || mp4Url.isEmpty) {
      throw const ProviderException(
        providerKey: pusatFilmProviderKey,
        userMessage:
            'Gagal mengekstrak video MP4 langsung dari halaman Streamtape.',
      );
    }

    return PusatFilmResolved(
      url: mp4Url,
      headers: const {
        'Referer': 'https://streamtape.net/',
        'User-Agent': pusatFilmBrowserUserAgent,
      },
      server: server,
      label: mirror.label,
    );
  }
}

class _StaleKotakAjaibTokenException implements Exception {
  const _StaleKotakAjaibTokenException();
}
