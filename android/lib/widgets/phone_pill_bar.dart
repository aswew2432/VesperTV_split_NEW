import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../utils/refined_finish.dart';

/// One slot of a [PhonePillBar].
class PhonePillItem {
  const PhonePillItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
}

/// One slot's look: an icon over a short label, lit when [selected]. The
/// tab pill ([PhonePillBar]) and the phone player's pill (`PlayerPill`)
/// draw their slots with it, so both look the same.
class PhonePillSlot extends StatelessWidget {
  const PhonePillSlot({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
    this.iconColor,
    this.detail,
    this.semanticLabel,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool selected;

  /// The icon's own colour when not [selected] (a gold star, the red LIVE
  /// dot); white70 when null.
  final Color? iconColor;

  /// A short value under the label in the accent colour ("+150 ms").
  final String? detail;

  /// What a screen reader says; [label] when null.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: semanticLabel ?? label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          margin: const EdgeInsets.all(5),
          padding: const EdgeInsets.symmetric(vertical: 7),
          decoration: BoxDecoration(
            // A lighter bubble of the same glass, not a grey one.
            color: selected
                ? Colors.white.withValues(alpha: 0.10)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(28),
            border: Border.all(
                color: selected
                    ? Colors.white.withValues(alpha: 0.18)
                    : Colors.transparent),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon,
                  size: 24,
                  color:
                      selected ? scheme.primary : iconColor ?? Colors.white70),
              const SizedBox(height: 3),
              // Shrinks a long label to fit its slot ("Sports Trak" was
              // cut to "Sports T…" on a narrow phone) instead of an
              // ellipsis.
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(label,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                          color: selected ? Colors.white : Colors.white70,
                          fontSize: 11.5,
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500)),
                ),
              ),
              if (detail case final detail?)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(detail,
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(color: scheme.primary, fontSize: 9.5)),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The pill's own shape: dark glass (owner, 2026-11-30, a photo of the
/// Apple TV: "Can the pill be more of a frosted/glass type of pill". The
/// white wash it had read as a grey slab, more so on an Apple TV showing
/// its menus in Dolby Vision.) A see-through dark body, lighter at the top,
/// a soft sheen inside the top and a bright rim along the top edge fading
/// down the sides. No blur: the same on every device, and free on Apple TV,
/// where every video frame redraws the whole screen.
class PhonePillShell extends StatelessWidget {
  const PhonePillShell({super.key, required this.child});

  final Widget child;

  static const radius = 34.0;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x9E2B3039), Color(0xB80D0F13)],
        ),
        borderRadius: BorderRadius.circular(radius),
        // No blurred shadow on Apple TV (GlassBlur.shadows).
        boxShadow: GlassBlur.shadows(const [
          BoxShadow(color: Colors.black54, blurRadius: 14),
        ]),
      ),
      child: CustomPaint(
        painter: const _GlassSheenPainter(radius),
        foregroundPainter: const _GlassRimPainter(radius),
        child: ClipRRect(
            borderRadius: BorderRadius.circular(radius - 1), child: child),
      ),
    );
  }
}

/// Light falling on the top of the pill's glass (under its slots).
class _GlassSheenPainter extends CustomPainter {
  const _GlassSheenPainter(this.radius);
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final top = Rect.fromLTWH(0, 0, size.width, size.height * 0.55);
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(
        rect, Radius.circular(math.min(radius, size.height / 2))));
    canvas.drawRect(
        top,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x17FFFFFF), Color(0x00FFFFFF)],
          ).createShader(top));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlassSheenPainter old) => old.radius != radius;
}

/// The glass edge: bright along the top, fading down the sides, a faint
/// catch of light along the bottom.
class _GlassRimPainter extends CustomPainter {
  const _GlassRimPainter(this.radius);
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final r = math.min(radius, size.height / 2);
    canvas.drawRRect(
        RRect.fromRectAndRadius(rect.deflate(0.6), Radius.circular(r - 0.6)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0x73FFFFFF),
              Color(0x1FFFFFFF),
              Color(0x0DFFFFFF),
              Color(0x24FFFFFF),
            ],
            stops: [0, 0.45, 0.8, 1],
          ).createShader(rect));
  }

  @override
  bool shouldRepaint(_GlassRimPainter old) => old.radius != radius;
}

/// Portrait phone: the floating tab bar under the pages (streaming-app
/// style). The TV home's tabs (Home, TV, Movies...) and the Media Hub's
/// (Movies, TV Shows, Sources...) share it, so both look the same.
class PhonePillBar extends StatelessWidget {
  const PhonePillBar({
    super.key,
    required this.items,
    this.padding = const EdgeInsets.fromLTRB(0, 6, 0, 8),
  });

  final List<PhonePillItem> items;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: padding,
        child: PhonePillShell(
          child: Row(children: [
            for (final item in items)
              Expanded(
                child: PhonePillSlot(
                  icon: item.icon,
                  label: item.label,
                  selected: item.selected,
                  onTap: item.onTap,
                ),
              ),
          ]),
        ),
      ),
    );
  }
}
