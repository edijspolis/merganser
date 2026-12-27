import 'dart:math';

import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import 'code.dart';
import 'ink.dart';
import 'tap.dart';

bool isChanged(DiffLine l) => l.state == LineState.added || l.state == LineState.removed;

/// What goes next to each other when both versions are shown side by side, as places in the list of lines.
/// Two versions of the same line always share a row.
List<(int?, int?)> pairUp(List<DiffLine> lines) {
  final pairs = <(int?, int?)>[];
  for (var i = 0; i < lines.length;) {
    if (!isChanged(lines[i])) {
      pairs.add((i, i));
      i++;
      continue;
    }
    var a = i;
    while (i < lines.length && lines[i].state == LineState.removed) {
      i++;
    }
    var b = i;
    final aEnd = i;
    while (i < lines.length && lines[i].state == LineState.added) {
      i++;
    }
    void upTo(int x, int y) {
      while (a < x || b < y) {
        pairs.add((a < x ? a++ : null, b < y ? b++ : null));
      }
    }

    for (var x = a; x < aEnd; x++) {
      if (lines[x].mate == 0) continue;
      var y = b;
      while (y < i && lines[y].newNo != lines[x].mate) {
        y++;
      }
      // it can be among the lines that aren't sent
      if (y == i) continue;
      upTo(x, y);
      upTo(x + 1, y + 1);
    }
    upTo(aEnd, i);
  }
  return pairs;
}

/// A row with the old version on the left and the new one on the right.
class SplitRow extends StatelessWidget {
  const SplitRow(this.old, this.now, {super.key});
  final Widget old, now;

  @override
  Widget build(BuildContext context) => IntrinsicHeight(
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: old),
        Container(width: 1.5, color: Ink.hairline),
        Expanded(child: now),
      ],
    ),
  );
}

/// The colour behind a line.
Color lineTint(LineState s) => switch (s) {
  LineState.added => Ink.added,
  LineState.removed => Ink.removed,
  _ => Ink.paper.withValues(alpha: 0),
};

/// One side of a line that is shown next to the other. Long lines go on below.
class SplitHalf extends StatelessWidget {
  const SplitHalf({super.key, required this.line, required this.old, required this.digits, this.height = 32, this.taken = true, this.copied = true, this.onTap, this.onRightTap});

  /// Nothing when only the other side has something here.
  final DiffLine? line;

  /// It is part of the commit. Copied tells whether its text can be selected.
  final bool old, taken, copied;
  final int digits;
  final double height;
  final VoidCallback? onTap;
  final void Function(Offset at)? onRightTap;

  @override
  Widget build(BuildContext context) {
    final l = line;
    if (l == null) {
      return ColoredBox(
        color: Ink.blank,
        child: SizedBox(height: height),
      );
    }
    final style = Type.mono(14, height: height / 14), n = old ? l.oldNo : l.newNo;
    final text = Padding(
      padding: const EdgeInsets.only(right: 12),
      child: Text.rich(
        codeSpan(
          l,
          taken ? style : style.copyWith(decoration: TextDecoration.lineThrough, decorationColor: Ink.dim),
          marks: taken,
        ),
        textScaler: TextScaler.noScaling,
      ),
    );
    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectionOff(
          child: SizedBox(
            width: max(36, 8 + digits * 14 * codeWidth),
            child: Text(
              n == 0 ? '' : '$n',
              textAlign: TextAlign.right,
              style: style.copyWith(color: Ink.number),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(child: copied ? text : SelectionOff(child: text)),
        // see PlainDiffLine
        if (copied) SizedBox(width: 0, child: Text('\n', style: style, softWrap: false, maxLines: 1)),
      ],
    );
    if (onTap == null) return ColoredBox(color: lineTint(l.state), child: row);
    final sign = l.state == LineState.added ? Ink.plus : Ink.minus;
    return Tap(
      onTap: onTap,
      onRightTap: onRightTap,
      inset: true,
      radius: 0,
      color: taken ? lineTint(l.state) : null,
      hover: taken ? Color.lerp(lineTint(l.state), sign, .12) : Ink.soft,
      label: '${l.state == LineState.added ? 'Added' : 'Removed'}, ${taken ? 'included' : 'left out'}: ${l.text}',
      selected: taken,
      child: Opacity(opacity: taken ? 1 : .66, child: row),
    );
  }
}
