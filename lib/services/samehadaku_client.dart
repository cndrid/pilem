/// Client Samehadaku — provider khusus **film & serial anime** (sub Indo).
///
/// Situs WordPress/Themesia (`https://samehadaku.li` default, domain dapat
/// diganti lewat Pengaturan atau `SAMEHADAKU_BASE_URL`):
/// - Pencarian: `GET /?s=<judul>`
/// - Jelajah update terbaru: `GET /anime/?order=update`
/// - Detail + daftar episode: `GET /anime/<slug>/`
/// - Stream episode/film: halaman episode menyediakan mirror langsung
///   **PixelDrain** (`pixeldrain.com/u/<id>` -> `pixeldrain.com/api/file/<id>`)
///   sebagai sumber utama (1080p/720p/480p), dan `<option value="<base64>">`
///   menuju **Blogger** (`draft.blogger.com/video.g` -> `googlevideo.com`)
///   sebagai cadangan otomatis.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../models/catalog.dart';
import 'provider_helpers.dart';
import 'pusatfilm_client.dart';

const String samehadakuProviderKey = 'samehadaku';
const String samehadakuBaseUrlSettingKey = 'samehadaku_base_url';
const String defaultSamehadakuBaseUrl = 'https://samehadaku.li';
const String samehadakuBrowserUserAgent = pusatFilmBrowserUserAgent;

const String _dartDefineSamehadakuBaseUrl = String.fromEnvironment(
  'SAMEHADAKU_BASE_URL',
);

/// Normalisasi URL dasar Samehadaku (`https://...`, tanpa garis miring akhir).
String? normalizeSamehadakuBaseUrl(String? raw) =>
    normalizePusatFilmBaseUrl(raw);

/// Pilih URL dasar Samehadaku efektif: [override] -> `--dart-define` -> env
/// `SAMEHADAKU_BASE_URL` -> [defaultSamehadakuBaseUrl].
String effectiveSamehadakuBaseUrl([String? override]) {
  return normalizeSamehadakuBaseUrl(override) ??
      normalizeSamehadakuBaseUrl(_dartDefineSamehadakuBaseUrl) ??
      normalizeSamehadakuBaseUrl(Platform.environment['SAMEHADAKU_BASE_URL']) ??
      defaultSamehadakuBaseUrl;
}

/// Normalisasi URL/path/slug anime Samehadaku menjadi slug polos, mis.
/// `https://samehadaku.li/anime/black-clover-2nd-season/` -> `'black-clover-2nd-season'`.
String normalizeSamehadakuSlug(String raw) {
  var value = raw.trim();
  if (value.isEmpty) return '';
  final parsed = Uri.tryParse(value);
  if (parsed != null && parsed.path.isNotEmpty) {
    value = parsed.path;
  }
  value = value.replaceAll(RegExp(r'^/+|/+$'), '');
  if (value.startsWith('anime/')) {
    value = value.substring('anime/'.length);
  } else {
    final idx = value.indexOf('/anime/');
    if (idx >= 0) {
      value = value.substring(idx + '/anime/'.length);
    }
  }
  value = value.replaceAll(RegExp(r'^/+|/+$'), '');
  final slashIdx = value.indexOf('/');
  if (slashIdx > 0) {
    value = value.substring(0, slashIdx);
  }
  return value;
}

ReleaseQuality _samehadakuQualityForLabel(String rawLabel) {
  final lower = rawLabel.trim().toLowerCase();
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

String _slugToDisplayTitle(String slug) {
  final cleaned = slug
      .trim()
      .replaceAll(RegExp(r'[-_]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (cleaned.isEmpty) return slug;
  return cleaned
      .split(' ')
      .map((word) => word.isEmpty ? word : word[0].toUpperCase() + word.substring(1))
      .join(' ');
}

/// Satu tautan episode pada halaman detail anime Samehadaku.
class SamehadakuEpisodeLink {
  const SamehadakuEpisodeLink({
    required this.number,
    required this.title,
    required this.url,
    this.airDate,
  });

  final int number;
  final String title;
  final String url;
  final String? airDate;
}

/// Hasil parse halaman detail anime Samehadaku.
class SamehadakuDetailsParsed {
  const SamehadakuDetailsParsed({
    required this.details,
    required this.episodeLinks,
  });

  final TitleDetails details;
  final List<SamehadakuEpisodeLink> episodeLinks;
}

/// Hasil resolve stream akhir Samehadaku siap putar di `mpv`.
class SamehadakuResolved {
  const SamehadakuResolved({
    required this.url,
    required this.headers,
    required this.label,
  });

  final String url;
  final Map<String, String> headers;
  final String label;
}

// ---------------------------------------------------------------------------
// Parser HTML murni (top-level untuk unit test langsung)
// ---------------------------------------------------------------------------

String _decodeHtml(String input) {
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

String _stripHtml(String html) {
  return _decodeHtml(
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

String? _attr(String tag, String attrName) {
  final pattern = RegExp(
    '(?:^|\\s)${RegExp.escape(attrName)}\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\'|([^\\s>]+))',
    caseSensitive: false,
  );
  final m = pattern.firstMatch(tag);
  if (m == null) return null;
  final raw = m.group(1) ?? m.group(2) ?? m.group(3);
  if (raw == null) return null;
  return _decodeHtml(raw).trim();
}

String? _meta(String html, String key) {
  final escaped = RegExp.escape(key);
  final m1 = RegExp(
    '''<meta\\b[^>]*(?:property|name)\\s*=\\s*["']$escaped["'][^>]*content\\s*=\\s*(?:"([^"]*)"|'([^']*)')[^>]*>''',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(html);
  if (m1 != null) {
    final v = (m1.group(1) ?? m1.group(2) ?? '').trim();
    return v.isEmpty ? null : _decodeHtml(v);
  }
  final m2 = RegExp(
    '''<meta\\b[^>]*content\\s*=\\s*(?:"([^"]*)"|'([^']*)')[^>]*(?:property|name)\\s*=\\s*["']$escaped["'][^>]*>''',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(html);
  if (m2 != null) {
    final v = (m2.group(1) ?? m2.group(2) ?? '').trim();
    return v.isEmpty ? null : _decodeHtml(v);
  }
  return null;
}

String? _firstImgUrl(String fragment, Uri base) {
  for (final m in RegExp(r'<img\b[^>]*>', caseSensitive: false).allMatches(fragment)) {
    final tag = m.group(0)!;
    for (final attr in const ['data-src', 'data-lazy-src', 'data-original', 'src']) {
      final raw = _attr(tag, attr);
      if (raw == null || raw.isEmpty || raw.startsWith('data:image')) continue;
      if (raw.startsWith('//')) return 'https:$raw';
      return base.resolve(raw).toString();
    }
  }
  return null;
}

/// Parse daftar anime dari HTML pencarian (`/?s=...`) maupun daftar terbaru
/// (`/anime/?order=update`).
List<Title> parseSamehadakuListingHtml(
  String html, {
  required String baseUrl,
}) {
  final base = Uri.parse(baseUrl);
  final items = <Title>[];
  final seen = <String>{};

  final articleRe = RegExp(
    r'<article\b[^>]*>(.*?)</article>',
    caseSensitive: false,
    dotAll: true,
  );
  final blocks = articleRe.allMatches(html).map((m) => m.group(0)!).toList();

  void addCard({
    required String slug,
    required String titleText,
    required MediaType mediaType,
    String? posterUrl,
  }) {
    if (slug.isEmpty || !seen.add(slug)) return;
    items.add(
      Title(
        provider: samehadakuProviderKey,
        subjectId: slug,
        mediaType: mediaType,
        title: cleanDisplayTitle(titleText),
        originalTitle:
            cleanDisplayTitle(titleText) == titleText ? null : titleText,
        posterUrl: posterUrl,
        genres: const ['Anime'],
      ),
    );
  }

  for (final block in blocks) {
    final linkMatch = RegExp(
      r'''<a\b[^>]*href\s*=\s*(?:"([^"]*?/anime/[^"#?]+/?[^"]*)"|'([^']*?/anime/[^'#?]+/?[^']*)')[^>]*>''',
      caseSensitive: false,
    ).firstMatch(block);
    if (linkMatch == null) continue;
    final href = (linkMatch.group(1) ?? linkMatch.group(2) ?? '').trim();
    final slug = normalizeSamehadakuSlug(href);
    if (slug.isEmpty) continue;

    final typeMatch = RegExp(
      r'''<div\b[^>]*class\s*=\s*["'][^"']*\btypez\b[^"']*["'][^>]*>(.*?)</div>''',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(block);
    final typeText = typeMatch == null
        ? ''
        : _stripHtml(typeMatch.group(1)!).toLowerCase();
    final mediaType =
        typeText.contains('movie') ? MediaType.movie : MediaType.series;

    var titleText = (_attr(linkMatch.group(0)!, 'title') ?? '').trim();
    if (titleText.isEmpty) {
      final ttMatch = RegExp(
        r'''<div\b[^>]*class\s*=\s*["'][^"']*\btt\b[^"']*["'][^>]*>(.*?)</div>''',
        caseSensitive: false,
        dotAll: true,
      ).firstMatch(block);
      if (ttMatch != null) {
        titleText = _stripHtml(
          ttMatch.group(1)!.replaceAll(
            RegExp(r'<h[1-5]\b[^>]*>.*?</h[1-5]>', dotAll: true, caseSensitive: false),
            '',
          ),
        );
        if (titleText.isEmpty) {
          titleText = _stripHtml(ttMatch.group(1)!);
        }
      }
    }
    if (titleText.isEmpty) {
      final hMatch = RegExp(
        r'<h[1-5]\b[^>]*>(.*?)</h[1-5]>',
        caseSensitive: false,
        dotAll: true,
      ).firstMatch(block);
      if (hMatch != null) titleText = _stripHtml(hMatch.group(1)!);
    }
    if (titleText.isEmpty) {
      final imgMatch = RegExp(r'<img\b[^>]*>', caseSensitive: false).firstMatch(block);
      if (imgMatch != null) {
        titleText =
            (_attr(imgMatch.group(0)!, 'title') ??
                    _attr(imgMatch.group(0)!, 'alt') ??
                    '')
                .trim();
      }
    }
    if (titleText.isEmpty) {
      titleText = _slugToDisplayTitle(slug);
    }

    addCard(
      slug: slug,
      titleText: titleText,
      mediaType: mediaType,
      posterUrl: _firstImgUrl(block, base),
    );
  }

  if (items.isNotEmpty) return items;

  // Fallback defensif bila template tanpa <article>.
  final fallbackLinkRe = RegExp(
    r'''<a\b[^>]*href\s*=\s*(?:"([^"]*?/anime/[^"#?]+/?[^"]*)"|'([^']*?/anime/[^'#?]+/?[^']*)')[^>]*>(.*?)</a>''',
    caseSensitive: false,
    dotAll: true,
  );
  for (final m in fallbackLinkRe.allMatches(html)) {
    final href = (m.group(1) ?? m.group(2) ?? '').trim();
    final slug = normalizeSamehadakuSlug(href);
    if (slug.isEmpty) continue;
    final tag = m.group(0)!;
    final inner = m.group(3) ?? '';
    var titleText = (_attr(tag, 'title') ?? _stripHtml(inner)).trim();
    if (titleText.isEmpty) titleText = _slugToDisplayTitle(slug);
    addCard(
      slug: slug,
      titleText: titleText,
      mediaType: MediaType.series,
      posterUrl: _firstImgUrl(inner, base),
    );
  }
  return items;
}

/// Parse halaman detail anime (`/anime/<slug>/`) termasuk metadata & `eplister`.
SamehadakuDetailsParsed parseSamehadakuDetailsHtml(
  String html, {
  required String slug,
  required String baseUrl,
}) {
  final normalizedSlug = normalizeSamehadakuSlug(slug);
  final base = Uri.parse(baseUrl);

  final h1Match = RegExp(
    r'<h1\b[^>]*>(.*?)</h1>',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(html);
  var title = h1Match == null ? '' : _stripHtml(h1Match.group(1)!);
  if (title.isEmpty) {
    title = (_meta(html, 'og:title') ?? '')
        .replaceFirst(RegExp(r'\s*[-–|]\s*Samehadaku.*$', caseSensitive: false), '')
        .trim();
  }
  if (title.isEmpty) {
    title = _slugToDisplayTitle(normalizedSlug);
  }

  final alterMatch = RegExp(
    r'''<span\b[^>]*class\s*=\s*["'][^"']*\balter\b[^"']*["'][^>]*>(.*?)</span>''',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(html);
  final originalTitle = alterMatch == null
      ? null
      : _stripHtml(alterMatch.group(1)!);

  final releasedMatch = RegExp(
    r'<b>\s*Released:\s*</b>\s*([^<]+)',
    caseSensitive: false,
  ).firstMatch(html);
  final year =
      int.tryParse(extractYear(releasedMatch?.group(1) ?? '')) ??
      int.tryParse(
        extractYear(
          RegExp(r'datePublished"\s+datetime="([^"]+)"').firstMatch(html)?.group(1) ??
              '',
        ),
      ) ??
      int.tryParse(extractYear(title));

  final typeMatch = RegExp(
    r'<b>\s*Type:\s*</b>\s*([^<]+)',
    caseSensitive: false,
  ).firstMatch(html);
  final typeStr = _stripHtml(typeMatch?.group(1) ?? '').toLowerCase();
  final mediaType =
      typeStr.contains('movie') ? MediaType.movie : MediaType.series;

  final genres = <String>['Anime'];
  final seenGenres = <String>{'anime'};
  final genxedMatch = RegExp(
    r'''<div\b[^>]*class\s*=\s*["'][^"']*\bgenxed\b[^"']*["'][^>]*>(.*?)</div>''',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(html);
  if (genxedMatch != null) {
    for (final gm in RegExp(
      r'<a\b[^>]*>(.*?)</a>',
      caseSensitive: false,
      dotAll: true,
    ).allMatches(genxedMatch.group(1)!)) {
      final g = _stripHtml(gm.group(1)!);
      if (g.isNotEmpty && seenGenres.add(g.toLowerCase())) {
        genres.add(g);
      }
    }
  }

  String? overview;
  final descMatch = RegExp(
    r'''<div\b[^>]*class\s*=\s*["'][^"']*\bentry-content\b[^"']*["'][^>]*itemprop\s*=\s*["']description["'][^>]*>(.*?)</div>''',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(html);
  if (descMatch != null) {
    final text = _stripHtml(descMatch.group(1)!);
    if (text.isNotEmpty) overview = text;
  }
  overview ??= _meta(html, 'og:description') ?? _meta(html, 'description');

  String? posterUrl = _meta(html, 'og:image');
  if (posterUrl != null && posterUrl.startsWith('//')) {
    posterUrl = 'https:$posterUrl';
  }
  if (posterUrl == null || posterUrl.isEmpty) {
    final thumbMatch = RegExp(
      r'''<div\b[^>]*class\s*=\s*["'][^"']*\bthumb\b[^"']*["'][^>]*>(.*?)</div>''',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(html);
    posterUrl = thumbMatch != null
        ? _firstImgUrl(thumbMatch.group(1)!, base)
        : _firstImgUrl(html, base);
  }

  double? rating;
  final ratingMeta = RegExp(
    r'''<meta\b[^>]*itemprop\s*=\s*["']ratingValue["'][^>]*content\s*=\s*["']([^"']+)["']''',
    caseSensitive: false,
  ).firstMatch(html);
  if (ratingMeta != null) {
    rating = double.tryParse(ratingMeta.group(1)!.trim());
  }
  if (rating == null) {
    final widthPct = RegExp(
      r'''<div\b[^>]*class\s*=\s*["'][^"']*\brtb\b[^"']*["'][^>]*>\s*<span\b[^>]*style\s*=\s*["'][^"']*width:\s*([\d.]+)%''',
      caseSensitive: false,
    ).firstMatch(html);
    if (widthPct != null) {
      final pct = double.tryParse(widthPct.group(1)!);
      if (pct != null && pct > 0) {
        rating = double.parse((pct / 10.0).toStringAsFixed(2));
      }
    }
  }

  final epLinks = <SamehadakuEpisodeLink>[];
  final seenEpUrls = <String>{};
  final eplisterMatch = RegExp(
    r'''<div\b[^>]*class\s*=\s*["'][^"']*\beplister\b[^"']*["'][^>]*>.*?<ul\b[^>]*>(.*?)</ul>''',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(html);
  final epSearchArea = eplisterMatch?.group(1) ?? html;
  final liMatches = RegExp(
    r'''<li\b[^>]*>\s*<a\b[^>]*href\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*>(.*?)</a>\s*</li>''',
    caseSensitive: false,
    dotAll: true,
  ).allMatches(epSearchArea).toList();

  var autoSeq = 1;
  for (final li in liMatches.reversed) {
    final rawHref = (li.group(1) ?? li.group(2) ?? '').trim();
    if (rawHref.isEmpty || rawHref.contains('/anime/')) continue;
    final resolvedUrl = base.resolve(rawHref).toString();
    if (!seenEpUrls.add(resolvedUrl)) continue;
    final inner = li.group(3) ?? '';

    final numMatch = RegExp(
      r'''<div\b[^>]*class\s*=\s*["'][^"']*\bepl-num\b[^"']*["'][^>]*>(.*?)</div>''',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(inner);
    final epNumText = numMatch == null ? '' : _stripHtml(numMatch.group(1)!);
    final parsedNum =
        int.tryParse(RegExp(r'\d+').firstMatch(epNumText)?.group(0) ?? '') ??
        autoSeq;
    autoSeq = parsedNum + 1;

    final titleMatch = RegExp(
      r'''<div\b[^>]*class\s*=\s*["'][^"']*\bepl-title\b[^"']*["'][^>]*>(.*?)</div>''',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(inner);
    final epTitle = titleMatch != null && _stripHtml(titleMatch.group(1)!).isNotEmpty
        ? _stripHtml(titleMatch.group(1)!)
        : 'Episode $parsedNum';

    final dateMatch = RegExp(
      r'''<div\b[^>]*class\s*=\s*["'][^"']*\bepl-date\b[^"']*["'][^>]*>(.*?)</div>''',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(inner);
    final airDate =
        dateMatch != null && _stripHtml(dateMatch.group(1)!).isNotEmpty
        ? _stripHtml(dateMatch.group(1)!)
        : null;

    epLinks.add(
      SamehadakuEpisodeLink(
        number: parsedNum,
        title: epTitle,
        url: resolvedUrl,
        airDate: airDate,
      ),
    );
  }

  epLinks.sort((a, b) => a.number.compareTo(b.number));

  final seasons = mediaType == MediaType.series && epLinks.isNotEmpty
      ? [
          Season(
            number: 1,
            name: 'Season 1',
            episodes: epLinks
                .map(
                  (e) => Episode(
                    number: e.number,
                    title: e.title,
                    airDate: e.airDate,
                  ),
                )
                .toList(),
          ),
        ]
      : const <Season>[];

  return SamehadakuDetailsParsed(
    details: TitleDetails(
      title: Title(
        provider: samehadakuProviderKey,
        subjectId: normalizedSlug,
        mediaType: mediaType,
        title: cleanDisplayTitle(title),
        originalTitle:
            originalTitle != null && originalTitle.isNotEmpty
                ? originalTitle
                : (cleanDisplayTitle(title) == title ? null : title),
        releaseYear: year,
        overview: overview,
        posterUrl: posterUrl,
        imdbRating: rating,
        genres: genres,
        seasonCount: seasons.isEmpty ? null : seasons.length,
      ),
      seasons: seasons,
    ),
    episodeLinks: epLinks,
  );
}

/// Ekstrak stream MP4 langsung **PixelDrain** (prioritas) dan cadangan **Blogger**
/// dari HTML halaman episode/film Samehadaku.
List<Release> parseSamehadakuEpisodeStreamsHtml(
  String html, {
  required String title,
  int? seasonNumber,
  int? episodeNumber,
}) {
  final epSuffix = episodeNumber != null ? ' Ep $episodeNumber' : '';
  final pixelReleases = <Release>[];
  final seenPixelIds = <String>{};

  for (final rowMatch in RegExp(
    r'''<div\b[^>]*class\s*=\s*["'][^"']*\bsoraurlx\b[^"']*["'][^>]*>(.*?)</div>''',
    caseSensitive: false,
    dotAll: true,
  ).allMatches(html)) {
    final rowHtml = rowMatch.group(1)!;
    final resMatch = RegExp(
      r'<strong\b[^>]*>(.*?)</strong>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(rowHtml);
    final resLabelRaw =
        resMatch == null ? '720p' : _stripHtml(resMatch.group(1)!);
    final resLabel = resLabelRaw.isEmpty ? '720p' : resLabelRaw;

    for (final pdMatch in RegExp(
      r'''href\s*=\s*["'](https?://(?:www\.)?pixeldrain\.com/u/([A-Za-z0-9_-]+))["']''',
      caseSensitive: false,
    ).allMatches(rowHtml)) {
      final fileId = pdMatch.group(2)!;
      if (!seenPixelIds.add(fileId)) continue;
      final quality = _samehadakuQualityForLabel(resLabel);
      final label = 'PixelDrain $resLabel';
      pixelReleases.add(
        Release(
          provider: samehadakuProviderKey,
          filename: '$title$epSuffix ($label)',
          quality: quality,
          isDash: false,
          seasonNumber: seasonNumber,
          episodeNumber: episodeNumber,
          resourceId: 'pd:$fileId',
          mirrors: [
            Mirror(
              label: label,
              resolverUrl: 'https://pixeldrain.com/api/file/$fileId',
              isDirect: true,
              headers: const {'User-Agent': samehadakuBrowserUserAgent},
            ),
          ],
        ),
      );
    }
  }

  // Fallback bila link PixelDrain muncul di luar blok soraurlx.
  if (pixelReleases.isEmpty) {
    for (final pdMatch in RegExp(
      r'https?://(?:www\.)?pixeldrain\.com/u/([A-Za-z0-9_-]+)',
      caseSensitive: false,
    ).allMatches(html)) {
      final fileId = pdMatch.group(1)!;
      if (!seenPixelIds.add(fileId)) continue;
      pixelReleases.add(
        Release(
          provider: samehadakuProviderKey,
          filename: '$title$epSuffix (PixelDrain)',
          quality: ReleaseQuality.p720,
          isDash: false,
          seasonNumber: seasonNumber,
          episodeNumber: episodeNumber,
          resourceId: 'pd:$fileId',
          mirrors: [
            Mirror(
              label: 'PixelDrain',
              resolverUrl: 'https://pixeldrain.com/api/file/$fileId',
              isDirect: true,
              headers: const {'User-Agent': samehadakuBrowserUserAgent},
            ),
          ],
        ),
      );
    }
  }

  if (pixelReleases.isNotEmpty) {
    pixelReleases.sort(
      (a, b) => resolutionValue(b.quality.label).compareTo(
        resolutionValue(a.quality.label),
      ),
    );
    return pixelReleases;
  }

  // Prioritas 2: cadangan embed Blogger dari <option value="<base64>">...</option>.
  final bloggerReleases = <Release>[];
  final seenBloggerUrls = <String>{};
  for (final optMatch in RegExp(
    r'''<option\b[^>]*value\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*>(.*?)</option>''',
    caseSensitive: false,
    dotAll: true,
  ).allMatches(html)) {
    final b64 = (optMatch.group(1) ?? optMatch.group(2) ?? '').trim();
    if (b64.length < 16) continue;
    final optLabel = _stripHtml(optMatch.group(3) ?? '');
    try {
      final decodedHtml = utf8.decode(base64Decode(b64));
      final srcMatch = RegExp(
        r'''src\s*=\s*["'](https?://[^"']*blogger\.com/video\.g\?token=[^"']+)["']''',
        caseSensitive: false,
      ).firstMatch(decodedHtml);
      if (srcMatch == null) continue;
      final bloggerUrl = _decodeHtml(srcMatch.group(1)!);
      if (!seenBloggerUrls.add(bloggerUrl)) continue;
      final quality = optLabel.isEmpty
          ? ReleaseQuality.p720
          : _samehadakuQualityForLabel(optLabel);
      final label = optLabel.isEmpty ? 'Blogger' : 'Blogger $optLabel';
      bloggerReleases.add(
        Release(
          provider: samehadakuProviderKey,
          filename: '$title$epSuffix ($label)',
          quality: quality,
          isDash: false,
          seasonNumber: seasonNumber,
          episodeNumber: episodeNumber,
          resourceId: 'blogger:${bloggerReleases.length}',
          mirrors: [
            Mirror(
              label: label,
              resolverUrl:
                  'samehadaku-blogger://${Uri.encodeComponent(bloggerUrl)}',
              isDirect: false,
            ),
          ],
        ),
      );
    } catch (_) {
      // Lewati option non-base64 / placeholder.
    }
  }

  return bloggerReleases;
}

/// Ekstrak URL video langsung `https://...googlevideo.com/videoplayback?...`
/// dari HTML `draft.blogger.com/video.g?token=...`.
String? extractBloggerVideoUrl(String html) {
  final normalized = _decodeHtml(html)
      .replaceAll(r'\u0026', '&')
      .replaceAll(r'\u003d', '=')
      .replaceAll(r'\/', '/');

  final urls = <String>[];
  for (final m in RegExp(
    r'''https://[^"'\s<>\\]+googlevideo\.com/videoplayback[^"'\s<>\\]+''',
    caseSensitive: false,
  ).allMatches(normalized)) {
    final candidate = m.group(0)!;
    if (!urls.contains(candidate)) {
      urls.add(candidate);
    }
  }
  if (urls.isEmpty) return null;
  // Utamakan itag=22 (720p) bila tersedia, selain itu URL valid pertama.
  for (final url in urls) {
    if (url.contains('itag=22')) return url;
  }
  return urls.first;
}

// ---------------------------------------------------------------------------
// Client jaringan Samehadaku
// ---------------------------------------------------------------------------

class SamehadakuClient {
  SamehadakuClient({
    Dio? dio,
    String? baseUrl,
    Future<String?> Function()? baseUrlProvider,
  }) : _dio = dio ?? createPusatFilmDio(),
       _explicitBaseUrl = normalizeSamehadakuBaseUrl(baseUrl),
       _baseUrlProvider = baseUrlProvider; // ignore: prefer_initializing_formals

  final Dio _dio;
  final String? _explicitBaseUrl;
  final Future<String?> Function()? _baseUrlProvider;

  String? _cachedDetailKey;
  DateTime? _cachedDetailAt;
  String? _cachedDetailHtml;

  void clearCache() {
    _cachedDetailKey = null;
    _cachedDetailAt = null;
    _cachedDetailHtml = null;
  }

  Future<String> resolveBaseUrl() async {
    if (_explicitBaseUrl != null) return _explicitBaseUrl;
    final fromSettings = await _baseUrlProvider?.call();
    return effectiveSamehadakuBaseUrl(fromSettings);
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
            'User-Agent': samehadakuBrowserUserAgent,
            'Accept':
                'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
            ...?headers,
          },
        ),
      );
      return response.data ?? '';
    } on DioException catch (e) {
      throw ProviderException.unavailable(samehadakuProviderKey, e);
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
    final html = await _getHtml(
      '$baseUrl/anime/$slug/',
      headers: {'Referer': '$baseUrl/'},
    );
    _cachedDetailKey = cacheKey;
    _cachedDetailAt = DateTime.now();
    _cachedDetailHtml = html;
    return html;
  }

  /// Cari anime di Samehadaku (`GET /?s=<judul>`).
  Future<List<Title>> search(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final baseUrl = await resolveBaseUrl();
    final url = '$baseUrl/?s=${Uri.encodeQueryComponent(trimmed)}';
    final html = await _getHtml(url, headers: {'Referer': '$baseUrl/'});
    return parseSamehadakuListingHtml(html, baseUrl: baseUrl);
  }

  /// Ambil daftar anime update terbaru (`GET /anime/?order=update`).
  Future<List<Title>> browse() async {
    final baseUrl = await resolveBaseUrl();
    final html = await _getHtml('$baseUrl/anime/?order=update');
    return parseSamehadakuListingHtml(html, baseUrl: baseUrl);
  }

  /// Ambil detail anime + daftar episode (`GET /anime/<slug>/`).
  Future<TitleDetails> details(String subjectId) async {
    final slug = normalizeSamehadakuSlug(subjectId);
    if (slug.isEmpty) {
      throw ProviderException.notFound(samehadakuProviderKey);
    }
    final baseUrl = await resolveBaseUrl();
    final html = await _fetchDetailHtml(slug, baseUrl);
    return parseSamehadakuDetailsHtml(
      html,
      slug: slug,
      baseUrl: baseUrl,
    ).details;
  }

  /// Ambil daftar rilis episode/film dari halaman episode Samehadaku.
  Future<List<Release>> streams(
    String subjectId, {
    int season = 0,
    int episode = 0,
  }) async {
    final slug = normalizeSamehadakuSlug(subjectId);
    if (slug.isEmpty) {
      throw ProviderException.notFound(samehadakuProviderKey);
    }
    final baseUrl = await resolveBaseUrl();
    final detailHtml = await _fetchDetailHtml(slug, baseUrl);
    final parsed = parseSamehadakuDetailsHtml(
      detailHtml,
      slug: slug,
      baseUrl: baseUrl,
    );
    if (parsed.episodeLinks.isEmpty) {
      throw const ProviderException(
        providerKey: samehadakuProviderKey,
        userMessage: 'Daftar episode Samehadaku belum tersedia.',
      );
    }

    SamehadakuEpisodeLink targetEp;
    if (episode > 0) {
      targetEp = parsed.episodeLinks.firstWhere(
        (e) => e.number == episode,
        orElse: () {
          final idx = episode - 1;
          if (idx >= 0 && idx < parsed.episodeLinks.length) {
            return parsed.episodeLinks[idx];
          }
          return parsed.episodeLinks.first;
        },
      );
    } else {
      targetEp = parsed.episodeLinks.first;
    }

    final epHtml = await _getHtml(
      targetEp.url,
      headers: {'Referer': '$baseUrl/anime/$slug/'},
    );
    final isSeries = parsed.details.title.mediaType == MediaType.series;
    final releases = parseSamehadakuEpisodeStreamsHtml(
      epHtml,
      title: parsed.details.title.title,
      seasonNumber: isSeries ? (season > 0 ? season : 1) : null,
      episodeNumber: isSeries ? targetEp.number : null,
    );
    if (releases.isEmpty) {
      throw const ProviderException(
        providerKey: samehadakuProviderKey,
        userMessage:
            'Stream PixelDrain maupun Blogger tidak ditemukan untuk episode ini.',
      );
    }
    return releases;
  }

  /// Resolve rilis Samehadaku menjadi URL MP4 siap putar (`PixelDrain` langsung
  /// atau ekstraksi `Blogger` -> `googlevideo.com`).
  Future<SamehadakuResolved> resolveRelease(Release release) async {
    if (release.mirrors.isEmpty) {
      throw const ProviderException(
        providerKey: samehadakuProviderKey,
        userMessage: 'Rilis Samehadaku tidak memiliki mirror.',
      );
    }
    final mirror = release.mirrors.first;
    if (mirror.isDirect) {
      return SamehadakuResolved(
        url: mirror.resolverUrl,
        headers: mirror.headers.isNotEmpty
            ? mirror.headers
            : const {'User-Agent': samehadakuBrowserUserAgent},
        label: mirror.label,
      );
    }

    if (mirror.resolverUrl.startsWith('samehadaku-blogger://')) {
      final encoded = mirror.resolverUrl.substring('samehadaku-blogger://'.length);
      final bloggerUrl = Uri.decodeComponent(encoded);
      final html = await _getHtml(
        bloggerUrl,
        headers: const {'Referer': 'https://draft.blogger.com/'},
      );
      final videoUrl = extractBloggerVideoUrl(html);
      if (videoUrl == null || videoUrl.isEmpty) {
        throw const ProviderException(
          providerKey: samehadakuProviderKey,
          userMessage: 'Gagal mengekstrak video dari embed Blogger Samehadaku.',
        );
      }
      return SamehadakuResolved(
        url: videoUrl,
        headers: const {
          'User-Agent': samehadakuBrowserUserAgent,
          'Referer': 'https://draft.blogger.com/',
        },
        label: mirror.label,
      );
    }

    throw const ProviderException(
      providerKey: samehadakuProviderKey,
      userMessage: 'Format mirror Samehadaku tidak dikenali.',
    );
  }
}
