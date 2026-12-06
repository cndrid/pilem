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

    return DecoratedBox(
      decoration: const BoxDecoration(
        color: Color(0xFA0E1412),
        border: Border(top: BorderSide(color: PilemColors.border)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 60,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Stack(
              children: [
                // Pill indikator emerald yang meluncur elastis ke tab aktif.
                Positioned.fill(
                  child: AnimatedAlign(
                    alignment: Alignment(alignmentX, 0),
                    duration: const Duration(milliseconds: 320),
                    curve: Curves.easeOutBack,
                    child: FractionallySizedBox(
                      widthFactor: 1 / count,
                      child: Center(
                        child: Container(
                          width: 52,
                          height: 38,
                          decoration: BoxDecoration(
                            color: PilemColors.accentSoft,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: PilemColors.accent.withValues(alpha: 0.35),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: PilemColors.accent.withValues(alpha: 0.22),
                                blurRadius: 14,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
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
    final scale = pressed ? 0.84 : (active ? 1.12 : 1.0);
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
          borderRadius: BorderRadius.circular(16),
          splashColor: PilemColors.accent.withValues(alpha: 0.2),
          highlightColor: Colors.transparent,
          child: SizedBox(
            height: 54,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    AnimatedSlide(
                      offset: active ? const Offset(0, -0.06) : Offset.zero,
                      duration: const Duration(milliseconds: 260),
                      curve: Curves.easeOutBack,
                      child: AnimatedScale(
                        scale: scale,
                        duration: const Duration(milliseconds: 240),
                        curve: Curves.easeOutBack,
                        child: Icon(
                          active ? slot.activeIcon : slot.icon,
                          size: 23,
                          color: active
                              ? PilemColors.accentHover
                              : PilemColors.textMuted,
                        ),
                      ),
                    ),
                    if (slot.badgeCount > 0)
                      Positioned(
                        top: -5,
                        right: -9,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: PilemColors.accent,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: const Color(0xFF0E1412),
                              width: 1.5,
                            ),
                          ),
                          child: Text(
                            '${slot.badgeCount}',
                            style: const TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w800,
                              color: PilemColors.onAccent,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                AnimatedScale(
                  scale: active ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 240),
                  curve: Curves.easeOutBack,
                  child: Container(
                    width: 5,
                    height: 5,
                    decoration: BoxDecoration(
                      color: PilemColors.accent,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: PilemColors.accent.withValues(alpha: 0.8),
                          blurRadius: 6,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
