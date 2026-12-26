import 'package:flutter/widgets.dart';

import 'ink.dart';

/// The tab of the chosen row: paper that grows out of the sheet on the right.
class PaperTab extends CustomPainter {
  const PaperTab();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    const flare = Radius.circular(16), corner = Radius.circular(18);
    final path = Path()
      ..moveTo(w, -16)
      ..arcToPoint(Offset(w - 16, 0), radius: flare)
      ..lineTo(18, 0)
      ..arcToPoint(const Offset(0, 18), radius: corner, clockwise: false)
      ..lineTo(0, h - 18)
      ..arcToPoint(Offset(18, h), radius: corner, clockwise: false)
      ..lineTo(w - 16, h)
      ..arcToPoint(Offset(w, h + 16), radius: flare)
      ..close();
    canvas.drawPath(path, Paint()..color = Ink.paper);
  }

  @override
  bool shouldRepaint(PaperTab old) => false;
}
