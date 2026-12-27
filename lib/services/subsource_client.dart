/// Client SubSource API v1 (`https://api.subsource.net/api/v1`) sebagai
/// fallback subtitle publik bila subtitle MovieBox kosong atau belum ada
/// Bahasa Indonesia.
///
/// Permintaan melewati perantara Cloudflare Worker milik Pilem
/// (`pilem-subtitle.cancilripay.workers.dev`) yang menyimpan API key
/// pemilik sebagai Secret, jadi pengguna tidak perlu mengisi kunci
/// apa pun. Kunci pribadi di pengaturan tetap dihormati bila diisi,
/// tetapi tidak lagi wajib.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/catalog.dart';
import 'provider_helpers.dart';

/// Kunci penyimpanan API key SubSource di tabel `settings`.
const String subSourceApiKeySettingKey = 'subsource_api_key';

const List<String> _subtitleExtensions = [
  '.srt',
  '.vtt',
  '.ass',
  '.ssa',
  '.sub',
];

bool _isSubtitleFileName(String name) {
  final lower = name.toLowerCase();
  if (lower.startsWith('__macosx/') || lower.endsWith('/')) return false;
  return _subtitleExtensions.any(lower.endsWith);
}

int _subtitleFormatRank(String name) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.srt')) return 0;
  if (lower.endsWith('.vtt')) return 1;
  if (lower.endsWith('.ass') || lower.endsWith('.ssa')) return 2;
  return 3;
}

/// Ambil nomor season eksplisit dari judul atau teks (mis. `"Season 4"`,
/// `"4th Season"`, `"S04"`, `"S4"`). Mengembalikan null bila tidak ada.
int? extractSeasonFromTitle(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return null;
  final direct = RegExp(
    r'\b(?:season|musim)\s*0*(\d{1,2})\b',
    caseSensitive: false,
  ).firstMatch(trimmed);
  if (direct != null) {
    final v = int.tryParse(direct.group(1)!);
    if (v != null && v > 0) return v;
  }
  final ordinal = RegExp(
    r'\b(\d{1,2})(?:st|nd|rd|th)\s+season\b',
    caseSensitive: false,
  ).firstMatch(trimmed);
  if (ordinal != null) {
    final v = int.tryParse(ordinal.group(1)!);
    if (v != null && v > 0) return v;
  }
  final short = RegExp(
    r'(?:^|[\s._-])s0*(\d{1,2})(?=$|[\s._-]|e\d)',
    caseSensitive: false,
  ).firstMatch(trimmed);
  if (short != null) {
    final v = int.tryParse(short.group(1)!);
    if (v != null && v > 0) return v;
  }
  return null;
}

String _stripSeasonFromQuery(String title) {
  var q = subtitleSearchQuery(title);
  q = q
      .replaceAll(
        RegExp(r'\s*\b(?:season|musim)\s*\d{1,2}\b', caseSensitive: false),
        '',
      )
      .replaceAll(
        RegExp(r'\s*\b\d{1,2}(?:st|nd|rd|th)\s+season\b', caseSensitive: false),
        '',
      )
      .replaceAll(RegExp(r'\s*\bs0*\d{1,2}\b$', caseSensitive: false), '')
      .replaceAll(RegExp(r'\s*[-:]+\s*$'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return q.isEmpty ? subtitleSearchQuery(title) : q;
}

/// Evaluasi kecocokan teks rilis / nama file terhadap [season] & [episode].
///
/// Nilai kembalian (semakin kecil semakin cocok):
/// - `0`: cocok episode persis (dengan season cocok atau tanpa konflik season)
/// - `1`: season pack / rentang episode yang mencakup target
/// - `2`: netral (tanpa penanda episode/season yang bertentangan)
/// - `3`: konflik (episode berbeda pada season sama, atau season berbeda)
int _episodeMatchRank(
  String text, {
  int? season,
  int? episode,
  bool isFullSeasonHint = false,
}) {
  final lower = text.toLowerCase();
  final hasTargetSeason = season != null && season > 0;
  final hasTargetEpisode = episode != null && episode > 0;

  var foundExplicitSeasonMismatch = false;
  var foundExplicitSeasonMatch = false;

  void checkSeason(int s) {
    if (!hasTargetSeason || s <= 0) return;
    if (s == season) {
      foundExplicitSeasonMatch = true;
    } else {
      foundExplicitSeasonMismatch = true;
    }
  }

  // 1. Pola rentang episode: S03E01-10, S03E01-E12, E01-10
  for (final m in RegExp(
    r'(?:^|[^a-z0-9])(?:s0*(\d{1,2})[\s._-]*)?(?:e|ep\.?)[\s._-]*0*(\d{1,3})\s*[-~]\s*(?:e|ep\.?)?0*(\d{1,3})(?![0-9])',
  ).allMatches(lower)) {
    final s = m.group(1) != null ? int.tryParse(m.group(1)!) : null;
    final start = int.tryParse(m.group(2)!);
    final end = int.tryParse(m.group(3)!);
    if (s != null) checkSeason(s);
    if (hasTargetEpisode &&
        start != null &&
        end != null &&
        episode >= start &&
        episode <= end) {
      if (!foundExplicitSeasonMismatch) return 1;
    }
  }

  // 2. Pola lengkap S04E11, S4 - E11, S04.EP11, dan 4x11
  var sawPairTag = false;
  for (final m in RegExp(
    r'(?:^|[^a-z0-9])s0*(\d{1,2})[\s._-]*(?:e|ep\.?)[\s._-]*0*(\d{1,3})(?![0-9])',
  ).allMatches(lower)) {
    sawPairTag = true;
    final s = int.tryParse(m.group(1)!);
    final e = int.tryParse(m.group(2)!);
    if (s != null) checkSeason(s);
    if (hasTargetEpisode && e == episode && (!hasTargetSeason || s == season)) {
      return 0;
    }
  }
  for (final m in RegExp(
    r'(?:^|[^a-z0-9])(\d{1,2})x0*(\d{1,3})(?![0-9])',
  ).allMatches(lower)) {
    sawPairTag = true;
    final s = int.tryParse(m.group(1)!);
    final e = int.tryParse(m.group(2)!);
    if (s != null) checkSeason(s);
    if (hasTargetEpisode && e == episode && (!hasTargetSeason || s == season)) {
      return 0;
    }
  }

  // Deteksi tag season berdiri sendiri (Season 1, S01, 1st Season).
  for (final m in RegExp(
    r'(?:^|[^a-z0-9])(?:s0*(\d{1,2})(?=$|[^a-z0-9])|(?:season|musim)\s*0*(\d{1,2})\b|(\d{1,2})(?:st|nd|rd|th)\s+season\b)',
  ).allMatches(lower)) {
    final raw = m.group(1) ?? m.group(2) ?? m.group(3);
    final s = raw == null ? null : int.tryParse(raw);
    if (s != null) checkSeason(s);
  }

  if (foundExplicitSeasonMismatch && !foundExplicitSeasonMatch) {
    return 3;
  }

  if (sawPairTag) {
    // Terdapat tag SxEy eksplisit tetapi bukan episode yang dicari.
    return 3;
  }

  // 3. Pola episode berdiri sendiri: episode 11, ep 11, e11, - 11, [11], 11.srt
  final standaloneEpisodes = <int>[];
  for (final m in RegExp(
    r'(?:^|[^a-z0-9])(?:episodes?|eps?|e)[\s._-]*0*(\d{1,3})(?![0-9])',
  ).allMatches(lower)) {
    final e = int.tryParse(m.group(1)!);
    if (e != null && e > 0) standaloneEpisodes.add(e);
  }
  for (final m in RegExp(
    r'(?:\s-\s|\[|\b0*)(\d{1,3})(?=\]|\.(?:srt|vtt|ass|ssa|sub)\b|\s|$)',
  ).allMatches(lower)) {
    final raw = m.group(1)!;
    final e = int.tryParse(raw);
    if (e != null && e > 0 && e <= 500) {
      // Hindari salah baca tahun (1900-2099) atau resolusi umum (360/480/720/1080).
      if (e != 360 && e != 480 && e != 720 && e != 1080) {
        standaloneEpisodes.add(e);
      }
    }
  }
  if (hasTargetEpisode && standaloneEpisodes.isNotEmpty) {
    if (standaloneEpisodes.contains(episode)) {
      return 0;
    }
    return 3;
  }

  if (isFullSeasonHint ||
      lower.contains('complete') ||
      lower.contains('full season') ||
      foundExplicitSeasonMatch) {
    return 1;
  }

  return 2;
}

class _ZipEntry {
  const _ZipEntry({
    required this.fileName,
    required this.compressionMethod,
    required this.compressedSize,
    required this.localHeaderOffset,
  });

  final String fileName;
  final int compressionMethod;
  final int compressedSize;
  final int localHeaderOffset;
}

/// Ekstrak satu file subtitle (`.srt`, `.vtt`, `.ass`, `.ssa`, `.sub`) dari
/// byte arsip `.zip` menggunakan parser ZIP murni Dart + `ZLibDecoder(raw: true)`.
///
/// Bila [data] tidak diawali signature ZIP (`PK\x03\x04`), diperlakukan sebagai
/// file subtitle teks mentah. Mengembalikan null bila tidak valid/kosong.
({String fileName, Uint8List bytes})? extractSubtitleFromZip(
  Uint8List data, {
  int? season,
  int? episode,
}) {
  if (data.isEmpty) return null;
  final hasZipMagic =
      data.length >= 4 &&
      data[0] == 0x50 &&
      data[1] == 0x4B &&
      data[2] == 0x03 &&
      data[3] == 0x04;
  if (!hasZipMagic) {
    return (fileName: 'subtitle.srt', bytes: data);
  }
  if (data.length < 22) return null;

  final view = ByteData.sublistView(data);
  final minOffset = data.length > 65557 ? data.length - 65557 : 0;
  var eocdOffset = -1;
  for (var i = data.length - 22; i >= minOffset; i--) {
    if (view.getUint32(i, Endian.little) == 0x06054b50) {
      eocdOffset = i;
      break;
    }
  }
  if (eocdOffset < 0) return null;

  final totalEntries = view.getUint16(eocdOffset + 10, Endian.little);
  final cdOffset = view.getUint32(eocdOffset + 16, Endian.little);
  if (cdOffset >= data.length) return null;

  final entries = <_ZipEntry>[];
  var cursor = cdOffset;
  for (var i = 0; i < totalEntries && cursor + 46 <= data.length; i++) {
    if (view.getUint32(cursor, Endian.little) != 0x02014b50) break;
    final method = view.getUint16(cursor + 10, Endian.little);
    final compressedSize = view.getUint32(cursor + 20, Endian.little);
    final nameLen = view.getUint16(cursor + 28, Endian.little);
    final extraLen = view.getUint16(cursor + 30, Endian.little);
    final commentLen = view.getUint16(cursor + 32, Endian.little);
    final localOffset = view.getUint32(cursor + 42, Endian.little);

    final nameStart = cursor + 46;
    final nameEnd = nameStart + nameLen;
    if (nameEnd > data.length) break;
    final fileName = utf8.decode(
      data.sublist(nameStart, nameEnd),
      allowMalformed: true,
    );
    cursor = nameEnd + extraLen + commentLen;

    if (!_isSubtitleFileName(fileName)) continue;
    if (method != 0 && method != 8) continue;
    entries.add(
      _ZipEntry(
        fileName: fileName,
        compressionMethod: method,
        compressedSize: compressedSize,
        localHeaderOffset: localOffset,
      ),
    );
  }
  if (entries.isEmpty) return null;

  entries.sort((a, b) {
    final epA = _episodeMatchRank(a.fileName, season: season, episode: episode);
    final epB = _episodeMatchRank(b.fileName, season: season, episode: episode);
    if (epA != epB) return epA.compareTo(epB);
    final rankDiff = _subtitleFormatRank(a.fileName)
        .compareTo(_subtitleFormatRank(b.fileName));
    if (rankDiff != 0) return rankDiff;
    return a.fileName.toLowerCase().compareTo(b.fileName.toLowerCase());
  });

  for (final entry in entries) {
    final offset = entry.localHeaderOffset;
    if (offset + 30 > data.length) continue;
    if (view.getUint32(offset, Endian.little) != 0x04034b50) continue;
    final localNameLen = view.getUint16(offset + 26, Endian.little);
    final localExtraLen = view.getUint16(offset + 28, Endian.little);
    final dataStart = offset + 30 + localNameLen + localExtraLen;
    final dataEnd = dataStart + entry.compressedSize;
    if (dataStart < 0 || dataEnd > data.length) continue;
    final slice = Uint8List.sublistView(data, dataStart, dataEnd);
    try {
      final extracted = entry.compressionMethod == 0
          ? Uint8List.fromList(slice)
          : Uint8List.fromList(ZLibDecoder(raw: true).convert(slice));
      if (extracted.isEmpty) continue;
      return (fileName: entry.fileName, bytes: extracted);
    } catch (_) {
      continue;
    }
  }
  return null;
}

/// Client API SubSource v1 (pencarian + daftar subtitle + unduh `.zip`).
class SubSourceClient {
  SubSourceClient({
    Dio? dio,
    this.apiKeyProvider,
    this.cacheDirProvider,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               baseUrl: 'https://pilem-subtitle.cancilripay.workers.dev',
               connectTimeout: const Duration(seconds: 5),
               receiveTimeout: const Duration(seconds: 15),
             ),
           );

  final Dio _dio;
  final Future<String?> Function()? apiKeyProvider;
  final Future<Directory> Function()? cacheDirProvider;

  Future<String?> _resolveApiKey() async {
    try {
      final provided = await apiKeyProvider?.call();
      if (provided != null && provided.trim().isNotEmpty) {
        return provided.trim();
      }
    } catch (_) {}
    final envKey = Platform.environment['SUBSOURCE_API_KEY'];
    if (envKey != null && envKey.trim().isNotEmpty) {
      return envKey.trim();
    }
    const defineKey = String.fromEnvironment('SUBSOURCE_API_KEY');
    if (defineKey.trim().isNotEmpty) {
      return defineKey.trim();
    }
    return null;
  }

  /// Pencarian subtitle online selalu aktif lewat perantara Pilem,
  /// pengguna tidak perlu API key sendiri.
  Future<bool> hasApiKey() async => true;

  Map<String, String> _headers(String? key) =>
      key == null ? const {} : {'X-API-Key': key};

  /// Cari subtitle SubSource untuk [title].
  ///
  /// Bila [language] diisi (mis. `'indonesian'`, `'english'`), pencarian hanya
  /// memakai bahasa tersebut tanpa fallback ke bahasa lain. Bila [language] null,
  /// mencoba `'indonesian'` lalu fallback ke `'english'`.
  Future<List<SubtitleTrack>> searchSubtitles({
    required String title,
    int? releaseYear,
    int? season,
    int? episode,
    String? language,
    int maxResults = 20,
  }) async {
    final key = await _resolveApiKey();

    // Season dari episode terpilih menang bila > 1; season 1 adalah
    // default Samehadaku sehingga penanda season di judul (mis.
    // "Tokyo Revengers Season 3") tetap dihormati.
    final effectiveSeason = (season != null && season > 1)
        ? season
        : extractSeasonFromTitle(title) ??
              (season != null && season > 0 ? season : null);
    final query = _stripSeasonFromQuery(title);
    if (query.isEmpty) return const [];

    try {
      final searchResp = await _dio.get<dynamic>(
        '/movies/search',
        queryParameters: {'searchType': 'text', 'q': query},
        options: Options(headers: _headers(key)),
      );
      final movieId = _pickBestMovieId(
        _extractList(searchResp.data),
        targetTitle: query,
        targetYear: releaseYear,
        isSeries:
            (effectiveSeason != null && effectiveSeason > 0) ||
            (episode != null && episode > 0),
        targetSeason: effectiveSeason,
      );
      if (movieId == null) return const [];

      final explicitLang = language?.trim();
      List<Map<String, dynamic>> items;
      if (explicitLang != null && explicitLang.isNotEmpty) {
        items = await _fetchSubtitlesByLanguage(
          key: key,
          movieId: movieId,
          language: explicitLang,
        );
      } else {
        items = await _fetchSubtitlesByLanguage(
          key: key,
          movieId: movieId,
          language: 'indonesian',
        );
        if (items.isEmpty) {
          items = await _fetchSubtitlesByLanguage(
            key: key,
            movieId: movieId,
            language: 'english',
          );
        }
      }
      if (items.isEmpty) return const [];

      if (effectiveSeason != null && effectiveSeason > 0) {
        items = items.where((item) {
          final itemSeason = _int(item['season']);
          if (itemSeason != null &&
              itemSeason > 0 &&
              itemSeason != effectiveSeason) {
            return false;
          }
          final rels = _extractReleaseNames(item);
          if (rels.isNotEmpty &&
              rels.every(
                (r) =>
                    _hasExplicitOtherSeason(r, effectiveSeason),
              )) {
            return false;
          }
          return true;
        }).toList();
      }
      if (items.isEmpty) return const [];

      int rankItem(Map<String, dynamic> item) {
        final relText = _extractReleaseNames(item).join(' ');
        final fullSeason = item['fullSeason'] == true;
        if (relText.isEmpty) return fullSeason ? 1 : 2;
        return _episodeMatchRank(
          relText,
          season: effectiveSeason,
          episode: episode,
          isFullSeasonHint: fullSeason,
        );
      }

      items.sort((a, b) {
        final rA = rankItem(a);
        final rB = rankItem(b);
        if (rA != rB) return rA.compareTo(rB);
        final dlA = _int(a['downloadCount'] ?? a['downloads']) ?? 0;
        final dlB = _int(b['downloadCount'] ?? b['downloads']) ?? 0;
        return dlB.compareTo(dlA);
      });

      final tracks = <SubtitleTrack>[];
      final seenIds = <String>{};
      for (final item in items) {
        final subId = _str(item['subtitleId'] ?? item['id']);
        if (subId == null || subId.isEmpty || !seenIds.add(subId)) continue;
        final rawLang = _str(item['language']) ?? (explicitLang ?? 'Indonesian');
        final langLabel = sanitizeLanguageLabel(rawLang);
        final langCode = languageToCode(langLabel) ?? languageToCode(rawLang);
        final relNames = _extractReleaseNames(item);
        final cleanRel = relNames.isEmpty ? '' : relNames.first;
        final String displayName;
        if (explicitLang != null && explicitLang.isNotEmpty) {
          displayName = cleanRel.isEmpty
              ? langLabel
              : (cleanRel.length > 96
                    ? '${cleanRel.substring(0, 96)}…'
                    : cleanRel);
        } else {
          final shortRel = cleanRel.length > 36
              ? '${cleanRel.substring(0, 36)}…'
              : cleanRel;
          displayName = shortRel.isEmpty
              ? '$langLabel (SubSource)'
              : '$langLabel — $shortRel (SubSource)';
        }
        tracks.add(
          SubtitleTrack(
            name: displayName,
            url: 'subsource://$subId',
            language: langCode,
            format: SubtitleFormat.srt,
          ),
        );
        if (tracks.length >= maxResults) break;
      }
      return tracks;
    } catch (_) {
      return const [];
    }
  }

  Future<List<Map<String, dynamic>>> _fetchSubtitlesByLanguage({
    required String? key,
    required String movieId,
    required String language,
  }) async {
    final resp = await _dio.get<dynamic>(
      '/subtitles',
      queryParameters: {'movieId': movieId, 'language': language},
      options: Options(headers: _headers(key)),
    );
    return _extractList(resp.data);
  }

  /// Unduh arsip `.zip` dari SubSource dan ekstrak ke cache lokal sehingga
  /// `localPath` siap diputar langsung oleh `libmpv`.
  Future<SubtitleTrack> downloadSubtitle(
    SubtitleTrack track, {
    int? season,
    int? episode,
  }) async {
    if (!track.url.startsWith('subsource://')) return track;
    final existingLocal = track.localPath;
    if (existingLocal != null && existingLocal.isNotEmpty) {
      try {
        if (File(existingLocal).existsSync()) return track;
      } catch (_) {}
    }

    final subtitleId = track.url.substring('subsource://'.length).trim();
    if (subtitleId.isEmpty) return track;

    final baseDir = await (cacheDirProvider?.call() ?? getTemporaryDirectory());
    final subDir = Directory(p.join(baseDir.path, 'pilem_subtitles'));
    if (!subDir.existsSync()) {
      subDir.createSync(recursive: true);
    }

    final baseNamePrefix = (season != null && season > 0) ||
            (episode != null && episode > 0)
        ? 'subsource_${subtitleId}_s${season ?? 0}e${episode ?? 0}'
        : 'subsource_$subtitleId';

    for (final ext in _subtitleExtensions) {
      final candidate = File(p.join(subDir.path, '$baseNamePrefix$ext'));
      if (candidate.existsSync()) {
        return SubtitleTrack(
          name: track.name,
          url: track.url,
          language: track.language,
          format: SubtitleFormat.fromFileName(candidate.path),
          localPath: candidate.path,
        );
      }
    }

    final key = await _resolveApiKey();

    try {
      final resp = await _dio.get<List<int>>(
        '/subtitles/$subtitleId/download',
        options: Options(
          headers: _headers(key),
          responseType: ResponseType.bytes,
        ),
      );
      final rawBytes = resp.data;
      if (rawBytes == null || rawBytes.isEmpty) return track;

      final extracted = extractSubtitleFromZip(
        Uint8List.fromList(rawBytes),
        season: season,
        episode: episode,
      );
      if (extracted == null) return track;

      final ext = p.extension(extracted.fileName).toLowerCase();
      final safeExt = _subtitleExtensions.contains(ext) ? ext : '.srt';
      final outFile = File(
        p.join(subDir.path, '$baseNamePrefix$safeExt'),
      );
      await outFile.writeAsBytes(extracted.bytes, flush: true);

      return SubtitleTrack(
        name: track.name,
        url: track.url,
        language: track.language,
        format: SubtitleFormat.fromFileName(outFile.path),
        localPath: outFile.path,
      );
    } catch (_) {
      return track;
    }
  }

  static List<Map<String, dynamic>> _extractList(dynamic raw) {
    dynamic payload = raw;
    if (payload is String) {
      try {
        payload = jsonDecode(payload);
      } catch (_) {
        return const [];
      }
    }
    List<dynamic>? list;
    if (payload is List) {
      list = payload;
    } else if (payload is Map) {
      final map = Map<String, dynamic>.from(payload);
      final candidate =
          map['data'] ?? map['results'] ?? map['movies'] ?? map['subtitles'];
      if (candidate is List) {
        list = candidate;
      } else if (candidate is Map) {
        final nested =
            candidate['results'] ??
            candidate['movies'] ??
            candidate['subtitles'] ??
            candidate['data'];
        if (nested is List) list = nested;
      }
    }
    if (list == null) return const [];
    return list
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
  }

  static List<String> _extractReleaseNames(Map<String, dynamic> item) {
    final out = <String>[];
    void addRaw(dynamic val) {
      if (val is String) {
        final t = val.trim();
        if (t.isNotEmpty && !out.contains(t)) out.add(t);
      } else if (val is List) {
        for (final entry in val) {
          addRaw(entry);
        }
      }
    }

    addRaw(item['releaseName']);
    addRaw(item['releaseInfo']);
    addRaw(item['title']);
    return out;
  }

  static bool _hasExplicitOtherSeason(String text, int targetSeason) {
    final lower = text.toLowerCase();
    var sawTarget = false;
    var sawOther = false;
    for (final m in RegExp(
      r'(?:^|[^a-z0-9])(?:s0*(\d{1,2})(?=[\s._-]*(?:e|ep\.?)?\d|$|[^a-z0-9])|(?:season|musim)\s*0*(\d{1,2})\b|(\d{1,2})(?:st|nd|rd|th)\s+season\b|(\d{1,2})x\d{1,3}\b)',
    ).allMatches(lower)) {
      final raw = m.group(1) ?? m.group(2) ?? m.group(3) ?? m.group(4);
      final s = raw == null ? null : int.tryParse(raw);
      if (s == null || s <= 0) continue;
      if (s == targetSeason) {
        sawTarget = true;
      } else {
        sawOther = true;
      }
    }
    return sawOther && !sawTarget;
  }

  static String? _pickBestMovieId(
    List<Map<String, dynamic>> candidates, {
    required String targetTitle,
    required int? targetYear,
    required bool isSeries,
    int? targetSeason,
  }) {
    if (candidates.isEmpty) return null;
    final wantedName = normalizeMatchTitle(targetTitle);
    final wantedSeason =
        (targetSeason != null && targetSeason > 0) ? targetSeason : null;

    int score(Map<String, dynamic> m) {
      var s = 0;
      final candidateTitle = _str(m['title'] ?? m['name']) ?? '';
      final altTitle = _str(m['alternateTitle']) ?? '';
      final normTitle = normalizeMatchTitle(_stripSeasonFromQuery(candidateTitle));
      final normAlt = normalizeMatchTitle(altTitle);
      if (normTitle == wantedName || (normAlt.isNotEmpty && normAlt == wantedName)) {
        s += 100;
      } else if (normTitle.contains(wantedName) ||
          (normAlt.isNotEmpty && normAlt.contains(wantedName))) {
        s += 40;
      }

      final type = (_str(m['type']) ?? '').toLowerCase();
      final looksSeries =
          type.contains('tv') || type.contains('series') || type.contains('show');
      if (isSeries) {
        s += looksSeries ? 20 : -100;
      } else if (!looksSeries && type.isNotEmpty) {
        s += 20;
      }

      final candSeason =
          _int(m['season']) ?? extractSeasonFromTitle(candidateTitle);
      if (wantedSeason != null) {
        if (candSeason == wantedSeason) {
          s += 200;
        } else if (candSeason != null && candSeason > 0) {
          // Kandidat milik season lain — jangan pernah dipilih diam-diam.
          return -999999;
        }
      } else if (candSeason == 1) {
        s += 10;
      }

      if (targetYear != null) {
        final year = _int(m['year'] ?? m['releaseYear']);
        if (year == targetYear) {
          s += 30;
        } else if (year != null && (year - targetYear).abs() <= 1) {
          s += 15;
        }
      }
      return s;
    }

    Map<String, dynamic>? best;
    var bestScore = -999998;
    for (final c in candidates) {
      final id = _str(c['movieId'] ?? c['id']);
      if (id == null || id.isEmpty) continue;
      final currentScore = score(c);
      if (currentScore > bestScore) {
        bestScore = currentScore;
        best = c;
      }
    }
    if (best == null) return null;
    return _str(best['movieId'] ?? best['id']);
  }

  static String? _str(dynamic v) {
    if (v is String) return v;
    if (v is num) return v.toString();
    return null;
  }

  static int? _int(dynamic v) {
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }
}
