import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// Reads the path commands the drawings use: absolute M, L, H, V, C, S, Q and Z.
Path svgPath(String d) {
  final path = Path();
  var at = Offset.zero, control = Offset.zero;
  for (final m in RegExp(r'([MLHVCSQZ])([^MLHVCSQZ]*)').allMatches(d)) {
    final n = [for (final x in RegExp(r'-?\d*\.?\d+').allMatches(m[2]!)) double.parse(x[0]!)];
    Offset point(int i) => Offset(n[i], n[i + 1]);
    void curve(Offset a, Offset b, Offset to) {
      path.cubicTo(a.dx, a.dy, b.dx, b.dy, to.dx, to.dy);
      control = b;
      at = to;
    }

    void line(Offset to) {
      path.lineTo(to.dx, to.dy);
      control = at = to;
    }

    switch (m[1]) {
      case 'M':
        control = at = point(0);
        path.moveTo(at.dx, at.dy);
        for (var i = 2; i < n.length; i += 2) {
          line(point(i));
        }
      case 'L':
        for (var i = 0; i < n.length; i += 2) {
          line(point(i));
        }
      case 'H':
        line(Offset(n[0], at.dy));
      case 'V':
        line(Offset(at.dx, n[0]));
      case 'C':
        for (var i = 0; i < n.length; i += 6) {
          curve(point(i), point(i + 2), point(i + 4));
        }
      case 'S':
        for (var i = 0; i < n.length; i += 4) {
          curve(at * 2 - control, point(i), point(i + 2));
        }
      case 'Q':
        for (var i = 0; i < n.length; i += 4) {
          final a = point(i), to = point(i + 2);
          path.quadraticBezierTo(a.dx, a.dy, to.dx, to.dy);
          control = at = to;
        }
      case 'Z':
        path.close();
    }
  }
  return path;
}

/// Goes from one colour to the other over a shape within `box`, from its top left to `x` along its bottom.
Paint fadeOver(Rect box, double x, int from, int to) => Paint()
  ..shader = ui.Gradient.linear(
    Offset.zero,
    Offset(x, 1),
    [Color(from), Color(to)],
    null,
    TileMode.clamp,
    (Matrix4.translationValues(box.left, box.top, 0)..scaleByDouble(box.width, box.height, 1, 1)).storage,
  );

/// The few line drawings used as icons, each on a 16 by 16 field.
enum Mark {
  search('M6.8 2C9.45 2 11.6 4.15 11.6 6.8S9.45 11.6 6.8 11.6S2 9.45 2 6.8S4.15 2 6.8 2ZM10.5 10.5L14 14'),
  chevron('M3.5 6L8 10.5L12.5 6'),
  funnel('M2 3H14L9.6 8.4V13L6.4 11.2V8.4Z'),
  sliders('M2 4.7H7.6M12.4 4.7H14M10 2.6V6.8M2 11.3H3.6M8.4 11.3H14M6 9.2V13.4'),
  grip('M3 5.5H13M3 10.5H13'),
  more('M3 8H3.01M8 8H8.01M13 8H13.01'),
  eye('M1.5 8C3.2 5 5.4 3.6 8 3.6S12.8 5 14.5 8C12.8 11 10.6 12.4 8 12.4S3.2 11 1.5 8ZM8 6.2C9 6.2 9.8 7 9.8 8S9 9.8 8 9.8S6.2 9 6.2 8S7 6.2 8 6.2Z'),
  eyeShut('M1.5 6.5C3.2 9.4 5.4 10.8 8 10.8S12.8 9.4 14.5 6.5M8 10.8V13.4M4.2 9.8L2.9 12M11.8 9.8L13.1 12'),
  back('M7.5 2.5L2.3 8L7.5 13.5M2.5 8H14.5'),
  tick('M3 8.5L6.4 11.6L12.7 4.6'),
  close('M3 3L13 13M13 3L3 13'),
  plus('M8 3V13M3 8H13'),
  up('M3.5 10L8 5.5L12.5 10'),
  expand('M9.5 2.5H13.5V6.5M13.5 2.5L9.2 6.8M6.5 13.5H2.5V9.5M2.5 13.5L6.8 9.2'),
  folder('M2 4.5C2 3.7 2.7 3 3.5 3H6.2L7.8 4.8H12.5C13.3 4.8 14 5.5 14 6.3V11.5C14 12.3 13.3 13 12.5 13H3.5C2.7 13 2 12.3 2 11.5Z'),
  proposal(
    'M4 6V14M4 2.2C5 2.2 5.8 3 5.8 4S5 5.8 4 5.8S2.2 5 2.2 4S3 2.2 4 2.2ZM12 10.2C13 10.2 13.8 11 13.8 12S13 13.8 12 13.8S10.2 13 10.2 12S11 10.2 12 10.2ZM12 10V6.5C12 5 11 4 9.5 4H8.5M10.3 2L8.3 4L10.3 6',
  ),
  circleDot('M8 1.8C11.4 1.8 14.2 4.6 14.2 8S11.4 14.2 8 14.2S1.8 11.4 1.8 8S4.6 1.8 8 1.8ZM8 8H8.01'),
  circleTick('M8 1.8C11.4 1.8 14.2 4.6 14.2 8S11.4 14.2 8 14.2S1.8 11.4 1.8 8S4.6 1.8 8 1.8ZM5.3 8.3L7.2 10.1L10.8 6.2'),
  circleCross('M8 1.8C11.4 1.8 14.2 4.6 14.2 8S11.4 14.2 8 14.2S1.8 11.4 1.8 8S4.6 1.8 8 1.8ZM6 6L10 10M10 6L6 10'),
  circleDash('M8 1.8C11.4 1.8 14.2 4.6 14.2 8S11.4 14.2 8 14.2S1.8 11.4 1.8 8S4.6 1.8 8 1.8ZM5.3 8H10.7'),
  circle('M8 1.8C11.4 1.8 14.2 4.6 14.2 8S11.4 14.2 8 14.2S1.8 11.4 1.8 8S4.6 1.8 8 1.8Z'),
  shield('M8 1.6L13.4 3.5V7.4C13.4 10.9 11.2 13.3 8 14.5C4.8 13.3 2.6 10.9 2.6 7.4V3.5Z'),
  shieldTick('M8 1.6L13.4 3.5V7.4C13.4 10.9 11.2 13.3 8 14.5C4.8 13.3 2.6 10.9 2.6 7.4V3.5ZM5.5 8L7.3 9.8L10.6 6.3'),
  shieldCross('M8 1.6L13.4 3.5V7.4C13.4 10.9 11.2 13.3 8 14.5C4.8 13.3 2.6 10.9 2.6 7.4V3.5ZM6.2 6.1L9.8 9.7M9.8 6.1L6.2 9.7');

  const Mark(this.d);
  final String d;
}

class MarkIcon extends StatelessWidget {
  const MarkIcon(this.mark, {super.key, this.size = 16, this.width = 2.2, this.color});
  final Mark mark;
  final double size, width;
  final Color? color;

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: _MarkPainter(mark, width, color ?? DefaultTextStyle.of(context).style.color!));
}

class _MarkPainter extends CustomPainter {
  _MarkPainter(this.mark, this.width, this.color);
  final Mark mark;
  final double width;
  final Color color;
  static final _paths = <Mark, Path>{};

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 16);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;
    canvas.drawPath(_paths[mark] ??= svgPath(mark.d), paint);
  }

  @override
  bool shouldRepaint(_MarkPainter old) => old.mark != mark || old.color != color || old.width != width;
}
