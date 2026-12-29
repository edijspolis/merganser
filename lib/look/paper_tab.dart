import 'dart:math';

import 'package:flutter/widgets.dart';

import 'ink.dart';

/// The tab of the chosen row: paper that grows out of the sheet on the right.
class PaperTab extends CustomPainter {
  const PaperTab();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    // a low row has no room for the usual corners
    final round = min(18.0, h / 2), corner = Radius.circular(round);
    const flare = Radius.circular(16);
    final path = Path()
      ..moveTo(w, -16)
      ..arcToPoint(Offset(w - 16, 0), radius: flare)
      ..lineTo(round, 0)
      ..arcToPoint(Offset(0, round), radius: corner, clockwise: false)
      ..lineTo(0, h - round)
      ..arcToPoint(Offset(round, h), radius: corner, clockwise: false)
      ..lineTo(w - 16, h)
      ..arcToPoint(Offset(w, h + 16), radius: flare)
      ..close();
    canvas.drawPath(path, Paint()..color = Ink.paper);
  }

  @override
  bool shouldRepaint(PaperTab old) => false;
}
