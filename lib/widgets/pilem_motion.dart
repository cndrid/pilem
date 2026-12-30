import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../design/pilem_theme.dart';

/// Pembungkus sentuhan elastis (spring bounce) agar tombol terasa hidup saat ditekan.
class PilemBounceTap extends StatefulWidget {
  const PilemBounceTap({
    super.key,
    required this.child,
    this.onTap,
    this.pressedScale = 0.93,
  });

  final Widget child;
  final VoidCallback? onTap;
  final double pressedScale;

  @override
  State<PilemBounceTap> createState() => _PilemBounceTapState();
}

class _PilemBounceTapState extends State<PilemBounceTap> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTapDown: widget.onTap == null
          ? null
          : (_) => setState(() => _pressed = true),
      onTapUp: widget.onTap == null
          ? null
          : (_) => setState(() => _pressed = false),
      onTapCancel: widget.onTap == null
          ? null
          : () => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutBack,
        child: widget.child,
      ),
    );
  }
}

/// Satu item ikon pada [PilemMobileBottomBar] (tanpa label teks).
class PilemNavSlot {
  const PilemNavSlot({
    required this.tooltip,
    required this.icon,
    required this.activeIcon,
    this.badgeCount = 0,
  });

  final String tooltip;
  final IconData icon;
  final IconData activeIcon;
  final int badgeCount;
}

/// Bottom navigation bar Android khusus ikon saja (tanpa teks) dengan indikator
/// pill emerald yang meluncur elastis (`AnimatedAlign` + `Curves.easeOutBack`),
/// animasi pantul ikon aktif, dan titik indikator bercahaya.
class PilemMobileBottomBar extends StatefulWidget {
  const PilemMobileBottomBar({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onSelected,
  });

  final List<PilemNavSlot> items;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  State<PilemMobileBottomBar> createState() => _PilemMobileBottomBarState();
}

class _PilemMobileBottomBarState extends State<PilemMobileBottomBar> {
  int? _pressedIndex;

  @override
  Widget build(BuildContext context) {
    final count = widget.items.length;
    if (count == 0) return const SizedBox.shrink();
    final safeIndex = widget.selectedIndex.clamp(0, count - 1);
    final alignmentX = count == 1 ? 0.0 : -1.0 + (2.0 * safeIndex / (count - 1));

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
            child: Container(
              height: 62,
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: PilemColors.surface.withValues(
                  alpha: PilemColors.buttonBackgroundOpacity,
                ),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: PilemColors.borderStrong),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.55),
                    blurRadius: 28,
                    offset: const Offset(0, 12),
                  ),
                ],
              ),
              child: Stack(
                children: [
                  // Kapsul indikator hijau zamrud meluncur ke tab aktif.
                  Positioned.fill(
                    child: AnimatedAlign(
                      alignment: Alignment(alignmentX, 0),
                      duration: const Duration(milliseconds: 260),
                      curve: Curves.easeOutCubic,
                      child: FractionallySizedBox(
                        widthFactor: 1 / count,
                        child: Container(
                          height: 48,
                          decoration: BoxDecoration(
                            color: PilemColors.accent,
                            borderRadius: BorderRadius.circular(999),
                            boxShadow: [
                              BoxShadow(
                                color: PilemColors.accent.withValues(alpha: 0.35),
                                blurRadius: 14,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  // Baris tombol ikon (tanpa label teks).
                  Row(
                    children: [
                      for (var i = 0; i < count; i++)
                        Expanded(
                          child: _MobileNavIconButton(
                            slot: widget.items[i],
                            active: i == safeIndex,
                            pressed: _pressedIndex == i,
                            onPressChanged: (down) {
                              setState(() => _pressedIndex = down ? i : null);
                            },
                            onTap: () => widget.onSelected(i),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MobileNavIconButton extends StatelessWidget {
  const _MobileNavIconButton({
    required this.slot,
    required this.active,
    required this.pressed,
    required this.onPressChanged,
    required this.onTap,
  });

  final PilemNavSlot slot;
  final bool active;
  final bool pressed;
  final ValueChanged<bool> onPressChanged;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scale = pressed ? 0.88 : 1.0;
    return Semantics(
      button: true,
      selected: active,
      label: slot.tooltip,
      child: Tooltip(
        message: slot.tooltip,
        child: InkWell(
          onTap: onTap,
          onTapDown: (_) => onPressChanged(true),
          onTapUp: (_) => onPressChanged(false),
          onTapCancel: () => onPressChanged(false),
          borderRadius: BorderRadius.circular(999),
          splashColor: PilemColors.accent.withValues(alpha: 0.18),
          highlightColor: Colors.transparent,
          child: SizedBox(
            height: 48,
            child: Center(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  AnimatedScale(
                    scale: scale,
                    duration: const Duration(milliseconds: 160),
                    curve: Curves.easeOut,
                    child: Icon(
                      active ? slot.activeIcon : slot.icon,
                      size: 23,
                      color: active
                          ? PilemColors.onAccent
                          : PilemColors.textMuted,
                    ),
                  ),
                  if (slot.badgeCount > 0)
                    Positioned(
                      top: -5,
                      right: -8,
                      child: Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: active
                              ? PilemColors.onAccent
                              : PilemColors.accent,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: active
                                ? PilemColors.accent
                                : PilemColors.surface,
                            width: 1.5,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
