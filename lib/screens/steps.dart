import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../look/ink.dart';
import '../look/menu.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';

/// Lists what you did in the open repository, to take any of it back.
Future<void> showSteps(BuildContext context, Shell shell) => showPaper(context, label: 'Undo', width: 640, builder: (_) => _Steps(shell.desk!));

class _Steps extends StatefulWidget {
  const _Steps(this.desk);
  final Desk desk;

  @override
  State<_Steps> createState() => _StepsState();
}

class _StepsState extends State<_Steps> {
  static const _tall = 68.0;
  final _scroll = ScrollController();

  /// The step that Enter takes back. Until you pick one, the newest that can be.
  Step? _picked;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _back(Step s) {
    Navigator.of(context).pop();
    unawaited(widget.desk.takeBack(s, tell: true));
  }

  KeyEventResult _key(List<Step> free, Step? at, KeyEvent e) {
    if (e is KeyUpEvent || at == null) return KeyEventResult.ignored;
    final by = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowDown => 1,
      LogicalKeyboardKey.arrowUp => -1,
      _ => 0,
    };
    if (by != 0) {
      final next = free[(free.indexOf(at) + by).clamp(0, free.length - 1)];
      setState(() => _picked = next);
      final top = widget.desk.steps.indexOf(next) * _tall, room = _scroll.position.viewportDimension;
      if (top < _scroll.offset) _scroll.jumpTo(top);
      if (top + _tall > _scroll.offset + room) _scroll.jumpTo(top + _tall - room);
      return KeyEventResult.handled;
    }
    if (e is KeyDownEvent && (e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter)) {
      _back(at);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.desk,
    builder: (context, _) {
      final desk = widget.desk,
          all = desk.steps,
          free = [
            for (final s in all)
              if (desk.held(s) == null) s,
          ];
      final at = free.contains(_picked) ? _picked : free.firstOrNull;
      return Focus(
        autofocus: true,
        onKeyEvent: (_, e) => _key(free, at, e),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 24, 28, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Undo', style: Type.display(28, color: Ink.ink)),
                  const SizedBox(height: 4),
                  Text('What you did in ${desk.name} since you opened it. Enter takes the marked one back.', style: Type.ui(size: 15, color: Ink.dim)),
                ],
              ),
            ),
            Container(height: 1.5, color: Ink.hairline),
            Flexible(
              child: all.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(28, 22, 28, 28),
                      child: Text('There is nothing to undo yet.', style: Type.ui(color: Ink.dim)),
                    )
                  : ListView.builder(
                      controller: _scroll,
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 18),
                      itemExtent: _tall,
                      itemCount: all.length,
                      itemBuilder: (_, i) => _line(all[i], on: identical(all[i], at)),
                    ),
            ),
          ],
        ),
      );
    },
  );

  Widget _line(Step s, {required bool on}) {
    final why = widget.desk.held(s);
    return Container(
      decoration: BoxDecoration(color: on ? Ink.soft : null, borderRadius: BorderRadius.circular(16)),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.what,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(weight: FontWeight.w600, color: why == null ? Ink.ink : Ink.dim),
                ),
                Text(
                  why == null ? ago(s.time) : '${ago(s.time)}. $why',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(size: 14, color: Ink.dim),
                ),
              ],
            ),
          ),
          if (why == null) ...[
            const SizedBox(width: 16),
            // Enter belongs to the marked line
            ExcludeFocus(child: PaperButton('Undo', height: 40, onTap: () => _back(s))),
          ],
        ],
      ),
    );
  }
}
