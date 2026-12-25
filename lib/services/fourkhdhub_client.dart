/// Client 4KHDHub — provider cadangan Pilem M0.
///
/// Situs web publik yang di-scrape (HTML, tanpa auth/token). Mencari
/// lewat GET `?s=`, mem-parse kartu/detail/rilis dari HTML, lalu
/// me-resolve mirror lewat rantai HubCloud → HubDrive → GreenMotors
/// dengan penilaian kandidat + preflight Range.
///
/// CATATAN SUBTITLE: capability provider mengklaim mendukung subtitle,
/// tetapi tidak ditemukan logika pengambilan subtitle apa pun di kode
/// target (`provider-notes.md` §2.6) — sampai terbukti sebaliknya,
/// [subtitles] mengembalikan list kosong.
///
/// HTML diurai dengan RegExp murni Dart (tanpa dependensi baru — tidak
/// ada paket `html` di pubspec). Parser ditulis defensif: bila markup
/// berubah, hasil kosong lebih baik daripada crash.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';

import '../models/catalog.dart';
import 'provider_helpers.dart';

/// User-Agent browser Chrome di Windows 10 (sama dengan target).
const String fourKBrowserUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

/// Frasa error di badan preflight yang menandakan tautan kedaluwarsa/kuota.
const List<String> _preflightErrorPhrases = [
  'failed to extract link',
  'token expired',
  'file not found',
  '404 not found',
  'link has expired',
  'expired',
  'access denied',
  'downloadquotaexceeded',
  'generate link again',
];

/// Hasil resolve mirror 4KHDHub: URL putar final + header.
class FourKResolved {
  const FourKResolved({
    required this.url,
    required this.headers,
    required this.label,
  });

  final String url;
  final Map<String, String> headers;
  final String label;
}

class _Candidate {
  const _Candidate({
    required this.url,
    required this.label,
    required this.headers,
    required this.score,
  });

  final String url;
  final String label;
  final Map<String, String> headers;
  final int score;
}

class FourKHdHubClient {
  FourKHdHubClient({
    Dio? dio,
    String? baseUrl,
    Future<String?> Function()? baseUrlProvider,
  })
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 5),
              receiveTimeout: const Duration(seconds: 20),
              headers: {'User-Agent': fourKBrowserUserAgent},
              maxRedirects: 5,
            ),
          ),
      _baseUrl =
          baseUrl ??
          Platform.environment['MOVIEBOX_FOURKHDHUB_URL'] ??
          'https://4khdhub.one/',
      _baseUrlProvider = baseUrlProvider { // ignore: prefer_initializing_formals
    final parsed = Uri.tryParse(_baseUrl);
    if (parsed == null ||
        parsed.scheme != 'https' ||
        parsed.host.isEmpty) {
      throw const ProviderException(
        providerKey: '4khdhub',
        userMessage: 'Alamat 4KHDHub tidak valid.',
      );
    }
  }

  final Dio _dio;
  final String _baseUrl;
  final Future<String?> Function()? _baseUrlProvider;

  /// Base URL tanpa garis miring akhir (dipakai sebagai Referer putar).
  String get baseUrl => _baseUrl.replaceAll(RegExp(r'/+$'), '');

  /// Alamat terkini: konfigurasi jarak jauh bila ada dan valid,
  /// selain itu nilai bawaan. Domain provider sering berganti,
  /// jadi alamat tidak boleh hanya tertanam di aplikasi.
  Future<String> resolveBaseUrl() async {
    try {
      final remote = await _baseUrlProvider?.call();
      final uri = remote == null ? null : Uri.tryParse(remote);
      if (uri != null && uri.scheme == 'https' && uri.host.isNotEmpty) {
        return remote!.replaceAll(RegExp(r'/+$'), '');
      }
    } catch (_) {
      // Konfigurasi jarak jauh gagal: pakai nilai bawaan.
    }
    return baseUrl;
  }

  String get browserUserAgent => fourKBrowserUserAgent;

  // Cache halaman detail terakhir di memori selama 60 detik.
  String? _cachedPageKey;
  DateTime? _cachedPageAt;
  String? _cachedPageHtml;

  // Cache hasil resolveRelease di memori selama 5 menit agar klik Putar ulang cepat.
  static const Duration _resolveCacheTtl = Duration(minutes: 5);
  final Map<String, ({FourKResolved resolved, DateTime expiresAt})>
  _resolveCache = {};

  /// Bersihkan cache hasil resolve mirror (dipakai saat refresh stream).
  void clearResolveCache() => _resolveCache.clear();

  // -- HTTP ---------------------------------------------------------------

  ProviderException _toProviderException(Object e) {
    if (e is ProviderException) return e;
    if (e is DioException) {
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.receiveTimeout) {
        return const ProviderException(
          providerKey: '4khdhub',
          userMessage: '4KHDHub kehabisan waktu, coba lagi sebentar lagi.',
        );
      }
      final status = e.response?.statusCode;
      if (status == 403) {
        return const ProviderException(
          providerKey: '4khdhub',
          userMessage: '4KHDHub diblokir (HTTP 403).',
        );
      }
      if (status == 404) {
        return const ProviderException(
          providerKey: '4khdhub',
          userMessage: 'Halaman 4KHDHub tidak ditemukan.',
        );
      }
      if (status == 429) {
        return const ProviderException(
          providerKey: '4khdhub',
          userMessage: '4KHDHub membatasi laju, coba lagi sebentar lagi.',
        );
      }
      if (status != null && status >= 500) {
        return const ProviderException(
          providerKey: '4khdhub',
          userMessage: 'Server 4KHDHub sedang bermasalah.',
        );
      }
      return const ProviderException(
        providerKey: '4khdhub',
        userMessage: 'Tidak bisa menjangkau 4KHDHub.',
      );
    }
    return ProviderException.unavailable('4khdhub', e);
  }

  /// GET halaman sebagai teks. Error HTTP (403/404/429/5xx) langsung
  /// dilempar — tanpa retry, tanpa failover host (sesuai target).
  Future<String> _fetchText(String url) async {
    try {
      final response = await _dio.getUri(
        Uri.parse(url),
        options: Options(responseType: ResponseType.plain),
      );
      final data = response.data;
      if (data is String) return data;
      return data.toString();
    } on DioException catch (e) {
      throw _toProviderException(e);
    }
  }

  /// Health check: GET base URL harus 2xx.
  Future<void> healthCheck() async {
    await _fetchText(await resolveBaseUrl());
  }

  Future<Uri> _providerUri(String id) async {
    final base = Uri.parse(await resolveBaseUrl());
    final url = base.resolve(id.replaceAll(RegExp(r'^/+'), ''));
    if (url.host != base.host) {
      throw const ProviderException(
        providerKey: '4khdhub',
        userMessage: 'Alamat 4KHDHub tidak valid.',
      );
    }
    return url;
  }

  Future<String> _fetchCachedPage(String id) async {
    final url = await _providerUri(id);
    final key = url.toString();
    final at = _cachedPageAt;
    if (_cachedPageKey == key &&
        at != null &&
        DateTime.now().difference(at) < const Duration(seconds: 60) &&
        _cachedPageHtml != null) {
      return _cachedPageHtml!;
    }
    final html = await _fetchText(key);
    _cachedPageKey = key;
    _cachedPageAt = DateTime.now();
    _cachedPageHtml = html;
    return html;
  }

  // -- katalog ------------------------------------------------------------

  /// Cari judul (GET `?s=`, tanpa paginasi).
  Future<List<Title>> search(String query) async {
    try {
      final resolvedBase = await resolveBaseUrl();
      final base = Uri.parse(resolvedBase);
      final url = base.replace(
        queryParameters: {'s': query},
      );
      final html = await _fetchText(url.toString());
      return parseSearchHtml(resolvedBase, html);
    } catch (e) {
      throw _toProviderException(e);
    }
  }

  /// Katalog beranda 4KHDHub (rilisan terbaru / unggulan).
  Future<List<Title>> browse() async {
    try {
      final resolvedBase = await resolveBaseUrl();
      final html = await _fetchText(resolvedBase);
      final parsed = parseSearchHtml(resolvedBase, html);
      final seen = <String>{};
      final deduped = <Title>[];
      for (final item in parsed) {
        if (seen.add(item.subjectId)) {
          deduped.add(item);
        }
      }
      return deduped;
    } catch (e) {
      throw _toProviderException(e);
    }
  }

  /// Detail judul dari halaman yang sama dengan stream (cache 60 dtk).
  Future<TitleDetails> details(String subjectId) async {
    try {
      final html = await _fetchCachedPage(subjectId);
      return parseDetailsHtml(subjectId, html);
    } catch (e) {
      throw _toProviderException(e);
    }
  }

  /// Rilis/stream dari halaman detail yang sama.
  Future<List<Release>> releases(
    String subjectId, {
    int season = 0,
    int episode = 0,
  }) async {
    try {
      final html = await _fetchCachedPage(subjectId);
      return parseReleasesHtml(html, season, episode);
    } catch (e) {
      throw _toProviderException(e);
    }
  }

  /// Subtitle: tidak ada logika pengambilan subtitle di kode target
  /// (provider-notes.md §2.6) — selalu list kosong sampai terbukti ada
  /// sumbernya di halaman.
  Future<List<SubtitleTrack>> subtitles(
    String subjectId,
    String resourceId,
  ) async {
    return const [];
  }

  // -- resolve mirror -----------------------------------------------------

  /// Resolve satu rilis menjadi URL putar final: semua mirror dan kandidat
  /// terbaiknya di-resolve & di-preflight secara paralel (timeout 7 dtk/mirror,
  /// maks. 3 kandidat/mirror, total maks. 8 kandidat). Kandidat seekable
  /// pertama dengan skor ≤ 1 langsung menang tanpa menunggu mirror lambat;
  /// hasil di-cache 5 menit kecuali [bypassCache] true.
  Future<FourKResolved> resolveRelease(
    Release release, {
    bool forDownload = false,
    bool bypassCache = false,
  }) async {
    if (release.provider != '4khdhub') {
      throw const ProviderException(
        providerKey: '4khdhub',
        userMessage: 'Rilis ini bukan dari 4KHDHub.',
      );
    }
    final cacheKey =
        '$forDownload|${release.mirrors.map((m) => m.resolverUrl).join(',')}';
    if (!bypassCache) {
      final cached = _resolveCache[cacheKey];
      if (cached != null) {
        if (cached.expiresAt.isAfter(DateTime.now())) {
          return cached.resolved;
        }
        _resolveCache.remove(cacheKey);
      }
    }

    final referer = await resolveBaseUrl();
    final seen = <String>{};
    var spawned = 0;
    final fallbacks = <_Candidate>[];
    final fallbackSeekable = <bool>[];
    final winner = Completer<FourKResolved>();

    Future<void> probeCandidate(_Candidate candidate) async {
      if (winner.isCompleted) return;
      final headers = Map<String, String>.from(candidate.headers);
      if (!headers.keys.any((k) => k.toLowerCase() == 'referer')) {
        headers['Referer'] = referer;
      }
      if (!headers.keys.any((k) => k.toLowerCase() == 'user-agent')) {
        headers['User-Agent'] = fourKBrowserUserAgent;
      }
      final preflight = await _preflight(
        candidate.url,
        headers,
      ).then<(String, bool)?>(_ok).catchError((_) => null);
      if (preflight == null || winner.isCompleted) return;
      final (playableUrl, isSeekable) = preflight;
      final resolvedScore = min(
        candidate.score,
        scoreCandidate(
          playableUrl,
          candidate.label,
          forDownload: forDownload,
        ),
      );
      if (isSeekable && resolvedScore <= 1) {
        final resolved = FourKResolved(
          url: playableUrl,
          headers: headers,
          label: candidate.label,
        );
        if (!winner.isCompleted) {
          _resolveCache[cacheKey] = (
            resolved: resolved,
            expiresAt: DateTime.now().add(_resolveCacheTtl),
          );
          winner.complete(resolved);
        }
        return;
      }
      fallbacks.add(
        _Candidate(
          url: playableUrl,
          label: candidate.label,
          headers: headers,
          score: resolvedScore,
        ),
      );
      fallbackSeekable.add(isSeekable);
    }

    final mirrorTasks = release.mirrors.map((mirror) async {
      final list = await _resolveMirror(mirror, forDownload)
          .timeout(
            const Duration(seconds: 7),
            onTimeout: () => throw const ProviderException(
              providerKey: '4khdhub',
              userMessage: 'Mirror 4KHDHub kehabisan waktu.',
            ),
          )
          .then<List<_Candidate>?>(_ok)
          .catchError((_) => null);
      if (list == null || winner.isCompleted) return;
      final sorted = List<_Candidate>.from(list)
        ..sort((a, b) => a.score.compareTo(b.score));
      final probeFutures = <Future<void>>[];
      var perMirror = 0;
      for (final candidate in sorted) {
        if (perMirror >= 3 || spawned >= 8 || winner.isCompleted) break;
        if (!seen.add(candidate.url)) continue;
        perMirror++;
        spawned++;
        probeFutures.add(probeCandidate(candidate));
      }
      if (probeFutures.isNotEmpty) {
        await Future.wait(probeFutures);
      }
    }).toList();

    final allDone = Future.wait(mirrorTasks).then((_) => null);
    await Future.any<void>([winner.future.then((_) {}), allDone]);

    if (winner.isCompleted) {
      return winner.future;
    }

    if (fallbacks.isEmpty) {
      throw const ProviderException(
        providerKey: '4khdhub',
        userMessage: 'Tidak ada mirror 4KHDHub yang bisa diputar.',
      );
    }
    final order = List<int>.generate(fallbacks.length, (i) => i)
      ..sort((a, b) {
        if (fallbackSeekable[a] != fallbackSeekable[b]) {
          return fallbackSeekable[a] ? -1 : 1;
        }
        return fallbacks[a].score.compareTo(fallbacks[b].score);
      });
    final best = fallbacks[order.first];
    final resolved = FourKResolved(
      url: best.url,
      headers: best.headers,
      label: best.label,
    );
    _resolveCache[cacheKey] = (
      resolved: resolved,
      expiresAt: DateTime.now().add(_resolveCacheTtl),
    );
    return resolved;
  }

  static T? _ok<T>(T value) => value;

  Future<List<_Candidate>> _resolveMirror(
    Mirror mirror,
    bool forDownload,
  ) async {
    final url = mirror.resolverUrl;
    if (url.contains('hubcloud.')) {
      return _resolveHubCloud(url, forDownload);
    }
    if (url.contains('hubdrive.')) {
      return _resolveHubDrive(url, forDownload);
    }
    if (url.contains('greenmotors.') ||
        url.contains('greenmountmotors.')) {
      return _resolveGreenMotors(url, forDownload);
    }
    final valid = validatePlaybackUrl(url);
    if (valid == null) {
      throw const ProviderException(
        providerKey: '4khdhub',
        userMessage: 'Tautan mirror 4KHDHub tidak valid.',
      );
    }
    return [
      _Candidate(
        url: valid,
        label: mirror.label,
        headers: Map<String, String>.from(mirror.headers),
        score: scoreCandidate(
          valid,
          mirror.label,
          forDownload: forDownload,
        ),
      ),
    ];
  }

  /// HubCloud: GET halaman drive → cari tautan unduh → GET halaman
  /// resolver → kumpulkan kandidat (PixelDrain dari skrip + semua tautan).
  Future<List<_Candidate>> _resolveHubCloud(
    String driveUrl,
    bool forDownload,
  ) async {
    final uri = Uri.tryParse(driveUrl);
    if (uri == null ||
        uri.scheme != 'https' ||
        !(uri.host.contains('hubcloud.')) ||
        !uri.path.startsWith('/drive/')) {
      throw const ProviderException(
        providerKey: '4khdhub',
        userMessage: 'Tautan mirror 4KHDHub tidak valid.',
      );
    }
    final driveHtml = await _fetchText(driveUrl);
    final resolverUrl = _findHubCloudDownloadLink(driveHtml);
    if (resolverUrl == null) {
      throw const ProviderException(
        providerKey: '4khdhub',
        userMessage: 'Tautan unduh HubCloud tidak ditemukan.',
      );
    }
    final resolverHtml = await _fetchText(resolverUrl);
    final candidates = <_Candidate>[];
    for (final url in extractScriptPixelDrainUrls(resolverHtml)) {
      candidates.add(
        _Candidate(
          url: url,
          label: 'PixelDrain',
          headers: const {},
          score: scoreCandidate(url, 'PixelDrain', forDownload: forDownload),
        ),
      );
    }
    for (final link in _allLinks(resolverHtml)) {
      final href = link.$1;
      final label = link.$2;
      final unwrapped = unwrapWatchOnlineUrl(href);
      if (unwrapped != null) {
        final valid = validatePlaybackUrl(unwrapped);
        if (valid != null) {
          candidates.add(
            _Candidate(
              url: valid,
              label: 'Watch Online',
              headers: const {},
              score: scoreCandidate(
                valid,
                'Watch Online',
                forDownload: forDownload,
              ),
            ),
          );
        }
        continue;
      }
      final valid = validatePlaybackUrl(href);
      if (valid == null) continue;
      final apiUrl = pixelDrainApiUrl(valid) ?? valid;
      final cleanLabel = _cleanLabel(label);
      candidates.add(
        _Candidate(
          url: apiUrl,
          label: cleanLabel,
          headers: const {},
          score: scoreCandidate(
            apiUrl,
            cleanLabel,
            forDownload: forDownload,
          ),
        ),
      );
    }
    candidates.sort((a, b) => a.score.compareTo(b.score));
    final deduped = <_Candidate>[];
    final seen = <String>{};
    for (final candidate in candidates) {
      if (seen.add(candidate.url)) deduped.add(candidate);
    }
    if (deduped.isEmpty) {
      throw const ProviderException(
        providerKey: '4khdhub',
        userMessage: 'Tidak ada kandidat mirror HubCloud.',
      );
    }
    return deduped;
  }

  /// HubDrive: GET halaman → cari tautan HubCloud `/drive/` → alur HubCloud.
  Future<List<_Candidate>> _resolveHubDrive(
    String driveUrl,
    bool forDownload,
  ) async {
    final uri = Uri.tryParse(driveUrl);
    if (uri == null ||
        uri.scheme != 'https' ||
        !(uri.host.contains('hubdrive.')) ||
        !uri.path.startsWith('/file/')) {
      throw const ProviderException(
        providerKey: '4khdhub',
        userMessage: 'Tautan mirror 4KHDHub tidak valid.',
      );
    }
    final html = await _fetchText(driveUrl);
    final hubCloudUrl = _extractHubCloudDriveUrl(html);
    if (hubCloudUrl == null) {
      throw const ProviderException(
        providerKey: '4khdhub',
        userMessage: 'Tautan HubCloud dari HubDrive tidak ditemukan.',
      );
    }
    return _resolveHubCloud(hubCloudUrl, forDownload);
  }

  /// GreenMotors: GET halaman → ekstrak payload JS → decode berlapis
  /// (base64→base64→ROT13→base64→JSON→base64) → lanjut sesuai host target.
  Future<List<_Candidate>> _resolveGreenMotors(
    String driveUrl,
    bool forDownload,
  ) async {
    final uri = Uri.tryParse(driveUrl);
    if (uri == null ||
        uri.scheme != 'https' ||
        !(uri.host.contains('greenmotors.') ||
            uri.host.contains('greenmountmotors.'))) {
      throw const ProviderException(
        providerKey: '4khdhub',
        userMessage: 'Tautan mirror 4KHDHub tidak valid.',
      );
    }
    final html = await _fetchText(driveUrl);
    final target = unpackGreenMotorsUrl(html);
    if (target == null) {
      throw const ProviderException(
        providerKey: '4khdhub',
        userMessage: 'Tautan target GreenMotors tidak ditemukan.',
      );
    }
    if (target.contains('hubcloud.')) {
      return _resolveHubCloud(target, forDownload);
    }
    if (target.contains('hubdrive.')) {
      return _resolveHubDrive(target, forDownload);
    }
    final valid = validatePlaybackUrl(target);
    if (valid == null) {
      throw const ProviderException(
        providerKey: '4khdhub',
        userMessage: 'Tautan mirror 4KHDHub tidak valid.',
      );
    }
    return [
      _Candidate(
        url: valid,
        label: 'Direct',
        headers: const {},
        score: scoreCandidate(valid, 'Direct', forDownload: forDownload),
      ),
    ];
  }

  // -- preflight ----------------------------------------------------------

  /// Uji kelayakan kandidat: GET + `Range: bytes=0-8191` (timeout 3,5 dtk).
  /// Mengembalikan (URL final setelah redirect, seekable = status 206).
  /// Badan HTML/ZIP/teks dengan frasa error → gagal (tautan kedaluwarsa/
  /// kuota habis). Halaman pembungkus dengan query `link=<https-url>`
  /// diikuti sekali.
  Future<(String, bool)> _preflight(
    String url,
    Map<String, String> headers,
  ) async {
    Future<(String, bool)> probe(
      String targetUrl, {
      bool allowFollow = true,
    }) async {
      final valid = validatePlaybackUrl(targetUrl);
      if (valid == null) {
        throw const ProviderException(
          providerKey: '4khdhub',
          userMessage: 'Tautan mirror 4KHDHub tidak valid.',
        );
      }
      Response<List<int>> response;
      try {
        response = await _dio.getUri<List<int>>(
          Uri.parse(valid),
          options: Options(
            responseType: ResponseType.bytes,
            receiveTimeout: const Duration(milliseconds: 3500),
            headers: {
              ...headers,
              'Range': 'bytes=0-8191',
            },
          ),
        );
      } on DioException catch (e) {
        throw _toProviderException(e);
      }
      var isSeekable = response.statusCode == 206;
      var finalUrl = response.realUri.toString();
      if (validatePlaybackUrl(finalUrl) == null) {
        throw const ProviderException(
          providerKey: '4khdhub',
          userMessage: 'Tautan mirror 4KHDHub tidak valid.',
        );
      }
      final contentType =
          (response.headers.value('content-type') ?? '').toLowerCase();
      if (contentType.contains('text/html') ||
          contentType.contains('application/zip') ||
          contentType.contains('text/plain')) {
        final bodyLower = utf8
            .decode(response.data ?? const [], allowMalformed: true)
            .toLowerCase();
        if (_preflightErrorPhrases.any(bodyLower.contains)) {
          throw const ProviderException(
            providerKey: '4khdhub',
            userMessage:
                'Tautan mirror 4KHDHub kedaluwarsa atau kuota habis.',
          );
        }
        final wrapped = Uri.tryParse(
          finalUrl,
        )?.queryParameters['link'];
        if (wrapped == null ||
            !wrapped.startsWith('https://') ||
            !allowFollow) {
          throw ProviderException(
            providerKey: '4khdhub',
            userMessage:
                'Mirror 4KHDHub mengembalikan konten bukan media ($contentType).',
          );
        }
        return probe(wrapped, allowFollow: false);
      }
      return (finalUrl, isSeekable);
    }

    try {
      return await probe(
        url,
      ).timeout(const Duration(milliseconds: 3500));
    } on TimeoutException {
      throw const ProviderException(
        providerKey: '4khdhub',
        userMessage: 'Uji mirror 4KHDHub kehabisan waktu.',
      );
    }
  }

  // -- parsing HTML (statis, bisa dipakai tes) ----------------------------

  /// Parse hasil pencarian dari HTML (kartu `a.movie-card`).
  static List<Title> parseSearchHtml(String baseUrl, String html) {
    final base = Uri.parse(baseUrl);
    final items = <Title>[];
    final starts = _findTagStarts(html, 'a', 'movie-card');
    for (var i = 0; i < starts.length; i++) {
      final start = starts[i];
      final end = i + 1 < starts.length ? starts[i + 1] : html.length;
      final segment = html.substring(start, end);
      final tagEnd = segment.indexOf('>');
      if (tagEnd < 0) continue;
      final tag = segment.substring(0, tagEnd + 1);
      final href = _attrValue(tag, 'href');
      if (href == null || href.isEmpty) continue;
      final resolved = base.resolve(href);
      if (resolved.host != base.host) continue;
      final title = _elementText(segment, 'movie-card-title');
      if (title == null || title.isEmpty) continue;
      final meta = _elementText(segment, 'movie-card-meta') ?? '';
      final year = extractYear(meta);
      final imgTag = RegExp(
        r'<img\b[^>]*>',
        caseSensitive: false,
      ).firstMatch(segment);
      String? poster;
      if (imgTag != null) {
        final tagStr = imgTag.group(0)!;
        for (final attr in const [
          'data-src',
          'data-lazy-src',
          'data-original',
          'src',
        ]) {
          final candidate = _attrValue(tagStr, attr)?.trim();
          if (candidate != null &&
              candidate.isNotEmpty &&
              !candidate.startsWith('data:image')) {
            poster = candidate.startsWith('//')
                ? 'https:$candidate'
                : base.resolve(candidate).toString();
            break;
          }
        }
      }
      items.add(
        Title(
          provider: '4khdhub',
          subjectId: resolved.path,
          mediaType: href.contains('-series-')
              ? MediaType.series
              : MediaType.movie,
          title: title,
          releaseYear: year.isEmpty ? null : int.tryParse(year),
          posterUrl: poster,
          seasonCount: _parseSeasonCount(meta),
        ),
      );
    }
    return items;
  }

  /// Parse detail judul dari satu halaman HTML.
  static TitleDetails parseDetailsHtml(String id, String html) {
    final h1Match = RegExp(
      r'<h1\b[^>]*>(.*?)</h1>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(html);
    var rawTitle = h1Match == null
        ? null
        : _text(h1Match.group(1)!);
    rawTitle ??= _metaContent(html, 'og:title');
    if (rawTitle == null || rawTitle.isEmpty) {
      throw const ProviderException(
        providerKey: '4khdhub',
        userMessage: 'Judul 4KHDHub tidak ditemukan di halaman.',
      );
    }
    final title = _stripTrailingYear(rawTitle);
    final description =
        _contentSectionParagraph(html) ?? _metaContent(html, 'description');
    // Tagline halaman (.movie-tagline) tidak disimpan: model Title
    // tidak punya field tagline.
    final imdbText = _elementText(html, 'imdb-score');
    final rawPoster = _metaContent(html, 'og:image')?.trim();
    final poster = rawPoster == null || rawPoster.isEmpty
        ? null
        : (rawPoster.startsWith('//') ? 'https:$rawPoster' : rawPoster);
    final year =
        _firstYear(_findMetadata(html, 'Release:')) ??
        _firstYear(_findMetadata(html, 'Last Air:')) ??
        _firstYear(rawTitle);
    final genres = _badgeOutlineGenres(html);
    final seasons = _parseSeasonsFromHtml(html);
    final mediaType = id.contains('-series-')
        ? MediaType.series
        : MediaType.movie;
    return TitleDetails(
      title: Title(
        provider: '4khdhub',
        subjectId: id,
        mediaType: mediaType,
        title: title,
        releaseYear: year,
        overview: description,
        posterUrl: poster,
        imdbRating: imdbText == null
            ? null
            : double.tryParse(imdbText),
        genres: genres,
        seasonCount: seasons.isEmpty ? null : seasons.length,
      ),
      seasons: seasons,
      audioTracks: const [],
    );
  }

  /// Parse rilis/stream dari halaman detail yang sama.
  static List<Release> parseReleasesHtml(
    String html,
    int season,
    int episode,
  ) {
    final isSeries = season > 0;
    final itemClass = isSeries
        ? 'episode-download-item'
        : 'download-item';
    final fileClass = isSeries ? 'episode-file-title' : 'file-title';
    final starts = _findTagStarts(html, null, itemClass);
    final grouped = <String, Release>{};
    final order = <String>[];
    for (var i = 0; i < starts.length; i++) {
      final start = starts[i];
      final end = i + 1 < starts.length ? starts[i + 1] : html.length;
      final segment = html.substring(start, end);
      final filename = _elementText(segment, fileClass) ?? '';
      if (filename.isEmpty || _isArchive(filename)) continue;
      final parsedEpisode = parseSeasonEpisode(filename);
      if (isSeries && parsedEpisode != (season, episode)) continue;
      final mirrors = <Mirror>[];
      for (final link in _allLinks(segment)) {
        final href = link.$1;
        if (!href.startsWith('https://') || href.contains('logout')) {
          continue;
        }
        final label = link.$2.isEmpty ? 'Source' : link.$2;
        mirrors.add(
          Mirror(
            label: label,
            resolverUrl: href,
            isDirect:
                !href.contains('hubcloud.') &&
                !href.contains('hubdrive.') &&
                !href.contains('greenmotors.') &&
                !href.contains('greenmountmotors.'),
          ),
        );
      }
      if (mirrors.isEmpty) continue;
      String? sizeText;
      for (final badge in _elementTexts(segment, 'badge')) {
        if (parseSizeBytes(badge) != null) {
          sizeText = badge;
          break;
        }
      }
      final key = _normalizeFilename(filename);
      var release = grouped[key];
      if (release == null) {
        release = Release(
          provider: '4khdhub',
          filename: filename,
          quality: qualityFromLabel(detectQuality(filename)),
          codec: detectCodec(filename),
          sizeBytes: sizeText == null
              ? null
              : parseSizeBytes(sizeText),
          seasonNumber: parsedEpisode?.$1,
          episodeNumber: parsedEpisode?.$2,
          mirrors: const [],
        );
        grouped[key] = release;
        order.add(key);
      }
      final merged = List<Mirror>.from(release.mirrors);
      for (final mirror in mirrors) {
        if (!merged.any((m) => m.resolverUrl == mirror.resolverUrl)) {
          merged.add(mirror);
        }
      }
      grouped[key] = Release(
        provider: release.provider,
        filename: release.filename,
        quality: release.quality,
        codec: release.codec,
        sizeBytes: release.sizeBytes,
        seasonNumber: release.seasonNumber,
        episodeNumber: release.episodeNumber,
        resourceId: release.resourceId,
        mirrors: merged,
      );
    }
    // Bahasa hanya ditebak dari nama file (tidak ada field bahasa di
    // model Release) — dipakai pemanggil lewat detectLanguage bila perlu.
    final releases = order.map((key) => grouped[key]!).toList();
    releases.sort((a, b) {
      final res = resolutionValue(
        b.quality.dbValue,
      ).compareTo(resolutionValue(a.quality.dbValue));
      if (res != 0) return res;
      return (b.sizeBytes ?? -1).compareTo(a.sizeBytes ?? -1);
    });
    return releases;
  }

  // -- deteksi dari nama file (statis, dipakai tes) ------------------------

  /// Kualitas dari nama file: 2160p/1080p/720p/480p (atau null).
  static String? detectQuality(String filename) {
    final lower = filename.toLowerCase();
    if (lower.contains('2160p') ||
        lower.contains('2160') ||
        lower.contains('4k') ||
        lower.contains('uhd')) {
      return '2160p';
    }
    if (lower.contains('1080p') ||
        lower.contains('1080') ||
        lower.contains('fhd')) {
      return '1080p';
    }
    if (lower.contains('720p') ||
        lower.contains('720') ||
        lower.contains('hd')) {
      return '720p';
    }
    if (lower.contains('480p') ||
        lower.contains('480') ||
        lower.contains('sd')) {
      return '480p';
    }
    return null;
  }

  /// Codec dari nama file: AV1 / H.265 / HEVC / H.264 / REMUX.
  static String? detectCodec(String filename) {
    final lower = filename.toLowerCase();
    if (lower.contains('av1')) return 'AV1';
    if (lower.contains('h.265') ||
        lower.contains('h265') ||
        lower.contains('x265')) {
      return 'H.265';
    }
    if (lower.contains('hevc')) return 'HEVC';
    if (lower.contains('h.264') ||
        lower.contains('h264') ||
        lower.contains('x264')) {
      return 'H.264';
    }
    if (lower.contains('remux')) return 'REMUX';
    return null;
  }

  /// Bahasa dari nama file (pencocokan kata dengan batas kata, sesuai
  /// urutan kemunculan); `"Multi Audio"`/`"Dual Audio"` bila ada frasa itu.
  static String? detectLanguage(String filename) {
    const patterns = <List<String>, String>{
      ['hindi', 'hin']: 'Hindi',
      ['english', 'eng']: 'English',
      ['tamil', 'tam']: 'Tamil',
      ['telugu', 'tel']: 'Telugu',
      ['kannada', 'kan']: 'Kannada',
      ['malayalam', 'mal']: 'Malayalam',
      ['bengali', 'ben', 'bangla']: 'Bengali',
      ['marathi', 'mar']: 'Marathi',
      ['punjabi', 'pan', 'pun']: 'Punjabi',
      ['gujarati', 'guj']: 'Gujarati',
      ['urdu', 'urd']: 'Urdu',
      ['japanese', 'jap', 'jpn']: 'Japanese',
      ['korean', 'kor']: 'Korean',
      ['chinese', 'chi', 'mandarin', 'cantonese']: 'Chinese',
      ['spanish', 'spa', 'esp', 'castilian']: 'Spanish',
      ['french', 'fre', 'fra']: 'French',
      ['german', 'ger', 'deu']: 'German',
      ['italian', 'ita']: 'Italian',
      ['portuguese', 'por']: 'Portuguese',
      ['russian', 'rus']: 'Russian',
      ['arabic', 'ara']: 'Arabic',
      ['turkish', 'tur']: 'Turkish',
      ['thai']: 'Thai',
      ['indonesian', 'ind']: 'Indonesian',
      ['vietnamese', 'vie']: 'Vietnamese',
      ['polish', 'pol']: 'Polish',
      ['dutch', 'dut', 'nld']: 'Dutch',
      ['swedish', 'swe']: 'Swedish',
      ['danish', 'dan']: 'Danish',
      ['norwegian', 'nor']: 'Norwegian',
      ['finnish', 'fin']: 'Finnish',
    };
    final lower = filename.toLowerCase();
    final found = <(int, String)>[];
    for (final entry in patterns.entries) {
      for (final pattern in entry.key) {
        var searchFrom = 0;
        while (true) {
          final pos = lower.indexOf(pattern, searchFrom);
          if (pos < 0) break;
          final endPos = pos + pattern.length;
          final prevOk =
              pos == 0 || !_isAlpha(lower.codeUnitAt(pos - 1));
          final nextOk =
              endPos >= lower.length ||
              !_isAlpha(lower.codeUnitAt(endPos));
          if (prevOk && nextOk) {
            if (!found.any((f) => f.$2 == entry.value)) {
              found.add((pos, entry.value));
            }
            break;
          }
          searchFrom = pos + 1;
        }
      }
    }
    if (found.isNotEmpty) {
      found.sort((a, b) => a.$1.compareTo(b.$1));
      return found.map((f) => f.$2).join(', ');
    }
    // Frasa multi/dual audio — normalisasi pemisah (., _, -) ke spasi
    // karena nama file memakai titik sebagai pemisah kata.
    final normalized = lower.replaceAll(RegExp(r'[._\-]+'), ' ');
    if (normalized.contains('multi audio')) {
      return 'Multi Audio';
    }
    if (normalized.contains('dual audio')) {
      return 'Dual Audio';
    }
    return null;
  }

  static bool _isAlpha(int code) {
    return (code >= 0x41 && code <= 0x5A) ||
        (code >= 0x61 && code <= 0x7A);
  }

  /// Urai `S<angka>E<angka>` (case-insensitive) dari nama file.
  static (int, int)? parseSeasonEpisode(String value) {
    final upper = value.toUpperCase();
    for (var i = 0; i < upper.length; i++) {
      if (upper[i] != 'S') continue;
      var j = i + 1;
      while (j < upper.length &&
          upper.codeUnitAt(j) >= 0x30 &&
          upper.codeUnitAt(j) <= 0x39) {
        j++;
      }
      if (j == i + 1 || j >= upper.length || upper[j] != 'E') continue;
      var k = j + 1;
      while (k < upper.length &&
          upper.codeUnitAt(k) >= 0x30 &&
          upper.codeUnitAt(k) <= 0x39) {
        k++;
      }
      if (k == j + 1) continue;
      final season = int.tryParse(upper.substring(i + 1, j));
      final episode = int.tryParse(upper.substring(j + 1, k));
      if (season != null && episode != null) return (season, episode);
    }
    return null;
  }

  // -- skor & validasi URL (statis) ----------------------------------------

  /// Skor kandidat 0 (terbaik) – 4 (terburuk); sedikit berbeda untuk
  /// niat Putar vs Unduh.
  static int scoreCandidate(
    String url,
    String label, {
    bool forDownload = false,
  }) {
    final value = '$url $label'.toLowerCase();
    if (!forDownload) {
      if (value.contains('pixel.hubcloud.') ||
          value.contains('googleusercontent.com') ||
          value.contains('googlevideo.com') ||
          value.contains('cloudflarestorage.com') ||
          value.contains('r2.cloudflarestorage.com') ||
          value.contains('fsl server') ||
          value.contains('10gbps') ||
          value.contains('r2.dev') ||
          value.contains('watch online')) {
        return 0;
      }
    } else {
      if (value.contains('pixel.hubcloud.') ||
          value.contains('googleusercontent.com') ||
          value.contains('cloudflarestorage.com') ||
          value.contains('r2.cloudflarestorage.com') ||
          value.contains('fsl server') ||
          value.contains('r2.dev') ||
          value.contains('workers.dev') ||
          value.contains('watch online')) {
        return 0;
      }
    }
    if (value.contains('storage.googleapis.com') ||
        value.contains('hubcloud.cx/re/') ||
        value.contains('hubcloud.fans/re/')) {
      return 1;
    }
    if (value.contains('pixeldrain.com') ||
        value.contains('pixeldrain.dev') ||
        value.contains('pixeldrain')) {
      return 2;
    }
    if (value.contains('testzip.php') ||
        value.contains('vcloud.php') ||
        value.contains('drive.php') ||
        value.contains('gpdl.') ||
        (forDownload && value.contains('googlevideo.com'))) {
      return 3;
    }
    return 4;
  }

  /// Validasi URL putar: harus https, host ada, tolak localhost,
  /// domain `.local`, IP privat/loopback/link-local/dokumentasi, path
  /// `.zip`, `login.php`/`logout`, dan host greenmotors. Path yang
  /// belum ter-encode (mis. berisi spasi) di-encode persen per segmen
  /// (`:` di segmen dipertahankan). Mengembalikan URL ternormalisasi
  /// atau null bila tidak valid.
  static String? validatePlaybackUrl(String raw) {
    Uri? url = Uri.tryParse(raw);
    url ??= _normalizePlaybackUrl(raw);
    if (url == null) return null;
    if (url.scheme != 'https' || url.host.isEmpty) return null;
    final host = url.host.toLowerCase();
    final path = url.path.toLowerCase();
    if (host == 'localhost' ||
        host.endsWith('.local') ||
        path.endsWith('.zip') ||
        path.contains('login.php') ||
        path.contains('logout') ||
        host.contains('greenmotors.') ||
        host.contains('greenmountmotors.')) {
      return null;
    }
    if (_isNonPublicIpLiteral(host)) return null;
    return url.toString();
  }

  static bool _isNonPublicIpLiteral(String host) {
    final v4 = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$')
        .firstMatch(host);
    if (v4 != null) {
      final o = [
        int.parse(v4.group(1)!),
        int.parse(v4.group(2)!),
        int.parse(v4.group(3)!),
        int.parse(v4.group(4)!),
      ];
      if (o.any((n) => n > 255)) return true;
      if (o[0] == 0 || o[0] == 10 || o[0] == 127) return true;
      if (o[0] == 172 && o[1] >= 16 && o[1] <= 31) return true;
      if (o[0] == 192 && o[1] == 168) return true;
      if (o[0] == 169 && o[1] == 254) return true;
      if (o[0] == 100 && o[1] >= 64 && o[1] <= 127) return true;
      if (o[0] == 192 && o[1] == 0 && o[2] == 2) return true;
      if (o[0] == 198 && o[1] == 51 && o[2] == 100) return true;
      if (o[0] == 203 && o[1] == 0 && o[2] == 113) return true;
      if (o[0] == 255) return true;
      return false;
    }
    if (host.contains(':')) {
      final h = host.toLowerCase();
      if (h == '::1' || h == '::') return true;
      if (h.startsWith('fe80:') ||
          h.startsWith('fc') ||
          h.startsWith('fd')) {
        return true;
      }
    }
    return false;
  }

  static Uri? _normalizePlaybackUrl(String raw) {
    final schemeIdx = raw.indexOf('://');
    if (schemeIdx < 0) return null;
    final afterScheme = raw.substring(schemeIdx + 3);
    var hostEnd = afterScheme.length;
    for (var i = 0; i < afterScheme.length; i++) {
      if (afterScheme[i] == '/' ||
          afterScheme[i] == '?' ||
          afterScheme[i] == '#') {
        hostEnd = i;
        break;
      }
    }
    final host = afterScheme.substring(0, hostEnd);
    if (host.isEmpty || host.contains(' ')) return null;
    final rest = afterScheme.substring(hostEnd);
    var pathPart = rest;
    var queryFragment = '';
    final qPos = rest.indexOf(RegExp(r'[?#]'));
    if (qPos >= 0) {
      pathPart = rest.substring(0, qPos);
      queryFragment = rest.substring(qPos);
    }
    final encodedPath = pathPart
        .split('/')
        .map(
          (segment) => segment
              .split(':')
              .map(Uri.encodeComponent)
              .join(':'),
        )
        .join('/');
    return Uri.tryParse(
      '${raw.substring(0, schemeIdx + 3 + hostEnd)}$encodedPath$queryFragment',
    );
  }

  // -- GreenMotors & HubCloud (statis) --------------------------------------

  /// Ekstrak payload dari skrip JS berbentuk pemanggilan fungsi dengan
  /// argumen pertama `'o'` dan argumen kedua string payload.
  static String? extractGreenMotorsPayload(String html) {
    var searchIdx = 0;
    while (true) {
      final pos = html.indexOf('s(', searchIdx);
      if (pos < 0) return null;
      var rest = html.substring(pos + 2).trimLeft();
      String? afterKey;
      if (rest.startsWith("'o'")) {
        afterKey = rest.substring(3);
      } else if (rest.startsWith('"o"')) {
        afterKey = rest.substring(3);
      }
      if (afterKey == null) {
        searchIdx = pos + 2;
        continue;
      }
      afterKey = afterKey.trimLeft();
      if (!afterKey.startsWith(',')) {
        searchIdx = pos + 2;
        continue;
      }
      final trimmed = afterKey.substring(1).trimLeft();
      if (trimmed.isEmpty ||
          (trimmed[0] != "'" && trimmed[0] != '"')) {
        searchIdx = pos + 2;
        continue;
      }
      final quote = trimmed[0];
      final payloadSlice = trimmed.substring(1);
      final end = payloadSlice.indexOf(quote);
      if (end < 0) {
        searchIdx = pos + 2;
        continue;
      }
      return payloadSlice.substring(0, end);
    }
  }

  /// Decode berlapis payload GreenMotors:
  /// base64 → base64 → ROT13 → base64 → JSON → field `"o"` → base64 → URL.
  static String? decodeGreenMotorsPayload(String payload) {
    final step1 = decodeBase64Padded(payload);
    if (step1 == null) return null;
    String step1Str;
    try {
      step1Str = utf8.decode(step1);
    } catch (_) {
      return null;
    }
    final step2 = decodeBase64Padded(step1Str);
    if (step2 == null) return null;
    String step2Str;
    try {
      step2Str = utf8.decode(step2);
    } catch (_) {
      return null;
    }
    final step3 = rot13(step2Str);
    final step4 = decodeBase64Padded(step3);
    if (step4 == null) return null;
    String step4Str;
    try {
      step4Str = utf8.decode(step4);
    } catch (_) {
      return null;
    }
    try {
      final json = jsonDecode(step4Str) as Map<String, dynamic>;
      final targetB64 = json['o'] as String?;
      if (targetB64 == null) return null;
      final targetBytes = decodeBase64Padded(targetB64);
      if (targetBytes == null) return null;
      return utf8.decode(targetBytes);
    } catch (_) {
      return null;
    }
  }

  /// Gabungan ekstrak + decode payload GreenMotors dari HTML halaman.
  static String? unpackGreenMotorsUrl(String html) {
    final payload = extractGreenMotorsPayload(html);
    if (payload == null) return null;
    return decodeGreenMotorsPayload(payload);
  }

  /// Buka bungkus tautan "Watch Online" (`pages.dev` + `?u=` base64 URL).
  static String? unwrapWatchOnlineUrl(String raw) {
    final url = Uri.tryParse(raw);
    if (url == null) return null;
    final host = url.host;
    if (!host.contains('pages.dev')) return null;
    final b64 = url.queryParameters['u'];
    if (b64 == null) return null;
    final decoded = decodeBase64Padded(b64);
    if (decoded == null) return null;
    try {
      final str = utf8.decode(decoded);
      return str.startsWith('https://') ? str : null;
    } catch (_) {
      return null;
    }
  }

  /// URL PixelDrain di dalam skrip halaman → bentuk API
  /// `https://<host>/api/file/<id>?download`.
  static String? pixelDrainApiUrl(String raw) {
    final url = Uri.tryParse(raw);
    if (url == null) return null;
    final host = url.host;
    if (!host.contains('pixeldrain.')) return null;
    String? id;
    if (url.path.startsWith('/u/')) {
      id = url.path.substring(3).replaceAll('/', '');
    } else if (url.path.startsWith('/api/file/')) {
      id = url.path.substring(10).replaceAll('/', '');
    }
    if (id == null ||
        id.isEmpty ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)) {
      return null;
    }
    return 'https://$host/api/file/$id?download';
  }

  /// Semua URL PixelDrain dari skrip halaman (sudah bentuk API).
  static List<String> extractScriptPixelDrainUrls(String html) {
    final urls = <String>[];
    const prefixes = [
      'https://pixeldrain.dev/u/',
      'https://pixeldrain.com/u/',
      'https://pixeldrain.dev/api/file/',
      'https://pixeldrain.com/api/file/',
    ];
    for (final prefix in prefixes) {
      var remainder = html;
      while (true) {
        final offset = remainder.indexOf(prefix);
        if (offset < 0) break;
        final candidate = remainder.substring(offset);
        var end = candidate.length;
        for (var i = 0; i < candidate.length; i++) {
          final c = candidate[i];
          if (c == '"' ||
              c == "'" ||
              c == '<' ||
              c == '\\' ||
              c.trim().isEmpty) {
            end = i;
            break;
          }
        }
        final apiUrl = pixelDrainApiUrl(candidate.substring(0, end));
        if (apiUrl != null && !urls.contains(apiUrl)) urls.add(apiUrl);
        remainder = candidate.substring(end);
      }
    }
    return urls;
  }

  // -- helper HTML privat ---------------------------------------------------

  static String? _findHubCloudDownloadLink(String html) {
    // Prioritas: a#download, a.btn-primary, a.btn-success, href
    // mengandung /download/, gamerxyt.com, hubcloud.php.
    final links = _allLinkTags(html);
    String? pick(int Function(String tag, String href) rank) {
      String? best;
      var bestRank = 1 << 30;
      for (final link in links) {
        final href = link.$1;
        if (!href.startsWith('https://')) continue;
        final r = rank(link.$2, href);
        if (r >= 0 && r < bestRank) {
          bestRank = r;
          best = href;
        }
      }
      return best;
    }

    return pick((tag, href) {
      if (tag.contains('id="download"') ||
          tag.contains("id='download'")) {
        return 0;
      }
      if (tag.contains('btn-primary')) return 1;
      if (tag.contains('btn-success')) return 2;
      if (href.contains('/download/')) return 3;
      if (href.contains('gamerxyt.com')) return 4;
      if (href.contains('hubcloud.php')) return 5;
      return -1;
    });
  }

  static String? _extractHubCloudDriveUrl(String html) {
    for (final link in _allLinks(html)) {
      final uri = Uri.tryParse(link.$1);
      if (uri == null) continue;
      if (uri.host.contains('hubcloud.') &&
          uri.path.startsWith('/drive/')) {
        return uri.toString();
      }
    }
    return null;
  }

  /// Semua tautan `<a href>` di HTML: (href, teks label).
  static List<(String, String)> _allLinks(String html) {
    final links = <(String, String)>[];
    final regex = RegExp(
      r'''<a\b[^>]*href=(?:"([^"]*)"|'([^']*)')[^>]*>(.*?)</a>''',
      caseSensitive: false,
      dotAll: true,
    );
    for (final match in regex.allMatches(html)) {
      final href = match.group(1) ?? match.group(2) ?? '';
      final label = _text(match.group(3) ?? '');
      links.add((href, label));
    }
    return links;
  }

  /// Semua tag `<a ...>` (href, tag lengkap) untuk pencocokan prioritas.
  static List<(String, String)> _allLinkTags(String html) {
    final links = <(String, String)>[];
    final regex = RegExp(
      r'<a\b[^>]*>',
      caseSensitive: false,
    );
    for (final match in regex.allMatches(html)) {
      final tag = match.group(0)!;
      final href = _attrValue(tag, 'href') ?? '';
      links.add((href, tag));
    }
    return links;
  }

  /// Indeks awal tag (tag apa pun bila [tagName] null) yang class-nya
  /// mengandung [className].
  static List<int> _findTagStarts(
    String html,
    String? tagName,
    String className,
  ) {
    final starts = <int>[];
    final pattern = tagName == null
        ? RegExp(r'<[a-zA-Z][^>]*>', caseSensitive: false)
        : RegExp('<$tagName\\b[^>]*>', caseSensitive: false);
    for (final match in pattern.allMatches(html)) {
      final tag = match.group(0)!;
      final cls = _attrValue(tag, 'class') ?? '';
      final classes = cls.split(RegExp(r'\s+'));
      if (className == 'download-item') {
        if (classes.contains('download-item')) starts.add(match.start);
      } else if (classes.contains(className)) {
        starts.add(match.start);
      }
    }
    return starts;
  }

  static String? _attrValue(String tag, String attr) {
    final regex = RegExp(
      '''$attr\\s*=\\s*(?:"([^"]*)"|'([^']*)')''',
      caseSensitive: false,
    );
    final match = regex.firstMatch(tag);
    if (match == null) return null;
    return match.group(1) ?? match.group(2);
  }

  /// Teks elemen pertama yang class-nya mengandung [className].
  static String? _elementText(String html, String className) {
    final regex = RegExp(
      '<[^>]*class="[^"]*$className[^"]*"[^>]*>(.*?)</[^>]+>',
      caseSensitive: false,
      dotAll: true,
    );
    final match = regex.firstMatch(html);
    if (match == null) return null;
    final text = _text(match.group(1)!);
    return text.isEmpty ? null : text;
  }

  /// Semua teks elemen yang class-nya mengandung [className].
  static List<String> _elementTexts(String html, String className) {
    final texts = <String>[];
    final regex = RegExp(
      '<[^>]*class="[^"]*$className[^"]*"[^>]*>(.*?)</[^>]+>',
      caseSensitive: false,
      dotAll: true,
    );
    for (final match in regex.allMatches(html)) {
      final text = _text(match.group(1)!);
      if (text.isNotEmpty) texts.add(text);
    }
    return texts;
  }

  static String? _metaContent(String html, String propertyOrName) {
    final regex = RegExp(
      '<meta\\b[^>]*>',
      caseSensitive: false,
    );
    for (final match in regex.allMatches(html)) {
      final tag = match.group(0)!;
      final property = _attrValue(tag, 'property');
      final name = _attrValue(tag, 'name');
      if (property == propertyOrName || name == propertyOrName) {
        final content = _attrValue(tag, 'content');
        if (content != null && content.isNotEmpty) return content;
      }
    }
    return null;
  }

  static String? _findMetadata(String html, String label) {
    // Pasangan label/nilai `.metadata-item` (label harus sama persis).
    final starts = _findTagStarts(html, null, 'metadata-item');
    for (var i = 0; i < starts.length; i++) {
      final start = starts[i];
      final end = i + 1 < starts.length ? starts[i + 1] : html.length;
      final segment = html.substring(
        start,
        end > start + 2000 ? start + 2000 : end,
      );
      final currentLabel = _elementText(segment, 'metadata-label');
      if (currentLabel == label) {
        return _elementText(segment, 'metadata-value');
      }
    }
    return null;
  }

  static String? _contentSectionParagraph(String html) {
    final sectionIdx = html.indexOf('content-section');
    if (sectionIdx < 0) return null;
    final segment = html.substring(sectionIdx);
    final regex = RegExp(
      r'<p\b[^>]*class="[^"]*mt-4[^"]*"[^>]*>(.*?)</p>',
      caseSensitive: false,
      dotAll: true,
    );
    final match = regex.firstMatch(segment);
    if (match == null) return null;
    final text = _text(match.group(1)!);
    return text.isEmpty ? null : text;
  }

  static List<String> _badgeOutlineGenres(String html) {
    const knownGenres = {
      'action', 'adventure', 'animation', 'comedy', 'crime',
      'documentary', 'drama', 'family', 'fantasy', 'history', 'horror',
      'music', 'mystery', 'romance', 'science fiction', 'sci-fi',
      'thriller', 'war', 'western',
    };
    final genres = <String>[];
    var searchFrom = 0;
    while (true) {
      final idx = html.indexOf('badge-outline', searchFrom);
      if (idx < 0) break;
      final segment = html.substring(
        idx,
        idx + 3000 > html.length ? html.length : idx + 3000,
      );
      for (final link in _allLinks(segment)) {
        final label = link.$2;
        if (knownGenres.contains(label.toLowerCase()) &&
            !genres.contains(label)) {
          genres.add(label);
        }
      }
      searchFrom = idx + 1;
    }
    return genres;
  }

  static List<Season> _parseSeasonsFromHtml(String html) {
    final seasons = <int, Map<int, Episode>>{};
    final starts = _findTagStarts(html, null, 'episode-download-item');
    for (var i = 0; i < starts.length; i++) {
      final start = starts[i];
      final end = i + 1 < starts.length ? starts[i + 1] : html.length;
      final segment = html.substring(start, end);
      final filename = _elementText(segment, 'episode-file-title') ?? '';
      final parsed = parseSeasonEpisode(filename);
      if (parsed == null) continue;
      seasons
          .putIfAbsent(parsed.$1, () => {})
          .putIfAbsent(parsed.$2, () => Episode(number: parsed.$2));
    }
    return seasons.entries
        .map(
          (e) => Season(
            number: e.key,
            episodes: e.value.values.toList()
              ..sort((a, b) => a.number.compareTo(b.number)),
          ),
        )
        .toList()
      ..sort((a, b) => a.number.compareTo(b.number));
  }

  static int? _firstYear(String? value) {
    if (value == null) return null;
    final year = extractYear(value);
    return year.isEmpty ? null : int.tryParse(year);
  }

  static int? _parseSeasonCount(String meta) {
    final marker = meta.indexOf('S');
    if (marker < 0) return null;
    final suffix = meta.substring(marker);
    int? max;
    for (final part in suffix.split(RegExp(r'[- •]'))) {
      if (!part.startsWith('S')) continue;
      final n = int.tryParse(part.substring(1));
      if (n != null) max = max == null ? n : (n > max ? n : max);
    }
    return max;
  }

  static String _stripTrailingYear(String value) {
    final trimmed = value.trim();
    if (trimmed.length < 7) return trimmed;
    final start = trimmed.length - 6;
    if (trimmed[start] == '(' &&
        trimmed.endsWith(')') &&
        trimmed
            .substring(start + 1, trimmed.length - 1)
            .codeUnits
            .every((c) => c >= 0x30 && c <= 0x39)) {
      return trimmed.substring(0, start).trimRight();
    }
    return trimmed;
  }

  static bool _isArchive(String filename) {
    final lower = filename.toLowerCase();
    return lower.endsWith('.zip') ||
        lower.contains('complete season') ||
        lower.contains('season pack');
  }

  static String _normalizeFilename(String value) {
    return value.toLowerCase().replaceAll(
      RegExp(r'[^a-z0-9]'),
      '',
    );
  }

  static String _cleanLabel(String label) {
    final clean = label.split(RegExp(r'\s+')).join(' ').trim();
    return clean.isEmpty ? 'Direct' : clean;
  }

  /// Hapus tag HTML, decode entitas, rapikan spasi.
  static String _text(String fragment) {
    var text = fragment.replaceAll(RegExp(r'<[^>]*>'), ' ');
    text = _decodeEntities(text);
    return text.split(RegExp(r'\s+')).join(' ').trim();
  }

  static String _decodeEntities(String text) {
    var out = text
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&nbsp;', ' ');
    out = out.replaceAllMapped(
      RegExp(r'&#(\d+);'),
      (m) => String.fromCharCode(int.parse(m.group(1)!)),
    );
    out = out.replaceAllMapped(
      RegExp(r'&#x([0-9a-fA-F]+);'),
      (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
    );
    return out;
  }
}
