import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart' as mk;

import '../data/repositories.dart';

/// Kunci penyimpanan bahasa audio default di tabel `settings`.
const String preferredAudioLanguageSettingKey = 'preferred_audio_language';

/// Bahasa audio default (Inggris — menghindari dub Hindi bawaan HDPlay4u).
const String defaultPreferredAudioLanguage = 'en';

/// Satu pilihan preferensi bahasa audio default.
@immutable
class AudioLanguageOption {
  const AudioLanguageOption({
    required this.code,
    required this.label,
    required this.description,
  });

  final String code;
  final String label;
  final String description;
}

const List<AudioLanguageOption> audioLanguageOptions = [
  AudioLanguageOption(
    code: 'en',
    label: 'Inggris (English)',
    description:
        'Prioritaskan audio Inggris pada video multi-audio (hindari dub Hindi di HDPlay4u).',
  ),
  AudioLanguageOption(
    code: 'non_hindi',
    label: 'Non-Hindi (Bahasa Asli)',
    description:
        'Hindari dub Hindi bila ada trek bahasa lain (Inggris, Jepang, Korea, dll.).',
  ),
  AudioLanguageOption(
    code: 'id',
    label: 'Indonesia',
    description: 'Prioritaskan audio Bahasa Indonesia bila tersedia.',
  ),
  AudioLanguageOption(
    code: 'ja',
    label: 'Jepang (Japanese)',
    description: 'Prioritaskan audio Jepang.',
  ),
  AudioLanguageOption(
    code: 'ko',
    label: 'Korea (Korean)',
    description: 'Prioritaskan audio Korea.',
  ),
  AudioLanguageOption(
    code: 'zh',
    label: 'Mandarin (Chinese)',
    description: 'Prioritaskan audio Mandarin.',
  ),
  AudioLanguageOption(
    code: 'hi',
    label: 'Hindi',
    description: 'Prioritaskan audio Hindi.',
  ),
  AudioLanguageOption(
    code: 'auto',
    label: 'Bawaan video',
    description: 'Ikuti trek audio default bawaan file video.',
  ),
];

bool isValidAudioLanguagePreference(String code) {
  return audioLanguageOptions.any((opt) => opt.code == code);
}

String audioLanguageOptionLabel(String code) {
  for (final opt in audioLanguageOptions) {
    if (opt.code == code) return opt.label;
  }
  return audioLanguageDisplayName(code) ?? code;
}

const Map<String, String> _audioLanguageCodeMap = {
  'en': 'en',
  'eng': 'en',
  'english': 'en',
  'id': 'id',
  'ind': 'id',
  'in': 'id',
  'indonesian': 'id',
  'indonesia': 'id',
  'indo': 'id',
  'hi': 'hi',
  'hin': 'hi',
  'hindi': 'hi',
  'ja': 'ja',
  'jpn': 'ja',
  'jp': 'ja',
  'japanese': 'ja',
  'japan': 'ja',
  'ko': 'ko',
  'kor': 'ko',
  'kr': 'ko',
  'korean': 'ko',
  'korea': 'ko',
  'zh': 'zh',
  'zho': 'zh',
  'chi': 'zh',
  'cmn': 'zh',
  'yue': 'zh',
  'cn': 'zh',
  'chinese': 'zh',
  'mandarin': 'zh',
  'cantonese': 'zh',
  'ta': 'ta',
  'tam': 'ta',
  'tamil': 'ta',
  'te': 'te',
  'tel': 'te',
  'telugu': 'te',
  'ml': 'ml',
  'mal': 'ml',
  'malayalam': 'ml',
  'kn': 'kn',
  'kan': 'kn',
  'kannada': 'kn',
  'es': 'es',
  'spa': 'es',
  'spanish': 'es',
  'fr': 'fr',
  'fra': 'fr',
  'fre': 'fr',
  'french': 'fr',
  'de': 'de',
  'deu': 'de',
  'ger': 'de',
  'german': 'de',
  'pt': 'pt',
  'por': 'pt',
  'portuguese': 'pt',
  'ru': 'ru',
  'rus': 'ru',
  'russian': 'ru',
  'ar': 'ar',
  'ara': 'ar',
  'arabic': 'ar',
  'th': 'th',
  'tha': 'th',
  'thai': 'th',
  'vi': 'vi',
  'vie': 'vi',
  'vietnamese': 'vi',
  'it': 'it',
  'ita': 'it',
  'italian': 'it',
  'tr': 'tr',
  'tur': 'tr',
  'turkish': 'tr',
  'ms': 'ms',
  'msa': 'ms',
  'may': 'ms',
  'malay': 'ms',
};

const Map<String, String> _audioLanguageDisplayNames = {
  'en': 'English',
  'id': 'Indonesia',
  'hi': 'Hindi',
  'ja': 'Jepang',
  'ko': 'Korea',
  'zh': 'Mandarin',
  'ta': 'Tamil',
  'te': 'Telugu',
  'ml': 'Malayalam',
  'kn': 'Kannada',
  'es': 'Spanyol',
  'fr': 'Prancis',
  'de': 'Jerman',
  'pt': 'Portugis',
  'ru': 'Rusia',
  'ar': 'Arab',
  'th': 'Thailand',
  'vi': 'Vietnam',
  'it': 'Italia',
  'tr': 'Turki',
  'ms': 'Melayu',
};

final List<(String code, RegExp pattern)> _titleLanguageMatchers = [
  ('en', RegExp(r'\b(english|eng)\b', caseSensitive: false)),
  ('hi', RegExp(r'\b(hindi|hin)\b', caseSensitive: false)),
  ('id', RegExp(r'\b(indonesian|indonesia|indo|ind)\b', caseSensitive: false)),
  ('ja', RegExp(r'\b(japanese|japan|jpn)\b', caseSensitive: false)),
  ('ko', RegExp(r'\b(korean|korea|kor)\b', caseSensitive: false)),
  ('zh', RegExp(r'\b(chinese|mandarin|cantonese|zho|chi)\b', caseSensitive: false)),
  ('ta', RegExp(r'\b(tamil|tam)\b', caseSensitive: false)),
  ('te', RegExp(r'\b(telugu|tel)\b', caseSensitive: false)),
  ('ml', RegExp(r'\b(malayalam|mal)\b', caseSensitive: false)),
  ('kn', RegExp(r'\b(kannada|kan)\b', caseSensitive: false)),
  ('es', RegExp(r'\b(spanish|spa)\b', caseSensitive: false)),
  ('fr', RegExp(r'\b(french|fra|fre)\b', caseSensitive: false)),
  ('de', RegExp(r'\b(german|deu|ger)\b', caseSensitive: false)),
  ('pt', RegExp(r'\b(portuguese|por)\b', caseSensitive: false)),
  ('ru', RegExp(r'\b(russian|rus)\b', caseSensitive: false)),
  ('ar', RegExp(r'\b(arabic|ara)\b', caseSensitive: false)),
  ('th', RegExp(r'\b(thai|tha)\b', caseSensitive: false)),
  ('vi', RegExp(r'\b(vietnamese|vie)\b', caseSensitive: false)),
  ('it', RegExp(r'\b(italian|ita)\b', caseSensitive: false)),
  ('tr', RegExp(r'\b(turkish|tur)\b', caseSensitive: false)),
  ('ms', RegExp(r'\b(malay|msa|may)\b', caseSensitive: false)),
];

/// Normalisasi kode bahasa audio ke ISO 639-1 dua huruf jika dikenali.
String? normalizeAudioLanguageCode(String? raw) {
  if (raw == null) return null;
  var cleaned = raw.trim().toLowerCase();
  if (cleaned.isEmpty ||
      cleaned == 'und' ||
      cleaned == 'unk' ||
      cleaned == 'unknown') {
    return null;
  }
  final subtagIdx = cleaned.indexOf(RegExp(r'[-_]'));
  if (subtagIdx > 0) {
    cleaned = cleaned.substring(0, subtagIdx);
  }
  return _audioLanguageCodeMap[cleaned] ??
      (cleaned.length == 2 ? cleaned : null);
}

/// Deteksi bahasa trek audio dari field `language`, lalu fallback ke `title`.
String? detectAudioLanguageCode(mk.AudioTrack track) {
  final fromLang = normalizeAudioLanguageCode(track.language);
  if (fromLang != null) return fromLang;

  final title = track.title?.trim();
  if (title == null || title.isEmpty) return null;
  for (final matcher in _titleLanguageMatchers) {
    if (matcher.$2.hasMatch(title)) {
      return matcher.$1;
    }
  }
  return null;
}

/// Nama bahasa yang mudah dibaca pengguna dari kode kanonik.
String? audioLanguageDisplayName(String? code) {
  if (code == null || code.isEmpty) return null;
  return _audioLanguageDisplayNames[code];
}

/// Label singkat untuk tombol Audio di bar kontrol bawah.
String audioTrackShortLabel(mk.AudioTrack track) {
  final langCode = detectAudioLanguageCode(track);
  final displayName = audioLanguageDisplayName(langCode);
  if (displayName != null) return displayName;

  final title = track.title?.trim();
  if (title != null && title.isNotEmpty) return title;

  final rawLang = track.language?.trim();
  if (rawLang != null &&
      rawLang.isNotEmpty &&
      rawLang.toLowerCase() != 'und' &&
      rawLang.toLowerCase() != 'unk') {
    return rawLang.toUpperCase();
  }
  return 'Audio ${track.id}';
}

/// Label informatif untuk item menu Audio dan toast notifikasi.
String audioTrackLabel(mk.AudioTrack track) {
  final langCode = detectAudioLanguageCode(track);
  final langName = audioLanguageDisplayName(langCode);
  final title = track.title?.trim();
  if (langName != null && title != null && title.isNotEmpty) {
    final lowerTitle = title.toLowerCase();
    final rawLang = track.language?.trim().toLowerCase() ?? '';
    final containsLang =
        lowerTitle.contains(langName.toLowerCase()) ||
        (langCode != null && lowerTitle.contains(langCode)) ||
        (rawLang.isNotEmpty && lowerTitle.contains(rawLang));
    return containsLang ? title : '$langName • $title';
  }
  if (title != null && title.isNotEmpty) return title;
  if (langName != null) return langName;

  final rawLang = track.language?.trim();
  if (rawLang != null &&
      rawLang.isNotEmpty &&
      rawLang.toLowerCase() != 'und' &&
      rawLang.toLowerCase() != 'unk') {
    return rawLang.toUpperCase();
  }
  return 'Trek Audio ${track.id}';
}

/// Detail teknis trek audio (codec, channel layout, default flag).
String? audioTrackDetail(mk.AudioTrack track) {
  final parts = <String>[];
  final codec = track.codec?.trim();
  if (codec != null && codec.isNotEmpty) {
    parts.add(codec.toUpperCase());
  }

  final channelLabel = _formatChannels(track.channels, track.channelscount);
  if (channelLabel != null) {
    parts.add(channelLabel);
  }

  if (track.isDefault == true) {
    parts.add('Default');
  }
  return parts.isEmpty ? null : parts.join(' • ');
}

String? _formatChannels(String? channels, int? channelsCount) {
  if (channelsCount != null && channelsCount > 0) {
    return switch (channelsCount) {
      8 => '7.1',
      6 => '5.1',
      2 => 'Stereo',
      1 => 'Mono',
      _ => '$channelsCount ch',
    };
  }
  final raw = channels?.trim();
  if (raw == null || raw.isEmpty) return null;
  final lower = raw.toLowerCase();
  if (lower == '5.1(side)' || lower == '5.1') return '5.1';
  if (lower == '7.1(wide)' || lower == '7.1') return '7.1';
  if (lower == 'stereo' || lower == '2.0') return 'Stereo';
  if (lower == 'mono' || lower == '1.0') return 'Mono';
  return raw;
}

bool _isCommentaryTrack(mk.AudioTrack track) {
  final title = track.title?.toLowerCase() ?? '';
  return title.contains('commentary') ||
      title.contains('audio description') ||
      title.contains('descriptive');
}

/// Pilih trek audio terbaik sesuai [preference] bila tersedia >= 2 trek.
mk.AudioTrack? pickPreferredAudioTrack(
  List<mk.AudioTrack> tracks,
  String preference,
) {
  if (tracks.length < 2 || preference == 'auto') return null;

  if (preference == 'non_hindi') {
    final nonHindi = tracks
        .where((t) => detectAudioLanguageCode(t) != 'hi')
        .toList();
    if (nonHindi.isEmpty) return null;

    final englishNonComm = nonHindi.where(
      (t) => detectAudioLanguageCode(t) == 'en' && !_isCommentaryTrack(t),
    );
    if (englishNonComm.isNotEmpty) return englishNonComm.first;

    final otherNonComm = nonHindi.where((t) => !_isCommentaryTrack(t));
    if (otherNonComm.isNotEmpty) return otherNonComm.first;

    return nonHindi.first;
  }

  final matches = tracks
      .where((t) => detectAudioLanguageCode(t) == preference)
      .toList();
  if (matches.isEmpty) return null;

  final nonComm = matches.where((t) => !_isCommentaryTrack(t));
  if (nonComm.isNotEmpty) return nonComm.first;
  return matches.first;
}

/// State Riverpod untuk preferensi bahasa audio default beserta persistensi DB.
class PreferredAudioLanguageNotifier extends Notifier<String> {
  SettingsRepository? _boundRepo;

  @override
  String build() => defaultPreferredAudioLanguage;

  Future<void> loadFrom(SettingsRepository repo) async {
    _boundRepo = repo;
    try {
      final raw = await repo.getString(preferredAudioLanguageSettingKey);
      if (raw == null || raw.trim().isEmpty) return;
      final normalized = raw.trim();
      if (isValidAudioLanguagePreference(normalized)) {
        state = normalized;
      }
    } catch (_) {}
  }

  Future<void> setLanguage(String code, {SettingsRepository? repo}) async {
    if (!isValidAudioLanguagePreference(code)) return;
    state = code;
    final target = repo ?? _boundRepo;
    if (target == null) return;
    _boundRepo = target;
    try {
      await target.setString(preferredAudioLanguageSettingKey, code);
    } catch (_) {}
  }
}

final preferredAudioLanguageProvider =
    NotifierProvider<PreferredAudioLanguageNotifier, String>(
      PreferredAudioLanguageNotifier.new,
    );
