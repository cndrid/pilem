import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/repositories.dart';

/// Kunci penyimpanan gaya subtitle di tabel `settings`.
const String subtitleStyleSettingKey = 'subtitle_style';

/// Preset warna teks subtitle yang ramah keterbacaan di layar gelap/terang.
class SubtitleColorPreset {
  const SubtitleColorPreset({
    required this.id,
    required this.label,
    required this.colorValue,
  });

  final String id;
  final String label;
  final int colorValue;

  Color get color => Color(colorValue);
}

const List<SubtitleColorPreset> subtitleColorPresets = [
  SubtitleColorPreset(id: 'white', label: 'Putih', colorValue: 0xFFFFFFFF),
  SubtitleColorPreset(id: 'yellow', label: 'Kuning', colorValue: 0xFFFACC15),
  SubtitleColorPreset(id: 'emerald', label: 'Hijau', colorValue: 0xFF19C57D),
  SubtitleColorPreset(id: 'sky', label: 'Biru Muda', colorValue: 0xFF38BDF8),
  SubtitleColorPreset(
    id: 'silver',
    label: 'Abu Terang',
    colorValue: 0xFFE5E7EB,
  ),
];

/// Pengaturan tampilan subtitle yang dapat dikustomisasi pengguna.
@immutable
class SubtitleStyleSettings {
  const SubtitleStyleSettings({
    this.fontSize = 22.0,
    this.textColorValue = 0xFFFFFFFF,
    this.bold = false,
    this.backgroundOpacity = 0.65,
    this.outline = true,
    this.bottomMargin = 28.0,
  });

  final double fontSize;
  final int textColorValue;
  final bool bold;
  final double backgroundOpacity;
  final bool outline;
  final double bottomMargin;

  static const SubtitleStyleSettings defaults = SubtitleStyleSettings();

  Color get textColor => Color(textColorValue);

  SubtitleStyleSettings copyWith({
    double? fontSize,
    int? textColorValue,
    bool? bold,
    double? backgroundOpacity,
    bool? outline,
    double? bottomMargin,
  }) {
    return SubtitleStyleSettings(
      fontSize: (fontSize ?? this.fontSize).clamp(14.0, 44.0).toDouble(),
      textColorValue: textColorValue ?? this.textColorValue,
      bold: bold ?? this.bold,
      backgroundOpacity: (backgroundOpacity ?? this.backgroundOpacity)
          .clamp(0.0, 1.0)
          .toDouble(),
      outline: outline ?? this.outline,
      bottomMargin: (bottomMargin ?? this.bottomMargin)
          .clamp(8.0, 140.0)
          .toDouble(),
    );
  }

  Map<String, dynamic> toJson() => {
    'fontSize': fontSize,
    'textColorValue': textColorValue,
    'bold': bold,
    'backgroundOpacity': backgroundOpacity,
    'outline': outline,
    'bottomMargin': bottomMargin,
  };

  factory SubtitleStyleSettings.fromJson(Map<String, dynamic> json) {
    final fontSize = (json['fontSize'] as num?)?.toDouble() ?? 22.0;
    final textColorValue =
        (json['textColorValue'] as num?)?.toInt() ?? 0xFFFFFFFF;
    final bold = json['bold'] as bool? ?? false;
    final backgroundOpacity =
        (json['backgroundOpacity'] as num?)?.toDouble() ?? 0.65;
    final outline = json['outline'] as bool? ?? true;
    final bottomMargin = (json['bottomMargin'] as num?)?.toDouble() ?? 28.0;
    return SubtitleStyleSettings(
      fontSize: fontSize.clamp(14.0, 44.0).toDouble(),
      textColorValue: textColorValue,
      bold: bold,
      backgroundOpacity: backgroundOpacity.clamp(0.0, 1.0).toDouble(),
      outline: outline,
      bottomMargin: bottomMargin.clamp(8.0, 140.0).toDouble(),
    );
  }

  TextStyle buildTextStyle({double scale = 1.0}) {
    final scaledSize = (fontSize * scale).clamp(11.0, 56.0).toDouble();
    final outlineColor = Colors.black.withValues(alpha: 0.92);
    return TextStyle(
      fontSize: scaledSize,
      height: 1.35,
      color: textColor,
      fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
      shadows: outline
          ? [
              Shadow(
                offset: const Offset(-1.2, -1.2),
                blurRadius: 1.5,
                color: outlineColor,
              ),
              Shadow(
                offset: const Offset(1.2, -1.2),
                blurRadius: 1.5,
                color: outlineColor,
              ),
              Shadow(
                offset: const Offset(-1.2, 1.2),
                blurRadius: 1.5,
                color: outlineColor,
              ),
              Shadow(
                offset: const Offset(1.2, 1.2),
                blurRadius: 1.5,
                color: outlineColor,
              ),
              const Shadow(
                offset: Offset(0, 2),
                blurRadius: 4,
                color: Colors.black87,
              ),
            ]
          : null,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SubtitleStyleSettings &&
            other.fontSize == fontSize &&
            other.textColorValue == textColorValue &&
            other.bold == bold &&
            other.backgroundOpacity == backgroundOpacity &&
            other.outline == outline &&
            other.bottomMargin == bottomMargin;
  }

  @override
  int get hashCode => Object.hash(
    fontSize,
    textColorValue,
    bold,
    backgroundOpacity,
    outline,
    bottomMargin,
  );
}

/// StateRiverpod untuk gaya subtitle aktif beserta persistensi opsional ke DB.
class SubtitleStyleNotifier extends Notifier<SubtitleStyleSettings> {
  SettingsRepository? _boundRepo;

  @override
  SubtitleStyleSettings build() => SubtitleStyleSettings.defaults;

  Future<void> loadFrom(SettingsRepository repo) async {
    _boundRepo = repo;
    try {
      final raw = await repo.getString(subtitleStyleSettingKey);
      if (raw == null || raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        state = SubtitleStyleSettings.fromJson(decoded);
      }
    } catch (_) {}
  }

  Future<void> update(
    SubtitleStyleSettings next, {
    SettingsRepository? repo,
  }) async {
    state = next;
    final target = repo ?? _boundRepo;
    if (target == null) return;
    _boundRepo = target;
    try {
      await target.setString(
        subtitleStyleSettingKey,
        jsonEncode(next.toJson()),
      );
    } catch (_) {}
  }

  Future<void> reset({SettingsRepository? repo}) =>
      update(SubtitleStyleSettings.defaults, repo: repo);
}

final subtitleStyleProvider =
    NotifierProvider<SubtitleStyleNotifier, SubtitleStyleSettings>(
      SubtitleStyleNotifier.new,
    );
