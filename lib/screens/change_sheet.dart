import 'dart:math';

import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/code.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/tap.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'changes.dart';
import 'commit_sheet.dart';
import 'file_sheet.dart';
import 'pictures.dart';

/// What changed in the open file, where every changed line can be left out of the commit.
class ChangeSheet extends StatefulWidget {
  const ChangeSheet({super.key, required this.shell, required this.desk});
  final Shell shell;
  final Desk desk;

  @override
  State<ChangeSheet> createState() => _ChangeSheetState();
}

class _ChangeSheetState extends State<ChangeSheet> {
  final _scroll = ScrollController(), _sideways = Sideways();
  String? _shown;

  /// For every line its number among the changed ones, and the pairs for showing it side by side.
  DiffInfo? _diff;
  List<int> _count = const [];
  List<(int?, int?)> _pairs = const [];
  int _digits = 1;

  Desk get desk => widget.desk;

  @override
  void dispose() {
    _scroll.dispose();
    _sideways.dispose();
    super.dispose();
  }

  static bool _changed(DiffLine l) => l.state == LineState.added || l.state == LineState.removed;

  void _read(DiffInfo diff) {
    if (identical(diff, _diff)) return;
    _diff = diff;
    var n = 0, most = 0;
    _count = [for (final l in diff.lines) _changed(l) ? n++ : -1];
    final lines = diff.lines, pairs = <(int?, int?)>[];
    for (var i = 0; i < lines.length;) {
      most = max(most, max(lines[i].oldNo, lines[i].newNo));
      if (!_changed(lines[i])) {
        pairs.add((i, i));
        i++;
        continue;
      }
      final gone = <int>[], came = <int>[];
      while (i < lines.length && lines[i].state == LineState.removed) {
        gone.add(i++);
      }
      while (i < lines.length && lines[i].state == LineState.added) {
        came.add(i++);
      }
      for (var k = 0; k < max(gone.length, came.length); k++) {
        pairs.add((k < gone.length ? gone[k] : null, k < came.length ? came[k] : null));
      }
    }
    _pairs = pairs;
    _digits = '$most'.length;
  }

  /// Whether single lines of it can be taken back. A deleted file only comes back whole.
  static bool _canTake(ChangeInfo c) => const [FileState.new_, FileState.edited, FileState.renamed].contains(c.file.state);

  /// What can be done to the changed line `at`, and to those around it.
  void _menu(ChangeInfo change, DiffInfo diff, int at, Offset where) {
    if (desk.busy != null) return;
    final lines = diff.lines, ticks = desk.ticksOf(change), added = lines[at].state == LineState.added;
    var first = at, last = at;
    while (first > 0 && _changed(lines[first - 1])) {
      first--;
    }
    while (last < lines.length - 1 && _changed(lines[last + 1])) {
      last++;
    }
    final around = last - first + 1, out = ticks.on ? ticks.out.length : 0;
    // all of a new file is the file itself, and there is a button for that
    final all = change.file.state == FileState.new_ && around == ticks.lines.length;
    showPaperMenu(context, at: where, [
      if (_canTake(change)) ...[
        MenuEntry(added ? 'Throw this line away' : 'Bring this line back', note: 'You can undo this', onTap: () => desk.discardLines(change, diff, [_count[at]])),
        if (around > 1 && !all)
          MenuEntry('Throw away this change', note: 'The $around lines here go back to how they were', onTap: () => desk.discardLines(change, diff, [for (var i = first; i <= last; i++) _count[i]])),
        if (out > 1) MenuEntry('Throw away all you left out', note: plural(out, 'line'), onTap: () => desk.discardLines(change, diff, ticks.out.toList())),
      ],
      MenuEntry(ticks.takes(_count[at]) ? 'Leave this line out' : 'Take this line in', note: 'Of the next commit', onTap: () => desk.flipLine(_count[at])),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    if (desk.changes == null) return const SizedBox();
    final change = desk.opened;
    if (change == null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(40, 96, 40, 0),
        child: Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Text(desk.clashes.isEmpty ? 'Edit a file and it shows up here' : 'Settle the conflicts and the result shows up here', style: Type.display(40, color: Ink.dim)),
          ),
        ),
      );
    }
    final diff = desk.changeDiff?.path == change.file.path ? desk.changeDiff : null;
    if (_shown != change.file.path) {
      _shown = change.file.path;
      _sideways.to(0);
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }
    if (diff != null) _read(diff);
    final split = widget.shell.settings.sideBySide;
    return SidewaysArea(
      sideways: _sideways,
      on: diff?.note == null,
      child: CustomScrollView(
        controller: _scroll,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(40, 96, 40, 26),
            sliver: SliverToBoxAdapter(child: _about(context, change, diff, split)),
          ),
          const SliverPadding(
            padding: EdgeInsets.only(bottom: 6),
            sliver: SliverToBoxAdapter(
              child: SizedBox(height: 1.5, child: ColoredBox(color: Ink.hairline)),
            ),
          ),
          if (diff != null) ..._lines(change, diff, split),
          const SliverPadding(padding: EdgeInsets.only(bottom: 40)),
        ],
      ),
    );
  }

  Widget _about(BuildContext context, ChangeInfo change, DiffInfo? diff, bool split) {
    final f = change.file, ticks = desk.ticksOf(change), all = diff == null || diff.note != null ? 0 : ticks.lines.length;
    final kept = !ticks.on ? 0 : all - ticks.out.length;
    final says = diff == null
        ? ''
        : diff.hidden > 0
        ? '${plural(f.added + f.removed, 'changed line')}. Click a line to leave it out${_canTake(change) ? ', right-click to throw it away' : ''}.'
        : all == 0
        ? (ticks.on ? 'It goes into the commit as it is.' : 'It stays out of the commit.')
        : '${grouped(kept)} of ${plural(all, 'changed line')} included. Click a line to leave it out${_canTake(change) ? ', right-click to throw it away' : ''}.';
    return Wrap(
      spacing: 24,
      runSpacing: 16,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.end,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Tip(
                f.path,
                child: Text(baseName(f.path), style: Type.display(headingSize(context), color: Ink.ink)),
              ),
              const SizedBox(height: 10),
              Text(says, style: Type.ui(color: Ink.dim)),
            ],
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (hasStory(f)) ...[
              QuietButton('History', tip: 'The commits that changed this file', height: 44, onTap: () => showChanged(context, widget.shell, f)),
              if (f.state != FileState.submodule) QuietButton('Blame', tip: 'Who last changed each line', height: 44, onTap: () => showChanged(context, widget.shell, f, blame: true)),
            ],
            if (ticks.partly && diff != null && _canTake(change))
              Tap(
                onTap: desk.busy != null ? null : () => desk.discardLines(change, diff, ticks.out.toList()),
                hover: Ink.soft,
                height: 44,
                center: true,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                tip: 'You can undo this',
                child: Text(
                  'Throw away the ${plural(ticks.out.length, 'line')} left out',
                  style: Type.ui(weight: FontWeight.w600, color: Ink.minus),
                ),
              ),
            if (canDiscard(f))
              Tap(
                onTap: desk.busy != null ? null : () => desk.discard([change]),
                hover: Ink.soft,
                height: 44,
                center: true,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                tip: 'You can undo this',
                child: Text(
                  discardWord(f),
                  style: Type.ui(weight: FontWeight.w600, color: Ink.minus),
                ),
              ),
            if (diff?.note == null)
              Semantics(
                container: true,
                explicitChildNodes: true,
                label: 'Diff layout',
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(color: Ink.soft, borderRadius: BorderRadius.circular(16)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [_way('Unified', !split, false), _way('Side by side', split, true)]),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _way(String text, bool on, bool split) => Tap(
    onTap: () => setState(() {
      widget.shell.settings
        ..sideBySide = split
        ..save();
    }),
    selected: on,
    color: on ? const Color(0xffffffff) : null,
    radius: 13,
    height: 44,
    center: true,
    padding: const EdgeInsets.symmetric(horizontal: 18),
    child: Text(
      text,
      style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
    ),
  );

  List<Widget> _lines(ChangeInfo change, DiffInfo diff, bool split) {
    if (diff.note case final note?) {
      return [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(40, 14, 40, 0),
          sliver: SliverToBoxAdapter(
            child: diff.picture
                ? PictureDiff(
                    diff: diff,
                    load: () => desk.session.changePictures(file: change.file),
                  )
                : Text(note, style: Type.ui(color: Ink.dim)),
          ),
        ),
      ];
    }
    final ticks = desk.ticksOf(change), lines = diff.lines;
    bool taken(int i) => _count[i] < 0 || ticks.takes(_count[i]);
    return [
      if (split)
        SliverList.builder(
          itemCount: _pairs.length,
          itemBuilder: (_, i) {
            final (a, b) = _pairs[i];
            if (a != null && lines[a].state == LineState.gap) return SizedBox(height: 32, child: GapLine(lines[a].text, height: 32, indent: 48));
            Widget half(int? n, bool old) => _Half(
              line: n == null ? null : lines[n],
              old: old,
              digits: _digits,
              taken: n == null || taken(n),
              onTap: n == null || _count[n] < 0 ? null : () => desk.flipLine(_count[n]),
              onRightTap: n == null ? null : (at) => _menu(change, diff, n, at),
            );
            return IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: half(a, true)),
                  Container(width: 1.5, color: Ink.hairline),
                  Expanded(child: half(b, false)),
                ],
              ),
            );
          },
        )
      else
        SliverLayoutBuilder(
          builder: (_, box) {
            _sideways.room(diff.widest * 16 * codeWidth + 32, box.crossAxisExtent - _TickLine.numbers(_digits));
            return SliverFixedExtentList.builder(
              itemExtent: _TickLine.height,
              itemCount: lines.length,
              itemBuilder: (_, i) => _TickLine(
                lines[i],
                sideways: _sideways,
                digits: _digits,
                taken: taken(i),
                onTap: _count[i] < 0 ? null : () => desk.flipLine(_count[i]),
                onRightTap: (at) => _menu(change, diff, i, at),
              ),
            );
          },
        ),
      if (diff.hidden > 0) SliverToBoxAdapter(child: RestButton(diff.hidden, () => desk.showChange(diff.path, all: true))),
    ];
  }
}

Color _tint(LineState s, bool taken) => !taken
    ? const Color(0x00f6f8f4)
    : switch (s) {
        LineState.added => Ink.added,
        LineState.removed => Ink.removed,
        _ => const Color(0x00f6f8f4),
      };

/// A line of a unified diff with a box to tick.
class _TickLine extends StatelessWidget {
  const _TickLine(this.line, {required this.sideways, required this.digits, required this.taken, required this.onTap, required this.onRightTap});
  final DiffLine line;
  final Sideways sideways;
  final int digits;
  final bool taken;
  final VoidCallback? onTap;
  final void Function(Offset at) onRightTap;

  static const height = 35.0;
  static double _number(int digits) => max(28.0, digits * 16 * codeWidth);
  static double numbers(int digits) => 46 + (_number(digits) + 14) * 2 + 6 + 20;

  @override
  Widget build(BuildContext context) {
    if (line.state == LineState.gap) return GapLine(line.text, height: height, indent: numbers(digits));
    final added = line.state == LineState.added, sign = added ? Ink.plus : Ink.minus;
    final style = Type.mono(16, height: height / 16), number = style.copyWith(color: Ink.number);
    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 46,
          child: onTap == null
              ? null
              : Align(
                  alignment: Alignment.centerRight,
                  child: Container(
                    width: 16,
                    height: 16,
                    decoration: BoxDecoration(
                      color: taken ? sign : null,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: sign, width: 2),
                    ),
                  ),
                ),
        ),
        SizedBox(
          width: _number(digits) + 14,
          child: Text(line.oldNo == 0 ? '' : '${line.oldNo}', textAlign: TextAlign.right, style: number),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 6, right: 14),
          child: SizedBox(
            width: _number(digits),
            child: Text(line.newNo == 0 ? '' : '${line.newNo}', textAlign: TextAlign.right, style: number),
          ),
        ),
        SizedBox(
          width: 20,
          child: onTap == null
              ? null
              : Text(
                  added ? '+' : '-',
                  style: Type.mono(16, height: height / 16, weight: FontWeight.w600, color: sign),
                ),
        ),
        Expanded(
          child: SidewaysLine(
            sideways: sideways,
            child: Text.rich(
              codeSpan(line, taken ? style : style.copyWith(decoration: TextDecoration.lineThrough, decorationColor: Ink.dim)),
              softWrap: false,
              maxLines: 1,
              textScaler: TextScaler.noScaling,
            ),
          ),
        ),
      ],
    );
    if (onTap == null) return row;
    return Tap(
      onTap: onTap,
      onRightTap: onRightTap,
      inset: true,
      radius: 0,
      color: _tint(line.state, taken),
      hover: taken ? Color.lerp(_tint(line.state, true), sign, .12) : Ink.soft,
      label: '${added ? 'Added' : 'Removed'}, ${taken ? 'included' : 'left out'}: ${line.text}',
      selected: taken,
      child: Opacity(opacity: taken ? 1 : .66, child: row),
    );
  }
}

/// One side of a line that is shown next to the other.
class _Half extends StatelessWidget {
  const _Half({required this.line, required this.old, required this.digits, required this.taken, required this.onTap, required this.onRightTap});
  final DiffLine? line;
  final bool old, taken;
  final int digits;
  final VoidCallback? onTap;
  final void Function(Offset at)? onRightTap;

  @override
  Widget build(BuildContext context) {
    final l = line;
    if (l == null) return const ColoredBox(color: Ink.blank, child: SizedBox(height: 32));
    final style = Type.mono(14, height: 32 / 14), n = old ? l.oldNo : l.newNo;
    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: max(36, 8 + digits * 14 * codeWidth),
          child: Text(
            n == 0 ? '' : '$n',
            textAlign: TextAlign.right,
            style: style.copyWith(color: Ink.number),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Text.rich(
              codeSpan(l, taken ? style : style.copyWith(decoration: TextDecoration.lineThrough, decorationColor: Ink.dim)),
              textScaler: TextScaler.noScaling,
            ),
          ),
        ),
      ],
    );
    if (onTap == null) return row;
    final sign = l.state == LineState.added ? Ink.plus : Ink.minus;
    return Tap(
      onTap: onTap,
      onRightTap: onRightTap,
      inset: true,
      radius: 0,
      color: _tint(l.state, taken),
      hover: taken ? Color.lerp(_tint(l.state, true), sign, .12) : Ink.soft,
      label: '${l.state == LineState.added ? 'Added' : 'Removed'}, ${taken ? 'included' : 'left out'}: ${l.text}',
      selected: taken,
      child: Opacity(opacity: taken ? 1 : .66, child: row),
    );
  }
}
