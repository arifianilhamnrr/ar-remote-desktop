import 'dart:async';

import 'package:flutter/material.dart';

import 'brutal_tokens.dart';

/// Flat, zero-overdraw surface card with a crisp 1px border (no heavy shadow).
class BrutalCard extends StatelessWidget {
  const BrutalCard({
    super.key,
    required this.child,
    this.color = BrutalColors.white,
    this.borderColor,
    this.padding = const EdgeInsets.all(14),
    this.stroke = BrutalTokens.thin,
    this.shadows,
    this.onTap,
  });

  final Widget child;
  final Color color;
  final Color? borderColor;
  final EdgeInsetsGeometry padding;
  final double stroke;
  final List<BoxShadow>? shadows;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final isDarkSurface = color.computeLuminance() < 0.2;
    final resolvedBorder = borderColor ??
        (isDarkSurface ? BrutalColors.stageBorder : BrutalColors.borderSubtle);
    final box = DecoratedBox(
      decoration: BoxDecoration(
        color: color,
        border: Border.all(color: resolvedBorder, width: stroke),
        borderRadius: const BorderRadius.all(BrutalTokens.radiusCard),
        boxShadow: shadows,
      ),
      child: Padding(padding: padding, child: child),
    );
    if (onTap == null) return box;
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: box,
      ),
    );
  }
}

/// Zero-overhead flat button (no per-button AnimatedContainer/Matrix4/BoxShadow).
/// Keeps crisp tactile press feedback at 60 FPS even with many buttons mounted.
class BrutalButton extends StatefulWidget {
  const BrutalButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.variant = BrutalVariant.primary,
    this.icon,
    this.expanded = false,
    this.small = false,
    this.dark = false,
  });

  final String label;
  final VoidCallback onPressed;
  final BrutalVariant variant;
  final IconData? icon;
  final bool expanded;
  final bool small;
  final bool dark;

  @override
  State<BrutalButton> createState() => _BrutalButtonState();
}

class _BrutalButtonState extends State<BrutalButton> {
  bool _pressed = false;
  Timer? _pressDelay;

  void _handleTapDown(TapDownDetails _) {
    // Delay visual highlight slightly so touch-to-scroll inside horizontal docks
    // and bottom sheets cancels cleanly with ZERO setState / repaint overhead.
    _pressDelay?.cancel();
    _pressDelay = Timer(const Duration(milliseconds: 55), () {
      if (mounted && !_pressed) setState(() => _pressed = true);
    });
  }

  void _clearPressed() {
    _pressDelay?.cancel();
    _pressDelay = null;
    if (_pressed && mounted) setState(() => _pressed = false);
  }

  @override
  void dispose() {
    _pressDelay?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final baseBg = widget.dark ? widget.variant.darkColor : widget.variant.color;
    final fg =
        widget.dark ? widget.variant.darkForeground : widget.variant.foreground;
    final isGhost = widget.variant == BrutalVariant.ghost;
    final bg = _pressed
        ? Color.lerp(
            baseBg,
            widget.dark ? BrutalColors.white : BrutalColors.ink,
            isGhost ? 0.14 : 0.22,
          )!
        : baseBg;
    final borderColor = isGhost
        ? (widget.dark ? BrutalColors.stageBorder : BrutalColors.borderStrong)
        : bg;
    final hasLabel = widget.label.isNotEmpty;

    final content = Row(
      mainAxisSize: widget.expanded ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (widget.icon != null) ...[
          Icon(widget.icon, size: widget.small ? 15 : 18, color: fg),
          if (hasLabel) SizedBox(width: widget.small ? 5 : 7),
        ],
        if (hasLabel)
          Text(
            widget.label.toUpperCase(),
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  fontSize: widget.small ? 11.5 : 13.5,
                  color: fg,
                  letterSpacing: 0.35,
                ),
          ),
      ],
    );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: _handleTapDown,
      onTapUp: (_) => _clearPressed(),
      onTapCancel: _clearPressed,
      onTap: widget.onPressed,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: bg,
          border: Border.all(color: borderColor, width: BrutalTokens.thin),
          borderRadius: const BorderRadius.all(BrutalTokens.radiusCard),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: widget.small ? (hasLabel ? 10 : 9) : 14,
            vertical: widget.small ? 7 : 11,
          ),
          child: content,
        ),
      ),
    );
  }
}

/// Compact monospace status pill with subtle tinted background & crisp text.
class BrutalBadge extends StatelessWidget {
  const BrutalBadge({
    super.key,
    required this.label,
    this.color = BrutalColors.paperAlt,
    this.textColor,
    this.icon,
    this.small = false,
  });

  final String label;
  final Color color;
  final Color? textColor;
  final IconData? icon;
  final bool small;

  Color _resolvedTextColor() {
    if (textColor != null) return textColor!;
    return color.computeLuminance() < 0.38
        ? BrutalColors.white
        : BrutalColors.ink;
  }

  @override
  Widget build(BuildContext context) {
    final fg = _resolvedTextColor();
    final isDark = color.computeLuminance() < 0.25;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color,
        border: Border.all(
          color: isDark
              ? BrutalColors.stageBorder
              : BrutalColors.ink.withValues(alpha: 0.14),
          width: BrutalTokens.thin,
        ),
        borderRadius: const BorderRadius.all(BrutalTokens.radiusBadge),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: small ? 7 : 9,
          vertical: small ? 3 : 4,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: small ? 11 : 13, color: fg),
              const SizedBox(width: 4),
            ],
            Text(
              label.toUpperCase(),
              style: BrutalTokens.mono.copyWith(
                fontSize: small ? 10.5 : 11.5,
                color: fg,
                letterSpacing: 0.3,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Clean bottom sheet with 1px top divider, keyboard inset support, and zero blur.
Future<T?> showBrutalSheet<T>({
  required BuildContext context,
  required Widget child,
  bool scrim = true,
  double? maxHeightFraction,
}) {
  return showModalBottomSheet<T>(
    context: context,
    backgroundColor: BrutalColors.paper,
    elevation: 0,
    isScrollControlled: true,
    barrierColor: scrim ? Colors.black45 : Colors.transparent,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      side: BorderSide(color: BrutalColors.borderStrong, width: 1),
    ),
    builder: (sheetContext) {
      final bottomInset = MediaQuery.viewInsetsOf(sheetContext).bottom;
      final screenHeight = MediaQuery.sizeOf(sheetContext).height;
      Widget content = SafeArea(
        top: false,
        bottom: bottomInset == 0,
        child: RepaintBoundary(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            child: child,
          ),
        ),
      );
      if (maxHeightFraction != null) {
        content = ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: screenHeight * maxHeightFraction,
          ),
          child: content,
        );
      }
      return Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: content,
      );
    },
  );
}

/// Clean high-contrast slider for audio mixing, webcam sizing, and screen controls.
class BrutalSlider extends StatelessWidget {
  const BrutalSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.color = BrutalColors.ink,
    this.label,
    this.valueLabel,
  });

  final double value;
  final ValueChanged<double> onChanged;
  final Color color;
  final String? label;
  final String? valueLabel;

  @override
  Widget build(BuildContext context) {
    final clamped = value.clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (label != null || valueLabel != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                if (label != null)
                  Flexible(
                    child: Text(
                      label!.toUpperCase(),
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            fontSize: 12.5,
                          ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                if (valueLabel != null)
                  BrutalBadge(
                    label: valueLabel!,
                    color: BrutalColors.paperAlt,
                    small: true,
                  ),
              ],
            ),
          ),
        RepaintBoundary(
          child: LayoutBuilder(
            builder: (context, constraints) {
              const thumb = 22.0;
              final max =
                  (constraints.maxWidth - thumb).clamp(1.0, double.infinity);
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragUpdate: (details) {
                  final next = (details.localPosition.dx - thumb / 2) / max;
                  onChanged(next.clamp(0.0, 1.0));
                },
                onTapUp: (details) {
                  final next = (details.localPosition.dx - thumb / 2) / max;
                  onChanged(next.clamp(0.0, 1.0));
                },
                child: SizedBox(
                  height: thumb + 10,
                  child: Stack(
                    alignment: Alignment.centerLeft,
                    children: [
                      Container(
                        height: 6,
                        decoration: BoxDecoration(
                          color: BrutalColors.borderSubtle,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                      Container(
                        height: 6,
                        width: (clamped * max + thumb / 2)
                            .clamp(0.0, constraints.maxWidth),
                        decoration: BoxDecoration(
                          color: color,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                      Positioned(
                        left: clamped * max,
                        child: Container(
                          width: thumb,
                          height: thumb,
                          decoration: BoxDecoration(
                            color: BrutalColors.white,
                            border: Border.all(color: color, width: 2.5),
                            borderRadius: BorderRadius.circular(6),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Real-time segmented VU / microphone level meter (zero-blur).
class BrutalLevelMeter extends StatelessWidget {
  const BrutalLevelMeter({
    super.key,
    required this.level,
    required this.db,
    this.active = true,
    this.segments = 18,
  });

  final double level;
  final double db;
  final bool active;
  final int segments;

  @override
  Widget build(BuildContext context) {
    final clamped = level.clamp(0.0, 1.0);
    final litCount = active ? (clamped * segments).round() : 0;
    final dbLabel = active ? '${db.toStringAsFixed(0)} dB' : 'IDLE';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'MIC LEVEL REAL-TIME',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontSize: 12.5,
                  ),
            ),
            BrutalBadge(
              label: dbLabel,
              color: !active
                  ? BrutalColors.paperAlt
                  : (clamped > 0.85
                      ? BrutalColors.dangerSoft
                      : BrutalColors.mintSoft),
              textColor: !active
                  ? BrutalColors.inkMuted
                  : (clamped > 0.85
                      ? BrutalColors.dangerInk
                      : BrutalColors.mintInk),
              small: true,
            ),
          ],
        ),
        const SizedBox(height: 6),
        Container(
          height: 20,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: BrutalColors.stageSurface,
            border: Border.all(
                color: BrutalColors.borderStrong, width: BrutalTokens.thin),
            borderRadius: const BorderRadius.all(BrutalTokens.radiusBadge),
          ),
          child: Row(
            children: [
              for (var i = 0; i < segments; i++) ...[
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: i < litCount
                          ? (i >= segments - 3
                              ? BrutalColors.danger
                              : (i >= segments - 6
                                  ? BrutalColors.yellow
                                  : BrutalColors.mint))
                          : const Color(0xFF27272A),
                      borderRadius: BorderRadius.circular(1.5),
                    ),
                  ),
                ),
                if (i < segments - 1) const SizedBox(width: 2),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Crisp segmented mode switcher (works on both light sheets and dark Stage HUD).
class BrutalToggle extends StatelessWidget {
  const BrutalToggle({
    super.key,
    required this.value,
    required this.onChanged,
    required this.onLabel,
    required this.offLabel,
    this.dark = false,
  });

  final bool value;
  final ValueChanged<bool> onChanged;
  final String onLabel;
  final String offLabel;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final trackBg = dark ? BrutalColors.stageRaised : BrutalColors.paperAlt;
    final border = dark ? BrutalColors.stageBorder : BrutalColors.borderSubtle;
    final activeBg = dark ? BrutalColors.white : BrutalColors.ink;
    final activeFg = dark ? BrutalColors.ink : BrutalColors.white;
    final inactiveFg = dark ? BrutalColors.stageMuted : BrutalColors.inkMuted;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: trackBg,
        border: Border.all(color: border, width: BrutalTokens.thin),
        borderRadius: const BorderRadius.all(BrutalTokens.radiusCard),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Row(
          children: [
            _segment(context, offLabel, !value, activeBg, activeFg, inactiveFg,
                () => onChanged(false)),
            const SizedBox(width: 3),
            _segment(context, onLabel, value, activeBg, activeFg, inactiveFg,
                () => onChanged(true)),
          ],
        ),
      ),
    );
  }

  Widget _segment(
    BuildContext context,
    String label,
    bool active,
    Color activeBg,
    Color activeFg,
    Color inactiveFg,
    VoidCallback onTap,
  ) {
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: active ? activeBg : Colors.transparent,
            borderRadius: const BorderRadius.all(BrutalTokens.radiusBadge),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
            child: Text(
              label.toUpperCase(),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    fontSize: 11.5,
                    color: active ? activeFg : inactiveFg,
                    letterSpacing: 0.3,
                  ),
            ),
          ),
        ),
      ),
    );
  }
}
