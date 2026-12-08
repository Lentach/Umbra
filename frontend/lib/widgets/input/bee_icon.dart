import 'package:flutter/widgets.dart';

/// A bee glyph that sizes and colours itself from the ambient [IconTheme],
/// like an [Icon] does inside an `IconButton`. Seen from above: antennae, a
/// round head, two wings tucked behind a striped, pointed abdomen.
class BeeIcon extends StatelessWidget {
  const BeeIcon({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final size = theme.size ?? 24;
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _BeePainter(
          theme.color ?? const IconThemeData.fallback().color!,
        ),
      ),
    );
  }
}

/// Paints the bee on a 24x24 design grid. Parts keep a 1.5-unit gap from each
/// other so the glyph stays legible at 24 px beside Material outlined icons.
class _BeePainter extends CustomPainter {
  const _BeePainter(this.color);

  final Color color;

  static const double _grid = 24;

  /// Gap between neighbouring parts, in grid units.
  static const double _gap = 1.5;

  static final Path _solid = _buildSolid();
  static final Path _antennae = _buildAntennae();

  /// The abdomen outline: domed top, widest at y 14.5, pointed at the bottom
  /// (the stinger). [inflate] grows it outwards, for the gap around it.
  static Path _abdomen(double inflate) {
    final d = inflate;
    return Path()
      ..moveTo(8 - d, 14.5)
      ..cubicTo(8 - d, 12 - d * 0.6, 9.8 - d * 0.5, 10.5 - d, 12, 10.5 - d)
      ..cubicTo(14.2 + d * 0.5, 10.5 - d, 16 + d, 12 - d * 0.6, 16 + d, 14.5)
      ..cubicTo(16 + d, 18 + d, 13.5 + d, 20.5 + d, 12, 22 + d * 1.4)
      ..cubicTo(10.5 - d, 20.5 + d, 8 - d, 18 + d, 8 - d, 14.5)
      ..close();
  }

  /// Head, wings and abdomen bands as one filled path.
  static Path _buildSolid() {
    // Three bands: the stripes are the gaps between them.
    final bands = Path.combine(
      PathOperation.intersect,
      _abdomen(0),
      Path()
        ..addRect(const Rect.fromLTRB(0, 10.5, _grid, 13))
        ..addRect(const Rect.fromLTRB(0, 14.5, _grid, 17))
        ..addRect(const Rect.fromLTRB(0, 18.5, _grid, 22)),
    );

    // Wings: upswept ellipses that pass behind the abdomen.
    final wings = Path();
    for (final side in const [-1.0, 1.0]) {
      final placement = Matrix4.translationValues(12 + side * 6, 10.7, 0)
        ..rotateZ(side * -0.5);
      wings.addPath(
        Path()..addOval(
          Rect.fromCenter(center: Offset.zero, width: 9.4, height: 5.9),
        ),
        Offset.zero,
        matrix4: placement.storage,
      );
    }

    return Path()
      ..addPath(bands, Offset.zero)
      ..addPath(
        Path.combine(PathOperation.difference, wings, _abdomen(_gap)),
        Offset.zero,
      )
      ..addOval(Rect.fromCircle(center: const Offset(12, 6.5), radius: 2.5));
  }

  static Path _buildAntennae() {
    final path = Path();
    for (final side in const [-1.0, 1.0]) {
      path
        ..moveTo(12 + side * 1.1, 4.6)
        ..quadraticBezierTo(12 + side * 1.5, 2.9, 12 + side * 3.4, 2.75);
    }
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..scale(size.width / _grid, size.height / _grid)
      ..drawPath(_solid, Paint()..color = color)
      ..drawPath(
        _antennae,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..strokeCap = StrokeCap.round,
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_BeePainter oldDelegate) => oldDelegate.color != color;
}
