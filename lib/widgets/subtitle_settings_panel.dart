import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../data/repositories.dart';
import '../design/pilem_theme.dart';
import '../models/subtitle_style.dart';

/// Komponen teks subtitle yang merender teks sesuai [SubtitleStyleSettings].
class PilemSubtitleText extends StatelessWidget {
  const PilemSubtitleText({
    super.key,
    required this.text,
    required this.style,
    this.scale = 1.0,
  });

  final String text;
  final SubtitleStyleSettings style;
  final double scale;

  @override
  Widget build(BuildContext context) {
    final bgColor = style.backgroundOpacity > 0.01
        ? Colors.black.withValues(alpha: style.backgroundOpacity)
        : Colors.transparent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: style.buildTextStyle(scale: scale),
      ),
    );
  }
}

/// Kotak pratinjau langsung tampilan subtitle.
class SubtitlePreviewBox extends StatelessWidget {
  const SubtitlePreviewBox({
    super.key,
    required this.style,
    this.height = 156,
  });

  final SubtitleStyleSettings style;
  final double height;

  @override
  Widget build(BuildContext context) {
    final mappedBottom =
        ((style.bottomMargin - 8) / 132).clamp(0.0, 1.0) * 44 + 10;
    return ClipRRect(
      borderRadius: BorderRadius.circular(PilemColors.radiusMd),
      child: Container(
        height: height,
        width: double.infinity,
        decoration: BoxDecoration(
          border: Border.all(color: PilemColors.border),
          borderRadius: BorderRadius.circular(PilemColors.radiusMd),
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color(0xFF0A0F0D),
              Color(0xFF1F2A2E),
              Color(0xFF324148),
            ],
          ),
        ),
        child: Stack(
          children: [
            Positioned(
              left: 12,
              right: 12,
              bottom: mappedBottom,
              child: Center(
                child: PilemSubtitleText(
                  text:
                      'Contoh tampilan subtitle Pilem.\n'
                      'Sesuaikan ukuran, warna, dan posisi.',
                  style: style,
                  scale: 0.78,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Panel pengaturan subtitle lengkap (dipakai di Pengaturan & modal Pemutar).
class SubtitleSettingsPanel extends ConsumerWidget {
  const SubtitleSettingsPanel({
    super.key,
    this.compact = false,
    this.showPreview = true,
    this.repository,
  });

  final bool compact;
  final bool showPreview;
  final SettingsRepository? repository;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = ref.watch(subtitleStyleProvider);
    final notifier = ref.read(subtitleStyleProvider.notifier);

    void apply(SubtitleStyleSettings next) {
      unawaited(notifier.update(next, repo: repository));
    }

    return ListView(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 16 : 4,
        vertical: compact ? 12 : 4,
      ),
      children: [
        if (showPreview) ...[
          SubtitlePreviewBox(style: style, height: compact ? 132 : 156),
          const SizedBox(height: 16),
        ],
        _SliderSettingRow(
          label: 'Ukuran Teks',
          valueLabel: '${style.fontSize.round()} px',
          child: Slider(
            key: const ValueKey('sub-size-slider'),
            value: style.fontSize,
            min: 14,
            max: 44,
            divisions: 15,
            activeColor: PilemColors.accent,
            inactiveColor: PilemColors.border,
            onChanged: (v) => apply(style.copyWith(fontSize: v)),
          ),
        ),
        const Divider(height: 20),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            const Expanded(
              child: Text(
                'Warna Teks',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: PilemColors.text,
                ),
              ),
            ),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                for (final preset in subtitleColorPresets)
                  Tooltip(
                    message: preset.label,
                    child: InkWell(
                      key: ValueKey('sub-color-${preset.id}'),
                      customBorder: const CircleBorder(),
                      onTap: () => apply(
                        style.copyWith(textColorValue: preset.colorValue),
                      ),
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: preset.color,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: style.textColorValue == preset.colorValue
                                ? PilemColors.accent
                                : PilemColors.border,
                            width: style.textColorValue == preset.colorValue
                                ? 2.5
                                : 1.5,
                          ),
                        ),
                        child: style.textColorValue == preset.colorValue
                            ? const Icon(
                                Icons.check,
                                size: 17,
                                color: Colors.black,
                              )
                            : null,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
        const Divider(height: 20),
        _SwitchSettingRow(
          label: 'Teks Tebal (Bold)',
          subtitle: 'Membuat huruf subtitle lebih tegas dibaca.',
          switchKey: const ValueKey('sub-bold-switch'),
          value: style.bold,
          onChanged: (v) => apply(style.copyWith(bold: v)),
        ),
        const Divider(height: 16),
        _SwitchSettingRow(
          label: 'Bayangan / Outline Teks',
          subtitle: 'Garis tepi gelap agar jelas di adegan terang.',
          switchKey: const ValueKey('sub-outline-switch'),
          value: style.outline,
          onChanged: (v) => apply(style.copyWith(outline: v)),
        ),
        const Divider(height: 20),
        _SliderSettingRow(
          label: 'Opasitas Latar',
          valueLabel: '${(style.backgroundOpacity * 100).round()}%',
          child: Slider(
            key: const ValueKey('sub-bg-slider'),
            value: style.backgroundOpacity,
            min: 0,
            max: 1,
            divisions: 20,
            activeColor: PilemColors.accent,
            inactiveColor: PilemColors.border,
            onChanged: (v) => apply(style.copyWith(backgroundOpacity: v)),
          ),
        ),
        const Divider(height: 20),
        _SliderSettingRow(
          label: 'Posisi dari Bawah',
          valueLabel: '${style.bottomMargin.round()} px',
          child: Slider(
            key: const ValueKey('sub-pos-slider'),
            value: style.bottomMargin,
            min: 8,
            max: 140,
            divisions: 22,
            activeColor: PilemColors.accent,
            inactiveColor: PilemColors.border,
            onChanged: (v) => apply(style.copyWith(bottomMargin: v)),
          ),
        ),
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerRight,
          child: OutlinedButton.icon(
            key: const ValueKey('sub-reset-btn'),
            onPressed: () => unawaited(notifier.reset(repo: repository)),
            icon: const Icon(Icons.restart_alt, size: 18),
            label: const Text('Reset ke Default'),
          ),
        ),
      ],
    );
  }
}

class _SliderSettingRow extends StatelessWidget {
  const _SliderSettingRow({
    required this.label,
    required this.valueLabel,
    required this.child,
  });

  final String label;
  final String valueLabel;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: PilemColors.text,
                ),
              ),
            ),
            Text(
              valueLabel,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: PilemColors.accent,
              ),
            ),
          ],
        ),
        child,
      ],
    );
  }
}

class _SwitchSettingRow extends StatelessWidget {
  const _SwitchSettingRow({
    required this.label,
    required this.subtitle,
    required this.switchKey,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final String subtitle;
  final Key switchKey;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: PilemColors.text,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: const TextStyle(
                  fontSize: 12,
                  color: PilemColors.textMuted,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Switch(key: switchKey, value: value, onChanged: onChanged),
      ],
    );
  }
}
