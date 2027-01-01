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

/// Bersihkan judul mentah provider dari tag `[Dub]`, `(Director's Cut)`,
/// penanda season/episode (`S01 - EP01 …`, `S01E01`, `Season 1 Episode 1`,
/// `Episode 1 …`), akhiran subtitle (`Subtitle Indonesia`, `Sub Indo`),
/// tag kualitas/sumber (`720p`, `WEB-DL`, `HDRip`, …), akhiran
/// bahasa/dub, dan akhiran resolusi. Tahun dalam kurung dipertahankan
/// (`"Inception (2010)"` tetap); judul sah berangka/titik dua seperti
/// `"Dexter: Resurrection"`, `"1917"`, `"Se7en"` tidak diubah.
String cleanMovieboxTitle(String rawTitle) {
  var title = rawTitle.trim();
  if (title.isEmpty) return '';

  // 0. Rapikan spasi + buang awalan "#" (judul anime ala Samehadaku).
  title = title.replaceAll(RegExp(r'\s+'), ' ');
  title = title.replaceFirst(RegExp(r'^#+\s*'), '');

  // 0a. Buang ekor penanda season/episode beserta judul episodenya,
  // mis. "VisionQuest S01 - EP01 No Strings" -> "VisionQuest",
  // "Dexter: Resurrection S01E01" -> "Dexter: Resurrection".
  final episodeTailPatterns = <RegExp>[
    RegExp(
      r'\s*[-–—|:]\s*(?:s\d{1,2}\b|(?:season|musim)\s*\d{1,2}\b|(?:episodes?|eps?|ep)\.?\s*\d{1,3}\b).*$',
      caseSensitive: false,
    ),
    RegExp(
      r'\s+(?:s\d{1,2}[\s._-]*(?:e|ep\.?)[\s._-]*\d{1,3}|\d{1,2}x\d{1,3})\b.*$',
      caseSensitive: false,
    ),
    RegExp(
      r'\s+(?:season|musim)\s*\d{1,2}\b.*$',
      caseSensitive: false,
    ),
    RegExp(
      r'\s+(?:episodes?|eps?|ep)\.?\s*\d{1,3}\b.*$',
      caseSensitive: false,
    ),
    RegExp(r'\s+e\d{1,3}\b.*$', caseSensitive: false),
  ];
  for (final pattern in episodeTailPatterns) {
    final stripped = title.replaceFirst(pattern, '').trim();
    if (stripped.isNotEmpty) title = stripped;
  }

  // 0b. Buang akhiran subtitle, mis. "Judul Sub Indo".
  title = title
      .replaceFirst(
        RegExp(
          r'\s*[-–—|:]?\s*(?:subtitle|sub)\s+(?:indonesia|indo|english|inggris)\b.*$',
          caseSensitive: false,
        ),
        '',
      )
      .trim();

  // 0c. Buang tag kualitas/sumber/codec di ekor, berulang
  // ("Judul 2026 1080p WEB-DL x264" -> "Judul 2026").
  final qualityTail = RegExp(
    r'[\s._\-–—|(\[]+(?:\d{3,4}p|4k|uhd|web[\s._-]?dl|webrip|hdrip|bluray|blu[\s._-]?ray|brrip|dvdrip|hdtv|x26[45]|h\.?26[45]|hevc|aac|multi|dubbed|dub|complete|ongoing)[\s._\-–—|)\]]*$',
    caseSensitive: false,
  );
  var previous = '';
  while (previous != title) {
    previous = title;
    final stripped = title.replaceFirst(qualityTail, '').trim();
    if (stripped.isNotEmpty) title = stripped;
  }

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

/// Judul tampil bersih untuk semua provider (alias [cleanMovieboxTitle],
/// yang kini menangani pola kotor semua provider, bukan MovieBox saja).
String cleanDisplayTitle(String rawTitle) => cleanMovieboxTitle(rawTitle);

/// Kueri pencarian subtitle/TMDB dari judul mentah: judul bersih tanpa
/// tahun dalam kurung (`"Inception (2010)"` -> `"Inception"`), karena
/// tahun dikirim terpisah sebagai parameter.
String subtitleSearchQuery(String rawTitle) {
  var q = cleanMovieboxTitle(rawTitle);
  q = q
      .replaceFirst(RegExp(r'\s*\((?:19|20)\d{2}\)\s*$'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return q.isEmpty ? cleanMovieboxTitle(rawTitle) : q;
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

// ---------------------------------------------------------------------------
// Base64 / ROT13 (rantai GreenMotors HDPlay4u, §2.5)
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

// ---------------------------------------------------------------------------
// Routing katalog terpadu, pemilihan rilis & prioritas subtitle Indonesia
// ---------------------------------------------------------------------------

/// Apakah judul berasal dari Indonesia (berdasarkan field `country` atau genre).
bool isIndonesianTitle(Title title) {
  final country = title.country;
  if (country != null && country.trim().isNotEmpty) {
    for (final rawToken in country.split(RegExp(r'[,/;]+'))) {
      final token = rawToken.trim().toLowerCase();
      if (token.isEmpty) continue;
      if (token == 'indonesia' ||
          token == 'indonesian' ||
          token == 'id' ||
          token == 'idn' ||
          token.contains('indonesia')) {
        return true;
      }
    }
  }
  for (final genre in title.genres) {
    final lower = genre.trim().toLowerCase();
    if (lower == 'indonesia' || lower == 'indonesian') {
      return true;
    }
  }
  return false;
}

/// Normalisasi judul untuk pencocokan lintas-provider (MovieBox ↔ HDPlay4u).
String normalizeMatchTitle(String raw) {
  return cleanMovieboxTitle(raw)
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();
}

/// Apakah trek subtitle berbahasa Indonesia.
bool isIndonesianSubtitle(SubtitleTrack track) {
  if (track.language?.trim().toLowerCase() == 'id') return true;
  final canonical = sanitizeLanguageLabel(track.name).toLowerCase();
  if (canonical == 'indonesian') return true;
  return track.name.toLowerCase().contains('indo');
}

/// Ambil trek subtitle Indonesia pertama, atau null bila tidak ada.
SubtitleTrack? pickIndonesianSubtitle(List<SubtitleTrack> tracks) {
  for (final track in tracks) {
    if (isIndonesianSubtitle(track)) return track;
  }
  return null;
}

/// Urutkan daftar subtitle: Indonesia dulu, lalu Inggris, lalu alfabetis.
List<SubtitleTrack> sortSubtitlesPreferIndonesian(List<SubtitleTrack> tracks) {
  int rank(SubtitleTrack track) {
    if (isIndonesianSubtitle(track)) return 0;
    final lang = track.language?.trim().toLowerCase();
    final canonical = sanitizeLanguageLabel(track.name).toLowerCase();
    if (lang == 'en' || canonical == 'english') return 1;
    return 2;
  }

  final sorted = List<SubtitleTrack>.from(tracks);
  sorted.sort((a, b) {
    final rankCmp = rank(a).compareTo(rank(b));
    if (rankCmp != 0) return rankCmp;
    return sanitizeLanguageLabel(a.name)
        .compareTo(sanitizeLanguageLabel(b.name));
  });
  return sorted;
}

/// Pilih rilis default terbaik:
/// - MovieBox: utamakan 480p (non-DASH dulu) agar pemutaran non-VIP tidak
///   terpotong 15 menit.
/// - HDPlay4u & PusatFilm21: utamakan 720p paling ringan agar stream cepat
///   mulai dan tidak sering buffering di data seluler; pengguna tetap bisa
///   naik ke 1080p manual. Berikutnya 1080p paling ringan, agar tidak
///   otomatis memuat file 4K puluhan GB.
/// - Provider lain: rilis pertama.
Release? pickPreferredRelease(List<Release> releases) {
  if (releases.isEmpty) return null;
  final provider = releases.first.provider;
  if (provider == 'moviebox') {
    final p480 =
        releases.where((r) => r.quality == ReleaseQuality.p480).toList();
    if (p480.isNotEmpty) {
      for (final rel in p480) {
        if (!rel.isDash) return rel;
      }
      return p480.first;
    }
    return releases.first;
  }
  if (provider == 'hdplay4u' || provider == 'pusatfilm21') {
    final p720 =
        releases.where((r) => r.quality == ReleaseQuality.p720).toList();
    if (p720.isNotEmpty) {
      return _pickLightest(p720);
    }
    final p1080 =
        releases.where((r) => r.quality == ReleaseQuality.p1080).toList();
    if (p1080.isNotEmpty) {
      return _pickLightest(p1080);
    }
    final topQuality = releases.first.quality;
    final sameTop = releases.where((r) => r.quality == topQuality).toList();
    return _pickLightest(sameTop);
  }
  return releases.first;
}

Release _pickLightest(List<Release> candidates) {
  if (candidates.length <= 1) return candidates.first;
  Release? best;
  int? bestSize;
  for (final release in candidates) {
    final size = release.sizeBytes;
    if (size != null && size > 0 && (bestSize == null || size < bestSize)) {
      bestSize = size;
      best = release;
    }
  }
  return best ?? candidates.first;
}
// ---------------------------------------------------------------------------
// Peringkat relevansi hasil pencarian
// ---------------------------------------------------------------------------

const Map<String, String> _diacriticFold = {
  'à': 'a',
  'á': 'a',
  'â': 'a',
  'ã': 'a',
  'ä': 'a',
  'å': 'a',
  'æ': 'ae',
  'è': 'e',
  'é': 'e',
  'ê': 'e',
  'ë': 'e',
  'ì': 'i',
  'í': 'i',
  'î': 'i',
  'ï': 'i',
  'ò': 'o',
  'ó': 'o',
  'ô': 'o',
  'õ': 'o',
  'ö': 'o',
  'ø': 'o',
  'œ': 'oe',
  'ù': 'u',
  'ú': 'u',
  'û': 'u',
  'ü': 'u',
  'ý': 'y',
  'ÿ': 'y',
  'ñ': 'n',
  'ç': 'c',
  'ß': 'ss',
};

/// Normalisasi teks pencarian: huruf kecil, lipat diakritik, buang tanda baca.
String normalizeSearchText(String raw) {
  final lower = raw.toLowerCase();
  final buf = StringBuffer();
  for (final ch in lower.split('')) {
    buf.write(_diacriticFold[ch] ?? ch);
  }
  return buf
      .toString()
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// Jarak Levenshtein dua kata (untuk toleransi salah ketik).
int levenshteinDistance(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var prev = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final cur = List<int>.filled(b.length + 1, 0)..[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      var best = prev[j] + 1;
      if (cur[j - 1] + 1 < best) best = cur[j - 1] + 1;
      if (prev[j - 1] + cost < best) best = prev[j - 1] + cost;
      cur[j] = best;
    }
    prev = cur;
  }
  return prev[b.length];
}

bool _isTypoMatch(String queryWord, String titleWord) {
  final len = queryWord.length;
  if (len < 5) return false;
  final maxDist = len >= 9 ? 2 : 1;
  if ((queryWord.length - titleWord.length).abs() > maxDist) return false;
  return levenshteinDistance(queryWord, titleWord) <= maxDist;
}

/// Urutkan [titles] menurut relevansi terhadap [query].
///
/// Skor tertinggi: judul persis sama, lalu judul diawali query, lalu semua
/// kata query ada di judul, lalu kecocokan awalan kata, lalu tumpang tindih
/// sebagian. Token tahun (19xx/20xx) di query menaikkan judul dengan tahun
/// rilis sama dan tidak ikut pencocokan kata. Salah ketik ringan ditoleransi
/// (Levenshtein <=1 untuk kata >=5 huruf, <=2 untuk >=9 huruf) dengan skor
/// lebih rendah. Seri dipecahkan rating IMDb lalu tahun rilis terbaru.
/// Urutan asli dipertahankan untuk skor yang benar-benar sama (stabil).
List<Title> rankTitlesByRelevance(List<Title> titles, String query) {
  final normalizedQuery = normalizeSearchText(query);
  if (normalizedQuery.isEmpty || titles.length < 2) {
    return List<Title>.of(titles);
  }
  final queryWordsAll = normalizedQuery.split(' ');
  int? queryYear;
  final queryWords = <String>[];
  for (final w in queryWordsAll) {
    final year = int.tryParse(w);
    if (year != null && year >= 1900 && year <= 2099 && queryYear == null) {
      queryYear = year;
    } else {
      queryWords.add(w);
    }
  }
  final queryPhrase = queryWords.join(' ');

  double scoreOf(Title t) {
    final titleNorm = normalizeSearchText(t.title);
    final originalNorm = t.originalTitle == null
        ? ''
        : normalizeSearchText(t.originalTitle!);
    final candidates = [titleNorm, if (originalNorm.isNotEmpty) originalNorm];
    var best = 0.0;
    for (final cand in candidates) {
      var score = 0.0;
      if (queryPhrase.isNotEmpty) {
        if (cand == queryPhrase) {
          score += 1000;
        } else if (cand.startsWith('$queryPhrase ')) {
          score += 700;
        } else if (cand.contains(queryPhrase)) {
          score += 550;
        }
      }
      final titleWords = cand.split(' ').where((w) => w.isNotEmpty).toList();
      var exactWords = 0;
      var prefixWords = 0;
      var typoWords = 0;
      for (final qw in queryWords) {
        if (titleWords.contains(qw)) {
          exactWords++;
        } else if (titleWords.any((tw) => tw.startsWith(qw))) {
          prefixWords++;
        } else if (titleWords.any((tw) => _isTypoMatch(qw, tw))) {
          typoWords++;
        }
      }
      if (queryWords.isNotEmpty) {
        if (exactWords == queryWords.length) {
          score += 400;
        }
        score += exactWords * 60;
        score += prefixWords * 35;
        score += typoWords * 20;
        // Judul pendek yang padat kata query lebih relevan daripada judul
        // panjang yang hanya menyinggung query.
        if (titleWords.isNotEmpty) {
          score += (exactWords + prefixWords) / titleWords.length * 25;
        }
      }
      if (score > best) best = score;
    }
    if (queryYear != null && t.releaseYear == queryYear) {
      best += 300;
    }
    return best;
  }

  final scored = <({Title title, double score, int index})>[
    for (var i = 0; i < titles.length; i++)
      (title: titles[i], score: scoreOf(titles[i]), index: i),
  ];
  scored.sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    if (byScore != 0) return byScore;
    final byRating = (b.title.imdbRating ?? 0).compareTo(
      a.title.imdbRating ?? 0,
    );
    if (byRating != 0) return byRating;
    final byYear = (b.title.releaseYear ?? 0).compareTo(
      a.title.releaseYear ?? 0,
    );
    if (byYear != 0) return byYear;
    return a.index.compareTo(b.index);
  });
  return scored.map((e) => e.title).toList();
}

// ---------------------------------------------------------------------------
// Rekomendasi judul serupa ("Mirip Ini")
// ---------------------------------------------------------------------------

/// Petakan label genre (Indonesia maupun Inggris) ke kunci kanonik bahasa
/// Inggris yang dipakai API filter (mis. HDPlay4u `genre=...`) dan skor
/// kemiripan lintas-provider.
String normalizeGenreKey(String raw) {
  final s = raw.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
  if (s.isEmpty) return '';
  if (s == 'aksi' || s == 'action') return 'action';
  if (s == 'petualangan' || s == 'adventure') return 'adventure';
  if (s == 'animasi' || s == 'animation' || s == 'anime') return 'animation';
  if (s == 'komedi' || s == 'comedy') return 'comedy';
  if (s == 'kriminal' || s == 'kejahatan' || s == 'crime') return 'crime';
  if (s == 'dokumenter' || s == 'documentary') return 'documentary';
  if (s == 'drama' || s.contains('drama')) return 'drama';
  if (s == 'keluarga' || s == 'family') return 'family';
  if (s == 'fantasi' || s == 'fantasy') return 'fantasy';
  if (s == 'sejarah' || s == 'history') return 'history';
  if (s == 'horor' || s == 'horror') return 'horror';
  if (s == 'musik' || s == 'musikal' || s == 'music') return 'music';
  if (s == 'misteri' || s == 'mystery') return 'mystery';
  if (s == 'romansa' || s == 'romantis' || s == 'romance') return 'romance';
  if (s == 'fiksi ilmiah' ||
      s == 'sci fi' ||
      s == 'scifi' ||
      s == 'science fiction') {
    return 'sci-fi';
  }
  if (s == 'thriller' || s == 'tegang') return 'thriller';
  if (s == 'perang' || s == 'war') return 'war';
  if (s == 'western' || s == 'koboi') return 'western';
  return s;
}

/// Apakah judul termasuk domain animasi / anime.
bool isAnimationOrAnimeTitle(Title title) {
  if (title.provider == 'samehadaku') return true;
  for (final g in title.genres) {
    final norm = normalizeGenreKey(g);
    if (norm == 'animation') return true;
  }
  final country = title.country?.toLowerCase() ?? '';
  if (country.contains('japan') || country.contains('jepang')) {
    final lower = title.title.toLowerCase();
    if (lower.contains('anime') ||
        lower.contains('shippuden') ||
        lower.contains('the movie')) {
      return true;
    }
  }
  return false;
}

const Set<String> _franchiseStopWords = {
  'the',
  'and',
  'for',
  'with',
  'from',
  'that',
  'this',
  'into',
  'part',
  'movie',
  'film',
  'season',
  'episode',
  'chapter',
  'vol',
  'volume',
  'special',
  'specials',
  'final',
  'sub',
  'indo',
  'dan',
  'yang',
  'untuk',
  'dari',
  'dengan',
};

/// Ekstrak kata kunci waralaba/sekuel dari judul (mis. `"Dune: Part Two"` →
/// `"Dune"`, `"Naruto Shippuden: Bonds"` → `"Naruto Shippuden"`).
/// Mengembalikan `null` bila judul tidak memiliki prefix waralaba yang jelas.
String? extractFranchiseQuery(String rawTitle) {
  final cleaned = cleanMovieboxTitle(rawTitle).trim();
  if (cleaned.isEmpty) return null;

  // 1. Pisah di tanda `:` atau ` - ` (mis. "Dune: Part Two", "Avengers: Endgame").
  final sepMatch = RegExp(r'^([^:\-–—]{3,}?)(?:\s*[:\-–—]\s+.+)$')
      .firstMatch(cleaned);
  if (sepMatch != null) {
    final prefix = sepMatch.group(1)!.trim();
    if (prefix.length >= 4 && prefix.toLowerCase() != cleaned.toLowerCase()) {
      return prefix;
    }
  }

  // 2. Lepas akhiran angka/romawi/sekuel (mis. "John Wick 4", "Toy Story III").
  final seqMatch = RegExp(
    r'^(.{4,}?)\s+(?:part\s+\w+|chapter\s+\w+|the\s+movie|\d+|[ivx]{2,4})$',
    caseSensitive: false,
  ).firstMatch(cleaned);
  if (seqMatch != null) {
    final prefix = seqMatch.group(1)!.trim();
    if (prefix.length >= 4 && prefix.toLowerCase() != cleaned.toLowerCase()) {
      return prefix;
    }
  }

  return null;
}

Set<String> _distinctiveTitleTokens(String raw) {
  return normalizeMatchTitle(raw)
      .split(' ')
      .where((w) => w.length >= 4 && !_franchiseStopWords.contains(w))
      .toSet();
}

String _normalizeCountryKey(String? raw) {
  if (raw == null) return '';
  final first = raw.split(RegExp(r'[,/|]')).first.trim().toLowerCase();
  if (first.contains('japan') || first.contains('jepang') || first == 'jp') {
    return 'japan';
  }
  if (first.contains('korea') || first == 'kr') return 'korea';
  if (first.contains('indonesia') || first == 'id' || first == 'idn') {
    return 'indonesia';
  }
  if (first.contains('united states') || first == 'usa' || first == 'us') {
    return 'usa';
  }
  if (first.contains('united kingdom') || first == 'uk' || first == 'gb') {
    return 'uk';
  }
  if (first.contains('china') || first == 'cn') return 'china';
  if (first.contains('india') || first == 'in') return 'india';
  if (first.contains('thailand') || first == 'th') return 'thailand';
  return first;
}

/// Peringkatkan kandidat judul yang benar-benar mirip dengan [target]
/// berdasarkan waralaba, kecocokan genre, domain anime/animasi, negara/wilayah,
/// jenis media, dan kedekatan tahun rilis.
///
/// Kandidat yang tidak memiliki kesamaan nyata (genre/waralaba/domain/negara)
/// disaring keluar agar tidak muncul judul trending acak.
List<Title> rankSimilarTitles(
  Title target,
  Iterable<Title> candidates, {
  int limit = 10,
}) {
  final targetNormTitle = normalizeMatchTitle(target.title);
  final targetTokens = _distinctiveTitleTokens(target.title);
  final targetGenres = target.genres
      .map(normalizeGenreKey)
      .where((g) => g.isNotEmpty)
      .toSet();
  final targetAnime = isAnimationOrAnimeTitle(target);
  final targetIndo = isIndonesianTitle(target);
  final targetCountry = _normalizeCountryKey(target.country);

  // Deduplikasi kandidat per (judul normal + tahun), pilih yang metadata-nya
  // paling lengkap.
  final deduped = <String, Title>{};
  for (final cand in candidates) {
    if (cand.provider == target.provider &&
        cand.subjectId == target.subjectId) {
      continue;
    }
    final normTitle = normalizeMatchTitle(cand.title);
    if (normTitle.isEmpty || normTitle == targetNormTitle) continue;
    final key = '$normTitle|${cand.releaseYear ?? 0}';
    final existing = deduped[key];
    if (existing == null ||
        cand.genres.length > existing.genres.length ||
        ((existing.posterUrl == null || existing.posterUrl!.isEmpty) &&
            (cand.posterUrl != null && cand.posterUrl!.isNotEmpty))) {
      deduped[key] = cand;
    }
  }

  final scored = <({Title title, double score})>[];
  for (final cand in deduped.values) {
    final candGenres = cand.genres
        .map(normalizeGenreKey)
        .where((g) => g.isNotEmpty)
        .toSet();
    final sharedGenres = targetGenres.intersection(candGenres);
    final candTokens = _distinctiveTitleTokens(cand.title);
    final sharedTokens = targetTokens.intersection(candTokens);
    final candAnime = isAnimationOrAnimeTitle(cand);
    final candIndo = isIndonesianTitle(cand);
    final candCountry = _normalizeCountryKey(cand.country);
    final sameCountry = targetCountry.isNotEmpty && candCountry == targetCountry;

    // Wajib ada minimal satu sinyal kemiripan konten nyata.
    final hasRealSignal =
        sharedTokens.isNotEmpty ||
        sharedGenres.isNotEmpty ||
        (targetAnime && candAnime) ||
        (targetIndo && candIndo) ||
        sameCountry;
    if (!hasRealSignal) continue;

    var score = 0.0;

    // 1. Kecocokan waralaba / sekuel / kata khas judul (paling kuat).
    if (sharedTokens.isNotEmpty) {
      score += (sharedTokens.length * 45).clamp(0, 90);
    }

    // 2. Kecocokan genre + rasio Jaccard (semakin banyak genre sama, makin tinggi).
    if (sharedGenres.isNotEmpty) {
      final unionSize = targetGenres.union(candGenres).length;
      score += sharedGenres.length * 30.0;
      if (unionSize > 0) {
        score += (sharedGenres.length / unionSize) * 25.0;
      }
    }

    // 3. Domain animasi/anime (cegah film anime disarankan live-action acak).
    if (targetAnime) {
      if (candAnime) {
        score += 35.0;
      } else {
        score -= 35.0;
      }
    } else if (candAnime && sharedTokens.isEmpty) {
      score -= 15.0;
    }

    // 4. Wilayah Indonesia / negara asal.
    if (targetIndo) {
      if (candIndo) {
        score += 30.0;
      } else {
        score -= 20.0;
      }
    } else if (sameCountry) {
      score += 18.0;
    }

    // 5. Jenis media (Film vs Serial).
    if (cand.mediaType == target.mediaType) {
      score += 12.0;
    }

    // 6. Kedekatan era/tahun rilis.
    if (target.releaseYear != null && cand.releaseYear != null) {
      final diff = (target.releaseYear! - cand.releaseYear!).abs();
      if (diff <= 5) {
        score += 6.0;
      } else if (diff <= 10) {
        score += 3.0;
      }
    }

    // 7. Penentu seri ringan berdasarkan rating.
    if (cand.imdbRating != null && cand.imdbRating! > 0) {
      score += cand.imdbRating! * 0.4;
    }

    if (score > 0) {
      scored.add((title: cand, score: score));
    }
  }

  scored.sort((a, b) {
    final cmp = b.score.compareTo(a.score);
    if (cmp != 0) return cmp;
    return (b.title.imdbRating ?? 0).compareTo(a.title.imdbRating ?? 0);
  });

  return scored.take(limit).map((e) => e.title).toList();
}
