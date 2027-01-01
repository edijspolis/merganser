import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import 'ink.dart';
import 'svg.dart';

/// The lines of a diff that are being picked, to write about all of them.
class Picking extends ChangeNotifier {
  List<DiffLine> _lines = const [];
  final _seen = <_WritableState>{};
  int? _from, _to;

  /// It began among the new lines of two sides, so the removed ones in between are left out.
  bool _now = false;
  bool _gone = false;

  @override
  void dispose() {
    _gone = true;
    super.dispose();
  }

  /// Starts over when the diff is another one.
  void follow(List<DiffLine> lines) {
    if (identical(lines, _lines)) return;
    _lines = lines;
    _from = _to = null;
  }

  bool has(int at) => _from != null && !(_now && _lines[at].state == LineState.removed) && at >= (_from! < _to! ? _from! : _to!) && at <= (_from! < _to! ? _to! : _from!);

  void _start(int at, {required bool now}) {
    _now = now;
    _from = _to = at;
    notifyListeners();
  }

  /// Goes as far as that line, but not over lines that aren't shown.
  void _reach(int at) {
    final from = _from;
    if (from == null) return;
    final step = at < from ? -1 : 1;
    var to = from;
    while (to != at && _lines[to + step].state != LineState.gap) {
      to += step;
    }
    if (to == _to) return;
    _to = to;
    notifyListeners();
  }

  void clear() {
    if (_gone || _from == null) return;
    _from = _to = null;
    notifyListeners();
  }

  List<DiffLine> _take() {
    final from = _from, to = _to;
    clear();
    if (from == null || to == null) return const [];
    return [
      for (final l in from < to ? _lines.sublist(from, to + 1) : _lines.sublist(to, from + 1))
        if (!_now || l.state != LineState.removed) l,
    ];
  }

  /// The line at that height, in the same column as the one it began with. Lines can be of any height, with notes in between.
  int? _at(double y, _WritableState start) {
    final left = start._place.left;
    int? best;
    var far = double.infinity;
    for (final s in _seen) {
      final r = s._place;
      if ((r.left - left).abs() > 1) continue;
      final away = y < r.top ? r.top - y : (y >= r.bottom ? y - r.bottom + .1 : 0.0);
      if (away < far) (best, far) = (s.widget.at, away);
    }
    return best;
  }
}

/// Lets you write about a line, by its numbers. A plus shows where while the mouse is on it. With `onLines`, dragging picks
/// several, and so does a click with Shift on the first and on the last.
class Writable extends StatefulWidget {
  const Writable({
    super.key,
    required this.line,
    required this.at,
    required this.pick,
    required this.width,
    required this.height,
    this.onTap,
    this.onLines,
    this.plus = true,
    this.now = false,
    required this.child,
  });
  final DiffLine line;

  /// Its place in the diff.
  final int at;
  final Picking pick;
  final double width, height;
  final ValueChanged<DiffLine>? onTap;
  final ValueChanged<List<DiffLine>>? onLines;

  /// Without it, a click is for what is below, and only dragging is for this.
  final bool plus;

  /// It is on the side of the new lines, with the old ones next to it.
  final bool now;
  final Widget child;

  @override
  State<Writable> createState() => _WritableState();
}

class _WritableState extends State<Writable> {
  bool _on = false, _picked = false, _dragging = false;

  Rect get _place {
    final box = context.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  bool get _able => widget.line.state != LineState.gap;

  @override
  void initState() {
    super.initState();
    _join();
  }

  void _join() {
    widget.pick.addListener(_look);
    if (_able) widget.pick._seen.add(this);
    _picked = widget.pick.has(widget.at);
  }

  void _part(Picking from) {
    from.removeListener(_look);
    from._seen.remove(this);
  }

  @override
  void didUpdateWidget(Writable old) {
    super.didUpdateWidget(old);
    _part(old.pick);
    _join();
  }

  @override
  void dispose() {
    final pick = widget.pick;
    _part(pick);
    // it was scrolled away with the button still down, and nobody will say when that is let go
    if (_dragging) WidgetsBinding.instance.addPostFrameCallback((_) => pick.clear());
    super.dispose();
  }

  void _look() {
    final now = widget.pick.has(widget.at);
    if (now != _picked) setState(() => _picked = now);
  }

  void _click() {
    final many = widget.onLines, pick = widget.pick;
    if (many == null) return widget.onTap!(widget.line);
    if (!HardwareKeyboard.instance.isShiftPressed) {
      pick.clear();
      return many([widget.line]);
    }
    if (pick._from == null) return pick._start(widget.at, now: widget.now);
    pick._reach(widget.at);
    many(pick._take());
  }

  void _dragged() {
    _dragging = false;
    final some = widget.pick._take();
    // a hand that shook a little while it clicked on something else
    if (some.isEmpty || (some.length == 1 && !widget.plus)) return;
    widget.onLines!(some);
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.line, many = widget.onLines;
    if (!_able || (many == null && widget.onTap == null)) return widget.child;
    Widget drag(Widget? child) => many == null
        ? child ?? const SizedBox.expand()
        : GestureDetector(
            behavior: widget.plus ? HitTestBehavior.opaque : HitTestBehavior.translucent,
            excludeFromSemantics: true,
            // a finger scrolls
            supportedDevices: const {PointerDeviceKind.mouse, PointerDeviceKind.stylus},
            dragStartBehavior: DragStartBehavior.down,
            onPanStart: (_) {
              _dragging = true;
              widget.pick._start(widget.at, now: widget.now);
            },
            onPanUpdate: (d) {
              final at = widget.pick._at(d.globalPosition.dy, this);
              if (at != null) widget.pick._reach(at);
            },
            onPanEnd: (_) => _dragged(),
            onPanCancel: () {
              if (_dragging) widget.pick.clear();
              _dragging = false;
            },
            child: child,
          );
    final stack = Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        // always there, as what is below would lose a drag that goes on when it comes and goes
        Positioned.fill(
          child: IgnorePointer(child: _picked ? ColoredBox(color: Ink.ink.withValues(alpha: .16)) : null),
        ),
        Positioned(
          left: 0,
          top: 0,
          width: widget.width,
          height: widget.height,
          child: !widget.plus
              ? drag(null)
              : Semantics(
                  container: true,
                  button: true,
                  label: 'Write about ${l.newNo > 0 ? 'line ${l.newNo}' : 'old line ${l.oldNo}'}',
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _click,
                      child: drag(
                        Align(
                          alignment: Alignment.centerLeft,
                          child: _on
                              ? Container(
                                  margin: const EdgeInsets.only(left: 4),
                                  width: 21,
                                  height: 21,
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(color: Ink.accent, borderRadius: BorderRadius.circular(7)),
                                  child: const MarkIcon(Mark.plus, size: 11, color: Ink.onAccent),
                                )
                              : null,
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
    if (!widget.plus) return stack;
    return MouseRegion(onEnter: (_) => setState(() => _on = true), onExit: (_) => setState(() => _on = false), child: stack);
  }
}
