import 'package:flutter/material.dart';

import '../../theme/brutal_tokens.dart';

enum FacecamShape { circle, brutalSquare, squircle, verticalCard, chamfered, hexagon }

/// On-device Apple Vision / CoreImage background replacement modes.
enum FacecamBgMode { off, transparent, green, dark, paper, yellow, mint }

extension FacecamBgModeLabel on FacecamBgMode {
  String get label => switch (this) {
        FacecamBgMode.off => 'BG: OFF',
        FacecamBgMode.transparent => 'CUTOUT',
        FacecamBgMode.green => 'GREEN',
        FacecamBgMode.dark => 'DARK',
        FacecamBgMode.paper => 'PAPER',
        FacecamBgMode.yellow => 'YELLOW',
        FacecamBgMode.mint => 'MINT',
      };
}

extension FacecamShapeLabel on FacecamShape {
  String get label => switch (this) {
        FacecamShape.circle => 'CIRCLE',
        FacecamShape.brutalSquare => 'SQUARE',
        FacecamShape.squircle => 'SQUIRCLE',
        FacecamShape.verticalCard => 'CARD',
        FacecamShape.chamfered => 'CHAMFER',
        FacecamShape.hexagon => 'HEXAGON',
      };
}

/// Builds the clip path for a facecam shape in a box of the given size.
class FacecamClipper extends CustomClipper<Path> {
  const FacecamClipper({required this.shape, required this.ratio});

  final FacecamShape shape;
  final double ratio;

  @override
  Path getClip(Size size) {
    final path = Path();
    final w = size.width;
    final h = size.height;
    switch (shape) {
      case FacecamShape.circle:
        path.addOval(Rect.fromLTWH(0, 0, w, h));
      case FacecamShape.brutalSquare:
        path.addRect(Rect.fromLTWH(0, 0, w, h));
      case FacecamShape.squircle:
        path.addRRect(RRect.fromRectAndRadius(
          Rect.fromLTWH(0, 0, w, h),
          const Radius.circular(20),
        ));
      case FacecamShape.verticalCard:
        path.addRRect(RRect.fromRectAndRadius(
          Rect.fromLTWH(0, 0, w, h),
          const Radius.circular(8),
        ));
      case FacecamShape.chamfered:
        const cut = 18.0;
        path
          ..moveTo(cut, 0)
          ..lineTo(w - cut, 0)
          ..lineTo(w, cut)
          ..lineTo(w, h - cut)
          ..lineTo(w - cut, h)
          ..lineTo(cut, h)
          ..lineTo(0, h - cut)
          ..lineTo(0, cut)
          ..close();
      case FacecamShape.hexagon:
        final inset = w * 0.22;
        path
          ..moveTo(inset, 0)
          ..lineTo(w - inset, 0)
          ..lineTo(w, h / 2)
          ..lineTo(w - inset, h)
          ..lineTo(inset, h)
          ..lineTo(0, h / 2)
          ..close();
    }
    return path;
  }

  @override
  bool shouldReclip(FacecamClipper oldDelegate) =>
      oldDelegate.shape != shape || oldDelegate.ratio != ratio;
}

/// Draws the Neobrutalism hard offset shadow BEHIND the clipped camera video.
class FacecamShadowPainter extends CustomPainter {
  const FacecamShadowPainter({
    required this.shape,
    required this.ratio,
    required this.shadowColor,
  });

  final FacecamShape shape;
  final double ratio;
  final Color? shadowColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (shadowColor == null) return;
    final path = FacecamClipper(shape: shape, ratio: ratio).getClip(size);
    canvas.save();
    canvas.translate(6, 6);
    canvas.drawPath(
      path,
      Paint()
        ..color = shadowColor!
        ..style = PaintingStyle.fill,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(FacecamShadowPainter oldDelegate) =>
      oldDelegate.shape != shape ||
      oldDelegate.ratio != ratio ||
      oldDelegate.shadowColor != shadowColor;
}

/// Draws the crisp Neobrutalism border ON TOP of the clipped camera video.
class FacecamBorderPainter extends CustomPainter {
  const FacecamBorderPainter({
    required this.shape,
    required this.ratio,
    required this.borderWidth,
    required this.borderColor,
  });

  final FacecamShape shape;
  final double ratio;
  final double borderWidth;
  final Color borderColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (borderWidth <= 0) return;
    final path = FacecamClipper(shape: shape, ratio: ratio).getClip(size);
    canvas.drawPath(
      path,
      Paint()
        ..color = borderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = borderWidth,
    );
  }

  @override
  bool shouldRepaint(FacecamBorderPainter oldDelegate) =>
      oldDelegate.shape != shape ||
      oldDelegate.ratio != ratio ||
      oldDelegate.borderWidth != borderWidth ||
      oldDelegate.borderColor != borderColor;
}

/// Customizable Neobrutalism Facecam container.
///
/// Renders hard offset shadow behind the camera texture and crisp solid border
/// in front so the video never clips or washes out the frame stroke.
class FacecamFrame extends StatelessWidget {
  const FacecamFrame({
    super.key,
    required this.shape,
    required this.size,
    this.borderWidth = 4,
    this.borderColor = BrutalColors.ink,
    this.shadowColor = BrutalColors.yellow,
    this.tagLabel,
    this.child,
  });

  final FacecamShape shape;
  final double size;
  final double borderWidth;
  final Color borderColor;
  final Color? shadowColor;
  final String? tagLabel;
  final Widget? child;

  double get ratio => switch (shape) {
        FacecamShape.verticalCard => 0.75,
        FacecamShape.circle || FacecamShape.hexagon => 1.0,
        _ => 1.0,
      };

  @override
  Widget build(BuildContext context) {
    final width = size;
    final height = size / ratio;
    return SizedBox(
      width: width,
      height: height,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: FacecamShadowPainter(
                shape: shape,
                ratio: ratio,
                shadowColor: shadowColor,
              ),
              foregroundPainter: FacecamBorderPainter(
                shape: shape,
                ratio: ratio,
                borderWidth: borderWidth,
                borderColor: borderColor,
              ),
              child: ClipPath(
                clipper: FacecamClipper(shape: shape, ratio: ratio),
                child: child ??
                    Container(
                      color: BrutalColors.paperAlt,
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.videocam,
                        size: size * 0.36,
                        color: BrutalColors.ink,
                      ),
                    ),
              ),
            ),
          ),
          if (tagLabel != null && tagLabel!.isNotEmpty)
            Positioned(
              left: 0,
              bottom: -8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: BrutalColors.magenta,
                  border: Border.all(color: BrutalColors.ink, width: 2),
                  borderRadius: const BorderRadius.all(BrutalTokens.radiusBadge),
                ),
                child: Text(
                  tagLabel!,
                  style: BrutalTokens.mono.copyWith(
                    color: BrutalColors.white,
                    fontSize: 9,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
