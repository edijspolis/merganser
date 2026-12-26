import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import 'duck.dart';
import 'ink.dart';
import 'motion.dart';

/// Height of a commit in the river.
const rowHeight = 62.0;

/// Where the lanes are. Many branches move closer together instead of pushing the text away, and when even
/// that isn't enough, the rest share the last lane.
@immutable
class Lanes {
  const Lanes(this.gap, this.gutter);

  factory Lanes.forCount(int count) {
    // the river keeps some width even when a single branch is all there is
    final n = max(count, 2);
    final gap = n <= 4 ? 42.0 : max(6.0, min(42.0, 192 / (n - 1)));
    return Lanes(gap, min(42 + gap * (n - 1) + (n <= 4 ? 44 : 34), _most));
  }

  /// The room for `count` lanes in steps, so that the text doesn't shift with every row.
  factory Lanes.stepped(int count) => Lanes.forCount([2, 4, 6, 8, 11, 15, 22, 33].firstWhere((n) => n >= count, orElse: () => 33));

  static const _most = 268.0;

  final double gap, gutter;

  double x(int lane) => min(42 + gap * lane, _most - 34);
  double get width => min(10, gap * .42);

  static Lanes lerp(Lanes a, Lanes b, double t) => Lanes(ui.lerpDouble(a.gap, b.gap, t)!, ui.lerpDouble(a.gutter, b.gutter, t)!);

  @override
  bool operator ==(Object other) => other is Lanes && other.gap == gap && other.gutter == gutter;

  @override
  int get hashCode => Object.hash(gap, gutter);
}

int linkFrom(int link) => link & 0xff;
int linkTo(int link) => link >> 8 & 0xff;
int linkColor(int link) => link >> 16 & 0xff;
bool linkOwn(int link) => link >> 24 & 1 == 1;

/// Draws the lines of some rows of history, or of a small sketch of one.
class River {
  River({required this.lanes, required this.rows, required this.linksOf, this.row = rowHeight, this.top = rowHeight / 2});

  final Lanes lanes;
  final double row, top;

  /// The first and one past the last row to draw.
  final (int, int) rows;
  final List<int> Function(int row) linksOf;

  double y(int r) => top + r * row;

  /// One path per colour, where lines that go on from row to row are a single stroke.
  Map<int, Path> paths({bool Function(int link)? only}) {
    final done = <int, Path>{};
    // the lines that reach the current row, as the lanes they passed, by lane and colour
    var open = <int, (int, List<int>)>{};
    void close((int, List<int>) line, int color) {
      final (start, at) = line;
      final path = done[color] ??= Path();
      path.moveTo(lanes.x(at.first), y(start));
      for (var i = 1; i < at.length; i++) {
        _to(path, lanes.x(at[i - 1]), lanes.x(at[i]), y(start + i - 1));
      }
    }

    for (var r = rows.$1; r < rows.$2; r++) {
      final next = <int, (int, List<int>)>{};
      for (final link in linksOf(r)) {
        if (only != null && !only(link)) continue;
        final color = linkColor(link), from = linkFrom(link) << 8 | color, to = linkTo(link) << 8 | color;
        final line = open.remove(from) ?? (r, [linkFrom(link)]);
        line.$2.add(linkTo(link));
        // two lines of one colour can meet in a lane; the first one carries on from there
        if (next.containsKey(to)) {
          close(line, color);
        } else {
          next[to] = line;
        }
      }
      open.forEach((key, line) => close(line, key & 0xff));
      open = next;
    }
    open.forEach((key, line) => close(line, key & 0xff));
    return done;
  }

  void _to(Path path, double a, double b, double y) {
    if (a == b) {
      path.lineTo(b, y + row);
    } else {
      path.cubicTo(a, y + row * .7, b, y + row * .3, b, y + row);
    }
  }

  static Paint _stroke(Color color, double width) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..strokeWidth = width
    ..color = color;

  /// Paints all lines, the current branch on top of the default one on top of the others.
  void paint(Canvas canvas, {required int own, bool plain = false, Path? tail, int tailColor = 0}) {
    final all = paths();
    if (tail != null) (all[tailColor] ??= Path()).addPath(tail, Offset.zero);
    final w = lanes.width;
    if (!plain) {
      final glow = paths(only: (l) => linkOwn(l) && linkColor(l) == own)[own];
      if (glow != null) {
        for (final (width, alpha) in const [(52.0, .07), (38.0, .09), (26.0, .14)]) {
          canvas.drawPath(glow, _stroke(Ink.lane(own).withValues(alpha: alpha), width * w / 10));
        }
      }
    }
    int rank(int color) => color == own ? 2 : (color == 0 ? 1 : 0);
    final colors = all.keys.toList()..sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : b - a);
    for (final color in colors) {
      final path = all[color]!;
      if (!plain) canvas.drawPath(path, _stroke(Ink.deep, w * 2));
      canvas.drawPath(path, _stroke(Ink.lane(color), w));
      if (plain) continue;
      if (color != 0) canvas.drawPath(path.shift(Offset(-.26 * w, 0)), _stroke(const Color(0x80ffffff), w * .2));
      canvas.drawPath(path.shift(Offset(.3 * w, 0)), _stroke(const Color(0x33000000), w * .24));
    }
  }

  /// The drops that drift along your own past, up towards the newest commit. Below the first commit ever,
  /// the river goes on until `end`.
  void paintDrops(Canvas canvas, double seconds, int own, {CommitRow? first, double end = 0}) {
    final shift = seconds / 1.8 * 56 % 56, from = y(rows.$1), spring = first == null ? double.infinity : y(rows.$2 - 1), to = first == null ? y(rows.$2) : end;
    final here = <Offset>[], there = <Offset>[];
    for (var base = (from / 56).floor() * 56.0; base < to + 56; base += 56) {
      for (final dot in const [0.0, 12.0, 31.0]) {
        final at = base + dot - shift, r = ((at - top) / row).floor();
        if (at >= spring) {
          if (first!.mine) (first.color == own ? here : there).add(Offset(lanes.x(first.lane), at));
          continue;
        }
        if (at < from || r < rows.$1 || r >= rows.$2) continue;
        for (final link in linksOf(r)) {
          if (!linkOwn(link)) continue;
          final a = lanes.x(linkFrom(link)), b = lanes.x(linkTo(link));
          (linkColor(link) == own ? here : there).add(Offset(a == b ? a : _curveX(a, b, (at - y(r)) / row), at));
          break;
        }
      }
    }
    final size = lanes.width * .48;
    if (here.isNotEmpty) canvas.drawPoints(ui.PointMode.points, here, _stroke(own == 0 ? Ink.streak : const Color(0xffffffff), size));
    if (there.isNotEmpty) canvas.drawPoints(ui.PointMode.points, there, _stroke(own == 0 ? Ink.streak : Ink.lane(own), size));
  }

  /// Where a bending line is after `part` of its height.
  static double _curveX(double a, double b, double part) {
    var lo = 0.0, hi = 1.0;
    for (var i = 0; i < 14; i++) {
      final t = (lo + hi) / 2, s = 1 - t;
      3 * s * s * t * .7 + 3 * s * t * t * .3 + t * t * t < part ? lo = t : hi = t;
    }
    final t = (lo + hi) / 2, s = 1 - t;
    return a * (s * s * s + 3 * s * s * t) + b * (3 * s * t * t + t * t * t);
  }
}

/// The lines of the history on screen. Repaints when the list scrolls or the lanes move.
class RiverPainter extends CustomPainter {
  RiverPainter({required this.offset, required this.lanes, required this.count, required this.rowOf, required this.own, required this.ends, required Listenable moves}) : super(repaint: moves);

  /// How far the list is scrolled, and so where row 0 is.
  final double Function() offset;
  final Lanes Function() lanes;
  final int count, own;
  final CommitRow Function(int) rowOf;

  /// The last row is the first commit ever, where the river comes from out of sight.
  final bool ends;

  River? _river(Size size) {
    if (count == 0) return null;
    final first = (offset() / rowHeight).floor() - 2, last = ((offset() + size.height) / rowHeight).ceil() + 1;
    return River(lanes: lanes(), rows: (first.clamp(0, count), last.clamp(0, count)), linksOf: (r) => rowOf(r).links);
  }

  /// The first commit ever, when it is on screen.
  CommitRow? _spring(River river) => ends && river.rows.$2 == count ? rowOf(count - 1) : null;

  @override
  void paint(Canvas canvas, Size size) {
    final river = _river(size);
    if (river == null) return;
    canvas.clipRect(Offset.zero & size);
    canvas.translate(0, -offset());
    final spring = _spring(river), x = river.lanes.x(spring?.lane ?? 0);
    final tail = Path()
      ..moveTo(x, river.y(count - 1))
      ..lineTo(x, offset() + size.height + 40);
    river.paint(canvas, own: own, tail: spring == null ? null : tail, tailColor: spring?.color ?? 0);
  }

  @override
  bool shouldRepaint(RiverPainter old) => true;
}

class DropsPainter extends RiverPainter {
  DropsPainter({required this.motion, required super.offset, required super.lanes, required super.count, required super.rowOf, required super.own, required super.ends, required super.moves});
  final Motion motion;

  @override
  void paint(Canvas canvas, Size size) {
    final river = motion.still ? null : _river(size);
    if (river == null) return;
    canvas.clipRect(Offset.zero & size);
    canvas.translate(0, -offset());
    river.paintDrops(canvas, motion.seconds, own, first: _spring(river), end: offset() + size.height + 40);
  }
}

/// The duck on the commit you're on, with rings in the water around it.
class SwimmerPainter extends CustomPainter {
  SwimmerPainter({required this.motion, required this.place, required Listenable moves}) : super(repaint: Listenable.merge([motion, moves]));
  final Motion motion;

  /// The middle of the commit's row, in the coordinates of the canvas.
  final Offset? Function() place;

  @override
  void paint(Canvas canvas, Size size) {
    final at = place();
    if (at == null || at.dy < -80 || at.dy > size.height + 80) return;
    canvas.clipRect(Offset.zero & size);
    canvas.translate(at.dx - 39, at.dy - 34);
    paintDuck(canvas, 78, motion);
  }

  /// Paints a swimming duck `width` wide.
  static void paintDuck(Canvas canvas, double width, Motion motion, {bool rings = true}) {
    canvas.save();
    canvas.scale(width / 78);
    if (rings) {
      void ring(double scale, double alpha) => canvas.drawOval(
        Rect.fromCenter(center: const Offset(39, 43), width: 84 * scale, height: 24 * scale),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 * scale
          ..color = Ink.foam.withValues(alpha: alpha),
      );
      if (motion.still) {
        ring(1, .35);
      } else {
        for (final delay in const [0.0, 1.5]) {
          final t = Curves.easeOut.transform((motion.seconds + 3 - delay) % 3 / 3);
          ring(.4 + .9 * t, .9 * (1 - t));
        }
      }
    }
    if (!motion.still) {
      final t = Curves.easeInOut.transform(1 - (motion.seconds % 3 / 1.5 - 1).abs());
      canvas.translate(0, -3 * t);
      canvas.translate(78 * .45, 52 * .85);
      canvas.rotate(-3 * t * pi / 180);
      canvas.translate(-78 * .45, -52 * .85);
    }
    DuckDrawing.paint(canvas, 78);
    canvas.restore();
  }

  @override
  bool shouldRepaint(SwimmerPainter old) => true;
}
