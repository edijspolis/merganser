import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../look/ink.dart';
import '../look/tap.dart';

/// A list on paper to walk through with the arrow keys, wherever in the window the keyboard is. One line of it is open.
class Walk extends StatefulWidget {
  const Walk({super.key, required this.count, required this.at, required this.onGo, required this.line, this.tall = 64, this.last});
  final int count;

  /// The open line, or -1.
  final int at;
  final ValueChanged<int> onGo;
  final WalkLine Function(int i) line;
  final double tall;

  /// Comes after the lines.
  final Widget? last;

  @override
  State<Walk> createState() => WalkState();
}

/// What a line says.
class WalkLine {
  const WalkLine(this.title, this.note, {this.icon, this.tip, this.onTap});
  final String title, note;
  final Widget? icon;
  final String? tip;

  /// What a click does, if that is more than opening the line.
  final VoidCallback? onTap;
}

class WalkState extends State<Walk> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void toTop() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  /// Goes up or down when this was one of the arrow keys.
  bool key(KeyEvent e) {
    final by = e is KeyUpEvent ? 0 : (e.logicalKey == LogicalKeyboardKey.arrowDown ? 1 : (e.logicalKey == LogicalKeyboardKey.arrowUp ? -1 : 0));
    if (by == 0) return false;
    if (widget.count == 0) return true;
    final next = (widget.at + by).clamp(0, widget.count - 1);
    if (next != widget.at) {
      widget.onGo(next);
      show(next);
    }
    return true;
  }

  void show(int i) {
    if (!_scroll.hasClients) return;
    final view = _scroll.position, top = 8 + i * widget.tall;
    if (top < view.pixels) {
      _scroll.jumpTo(max(0, top - 8));
    } else if (top + widget.tall > view.pixels + view.viewportDimension) {
      _scroll.jumpTo(min(view.maxScrollExtent, top + widget.tall + 8 - view.viewportDimension));
    }
  }

  @override
  Widget build(BuildContext context) => CustomScrollView(
    controller: _scroll,
    slivers: [
      SliverPadding(
        padding: const EdgeInsets.all(8),
        sliver: SliverFixedExtentList.builder(itemExtent: widget.tall, itemCount: widget.count, itemBuilder: (_, i) => _line(i)),
      ),
      if (widget.last case final last?) SliverToBoxAdapter(child: last),
    ],
  );

  Widget _line(int i) {
    final l = widget.line(i), on = i == widget.at;
    return ExcludeFocus(
      child: Tap(
        onTap: l.onTap ?? () => widget.onGo(i),
        selected: on,
        color: on ? Ink.soft : null,
        hover: Ink.soft,
        radius: 14,
        tip: l.tip,
        padding: EdgeInsets.symmetric(horizontal: l.icon == null ? 20 : 14),
        child: Row(
          children: [
            if (l.icon case final icon?) ...[icon, const SizedBox(width: 12)],
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
                  ),
                  if (l.note.isNotEmpty && widget.tall > 50)
                    Text(
                      l.note,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Type.ui(size: 14, color: Ink.dim),
                    ),
                ],
              ),
            ),
            if (l.note.isNotEmpty && widget.tall <= 50) ...[const SizedBox(width: 10), Text(l.note, style: Type.ui(size: 14, color: Ink.dim))],
          ],
        ),
      ),
    );
  }
}
