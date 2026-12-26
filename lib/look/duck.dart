import 'package:flutter/widgets.dart';

import 'svg.dart';

/// The merganser: rusty chest, green head with a windblown crest, red eye and bill.
abstract final class DuckDrawing {
  static const size = Size(96, 64);

  static Paint _fill(int color) => Paint()..color = Color(color);
  static Paint _line(int color, double width) => Paint()
    ..color = Color(color)
    ..style = PaintingStyle.stroke
    ..strokeWidth = width;

  static final List<(Path, Paint)> _parts = [
    (svgPath('M5 42C16 40 34 33 50 34C60 35 70 36 74 43C76 49 72 55 64 56L24 56C13 55 7 50 5 42Z'), _fill(0xffdfe8e3)),
    (svgPath('M5 42C16 40 34 33 50 34C54 34.4 57 35 59 36C50 44 26 47 5 42Z'), _fill(0xff0b1512)),
    (svgPath('M30 40.5C38 38 46 38 52 38.6C46 42.6 37 44 30 43Z'), _fill(0xffffffff)),
    (svgPath('M18 50C24 48 28 52 34 50S45 52 52 50M24 53.5C30 52 34 55 40 53.5S48 55 53 53.5'), _line(0xff9fb3ab, 1)),
    (svgPath('M58 36C66 35 72 38 74 43C76 49 72 55 64 56L54 56C59 50 60 42 58 36Z'), _fill(0xffb9562f)),
    (svgPath('M53 27C57 30 66 31 70 28L72.5 36.5C67 39.5 60 39.5 55 36Z'), _fill(0xffffffff)),
    (svgPath('M53 29C49 27 44 28 38 30.5C42 26 42 24 34 21.5C41 21 44 19 38 12.5C46 15 51 9 60 8C69 7 75 13 75 19C75 25 72 28 70 29C65 32 58 32 53 29Z'), _fill(0xff1c8f7b)),
    (svgPath('M50 15C54 10.5 62 9.5 67 12C62 12.5 56 14.5 52.5 20Z'), _fill(0xbf62dcc3)),
    (svgPath('M73.5 15C80 17 87 18.5 93 19C95 19.5 94.5 22.6 92.5 22C86 23.6 80 23.6 74.5 22.6Z'), _fill(0xffff5236)),
    (svgPath('M75.5 19.6C81 20.7 87 20.9 92.5 20.5'), _line(0xff8f1f0b, .9)),
    (Path()..addOval(Rect.fromCircle(center: const Offset(66, 16.6), radius: 2.7)), _fill(0xffff5236)),
    (Path()..addOval(Rect.fromCircle(center: const Offset(66, 16.6), radius: 1.2)), _fill(0xff120503)),
  ];

  /// Paints the duck `width` wide with its top left corner at the origin.
  static void paint(Canvas canvas, double width) {
    canvas.save();
    canvas.scale(width / size.width);
    for (final (path, paint) in _parts) {
      canvas.drawPath(path, paint);
    }
    canvas.restore();
  }
}

class Duck extends StatelessWidget {
  const Duck(this.width, {super.key});
  final double width;

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size(width, width * 2 / 3), painter: const _DuckPainter());
}

class _DuckPainter extends CustomPainter {
  const _DuckPainter();

  @override
  void paint(Canvas canvas, Size size) => DuckDrawing.paint(canvas, size.width);

  @override
  bool shouldRepaint(_DuckPainter old) => false;
}

/// The duck looking out of a rounded tile: the app's badge.
class DuckTile extends StatelessWidget {
  const DuckTile({super.key, this.size = 48});
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: const DuckTilePainter());
}

class DuckTilePainter extends CustomPainter {
  const DuckTilePainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRRect(RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(size.width * 15 / 48)));
    canvas.drawPaint(Paint()..color = const Color(0xff125a4e));
    canvas.scale(size.width / 64);
    canvas.translate(-34, 8);
    DuckDrawing.paint(canvas, 96);
  }

  @override
  bool shouldRepaint(DuckTilePainter old) => false;
}
