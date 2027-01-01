import 'dart:math';

import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/code.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/split.dart';
import '../look/tap.dart';
import '../look/writable.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'changes.dart';
import 'parts.dart';
import 'commit_sheet.dart';
import 'file_sheet.dart';
import 'notes.dart';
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
  final _pick = Picking();

  Desk get desk => widget.desk;

  @override
  void dispose() {
    _scroll.dispose();
    _sideways.dispose();
    _pick.dispose();
    super.dispose();
  }

  void _read(DiffInfo diff) {
    if (identical(diff, _diff)) return;
    _diff = diff;
    _pick.follow(diff.lines);
    var n = 0, most = 0;
    _count = [for (final l in diff.lines) isChanged(l) ? n++ : -1];
    for (final l in diff.lines) {
      most = max(most, max(l.oldNo, l.newNo));
    }
    _pairs = pairUp(diff.lines);
    _digits = '$most'.length;
  }

  /// Whether single lines of it can be taken back. A deleted file only comes back whole.
  static bool _canTake(ChangeInfo c) => const [FileState.new_, FileState.edited, FileState.renamed].contains(c.file.state);

  /// What can be done to the changed line `at`, and to those around it.
  void _menu(ChangeInfo change, DiffInfo diff, int at, Offset where) {
    if (desk.busy != null) return;
    final lines = diff.lines, ticks = desk.ticksOf(change), added = lines[at].state == LineState.added;
    var first = at, last = at;
    while (first > 0 && isChanged(lines[first - 1])) {
      first--;
    }
    while (last < lines.length - 1 && isChanged(lines[last + 1])) {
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
      MenuEntry('Write a note for Claude', note: 'About this line', onTap: () => widget.shell.askNote(diff, [lines[at]])),
      if (around > 1) MenuEntry('Write a note on this change', note: 'About the $around lines here', onTap: () => widget.shell.askNote(diff, lines.sublist(first, last + 1))),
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
    final split = widget.shell.settings.sideBySide, loose = desk.changeLoose?.path == change.file.path ? desk.changeLoose : null;
    return SidewaysArea(
      sideways: _sideways,
      on: !split && (loose ?? diff)?.note == null,
      child: CustomScrollView(
        controller: _scroll,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(40, 96, 40, 26),
            sliver: SliverToBoxAdapter(child: _about(context, change, diff, split, loose: loose != null)),
          ),
          SliverPadding(
            padding: EdgeInsets.only(bottom: 6),
            sliver: SliverToBoxAdapter(
              child: SizedBox(height: 1.5, child: ColoredBox(color: Ink.hairline)),
            ),
          ),
          if (loose != null && diff != null && diff.note == null)
            DiffLines(
              diff: loose,
              sideways: _sideways,
              split: split,
              onAll: () => desk.showChange(diff.path, all: true),
              pictures: () => desk.session.changePictures(file: change.file),
              notes: notesOn(widget.shell, loose),
            )
          else if (diff != null)
            ..._lines(change, diff, split),
          const SliverPadding(padding: EdgeInsets.only(bottom: 40)),
        ],
      ),
    );
  }

  Widget _about(BuildContext context, ChangeInfo change, DiffInfo? diff, bool split, {required bool loose}) {
    final f = change.file, ticks = desk.ticksOf(change), all = diff == null || diff.note != null ? 0 : ticks.lines.length;
    final kept = !ticks.on ? 0 : all - ticks.out.length;
    final says = diff == null
        ? ''
        : loose && all > 0
        ? '${grouped(kept)} of ${plural(all, 'changed line')} included. To pick single lines, stop ignoring spaces.'
        : diff.hidden > 0
        ? '${plural(f.added + f.removed, 'changed line')}. Click a line to leave it out${_canTake(change) ? ', right-click for more' : ''}.'
        : all == 0
        ? (ticks.on ? 'It goes into the commit as it is.' : 'It stays out of the commit.')
        : '${grouped(kept)} of ${plural(all, 'changed line')} included. Click a line to leave it out${_canTake(change) ? ', right-click for more' : ''}.';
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
            if (f.state != FileState.deleted && f.state != FileState.submodule) QuietButton('Edit', tip: 'In your editor', height: 44, onTap: () => widget.shell.edit(f.path)),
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
              Tap(
                onTap: () => widget.shell.showDiffs(ignoreSpaces: !loose),
                selected: loose,
                color: loose ? Ink.soft : null,
                hover: Ink.soft,
                line: loose ? Ink.plus : null,
                height: 44,
                center: true,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                tip: 'Lines that differ only in spaces count as the same',
                child: Text(
                  'Ignore spaces',
                  style: Type.ui(weight: FontWeight.w600, color: Ink.plus),
                ),
              ),
            if (diff?.note == null)
              Semantics(
                container: true,
                explicitChildNodes: true,
                label: 'Diff layout',
                child: Choices(
                  const {false: 'Unified', true: 'Side by side'},
                  value: split,
                  onPick: (v) => widget.shell.showDiffs(sideBySide: v),
                ),
              ),
          ],
        ),
      ],
    );
  }

  List<Widget> _lines(ChangeInfo change, DiffInfo diff, bool split) {
    if (diff.note != null) {
      return [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(40, 14, 40, 0),
          sliver: SliverToBoxAdapter(
            child: diff.picture
                ? PictureDiff(
                    diff: diff,
                    load: () => desk.session.changePictures(file: change.file),
                  )
                : change.file.state == FileState.submodule
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      DiffNote(diff),
                      const SizedBox(height: 18),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          PaperButton('Open it', onTap: () => openPart(widget.shell, change.file.path)),
                          if (desk.parts.where((p) => p.path == change.file.path && p.at != p.wanted).firstOrNull case final part?)
                            PaperButton('Move it to the commit that belongs here', onTap: desk.busy != null ? null : () => desk.updateParts([part])),
                        ],
                      ),
                    ],
                  )
                : DiffNote(diff),
          ),
        ),
      ];
    }
    final ticks = desk.ticksOf(change), lines = diff.lines;
    bool taken(int i) => _count[i] < 0 || ticks.takes(_count[i]);
    final notes = notesOn(widget.shell, diff), under = notes.all.isEmpty ? const <int, List<Widget>>{} : notes.sort(lines);
    Widget pairs(int from, int to) => SliverList.builder(
      itemCount: to - from,
      itemBuilder: (_, i) {
        final (a, b) = _pairs[from + i];
        if (a != null && lines[a].state == LineState.gap) return SizedBox(height: 32, child: GapLine(lines[a].text, height: 32, indent: 48));
        Widget half(int? n, bool old) {
          final it = SplitHalf(
            line: n == null ? null : lines[n],
            old: old,
            digits: _digits,
            taken: n == null || taken(n),
            onTap: n == null || _count[n] < 0 ? null : () => desk.flipLine(_count[n]),
            onRightTap: n == null ? null : (at) => _menu(change, diff, n, at),
          );
          // a click on a changed line is for its tick, so that has the note in its menu
          return n == null ? it : Writable(line: lines[n], at: n, now: !old, pick: _pick, width: 36, height: 32, plus: _count[n] < 0, onLines: notes.onLines, child: it);
        }

        return SplitRow(half(a, true), half(b, false));
      },
    );
    return [
      if (split)
        ...rowsWith(_pairs, under, pairs)
      else
        SliverLayoutBuilder(
          builder: (_, box) {
            _sideways.room(diff.widest * 16 * codeWidth + 32, box.crossAxisExtent - TickLine.numbers(_digits));
            Widget some(int from, int to) => SliverFixedExtentList.builder(
              itemExtent: TickLine.height,
              itemCount: to - from,
              itemBuilder: (_, n) {
                final i = from + n;
                return Writable(
                  line: lines[i],
                  at: i,
                  pick: _pick,
                  width: 28,
                  height: TickLine.height,
                  onLines: notes.onLines,
                  child: TickLine(
                    lines[i],
                    sideways: _sideways,
                    digits: _digits,
                    taken: taken(i),
                    onTap: _count[i] < 0 ? null : () => desk.flipLine(_count[i]),
                    onRightTap: (at) => _menu(change, diff, i, at),
                  ),
                );
              },
            );
            return SliverMainAxisGroup(slivers: rowsWith([for (var i = 0; i < lines.length; i++) (i, null)], under, some));
          },
        ),
      if (diff.hidden > 0) SliverToBoxAdapter(child: RestButton(diff.hidden, () => desk.showChange(diff.path, all: true))),
    ];
  }
}

/// A line of a unified diff with a box to tick.
class TickLine extends StatelessWidget {
  const TickLine(this.line, {super.key, required this.sideways, required this.digits, required this.taken, required this.onTap, required this.onRightTap});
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
              codeSpan(
                line,
                taken ? style : style.copyWith(decoration: TextDecoration.lineThrough, decorationColor: Ink.dim),
                marks: taken,
              ),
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
      color: taken ? lineTint(line.state) : null,
      hover: taken ? Color.lerp(lineTint(line.state), sign, .12) : Ink.soft,
      label: '${added ? 'Added' : 'Removed'}, ${taken ? 'included' : 'left out'}: ${line.text}',
      selected: taken,
      child: Opacity(opacity: taken ? 1 : .66, child: row),
    );
  }
}
