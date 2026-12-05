import 'package:flutter/material.dart';

import 'brutal_tokens.dart';

/// Solid card, 3px black stroke, hard offset shadow. Blur radius always 0.
class BrutalCard extends StatelessWidget {
  const BrutalCard({
    super.key,
    required this.child,
    this.color = BrutalColors.white,
    this.padding = const EdgeInsets.all(16),
    this.stroke = BrutalTokens.stroke,
    this.shadows,
    this.onTap,
  });

  final Widget child;
  final Color color;
  final EdgeInsetsGeometry padding;
  final double stroke;
  final List<BoxShadow>? shadows;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final box = DecoratedBox(
      decoration: BoxDecoration(
        color: color,
        border: Border.all(color: BrutalColors.ink, width: stroke),
        borderRadius: const BorderRadius.all(BrutalTokens.radiusCard),
        boxShadow: shadows ?? BrutalTokens.elevated,
      ),
      child: Padding(padding: padding, child: child),
    );
    if (onTap == null) return box;
    return Semantics(
      button: true,
      child: GestureDetector(onTap: onTap, child: box),
    );
  }
}

/// Mechanical button: translate(2,2) + shrink shadow while pressed (80ms).
class BrutalButton extends StatefulWidget {
  const BrutalButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.variant = BrutalVariant.primary,
    this.icon,
    this.expanded = false,
    this.small = false,
  });

  final String label;
  final VoidCallback onPressed;
  final BrutalVariant variant;
  final IconData? icon;
  final bool expanded;
  final bool small;

  @override
  State<BrutalButton> createState() => _BrutalButtonState();
}

class _BrutalButtonState extends State<BrutalButton> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final content = Row(
      mainAxisSize: widget.expanded ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (widget.icon != null) ...[
          Icon(widget.icon, size: widget.small ? 16 : 20, color: BrutalColors.ink),
          const SizedBox(width: 8),
        ],
        Text(
          widget.label.toUpperCase(),
          style: Theme.of(context).textTheme.labelLarge?.copyWith(
                fontSize: widget.small ? 12 : 14,
              ),
        ),
      ],
    );

    return GestureDetector(
      onTapDown: (_) => _setPressed(true),
      onTapUp: (_) => _setPressed(false),
      onTapCancel: () => _setPressed(false),
      onTap: widget.onPressed,
      child: AnimatedContainer(
        duration: BrutalTokens.pressDuration,
        transform: _pressed
            ? Matrix4.translationValues(
                BrutalTokens.pressOffset.dx, BrutalTokens.pressOffset.dy, 0)
            : Matrix4.identity(),
        decoration: BoxDecoration(
          color: widget.variant.color,
          border: Border.all(color: BrutalColors.ink, width: BrutalTokens.stroke),
          borderRadius: const BorderRadius.all(BrutalTokens.radiusCard),
          boxShadow: _pressed
              ? const [
                  BoxShadow(
                    offset: BrutalTokens.pressOffset,
                    color: BrutalColors.ink,
                    blurRadius: 0,
                  ),
                ]
              : BrutalTokens.elevated,
        ),
        padding: EdgeInsets.symmetric(
          horizontal: widget.small ? 10 : 16,
          vertical: widget.small ? 8 : 13,
        ),
        child: content,
      ),
    );
  }
}

/// Compact monospace status sticker.
class BrutalBadge extends StatelessWidget {
  const BrutalBadge({
    super.key,
    required this.label,
    this.color = BrutalColors.paperAlt,
    this.textColor = BrutalColors.ink,
    this.small = false,
  });

  final String label;
  final Color color;
  final Color textColor;
  final bool small;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: small ? 6 : 9, vertical: 4),
      decoration: BoxDecoration(
        color: color,
        border: Border.all(color: BrutalColors.ink, width: BrutalTokens.thin),
        borderRadius: const BorderRadius.all(BrutalTokens.radiusBadge),
      ),
      child: Text(
        label.toUpperCase(),
        style: BrutalTokens.mono.copyWith(
          fontSize: small ? 10 : 11,
          color: textColor,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

/// Bottom sheet with solid paper, thick top border and zero blur.
/// Optional [maxHeightFraction] (e.g. `0.48`) keeps the top half of a compact
/// screen visible in real time while adjusting live sliders.
Future<T?> showBrutalSheet<T>({
  required BuildContext context,
  required Widget child,
  bool scrim = true,
  double? maxHeightFraction,
}) {
  return showModalBottomSheet<T>(
    context: context,
    backgroundColor: BrutalColors.paper,
    isScrollControlled: true,
    barrierColor: scrim ? Colors.black38 : Colors.transparent,
    shape: const Border(
      top: BorderSide(color: BrutalColors.ink, width: BrutalTokens.heavy),
    ),
    builder: (sheetContext) {
      final bottomInset = MediaQuery.viewInsetsOf(sheetContext).bottom;
      final screenHeight = MediaQuery.sizeOf(sheetContext).height;
      Widget content = SafeArea(
        top: false,
        bottom: bottomInset == 0,
        child: SingleChildScrollView(child: child),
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

/// Square-thumb slider for audio mixing, webcam sizing, and screen positioning.
class BrutalSlider extends StatelessWidget {
  const BrutalSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.color = BrutalColors.yellow,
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
                      style: Theme.of(context).textTheme.titleMedium,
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
        LayoutBuilder(
          builder: (context, constraints) {
            const thumb = 26.0;
            final max = (constraints.maxWidth - thumb).clamp(1.0, double.infinity);
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragUpdate: (details) {
                final next = (details.localPosition.dx - thumb / 2) / max;
                onChanged(next.clamp(0.0, 1.0));
              },
              onTapDown: (details) {
                final next = (details.localPosition.dx - thumb / 2) / max;
                onChanged(next.clamp(0.0, 1.0));
              },
              child: SizedBox(
                height: thumb + 8,
                child: Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    Container(
                      height: 12,
                      decoration: BoxDecoration(
                        color: BrutalColors.paperAlt,
                        border: Border.all(color: BrutalColors.ink, width: BrutalTokens.thin),
                        borderRadius: const BorderRadius.all(BrutalTokens.radiusBadge),
                      ),
                    ),
                    Container(
                      height: 12,
                      width: (clamped * max + thumb / 2).clamp(0.0, constraints.maxWidth),
                      decoration: BoxDecoration(
                        color: color,
                        border: Border.all(color: BrutalColors.ink, width: BrutalTokens.thin),
                        borderRadius: const BorderRadius.all(BrutalTokens.radiusBadge),
                      ),
                    ),
                    Positioned(
                      left: clamped * max,
                      child: Container(
                        width: thumb,
                        height: thumb,
                        decoration: BoxDecoration(
                          color: color,
                          border: Border.all(color: BrutalColors.ink, width: BrutalTokens.thin),
                          borderRadius: const BorderRadius.all(BrutalTokens.radiusBadge),
                          boxShadow: const [
                            BoxShadow(
                              offset: Offset(2, 2),
                              color: BrutalColors.ink,
                              blurRadius: 0,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

/// Real-time segmented Neobrutalism VU / microphone level meter (0-blur).
class BrutalLevelMeter extends StatelessWidget {
  const BrutalLevelMeter({
    super.key,
    required this.level,
    required this.db,
    required this.active,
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'MIC LEVEL REAL-TIME',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            BrutalBadge(
              label: active ? '${db.toStringAsFixed(0)} DB' : 'INACTIVE',
              color: !active
                  ? BrutalColors.paperAlt
                  : clamped > 0.82
                      ? BrutalColors.magenta
                      : clamped > 0.55
                          ? BrutalColors.yellow
                          : BrutalColors.mint,
              small: true,
            ),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          height: 26,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: BrutalColors.ink,
            border: Border.all(color: BrutalColors.ink, width: BrutalTokens.thin),
            borderRadius: const BorderRadius.all(BrutalTokens.radiusBadge),
          ),
          child: Row(
            children: [
              for (var i = 0; i < segments; i++) ...[
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: i < litCount
                          ? (i >= (segments * 0.82).floor()
                              ? BrutalColors.magenta
                              : i >= (segments * 0.60).floor()
                                  ? BrutalColors.yellow
                                  : BrutalColors.mint)
                          : const Color(0xFF26262C),
                      borderRadius: const BorderRadius.all(Radius.circular(1)),
                    ),
                  ),
                ),
                if (i + 1 < segments) const SizedBox(width: 2),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Hard binary switch: STREAM LOCK <-> REMOTE MODE, CAM ON <-> CAM OFF.
class BrutalToggle extends StatelessWidget {
  const BrutalToggle({
    super.key,
    required this.value,
    required this.onLabel,
    required this.offLabel,
    required this.onChanged,
    this.onColor = BrutalColors.blue,
    this.offColor = BrutalColors.mint,
  });

  final bool value;
  final String onLabel;
  final String offLabel;
  final ValueChanged<bool> onChanged;
  final Color onColor;
  final Color offColor;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: BrutalButton(
            label: offLabel,
            small: true,
            expanded: true,
            variant: value ? BrutalVariant.ghost : BrutalVariant.mint,
            onPressed: () => onChanged(false),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: BrutalButton(
            label: onLabel,
            small: true,
            expanded: true,
            variant: value ? BrutalVariant.blue : BrutalVariant.ghost,
            onPressed: () => onChanged(true),
          ),
        ),
      ],
    );
  }
}
