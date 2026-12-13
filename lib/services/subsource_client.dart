/// Client SubSource API v1 (`https://api.subsource.net/api/v1`) sebagai
/// fallback subtitle publik bila subtitle MovieBox kosong atau belum ada
/// Bahasa Indonesia.
///
/// Membutuhkan API key opsional dari pengguna (disimpan di SettingsRepository
/// dengan kunci `subsource_api_key` atau env `SUBSOURCE_API_KEY`). Tanpa kunci,
/// seluruh panggilan langsung mengembalikan list kosong tanpa jaringan.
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

bool _matchesEpisodeTag(String text, int? season, int? episode) {
  if (season == null || episode == null || season <= 0 || episode <= 0) {
    return false;
  }
  final s = season.toString();
  final s2 = s.padLeft(2, '0');
  final e = episode.toString();
  final e2 = e.padLeft(2, '0');
  final lower = text.toLowerCase();
  return RegExp('s0?$s2?e0?$e2\\b').hasMatch(lower) ||
      RegExp('\\b${s}x0?$e2?\\b').hasMatch(lower);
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
    final epA = _matchesEpisodeTag(a.fileName, season, episode) ? 0 : 1;
    final epB = _matchesEpisodeTag(b.fileName, season, episode) ? 0 : 1;
    if (epA != epB) return epA.compareTo(epB);
    return _subtitleFormatRank(a.fileName)
        .compareTo(_subtitleFormatRank(b.fileName));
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
               baseUrl: 'https://api.subsource.net/api/v1',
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

  /// Apakah API key SubSource tersedia (dari pengaturan, env, atau build define).
  Future<bool> hasApiKey() async => (await _resolveApiKey()) != null;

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
    if (key == null) return const [];

    final query = cleanMovieboxTitle(title);
    if (query.isEmpty) return const [];

    try {
      final searchResp = await _dio.get<dynamic>(
        '/movies/search',
        queryParameters: {'searchType': 'text', 'q': query},
        options: Options(headers: {'X-API-Key': key}),
      );
      final movieId = _pickBestMovieId(
        _extractList(searchResp.data),
        targetTitle: title,
        targetYear: releaseYear,
        isSeries: season != null && season > 0,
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

      items.sort((a, b) {
        final aRel = _str(a['releaseName'] ?? a['releaseInfo'] ?? a['title']) ?? '';
        final bRel = _str(b['releaseName'] ?? b['releaseInfo'] ?? b['title']) ?? '';
        final epA = _matchesEpisodeTag(aRel, season, episode) ? 0 : 1;
        final epB = _matchesEpisodeTag(bRel, season, episode) ? 0 : 1;
        if (epA != epB) return epA.compareTo(epB);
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
        final rawRel =
            _str(item['releaseName'] ?? item['releaseInfo'] ?? item['title']) ??
            '';
        final cleanRel = rawRel.trim();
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
    required String key,
    required String movieId,
    required String language,
  }) async {
    final resp = await _dio.get<dynamic>(
      '/subtitles',
      queryParameters: {'movieId': movieId, 'language': language},
      options: Options(headers: {'X-API-Key': key}),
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

    for (final ext in _subtitleExtensions) {
      final candidate = File(p.join(subDir.path, 'subsource_$subtitleId$ext'));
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
    if (key == null) return track;

    try {
      final resp = await _dio.get<List<int>>(
        '/subtitles/$subtitleId/download',
        options: Options(
          headers: {'X-API-Key': key},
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
        p.join(subDir.path, 'subsource_$subtitleId$safeExt'),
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

  static String? _pickBestMovieId(
    List<Map<String, dynamic>> candidates, {
    required String targetTitle,
    required int? targetYear,
    required bool isSeries,
  }) {
    if (candidates.isEmpty) return null;
    final wantedName = normalizeMatchTitle(targetTitle);
    int score(Map<String, dynamic> m) {
      var s = 0;
      final candidateTitle = _str(m['title'] ?? m['name']) ?? '';
      if (normalizeMatchTitle(candidateTitle) == wantedName) {
        s += 100;
      } else if (normalizeMatchTitle(candidateTitle).contains(wantedName)) {
        s += 40;
      }
      final type = (_str(m['type']) ?? '').toLowerCase();
      final looksSeries =
          type.contains('tv') || type.contains('series') || type.contains('show');
      if (isSeries == looksSeries) s += 20;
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
    var bestScore = -1;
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
