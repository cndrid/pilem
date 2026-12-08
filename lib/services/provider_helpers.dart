/// Fungsi-fungsi murni bersama untuk client provider Pilem.
///
/// Semua fungsi di sini tidak menyentuh jaringan dan tidak menyimpan state:
/// normalisasi tahun/ukuran/kualitas, pembersih judul MovieBox, pemetaan
/// bahasa, deteksi klip pengumuman, dan pengurai manifest DASH dari cookie
/// bertanda-tangan. Perilaku mengikuti `replica/provider-notes.md` §1.4,
/// §1.8, §2.4 dan kode target yang diriset (clean-room: ditulis ulang
/// dari nol dalam Dart).
library;

import 'dart:convert';

import '../models/catalog.dart';

// ---------------------------------------------------------------------------
// Tahun & ukuran
// ---------------------------------------------------------------------------

/// Ambil 4 digit tahun pertama yang diawali `1` atau `2` dari [raw].
/// Mengembalikan string kosong bila tidak ada.
String extractYear(String raw) {
  for (var i = 0; i + 4 <= raw.length; i++) {
    final window = raw.substring(i, i + 4);
    final first = window.codeUnitAt(0);
    if ((first == 0x31 || first == 0x32) &&
        window.codeUnits.every((c) => c >= 0x30 && c <= 0x39)) {
      return window;
    }
  }
  return '';
}

/// Urai teks ukuran seperti `"1.2 GB"`, `"850 MB"`, `"720p"`-bukan-ukuran
/// menjadi byte (pengali biner: KB=1024, MB=1024², GB=1024³, TB=1024⁴).
/// Mengembalikan null bila tidak ada pasangan angka+satuan yang dikenali.
int? parseSizeBytes(String text) {
  final parts = text.split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  const multipliers = <String, double>{
    'TB': 1099511627776,
    'TIB': 1099511627776,
    'T': 1099511627776,
    'GB': 1073741824,
    'GIB': 1073741824,
    'G': 1073741824,
    'MB': 1048576,
    'MIB': 1048576,
    'M': 1048576,
    'KB': 1024,
    'KIB': 1024,
    'K': 1024,
  };
  for (var i = 0; i < parts.length; i++) {
    final clean =
        parts[i].replaceAll(RegExp(r'^[^0-9.]+|[^0-9.]+$'), '');
    final num = double.tryParse(clean);
    if (num != null && i + 1 < parts.length) {
      final unit = parts[i + 1]
          .replaceAll(RegExp(r'^[^A-Za-z]+|[^A-Za-z]+$'), '')
          .toUpperCase();
      final mult = multipliers[unit];
      if (mult != null) return (num * mult).toInt();
    }
    final upper = clean.toUpperCase();
    for (final entry in multipliers.entries) {
      if (entry.key.length > 1 && upper.endsWith(entry.key)) {
        final numStr = upper.substring(0, upper.length - entry.key.length);
        final n = double.tryParse(numStr);
        if (n != null) return (n * entry.value).toInt();
      }
    }
  }
  return null;
}

/// Nilai resolusi numerik untuk pengurutan: `"4k"`/`"uhd"` → 2160,
/// selain itu angka sebelum akhiran `p`; bila tidak bisa diurai → 1080
/// (default target — hati-hati untuk rilis tanpa label).
int resolutionValue(String? label) {
  if (label == null) return 1080;
  final trimmed = label.trim();
  if (trimmed.toLowerCase() == '4k' || trimmed.toLowerCase() == 'uhd') {
    return 2160;
  }
  final digits = trimmed.replaceAll(RegExp(r'[pP]$'), '');
  return int.tryParse(digits) ?? 1080;
}

/// Petakan label kualitas string ke [ReleaseQuality].
ReleaseQuality qualityFromLabel(String? label) {
  if (label == null) return ReleaseQuality.unknown;
  final lower = label.trim().toLowerCase();
  if (lower == 'multi' || lower == 'multi-res') return ReleaseQuality.multi;
  final value = resolutionValue(label);
  return switch (value) {
    >= 2000 => ReleaseQuality.fourK,
    >= 1000 => ReleaseQuality.p1080,
    >= 700 => ReleaseQuality.p720,
    >= 400 => ReleaseQuality.p480,
    _ => ReleaseQuality.unknown,
  };
}

/// Label kualitas kanonis dari angka resolusi, mis. 1080 → `"1080p"`.
String qualityLabel(int resolution) => '${resolution}p';

/// Tinggi video (px) dari [ReleaseQuality] untuk batas DASH (maxHeight).
int? maxHeightForQuality(ReleaseQuality quality) {
  return switch (quality) {
    ReleaseQuality.fourK => 2160,
    ReleaseQuality.p1080 => 1080,
    ReleaseQuality.p720 => 720,
    ReleaseQuality.p480 => 480,
    _ => null,
  };
}

// ---------------------------------------------------------------------------
// Pembersih judul MovieBox (§1.4)
// ---------------------------------------------------------------------------

/// Bersihkan judul mentah MovieBox dari tag `[Dub]`, `(Director's Cut)`,
/// akhiran bahasa/dub, `S01`/`Season 2`, dan akhiran resolusi.
/// Tahun dalam kurung dipertahankan (`"Inception (2010)"` tetap).
String cleanMovieboxTitle(String rawTitle) {
  var title = rawTitle.trim();
  if (title.isEmpty) return '';

  // 1. Buang tag di depan dalam kurung siku, berulang.
  while (title.startsWith('[')) {
    final closePos = title.indexOf(']');
    if (closePos < 0) break;
    final remainder = title.substring(closePos + 1).trim();
    if (remainder.isEmpty) break;
    title = remainder;
  }

  // 2. Buang tag kurung siku di belakang.
  final bracketPos = title.indexOf('[');
  if (bracketPos > 0) {
    title = title.substring(0, bracketPos).trim();
  }

  // 3. Buang isi kurung biasa di belakang, kecuali tahun 1900–2099.
  final parenPos = title.indexOf('(');
  if (parenPos > 0) {
    final inside = title.substring(parenPos + 1);
    final insideContent = inside.split(')').first.trim();
    final isYear =
        insideContent.length == 4 &&
        insideContent.codeUnits.every((c) => c >= 0x30 && c <= 0x39) &&
        (int.tryParse(insideContent) ?? 0) >= 1900 &&
        (int.tryParse(insideContent) ?? 0) <= 2099;
    if (!isYear) {
      title = title.substring(0, parenPos).trim();
    }
  }

  // 4a. Buang akhiran " - <bahasa/dub/audio/multi/season>".
  final dashPos = title.lastIndexOf(' - ');
  if (dashPos >= 0) {
    final suffix = title.substring(dashPos + 3);
    const tagWords = [
      'hindi', 'tamil', 'telugu', 'kannada', 'malayalam', 'bengali',
      'marathi', 'punjabi', 'gujarati', 'urdu', 'english', 'spanish',
      'french', 'german', 'italian', 'japanese', 'korean', 'chinese',
      'russian', 'portuguese', 'turkish', 'arabic', 'dub', 'audio',
      'multi', 'season',
    ];
    final lowerSuffix = suffix.toLowerCase();
    final isTag =
        tagWords.any(lowerSuffix.contains) ||
        (suffix.isNotEmpty &&
            (suffix[0] == 's' || suffix[0] == 'S') &&
            suffix.length > 1 &&
            suffix
                .substring(1)
                .codeUnits
                .every((c) => (c >= 0x30 && c <= 0x39) || c == 0x2D));
    if (isTag) {
      title = title.substring(0, dashPos).trim();
    }
  }

  // 4b. Buang akhiran " S01" / " S01-S02".
  final sPos = title.lastIndexOf(' S');
  if (sPos >= 0) {
    final suffix = title.substring(sPos + 2);
    final isSeason =
        suffix.isNotEmpty &&
        suffix.codeUnitAt(0) >= 0x30 &&
        suffix.codeUnitAt(0) <= 0x39 &&
        suffix.codeUnits.every(
          (c) => (c >= 0x30 && c <= 0x39) || c == 0x2D || c == 0x53,
        );
    if (isSeason) {
      title = title.substring(0, sPos).trim();
    }
  }

  // 4c. Buang akhiran " Season 2" (case-insensitive).
  final seasonPos = title.toLowerCase().lastIndexOf(' season ');
  if (seasonPos >= 0) {
    title = title.substring(0, seasonPos).trim();
  }

  // 5. Buang akhiran resolusi (_1080P, .720p, -480p, dst. 144–8640).
  for (final sep in ['_', ' ', '.', '-']) {
    final pos = title.lastIndexOf(sep);
    if (pos < 0) continue;
    final suffix = title.substring(pos + 1);
    if (suffix.length > 1 &&
        (suffix.endsWith('p') || suffix.endsWith('P'))) {
      final digits = suffix.substring(0, suffix.length - 1);
      final res = int.tryParse(digits);
      if (res != null && res >= 144 && res <= 8640) {
        title = title.substring(0, pos).trim();
      }
    }
  }

  // 6. Buang karakter penutup.
  var cleaned = title;
  while (cleaned.isNotEmpty &&
      '-:_. '.contains(cleaned[cleaned.length - 1])) {
    cleaned = cleaned.substring(0, cleaned.length - 1);
  }
  cleaned = cleaned.trim();
  return cleaned.isEmpty ? rawTitle.trim() : cleaned;
}

// ---------------------------------------------------------------------------
// Bahasa
// ---------------------------------------------------------------------------

/// Pemetaan nama bahasa → kode ISO (dipakai label subtitle/bahasa).
String? languageToCode(String name) {
  const map = <String, String>{
    'english': 'en', 'en': 'en', 'eng': 'en',
    'spanish': 'es', 'es': 'es', 'spa': 'es', 'español': 'es',
    'castellano': 'es',
    'hindi': 'hi', 'hi': 'hi', 'hin': 'hi',
    'french': 'fr', 'fr': 'fr', 'fre': 'fr', 'fra': 'fr',
    'français': 'fr',
    'german': 'de', 'de': 'de', 'ger': 'de', 'deu': 'de',
    'deutsch': 'de',
    'italian': 'it', 'it': 'it', 'ita': 'it', 'italiano': 'it',
    'japanese': 'ja', 'ja': 'ja', 'jpn': 'ja', '日本語': 'ja',
    'korean': 'ko', 'ko': 'ko', 'kor': 'ko', '한국어': 'ko',
    'chinese': 'zh', 'zh': 'zh', 'zho': 'zh', 'chi': 'zh',
    '中文': 'zh', 'mandarin': 'zh', 'cantonese': 'zh',
    'portuguese': 'pt', 'pt': 'pt', 'por': 'pt', 'português': 'pt',
    'russian': 'ru', 'ru': 'ru', 'rus': 'ru', 'русский': 'ru',
    'arabic': 'ar', 'ar': 'ar', 'ara': 'ar', 'العربية': 'ar',
    'turkish': 'tr', 'tr': 'tr', 'tur': 'tr', 'türkçe': 'tr',
    'bengali': 'bn', 'bn': 'bn', 'ben': 'bn', 'বাংলা': 'bn',
    'tamil': 'ta', 'ta': 'ta', 'tam': 'ta', 'தமிழ்': 'ta',
    'telugu': 'te', 'te': 'te', 'tel': 'te', 'తెలుగు': 'te',
    'malayalam': 'ml', 'ml': 'ml', 'mal': 'ml', 'മലയാളം': 'ml',
    'kannada': 'kn', 'kn': 'kn', 'kan': 'kn', 'ಕನ್ನಡ': 'kn',
    'marathi': 'mr', 'mr': 'mr', 'mar': 'mr', 'मराठी': 'mr',
    'punjabi': 'pa', 'pa': 'pa', 'pan': 'pa', 'ਪੰਜਾਬੀ': 'pa',
    'gujarati': 'gu', 'gu': 'gu', 'guj': 'gu', 'ગુજરાતી': 'gu',
    'urdu': 'ur', 'ur': 'ur', 'urd': 'ur', 'اردو': 'ur',
    'indonesian': 'id', 'id': 'id', 'ind': 'id', 'bahasa': 'id',
    'thai': 'th', 'th': 'th', 'tha': 'th', 'ไทย': 'th',
    'vietnamese': 'vi', 'vi': 'vi', 'vie': 'vi', 'tiếng việt': 'vi',
    'dutch': 'nl', 'nl': 'nl', 'dut': 'nl', 'nld': 'nl',
    'nederlands': 'nl',
    'polish': 'pl', 'pl': 'pl', 'pol': 'pl', 'polski': 'pl',
    'swedish': 'sv', 'sv': 'sv', 'swe': 'sv', 'svenska': 'sv',
    'danish': 'da', 'da': 'da', 'dan': 'da', 'dansk': 'da',
    'norwegian': 'no', 'no': 'no', 'nor': 'no', 'norsk': 'no',
    'finnish': 'fi', 'fi': 'fi', 'fin': 'fi', 'suomi': 'fi',
    'greek': 'el', 'ell': 'el', 'gre': 'el', 'ελληνικά': 'el',
    'hebrew': 'he', 'heb': 'he', 'עברית': 'he',
    'czech': 'cs', 'cze': 'cs', 'ces': 'cs', 'čeština': 'cs',
    'hungarian': 'hu', 'hun': 'hu', 'magyar': 'hu',
    'romanian': 'ro', 'rum': 'ro', 'ron': 'ro', 'română': 'ro',
    'ukrainian': 'uk', 'ukr': 'uk', 'українська': 'uk',
    'persian': 'fa', 'fas': 'fa', 'per': 'fa', 'فارسی': 'fa',
    'tagalog': 'tl', 'fil': 'tl', 'filipino': 'tl',
    'malay': 'ms', 'msa': 'ms', 'may': 'ms', 'melayu': 'ms',
  };
  return map[name.trim().toLowerCase()];
}

/// Samakan label bahasa untuk dedup subtitle: rapikan spasi dan samakan
/// beberapa nama/kode yang umum (English, Hindi, Indonesian, dst.).
String sanitizeLanguageLabel(String name) {
  final cleaned = name.trim().replaceAll(RegExp(r'\s+'), ' ');
  const canonical = <String, String>{
    'العربية': 'Arabic', 'Arabic': 'Arabic', 'ara': 'Arabic',
    'ar': 'Arabic',
    'اردو': 'Urdu', 'أردو': 'Urdu', 'Urdu': 'Urdu', 'urd': 'Urdu',
    'ur': 'Urdu',
    'বাংলা': 'Bengali', 'Bengali': 'Bengali', 'ben': 'Bengali',
    'bn': 'Bengali',
    'हिन्दी': 'Hindi', 'हिंदी': 'Hindi', 'Hindi': 'Hindi',
    'hin': 'Hindi', 'hi': 'Hindi',
    'Filipino': 'Filipino', 'Tagalog': 'Filipino', 'fil': 'Filipino',
    'tl': 'Filipino',
    'Indonesian': 'Indonesian', 'ind': 'Indonesian', 'id': 'Indonesian',
    'in_id': 'Indonesian',
    'English': 'English', 'eng': 'English', 'en': 'English',
    'Español': 'Spanish', 'Spanish': 'Spanish', 'spa': 'Spanish',
    'es': 'Spanish',
    'Français': 'French', 'French': 'French', 'fra': 'French',
    'fre': 'French', 'fr': 'French',
    'Deutsch': 'German', 'German': 'German', 'deu': 'German',
    'ger': 'German', 'de': 'German',
    'Italiano': 'Italian', 'Italian': 'Italian', 'ita': 'Italian',
    'it': 'Italian',
    'Português': 'Portuguese', 'Portuguese': 'Portuguese',
    'por': 'Portuguese', 'pt': 'Portuguese',
    'Русский': 'Russian', 'Russian': 'Russian', 'rus': 'Russian',
    'ru': 'Russian',
    'Türkçe': 'Turkish', 'Turkish': 'Turkish', 'tur': 'Turkish',
    'tr': 'Turkish',
    'Tiếng Việt': 'Vietnamese', 'Vietnamese': 'Vietnamese',
    'vie': 'Vietnamese', 'vi': 'Vietnamese',
    '中文': 'Chinese', 'Chinese': 'Chinese', 'zho': 'Chinese',
    'chi': 'Chinese', 'zh': 'Chinese',
    '日本語': 'Japanese', 'Japanese': 'Japanese', 'jpn': 'Japanese',
    'ja': 'Japanese',
    '한국어': 'Korean', 'Korean': 'Korean', 'kor': 'Korean',
    'ko': 'Korean',
    'ไทย': 'Thai', 'Thai': 'Thai', 'tha': 'Thai', 'th': 'Thai',
  };
  return canonical[cleaned] ?? cleaned;
}

// ---------------------------------------------------------------------------
// Klip pengumuman MovieBox (§1.8)
// ---------------------------------------------------------------------------

/// Pola hash klip pengumuman yang dikenal + `/notice.mp4` + path
/// `/other/` di CDN provider. URL seperti ini selalu ditolak.
bool isDeprecationNoticeUrl(String url) {
  final lower = url.toLowerCase();
  return lower.contains('1c7de0bd3393702d9191801f15f88f8d') ||
      lower.contains('9a0461bc39da389663bf3dbb17091d3f') ||
      lower.contains('b164fbfb4347792950bdfbfb563d39d9') ||
      lower.contains('/notice.mp4') ||
      (lower.contains('macdn.aoneroom.com') && lower.contains('/other/'));
}

// ---------------------------------------------------------------------------
// DASH dari signCookie (§1.8)
// ---------------------------------------------------------------------------

/// Decode base64 dengan padding yang dilengkapi bila perlu.
List<int>? decodeBase64Padded(String input) {
  var s = input;
  final padding = (4 - s.length % 4) % 4;
  if (padding > 0) s += '=' * padding;
  try {
    return base64.decode(s);
  } catch (_) {
    return null;
  }
}

/// Ubah pola URL CloudFront (`.../dash/.../*`) menjadi URL manifest.
String? _toDashMpd(String urlStr) {
  var base = urlStr;
  while (base.endsWith('*')) {
    base = base.substring(0, base.length - 1);
  }
  while (base.endsWith('/')) {
    base = base.substring(0, base.length - 1);
  }
  if (base.isNotEmpty &&
      (base.startsWith('http://') || base.startsWith('https://')) &&
      base.contains('/dash/')) {
    return '$base/index.mpd';
  }
  return null;
}

/// Urai manifest DASH (`.mpd`) dari `signCookie`.
///
/// Mengenali `CloudFront-Policy` (JSON kebijakan base64) dan
/// `Edge-Cache-Cookie` (`urlprefix=<base64>:...`). Mengembalikan null
/// bila cookie tidak menghasilkan manifest — termasuk bila hasil decode
/// adalah HLS (`/hls/`), karena target tidak memakai HLS di sini.
String? resolveDashManifestFromPolicy(String signCookie) {
  for (final part in signCookie.split(';')) {
    final trimmed = part.trim();
    final urlPrefixIdx = trimmed.indexOf('urlprefix=');
    if (urlPrefixIdx >= 0) {
      final prefixPart = trimmed.substring(
        urlPrefixIdx + 'urlprefix='.length,
      );
      final b64Token = prefixPart.split(':').first.trim();
      final normalized = b64Token
          .split('')
          .map((c) => c == '-' ? '+' : (c == '_' ? '/' : c))
          .join();
      final decoded = decodeBase64Padded(normalized);
      if (decoded != null) {
        try {
          final urlStr = utf8.decode(decoded);
          final mpd = _toDashMpd(urlStr);
          if (mpd != null) return mpd;
        } catch (_) {
          // Bukan UTF-8 valid — lanjut ke pasangan cookie berikutnya.
        }
      }
    }
    if (trimmed.startsWith('CloudFront-Policy=')) {
      final policyRaw = trimmed
          .substring('CloudFront-Policy='.length)
          .trim();
      final normalized = policyRaw
          .split('')
          .map(
            (c) => c == '-'
                ? '+'
                : (c == '_' ? '=' : (c == '~' ? '/' : c)),
          )
          .join();
      final decoded = decodeBase64Padded(normalized);
      if (decoded == null) continue;
      try {
        final json = jsonDecode(utf8.decode(decoded));
        final resource =
            (json as Map<String, dynamic>)['Statement']?[0]?['Resource']
                as String?;
        if (resource == null) continue;
        final mpd = _toDashMpd(resource);
        if (mpd != null) return mpd;
      } catch (_) {
        continue;
      }
    }
  }
  return null;
}

/// Ambil batas kedaluwarsa token CDN (epoch ms) dari `signCookie`:
/// `DateLessThan` (`AWS:EpochTime`) di dokumen kebijakan CloudFront.
/// Null bila tidak ada.
int? cloudFrontExpiryMs(String signCookie) {
  for (final part in signCookie.split(';')) {
    final trimmed = part.trim();
    if (!trimmed.startsWith('CloudFront-Policy=')) continue;
    final policyRaw = trimmed.substring('CloudFront-Policy='.length).trim();
    final normalized = policyRaw
        .split('')
        .map((c) => c == '-' ? '+' : (c == '_' ? '=' : (c == '~' ? '/' : c)))
        .join();
    final decoded = decodeBase64Padded(normalized);
    if (decoded == null) continue;
    try {
      final json = jsonDecode(utf8.decode(decoded)) as Map<String, dynamic>;
      final epoch =
          json['Statement']?[0]?['Condition']?['DateLessThan']?['AWS:EpochTime'];
      if (epoch is num) return epoch.toInt() * 1000;
      if (epoch is String) {
        final parsed = int.tryParse(epoch);
        if (parsed != null) return parsed * 1000;
      }
    } catch (_) {
      continue;
    }
  }
  return null;
}

/// Ambil batas kedaluwarsa token CDN (epoch ms) dari `Edge-Cache-Cookie`:
/// nilai cookie dipisah `:` dan field `t=<epoch detik>` dibaca
/// (pola target MovieBox-TUI `edge_cache_cookie_expiry`).
/// Null bila tidak ada.
int? edgeCacheCookieExpiryMs(String signCookie) {
  int? earliest;
  for (final part in signCookie.split(';')) {
    final trimmed = part.trim();
    if (!trimmed.startsWith('Edge-Cache-Cookie=')) continue;
    final value = trimmed.substring('Edge-Cache-Cookie='.length);
    for (final field in value.split(':')) {
      final f = field.trim();
      if (!f.startsWith('t=')) continue;
      final parsed = int.tryParse(f.substring(2));
      if (parsed == null) continue;
      final ms = parsed * 1000;
      earliest = earliest == null || ms < earliest ? ms : earliest;
    }
  }
  return earliest;
}

/// Batas kedaluwarsa token CDN paling awal (epoch ms) dari `signCookie`:
/// minimum dari `CloudFront-Policy` (`DateLessThan`) dan
/// `Edge-Cache-Cookie` (`t=`). Null bila keduanya tidak ada.
int? signCookieExpiryMs(String signCookie) {
  final candidates = <int>[
    ?cloudFrontExpiryMs(signCookie),
    ?edgeCacheCookieExpiryMs(signCookie),
  ];
  if (candidates.isEmpty) return null;
  return candidates.reduce((a, b) => a < b ? a : b);
}

/// Bersihkan `signCookie` untuk header `Cookie`: buang `;` di ujung,
/// tiap pasangan di-trim, gabung dengan `"; "`.
String cleanSignCookie(String signCookie) {
  var cookie = signCookie;
  while (cookie.endsWith(';')) {
    cookie = cookie.substring(0, cookie.length - 1);
  }
  return cookie
      .split(';')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .join('; ');
}

/// Host CDN DASH yang TIDAK dibatasi pratinjau ("unpaced"): manifest
/// stream utuh MovieBox berada di host ini, sementara stream pratinjau
/// 15 menit non-VIP dilayani lewat Edge-Cache (host lain).
const String unpacedDashCdnHost = 'sacdn.hakunaymatata.com';

/// Host manifest DASH pertama dari payload play-info: tiap stream
/// diturunkan manifest-nya dari `signCookie` (CloudFront-Policy atau
/// Edge-Cache-Cookie). Null bila tidak ada stream yang menghasilkan
/// manifest.
String? playInfoManifestHost(Map<String, dynamic> playInfoPayload) {
  final data = playInfoPayload['data'];
  final root = data is Map ? _asMapLike(data) : playInfoPayload;
  final streams = root['streams'];
  if (streams is! List) return null;
  for (final streamRaw in streams) {
    if (streamRaw is! Map) continue;
    final signCookie = _strLike(_asMapLike(streamRaw)['signCookie']);
    if (signCookie == null) continue;
    final manifest = resolveDashManifestFromPolicy(signCookie);
    if (manifest == null) continue;
    final host = Uri.tryParse(manifest)?.host;
    if (host != null && host.isNotEmpty) return host;
  }
  return null;
}

/// Apakah [host] adalah host CDN DASH yang tidak dibatasi pratinjau.
bool isUnpacedDashHost(String? host) =>
    host != null && host == unpacedDashCdnHost;

/// Apakah URL stream ini adalah stream pratinjau: path-nya berawalan
/// `/preview/` (pola aplikasi MovieBox resmi).
bool isPreviewStreamUrl(String url) {
  final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
  final firstSegment = path
      .split('/')
      .where((s) => s.isNotEmpty)
      .firstOrNull;
  return firstSegment == 'preview';
}

/// Apakah durasi stream ini menandakan pratinjau: durasi stream jauh
/// lebih pendek dari durasi judul. Ambang 80%: stream utuh durasinya
/// mendekati durasi judul; pratinjau 15 menit dari film ~2 jam hanya
/// ~13%. Null bila salah satu durasi tidak diketahui.
bool isPreviewDuration({
  required int? streamSeconds,
  required int? titleSeconds,
}) {
  if (streamSeconds == null ||
      titleSeconds == null ||
      streamSeconds <= 0 ||
      titleSeconds <= 0) {
    return false;
  }
  return streamSeconds < titleSeconds * 0.8;
}

/// Urai durasi dari respons MovieBox ke detik: angka berarti detik,
/// string `"110"`/`"110m"` berarti menit. Null bila tidak bisa diurai
/// atau nol (termasuk `"0"` dan `"0m"`).
int? parseDurationSeconds(dynamic raw) {
  if (raw is num && raw > 0) return raw.toInt();
  if (raw is String) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed == '0' || trimmed == '0m') {
      return null;
    }
    final minutes = int.tryParse(trimmed.replaceAll(RegExp(r'[^0-9]'), ''));
    if (minutes != null) return minutes * 60;
  }
  return null;
}

Map<String, dynamic> _asMapLike(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return Map<String, dynamic>.from(value);
  return {};
}

String? _strLike(dynamic value) {
  if (value is String) return value;
  return null;
}

// ---------------------------------------------------------------------------
// Base64 / ROT13 (rantai GreenMotors 4KHDHub, §2.5)
// ---------------------------------------------------------------------------

/// ROT13 atas huruf ASCII saja.
String rot13(String input) {
  return input.split('').map((c) {
    final code = c.codeUnitAt(0);
    if (code >= 0x61 && code <= 0x6D || code >= 0x41 && code <= 0x4D) {
      return String.fromCharCode(code + 13);
    }
    if (code >= 0x6E && code <= 0x7A || code >= 0x4E && code <= 0x5A) {
      return String.fromCharCode(code - 13);
    }
    return c;
  }).join();
}
