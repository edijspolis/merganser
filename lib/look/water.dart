import 'package:flutter/widgets.dart';

import 'ink.dart';
import 'svg.dart';

/// The dark water behind everything, with its faint waves.
class Water extends StatelessWidget {
  const Water({super.key});

  @override
  Widget build(BuildContext context) => const RepaintBoundary(
    child: CustomPaint(size: Size.infinite, painter: _WaterPainter(), isComplex: true),
  );
}

class _WaterPainter extends CustomPainter {
  const _WaterPainter();
  static final _wave = svgPath('M0 12C16 5 50 5 66 12S116 19 132 12');

  @override
  void paint(Canvas canvas, Size size) {
    final all = Offset.zero & size;
    canvas.clipRect(all);
    final sky = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Ink.waterTop, Ink.deep, Ink.waterEnd], stops: const [0, .48, 1]);
    canvas.drawRect(all, Paint()..shader = sky.createShader(all));
    final waves = Path();
    for (var y = 0.0; y < size.height; y += 24) {
      for (var x = 0.0; x < size.width; x += 132) {
        waves.addPath(_wave, Offset(x, y));
      }
    }
    canvas.drawPath(
      waves,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = Ink.wave,
    );
  }

  @override
  bool shouldRepaint(_WaterPainter old) => false;
}
