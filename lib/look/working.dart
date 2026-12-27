import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';

import 'ink.dart';
import 'motion.dart';
import 'tap.dart';

/// Signs that something is being worked on. They wait a moment before they show up, because most work is done by then
/// and a flicker would only be noise.
const _patience = Duration(milliseconds: 180);

/// Keeps time while there is something to show, and wakes nobody up otherwise.
abstract class _WorkingState<T extends StatefulWidget> extends State<T> {
  Timer? _wait, _beat;
  final _clock = Stopwatch();

  /// Seconds since it showed up, for painters to follow.
  final time = ValueNotifier<double>(0);
  bool shown = false;

  bool get on;

  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didUpdateWidget(T before) {
    super.didUpdateWidget(before);
    _follow();
  }

  void _follow() {
    if (!on) {
      _rest();
      shown = false;
    } else if (_wait == null && !shown) {
      _wait = Timer(_patience, _show);
    }
  }

  void _rest() {
    _wait?.cancel();
    _beat?.cancel();
    _wait = _beat = null;
    _clock.stop();
  }

  void _show() {
    _wait = null;
    setState(() => shown = true);
    if (MotionScope.of(context).still) return;
    _clock
      ..reset()
      ..start();
    _beat = Timer.periodic(Duration(milliseconds: Motion.pace), (_) => time.value = _clock.elapsedMicroseconds / 1e6);
  }

  @override
  void dispose() {
    _rest();
    time.dispose();
    super.dispose();
  }
}

/// A line along the edge of a view with a wave running through it, while that view waits for something.
class FlowLine extends StatefulWidget {
  const FlowLine({super.key, required this.on, this.height = 4});
  final bool on;
  final double height;

  @override
  State<FlowLine> createState() => _FlowLineState();
}

class _FlowLineState extends _WorkingState<FlowLine> {
  @override
  bool get on => widget.on;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: SizedBox(
      height: widget.height,
      width: double.infinity,
      child: shown ? RepaintBoundary(child: CustomPaint(painter: _FlowPainter(time, MotionScope.of(context).still))) : null,
    ),
  );
}

class _FlowPainter extends CustomPainter {
  _FlowPainter(this.time, this.still) : super(repaint: time);
  final ValueNotifier<double> time;
  final bool still;

  @override
  void paint(Canvas canvas, Size size) {
    final all = Offset.zero & size;
    canvas
      ..clipRect(all)
      ..drawRect(all, Paint()..color = Ink.accent.withValues(alpha: .22));
    if (still) return canvas.drawRect(all, Paint()..color = Ink.accent.withValues(alpha: .7));
    final wide = max(90.0, size.width * .3), at = Curves.easeInOut.transform(time.value / 1.5 % 1) * (size.width + wide) - wide;
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(at, 0, wide, size.height), Radius.circular(size.height / 2)), Paint()..color = Ink.accent);
  }

  @override
  bool shouldRepaint(_FlowPainter old) => old.still != still;
}

/// Three dots that bob on the water. They keep their place before they show up, so nothing moves when they do.
class Dots extends StatefulWidget {
  const Dots({super.key, required this.color, this.size = 5});
  final Color color;
  final double size;

  @override
  State<Dots> createState() => _DotsState();
}

class _DotsState extends _WorkingState<Dots> {
  @override
  bool get on => true;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: widget.size * 5,
    height: widget.size * 2.6,
    child: shown ? RepaintBoundary(child: CustomPaint(painter: _DotsPainter(time, widget.color, widget.size))) : null,
  );
}

class _DotsPainter extends CustomPainter {
  _DotsPainter(this.time, this.color, this.dot) : super(repaint: time);
  final ValueNotifier<double> time;
  final Color color;
  final double dot;

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < 3; i++) {
      final up = max(0.0, sin(time.value * 5.5 - i * .9)), y = size.height / 2 - (up - .5) * dot * (time.value == 0 ? 0 : 1.2);
      canvas.drawCircle(Offset(dot / 2 + i * dot * 2, y), dot / 2, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_DotsPainter old) => old.color != color || old.dot != dot;
}

/// Shows its child a moment later. What is over by then never shows up.
class Late extends StatefulWidget {
  const Late({super.key, required this.child});
  final Widget child;

  @override
  State<Late> createState() => _LateState();
}

class _LateState extends State<Late> {
  Timer? _wait;
  bool _shown = false;

  @override
  void initState() {
    super.initState();
    _wait = Timer(_patience, () => setState(() => _shown = true));
  }

  @override
  void dispose() {
    _wait?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _shown ? widget.child : const SizedBox();
}

/// Says what a view is waiting for, in the place of what will be there.
class Reading extends StatelessWidget {
  const Reading(this.text, {super.key, this.style});
  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final style = this.style ?? Type.ui(color: Ground.isPaper(context) ? Ink.dim : Ink.calm);
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 10,
      children: [
        Flexible(
          child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
        ),
        Dots(color: style.color ?? Ink.dim),
      ],
    );
  }
}
