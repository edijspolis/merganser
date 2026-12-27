import 'package:flutter/widgets.dart';

import 'svg.dart';

/// The merganser of the logo, swimming: the same head and collar, with the rest of the bird down to the water.
abstract final class DuckDrawing {
  static const size = Size(96, 64);

  static Paint _fill(int color) => Paint()..color = Color(color);

  static final List<(Path, Paint)> _parts = [
    (svgPath('M4 41C18 39 36 35 52 36C60 38 66 44 66 50C65 54 62 56 58 56L26 56C14 55 7 49 4 41Z'), fadeOver(const Rect.fromLTRB(4, 35.84, 66, 56), 0.5, 0xffedf4f6, 0xffa9c5cf)),
    (svgPath('M14 50C24 51 34 49 43 46C36 52 27 53.5 17.5 52.5ZM27 55C36 55 44 53 51 50C46 55 40 56 34 56Z'), _fill(0xff638b9d)),
    (svgPath('M1.5 39.5C14 37.5 26 29.2 42 29.2C50 29.2 56 32 59 37L40 40L5 43Z'), _fill(0xff1f6572)),
    (svgPath('M3 40.6C15 38.8 27 30.8 42 30.6C50 30.5 56 33 59 37C50 43 24 47 5 43Z'), _fill(0xff071c29)),
    (svgPath('M22 40.5C32 36 42 35.5 52 37.5C44 42 32 43.5 24 43Z'), fadeOver(const Rect.fromLTRB(22, 36.38, 52, 43.09), 0.5, 0xffedf4f6, 0xffa9c5cf)),
    (svgPath('M56.12 39.67C61.08 38.39 65.98 38.51 70.81 40.04C74.47 43.33 75.46 48.6 73.48 52.01Q71.12 55.98 65.42 55.98L56.74 55.98Q61.08 47.36 56.12 39.67Z'), fadeOver(const Rect.fromLTRB(56.12, 38.8, 74.48, 55.98), 0.8, 0xffb74b25, 0xff77301d)),
    (svgPath('M74.35 46.74Q71 53.25 57.98 55.98L65.42 55.98Q71.12 55.98 73.48 52.01Q74.6 49.84 74.35 46.74Z'), _fill(0x8c77301d)),
    (svgPath('M38.64 32.85C41.61 30.7 44.46 30.23 47.19 31.43C49.75 32.46 52.17 35.02 54.45 39.11L59.03 41.72L68.09 33.47C67.88 30.66 71.74 28.09 76.99 26.72L76.89 17.35C73.87 11.15 68.87 8.03 61.89 7.99C56.88 7.95 51.92 9.33 47.01 12.14C43.66 13.96 40.7 14.27 38.14 13.07C38.59 15.22 39.92 16.94 42.11 18.22C40.21 20.66 37.52 22.04 34.05 22.37C36.28 24.65 38.74 25.99 41.43 26.4Z'), _fill(0xff00545a)),
    (svgPath('M38.14 13.07Q42.48 15 48 12.02Q55.13 7.99 61.89 7.99Q71.74 7.99 75.4 16.98Q77.08 23.18 71 27.52Q65.73 32.05 58.04 30.62Q51.1 28.14 47.25 28.39Q42.29 28.64 38.57 32.85L43.97 20.45Q39.19 25.04 34.05 22.37Q39.32 21.82 42.11 18.22Q39.26 16.24 38.14 13.07Z'), fadeOver(const Rect.fromLTRB(34.05, 7.99, 75.76, 32.85), 0.8, 0xff00998d, 0xff006d72)),
    (svgPath('M38.14 13.07Q42.48 15 48 12.02Q55.13 7.99 61.89 7.99Q71.74 7.99 75.4 16.98Q69.7 10.28 61.89 10.53Q55.44 10.47 48.56 14Q42.05 17.48 38.14 13.07Z'), _fill(0xff00bba9)),
    (svgPath('M48.12 22.06Q51.47 13.07 59.53 11.96Q64.8 11.21 68.52 13.76Q58.41 13.26 51.9 21.75Z'), _fill(0xff37c5b7)),
    (svgPath('M75.4 17.04Q80.73 20.45 91.27 22.25Q94.06 22.56 93.94 24.11Q93.88 25.35 91.52 25.6Q81.91 26.9 77.94 26.78Q75.22 26.84 73.98 24.98Q75.71 21.82 75.4 17.04Z'), _fill(0xffff5536)),
    (svgPath('M77.14 22.19Q82.1 23.43 92.45 24.23Q83.96 24.54 78.25 23.86Q76.46 23.55 76.52 22.81Q76.52 22.13 77.14 22.19Z'), _fill(0xff81251b)),
    (Path()..addOval(Rect.fromCircle(center: const Offset(67.84, 19.03), radius: 2.6)), _fill(0xffff5335)),
    (Path()..addOval(Rect.fromCircle(center: const Offset(68.09, 18.84), radius: 1.43)), _fill(0xff080e15)),
    (svgPath('M53.89 32.36Q61.39 36.82 68.21 33.22L71.25 40.23Q63.56 44.69 54.2 39.67Q55.81 36.01 53.89 32.36Z'), _fill(0xfff5f8fa)),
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
