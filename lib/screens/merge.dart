import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Ink;

import '../engine/api/types.dart';
import '../look/code.dart';
import '../look/ink.dart';
import '../look/motion.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import '../model/writing.dart';
import 'changes.dart';
import 'commit_sheet.dart';

/// Lets the ribbons on the water find the lines they pour into on the paper.
class MergeKeys {
  final top = GlobalKey();
  final scroll = ScrollController();

  /// How far below [top] the middle of each side's lines is.
  double ours = 0, theirs = 0;

  /// The same on the screen.
  double? screenY(bool theirs) {
    final box = top.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return null;
    return box.localToGlobal(Offset(0, theirs ? this.theirs : ours)).dy;
  }
}

/// The colour a branch has in the river.
Color _laneOf(Desk desk, String name, {required bool theirs}) {
  final b = desk.state.branches.where((b) => b.name == name).firstOrNull;
  if (b != null) return Ink.lane(b.color);
  final other = desk.here?.color ?? 1;
  return theirs ? Ink.lane(other == 0 ? 1 : 0) : Ink.lane(other);
}

/// The paper behind lines that come from a side.
Color _tintOf(Color lane) => lane == Ink.foam ? Ink.theirTint : (lane == Ink.accent ? Ink.ourTint : Color.lerp(Ink.paper, lane, .3)!);

/// Where two sides changed the same thing, and you pick what stays.
class MergeScreen extends StatefulWidget {
  const MergeScreen({super.key, required this.desk, required this.keys});
  final Desk desk;
  final MergeKeys keys;

  @override
  State<MergeScreen> createState() => _MergeScreenState();
}

class _MergeScreenState extends State<MergeScreen> {
  static const _button = 58.0;

  Desk get desk => widget.desk;
  MergeKeys get keys => widget.keys;

  @override
  void initState() {
    super.initState();
    // before the arrows would move the focus from button to button
    FocusManager.instance.addEarlyKeyEventHandler(_key);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_key);
    super.dispose();
  }

  /// The sides lie one above the other, and so do the keys that take them.
  KeyEventResult _key(KeyEvent e) {
    final held = HardwareKeyboard.instance, focus = FocusManager.instance.primaryFocus;
    if (e is! KeyDownEvent || !mounted || ModalRoute.of(context)?.isCurrent != true) return KeyEventResult.ignored;
    if (held.isControlPressed || held.isMetaPressed || held.isAltPressed || held.isShiftPressed) return KeyEventResult.ignored;
    // in a field, they are for the text
    if (focus?.context?.findAncestorStateOfType<EditableTextState>() != null) return KeyEventResult.ignored;
    final d = desk.decision, lines = d?.file.kind == DecisionKind.lines;
    final VoidCallback? act = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowUp when d != null => () => desk.decide(Side.ours),
      LogicalKeyboardKey.arrowDown when d != null => () => desk.decide(Side.theirs),
      LogicalKeyboardKey.keyB when lines => () => desk.decide(Side.both),
      LogicalKeyboardKey.keyE when lines => () => desk.writeDecision(d!),
      LogicalKeyboardKey.arrowLeft => () => desk.stepSpot(-1),
      LogicalKeyboardKey.arrowRight => () => desk.stepSpot(1),
      // a button that you went to with Tab is what Enter presses
      LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when focus == null || focus is FocusScopeNode => desk.goOn,
      _ => null,
    };
    if (act == null) return KeyEventResult.ignored;
    if (desk.busy == null) act();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final clash = desk.clash;
    if (clash == null) return const SizedBox();
    final d = desk.decision, us = clash.ours, them = clash.theirs, title = titleSize(context);
    final head = switch (desk.state.underway) {
      Underway.merge => 'Merging $them into $us',
      Underway.cherryPick => 'Cherry-picking $them onto $us',
      Underway.squash => 'Merging $them into $us as one commit',
      Underway.revert => 'Reverting $them on $us',
      Underway.rebase => 'Moving $them onto $us',
      Underway.cleanUp => 'Cleaning up your commits',
      _ => 'Putting $them back',
    };
    final file = d == null ? '' : baseName(d.file.path);
    final says = d == null
        ? 'Every file is settled. Finish it to go on.'
        : desk.ownOf(d) != null
        ? 'You wrote these lines of $file yourself.'
        : switch (d.file.kind) {
            DecisionKind.weDeleted => '$us deleted $file, and $them changed it. Pick what stays.',
            DecisionKind.theyDeleted => '$them deleted $file, and $us changed it. Pick what stays.',
            DecisionKind.whole => 'Both changed $file, and it can\'t be mixed. Pick one.',
            _ => 'Both changed the same lines of $file. Pick what stays.',
          };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) => SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: box.maxHeight),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 0, 0),
                  child: _Fill(
                    height: box.maxHeight - 14,
                    least: d == null ? 0 : 2 * 168 + 14,
                    top: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 20),
                          child: Text(head, maxLines: 3, overflow: TextOverflow.ellipsis, style: Type.display(title)),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 10, right: 20, bottom: 20),
                          child: Text(desk.state.underway == Underway.cleanUp ? says[0].toUpperCase() + says.substring(1) : says, style: Type.ui(color: Ink.calm)),
                        ),
                        if (d != null) Padding(padding: const EdgeInsets.only(right: 20, bottom: 20), child: _Steps(desk)),
                      ],
                    ),
                    body: d == null ? const SizedBox() : _Pair(desk: desk, clash: clash, decision: d, keys: keys),
                  ),
                ),
              ),
            ),
          ),
        ),
        _buttons(d),
      ],
    );
  }

  Widget _buttons(Decision? d) {
    final word = underwayWord(desk.state.underway), busy = desk.busy != null, left = desk.undecided;
    final (text, tap) = desk.writing != null
        ? ('Done writing', desk.doneWriting)
        : left == 0
        ? ('Finish the $word', desk.finish as VoidCallback)
        : (d != null && desk.settled(d) ? ('Next decision', desk.nextDecision) : ('Pick a side', null));
    final both = d?.file.kind == DecisionKind.lines, picked = d?.side == Side.both;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 26),
      child: Row(
        spacing: 10,
        children: [
          Expanded(
            flex: 5,
            child: MainButton(text, height: _button, onTap: busy ? null : tap),
          ),
          if (both)
            Expanded(
              flex: 3,
              child: Tap(
                onTap: () => desk.decide(Side.both),
                selected: picked,
                radius: 18,
                line: Ink.foam,
                lineWidth: picked ? 4 : 1.5,
                hover: const Color(0x1496d7c6),
                height: _button,
                center: true,
                tip: 'Upper lines first (B)',
                child: Text('Keep both', style: Type.ui(weight: FontWeight.w600)),
              ),
            ),
          if (desk.state.underway != null)
            Expanded(
              flex: 3,
              child: Tap(
                onTap: busy ? null : desk.cancelMerge,
                radius: 18,
                hover: const Color(0x1496d7c6),
                height: _button,
                center: true,
                child: Text(
                  'Cancel $word',
                  textAlign: TextAlign.center,
                  style: Type.ui(weight: FontWeight.w600, color: Ink.calm, height: 1.2),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Gives the second part whatever room the first one leaves, but never less than it needs.
class _Fill extends MultiChildRenderObjectWidget {
  _Fill({required this.height, required this.least, required Widget top, required Widget body}) : super(children: [top, body]);
  final double height, least;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderFill(height, least);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) => (renderObject as _RenderFill).set(height, least);
}

class _FillData extends ContainerBoxParentData<RenderBox> {}

class _RenderFill extends RenderBox with ContainerRenderObjectMixin<RenderBox, _FillData>, RenderBoxContainerDefaultsMixin<RenderBox, _FillData> {
  _RenderFill(this._height, this._least);
  double _height, _least;

  void set(double height, double least) {
    if (height == _height && least == _least) return;
    _height = height;
    _least = least;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _FillData) child.parentData = _FillData();
  }

  @override
  void performLayout() {
    final top = firstChild!, body = lastChild!, w = constraints.maxWidth;
    top.layout(BoxConstraints.tightFor(width: w), parentUsesSize: true);
    final rest = max(_least, _height - top.size.height);
    body.layout(BoxConstraints.tightFor(width: w, height: rest));
    (body.parentData! as _FillData).offset = Offset(0, top.size.height);
    size = constraints.constrain(Size(w, top.size.height + rest));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) => defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) => defaultPaint(context, offset);
}

/// Which decision you're at: a button for each while they fit, arrows when there are many.
class _Steps extends StatelessWidget {
  const _Steps(this.desk);
  final Desk desk;

  @override
  Widget build(BuildContext context) {
    final all = desk.decisions, at = desk.spot;
    String name(int i) => 'Decision ${i + 1}${desk.settled(all[i]) ? ', settled' : ''}';
    if (all.length <= 3) {
      return Row(
        spacing: 8,
        children: [
          for (var i = 0; i < all.length; i++)
            Expanded(
              child: Tap(
                onTap: () => desk.goToSpot(i),
                selected: i == at,
                color: i == at ? Ink.foam : Ink.pill,
                height: 48,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    name(i),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Type.ui(weight: FontWeight.w600, color: i == at ? Ink.night : Ink.foam),
                  ),
                ),
              ),
            ),
        ],
      );
    }
    Widget arrow(String label, int to, int turns) => Tap(
      onTap: () => desk.goToSpot((to + all.length) % all.length),
      label: label,
      tip: '$label (${to < at ? '←' : '→'})',
      color: Ink.pill,
      height: 48,
      child: SizedBox(
        width: 48,
        child: Center(
          child: RotatedBox(quarterTurns: turns, child: const MarkIcon(Mark.chevron)),
        ),
      ),
    );
    final done = all.length - desk.undecided;
    return Row(
      spacing: 8,
      children: [
        arrow('The decision before', at - 1, 1),
        Expanded(
          child: Container(
            height: 48,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: Ink.foam, borderRadius: BorderRadius.circular(14)),
            child: Text(
              'Decision ${at + 1} of ${all.length}, $done settled',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Type.ui(weight: FontWeight.w600, color: Ink.night),
            ),
          ),
        ),
        arrow('The next decision', at + 1, 3),
      ],
    );
  }
}

/// The two sides as cards, each with a ribbon to where its lines would go.
class _Pair extends StatelessWidget {
  const _Pair({required this.desk, required this.clash, required this.decision, required this.keys});
  final Desk desk;
  final ClashInfo clash;
  final Decision decision;
  final MergeKeys keys;

  @override
  Widget build(BuildContext context) {
    final d = decision, motion = MotionScope.of(context);
    final ours = _laneOf(desk, clash.ours, theirs: false), theirs = _laneOf(desk, clash.theirs, theirs: true);
    var n = 0;
    ClashPart? part;
    for (final p in d.file.parts) {
      if (p.spot && n++ == d.spot) part = p;
    }
    Widget card(bool them) {
      final on = d.side == Side.both || d.side == (them ? Side.theirs : Side.ours);
      return _Card(
        name: them ? clash.theirs : clash.ours,
        them: them,
        rebase: desk.state.underway == Underway.rebase,
        tidy: desk.state.underway == Underway.cleanUp,
        color: them ? theirs : ours,
        kind: d.file.kind,
        lines: (them ? part?.theirs : part?.ours) ?? const [],
        who: them ? d.theirs : d.ours,
        on: on,
        onTap: () => desk.decide(them ? Side.theirs : Side.ours),
      );
    }

    final box = GlobalObjectKey(keys);
    return CustomPaint(
      key: box,
      painter: _Ribbons(
        motion: motion,
        scroll: keys.scroll,
        side: d.side,
        ours: ours,
        theirs: theirs,
        aim: (them) {
          final y = keys.screenY(them), here = box.currentContext?.findRenderObject() as RenderBox?;
          return y == null || here == null ? null : here.globalToLocal(Offset(0, y)).dy;
        },
      ),
      child: Padding(
        padding: const EdgeInsets.only(right: 116),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 14,
          children: [
            Expanded(child: card(false)),
            Expanded(child: card(true)),
          ],
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({
    required this.name,
    required this.them,
    required this.rebase,
    required this.tidy,
    required this.color,
    required this.kind,
    required this.lines,
    required this.who,
    required this.on,
    required this.onTap,
  });
  final String name;
  final bool them, rebase, tidy, on;
  final Color color;
  final DecisionKind kind;
  final List<DiffLine> lines;
  final WhoSaid? who;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final short = MediaQuery.sizeOf(context).height <= 820;
    final gone = kind == (them ? DecisionKind.theyDeleted : DecisionKind.weDeleted);
    final kept = kind == (them ? DecisionKind.weDeleted : DecisionKind.theyDeleted);
    final says = gone
        ? 'Delete the file'
        : kept
        ? 'Keep it, as changed here'
        : who?.summary ?? (kind == DecisionKind.whole ? 'Take this one' : '');
    final label = tidy
        ? '${name[0].toUpperCase()}${name.substring(1)}'
        : rebase
        ? (them ? 'Being moved, $name' : 'Already there, $name')
        : '${them ? 'Theirs' : 'Yours'}, $name';
    return Tap(
      onTap: onTap,
      selected: on,
      label: '$label. $says. ${lines.map((l) => l.text).join('\n')}',
      color: Ink.card,
      radius: 24,
      line: on ? color : const Color(0x00000000),
      lineWidth: 4,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            spacing: 9,
            children: [
              Container(
                width: 10,
                height: 20,
                decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(5)),
              ),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(weight: FontWeight.w600, color: color),
                ),
              ),
              Container(
                width: 26,
                height: 26,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Ink.fieldLine, width: 1.5),
                ),
                child: Text(
                  them ? '↓' : '↑',
                  textScaler: TextScaler.noScaling,
                  style: Type.mono(14, height: 1, color: Ink.mist),
                ),
              ),
            ],
          ),
          if (says.isNotEmpty) ...[const SizedBox(height: 10), Text(says, maxLines: 2, overflow: TextOverflow.ellipsis, style: Type.display(short ? 24 : 30, height: 1.1))],
          if (kind == DecisionKind.lines) ...[
            const SizedBox(height: 10),
            Flexible(
              child: lines.isEmpty
                  ? Text('These lines are gone here', style: Type.ui(size: 15, color: Ink.mist))
                  : SingleChildScrollView(
                      child: Text(
                        _plain(lines),
                        textScaler: TextScaler.noScaling,
                        style: Type.mono(15, height: 1.5, color: Ink.foam),
                      ),
                    ),
            ),
          ],
          if (who case final w? when !short) ...[
            const SizedBox(height: 10),
            Text(
              '${w.you ? 'You' : w.who}, ${ago(w.time)}${gone || kept ? ', in "${w.summary}"' : ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Type.ui(size: 15, color: Ink.mist),
            ),
          ],
        ],
      ),
    );
  }

  /// The code without the space all of its lines start with.
  static String _plain(List<DiffLine> lines) {
    final texts = lines.map((l) => l.text).toList();
    final indent = texts.where((t) => t.trim().isNotEmpty).fold<int?>(null, (n, t) => min(n ?? 999, t.length - t.trimLeft().length)) ?? 0;
    return texts.map((t) => t.length < indent ? '' : t.substring(indent)).join('\n');
  }
}

class _Ribbons extends CustomPainter {
  _Ribbons({required this.motion, required ScrollController scroll, required this.side, required this.ours, required this.theirs, required this.aim})
    : super(repaint: Listenable.merge([motion, scroll]));
  final Motion motion;
  final Side? side;
  final Color ours, theirs;

  /// Where the lines of a side are, in the coordinates of the canvas.
  final double? Function(bool theirs) aim;

  static Paint _stroke(Color color, double width, [StrokeCap cap = StrokeCap.butt]) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeCap = cap
    ..color = color;

  @override
  void paint(Canvas canvas, Size size) {
    const wide = 132.0;
    canvas.translate(size.width - wide, 0);
    Path ribbon(bool them) {
      final y = size.height * (them ? .75 : .25), to = (aim(them) ?? y).clamp(-size.height, size.height * 2);
      return Path()
        ..moveTo(0, y)
        ..cubicTo(wide * .55, y, wide * .4, to, wide * 1.01, to);
    }

    void draw(bool them, double halo) {
      final on = side == Side.both || side == (them ? Side.theirs : Side.ours), lane = them ? theirs : ours, path = ribbon(them);
      canvas.drawPath(path, _stroke(Ink.deep, halo));
      canvas.drawPath(path, _stroke(on || side == null ? lane : const Color(0xff1b5a4e), on ? 16 : 11));
      if (!on || motion.still) return;
      final drops = <Offset>[], shift = motion.seconds / 1.4 * 56 % 56;
      for (final ui.PathMetric m in path.computeMetrics()) {
        for (var base = shift - 56; base < m.length; base += 56) {
          for (final dot in const [0.0, 12.0, 31.0]) {
            if (base + dot >= 0 && base + dot <= m.length) drops.add(m.getTangentForOffset(base + dot)!.position);
          }
        }
      }
      canvas.drawPoints(ui.PointMode.points, drops, _stroke(lane == Ink.foam ? Ink.streak : const Color(0xffffffff), 6, StrokeCap.round));
    }

    // the one that was picked lies on top
    final first = side != Side.ours;
    draw(!first, 24);
    draw(first, side == null ? 11 : 28);
  }

  @override
  bool shouldRepaint(_Ribbons old) => true;
}

/// The file as it will be, with every decision in place.
class MergeSheet extends StatefulWidget {
  const MergeSheet({super.key, required this.shell, required this.desk, required this.keys});
  final Shell shell;
  final Desk desk;
  final MergeKeys keys;

  @override
  State<MergeSheet> createState() => _MergeSheetState();
}

class _MergeSheetState extends State<MergeSheet> {
  static const _line = 36.0, _open = 48.0;
  final _sideways = Sideways();
  Object? _shown;

  /// What is being written, with how many lines it has and how wide it is.
  Writing? _writing;
  (int, int) _size = (0, 0);

  static (int, int) _measure(Writing w) {
    final lines = w.text.text.split('\n');
    return (lines.length, lines.fold(0, (n, l) => max(n, l.length + '\t'.allMatches(l).length * 3)));
  }

  void _typed() {
    final now = _measure(_writing!);
    if (now != _size) setState(() => _size = now);
  }

  void _follow(Writing? w) {
    if (w == _writing) return;
    // the old one takes its listeners along when it goes
    _writing = w?..text.addListener(_typed);
    if (w != null) _size = _measure(w);
  }

  @override
  void dispose() {
    if (widget.desk.writing == _writing) _writing?.text.removeListener(_typed);
    _sideways.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final desk = widget.desk, keys = widget.keys, clash = desk.clash;
    if (clash == null) return const SizedBox();
    final d = desk.decision, file = d?.file ?? clash.files.firstOrNull;
    final ours = _tintOf(_laneOf(desk, clash.ours, theirs: false)), theirs = _tintOf(_laneOf(desk, clash.theirs, theirs: true));
    final rows = <_Line>[], open = file != null && (desk.writing?.isFor(file) ?? false) ? desk.writing : null;
    _follow(open);
    if (file != null) {
      final sides = [
        for (final x in desk.decisions)
          if (identical(x.file, file)) x,
      ];
      final before = desk.decisions.indexWhere((x) => identical(x.file, file));
      var n = 1, spot = 0, longest = 0;
      final can = file.kind == DecisionKind.lines;
      // each line knows what a click on it opens
      void add(Iterable<DiffLine> lines, Color? tint, void Function(int line) open) {
        for (final (i, l) in lines.indexed) {
          rows.add(_Line(n++, l, tint, can ? () => open(i) : null));
          longest = max(longest, l.text.length);
        }
      }

      void write(Writing w) {
        rows.add(_Line.writing(n, w, _size.$1));
        n += _size.$1;
      }

      void text(int part, List<DiffLine> lines) {
        var at = 0;
        void plain(int to) {
          final from = at;
          add(lines.getRange(from, to), null, (i) => desk.writeAround(file, part, from + i));
          at = to;
        }

        final w = open?.part == part ? open : null;
        final mine = [
          for (final s in desk.writtenIn(file))
            if (s.part == part && (w == null || s.to < w.from || s.from > w.to)) (s.from, s.to, s),
          if (w != null) (w.from, w.to, null),
        ]..sort((a, b) => a.$1.compareTo(b.$1));
        for (final (from, to, s) in mine) {
          plain(from);
          at = to;
          if (s == null) {
            write(w!);
          } else if (s.lines.isEmpty) {
            rows.add(_Line.open('You took out ${plural(to - from, 'line')} here', Ink.added, () => desk.writeAround(file, part, 0, within: s)));
          } else {
            add(s.shown, Ink.added, (i) => desk.writeAround(file, part, i, within: s));
          }
        }
        plain(lines.length);
      }

      for (final (i, p) in file.parts.indexed) {
        if (!p.spot) {
          text(i, p.text);
          continue;
        }
        final x = sides[spot++], here = identical(x, d), from = rows.length, own = desk.ownOf(x);
        void edit([int _ = 0]) => desk.writeDecision(x);
        if (open?.part == i || own != null) {
          if (open?.part == i) {
            write(open!);
          } else if (own!.lines.isEmpty) {
            rows.add(_Line.open('Nothing stays here', Ink.added, edit));
          } else {
            add(own.shown, Ink.added, edit);
          }
          if (here) keys.ours = keys.theirs = (_top(rows, from) + _top(rows, rows.length)) / 2;
          continue;
        }
        if (x.side == null) {
          rows.add(_Line.open('Decision ${before + spot} goes here', here ? Ink.open : Ink.blank, edit));
          if (here) keys.ours = keys.theirs = _top(rows, from) + _open / 2;
          continue;
        }
        final (us, them) = (x.side != Side.theirs ? p.ours : const <DiffLine>[], x.side != Side.ours ? p.theirs : const <DiffLine>[]);
        add(us, ours, edit);
        final mid = rows.length;
        add(them, theirs, edit);
        if (us.isEmpty && them.isEmpty) rows.add(_Line.open('Nothing stays here', x.side == Side.ours ? ours : theirs, edit));
        if (!here) continue;
        double middle(int a, int b) => (_top(rows, a) + _top(rows, b)) / 2;
        final all = middle(from, rows.length);
        keys
          ..ours = us.isEmpty ? all : middle(from, mid)
          ..theirs = them.isEmpty ? all : middle(mid, rows.length);
      }
      if (file.kind != DecisionKind.lines && d != null && identical(d.file, file)) {
        final (gone, kept) = switch (file.kind) {
          DecisionKind.weDeleted => (Side.ours, 'It stays, as ${clash.theirs} has it'),
          DecisionKind.theyDeleted => (Side.theirs, 'It stays, as ${clash.ours} has it'),
          _ => (null, 'All of it comes from ${d.side == Side.theirs ? clash.theirs : clash.ours}'),
        };
        rows.add(
          d.side == null ? _Line.open('Decision ${desk.decisions.indexOf(d) + 1} goes here', Ink.open) : _Line.open(d.side == gone ? 'It is deleted' : kept, d.side == Side.theirs ? theirs : ours),
        );
        keys.ours = keys.theirs = _open / 2;
      }
      _sideways.room(longest * 16 * codeWidth + 32, 100000);
      final show = (file.path, d?.spot, open?.spot != null);
      if (_shown != show) {
        final first = _shown == null;
        _shown = show;
        WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _reveal(first) : null);
      }
      return _sheet(context, file, rows, longest);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(40, 96, 40, 0),
      child: Text('Everything is settled', style: Type.display(headingSize(context), color: Ink.ink)),
    );
  }

  static double _top(List<_Line> rows, int to) {
    var y = 0.0;
    for (var i = 0; i < to; i++) {
      y += rows[i].height;
    }
    return y;
  }

  void _reveal(bool first) {
    final keys = widget.keys, y = keys.screenY(false), box = context.findRenderObject() as RenderBox?;
    if (y == null || box == null || !keys.scroll.hasClients) return;
    final here = box.globalToLocal(Offset(0, y)).dy, view = box.size.height;
    if (here > 200 && here < view * .7) return;
    final to = (keys.scroll.offset + here - view * .42).clamp(0.0, keys.scroll.position.maxScrollExtent);
    first || MotionScope.of(context).still ? keys.scroll.jumpTo(to) : keys.scroll.animateTo(to, duration: const Duration(milliseconds: 450), curve: Curves.easeInOut);
  }

  Widget _sheet(BuildContext context, ClashFileInfo file, List<_Line> rows, int longest) {
    final desk = widget.desk, left = desk.undecided, name = baseName(file.path), digits = '${rows.length}'.length;
    final number = max(44.0, 14 + digits * 16 * codeWidth);
    final what = switch (file.kind) {
      DecisionKind.weDeleted || DecisionKind.theyDeleted => 'One side deleted this file. It stays or goes as a whole.',
      DecisionKind.whole => 'This file can only be taken whole, from one side or the other.',
      DecisionKind.settled || DecisionKind.lines => null,
    };
    return SidewaysArea(
      sideways: _sideways,
      child: CustomScrollView(
        controller: widget.keys.scroll,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(40, 96, 40, 26),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Tip(
                    file.path,
                    child: Text('$name after the ${underwayWord(desk.state.underway)}', style: Type.display(headingSize(context), color: Ink.ink)),
                  ),
                  const SizedBox(height: 10),
                  Text(left == 0 ? 'Everything is settled' : '${plural(left, 'decision')} left', style: Type.ui(color: Ink.dim)),
                  if (file.kind == DecisionKind.lines) ...[
                    Text('Click any line to change it.', style: Type.ui(color: Ink.dim)),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (desk.decision case final d?)
                          Tip(
                            'Press E',
                            child: PaperButton(
                              desk.settled(d) ? 'Edit these lines' : 'Write it yourself',
                              onTap: desk.busy != null || desk.writing?.spot == d.spot ? null : () => desk.writeDecision(d),
                            ),
                          ),
                        _OutsideButton(widget.shell, desk, file.path),
                      ],
                    ),
                  ],
                  for (final f in desk.clash!.files)
                    if (f.kind == DecisionKind.settled) _Settled(widget.shell, desk, f.path),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.only(bottom: 10),
            sliver: SliverToBoxAdapter(
              child: SizedBox(height: 1.5, child: ColoredBox(color: Ink.hairline)),
            ),
          ),
          if (what != null)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(40, 14, 40, 22),
              sliver: SliverToBoxAdapter(
                child: Text(what, style: Type.ui(color: Ink.dim)),
              ),
            ),
          SliverToBoxAdapter(child: SizedBox(key: widget.keys.top, height: 0)),
          SliverLayoutBuilder(
            builder: (_, box) {
              _sideways.room(longest * 16 * codeWidth + 32, box.crossAxisExtent - number - 16);
              return SliverVariedExtentList.builder(itemExtentBuilder: (i, _) => i < rows.length ? rows[i].height : null, itemCount: rows.length, itemBuilder: (_, i) => _row(rows[i], number));
            },
          ),
          const SliverPadding(padding: EdgeInsets.only(bottom: 60)),
        ],
      ),
    );
  }

  Widget _row(_Line l, double number) {
    final style = Type.mono(16, height: _line / 16);
    if (l.writing case final w?) return _Editor(key: ObjectKey(w), desk: widget.desk, writing: w, first: l.number, size: _size, number: number);
    final row = ColoredBox(
      color: l.tint ?? const Color(0x00000000),
      child: Row(
        children: [
          SizedBox(
            width: number,
            child: Text(
              l.number == 0 ? '' : '${l.number}',
              textAlign: TextAlign.right,
              style: style.copyWith(color: l.tint == null ? Ink.number : Ink.ink),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: l.code == null
                ? Text(
                    l.text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style.copyWith(color: Ink.ink),
                  )
                : SidewaysLine(
                    sideways: _sideways,
                    child: Text.rich(codeSpan(l.code!, style), softWrap: false, maxLines: 1, textScaler: TextScaler.noScaling),
                  ),
          ),
        ],
      ),
    );
    if (l.onTap == null) return row;
    return MouseRegion(
      cursor: SystemMouseCursors.text,
      child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: l.onTap, child: row),
    );
  }
}

/// Lines of the merged file that you can type into, where they are.
class _Editor extends StatelessWidget {
  const _Editor({super.key, required this.desk, required this.writing, required this.first, required this.size, required this.number});
  final Desk desk;
  final Writing writing;

  /// The number of its first line.
  final int first;

  /// How many lines there are, and how many characters the longest one has.
  final (int, int) size;
  final double number;

  static const _pad = 8.0, _foot = 60.0;
  static double height(int lines) => lines * _MergeSheetState._line + 2 * _pad + _foot;

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    final keys = HardwareKeyboard.instance;
    if (e is KeyUpEvent || e.logicalKey != LogicalKeyboardKey.tab || keys.isControlPressed || keys.isAltPressed || keys.isMetaPressed) return KeyEventResult.ignored;
    writing.shift(out: keys.isShiftPressed);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final style = Type.mono(16, height: _MergeSheetState._line / 16, color: Ink.ink);
    return Container(
      color: Ink.paper,
      foregroundDecoration: BoxDecoration(border: Border.all(color: Ink.ringOnPaper, width: 2.5)),
      padding: const EdgeInsets.symmetric(vertical: _pad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: number,
                  child: Text(
                    [for (var i = 0; i < size.$1; i++) '${first + i}'].join('\n'),
                    textAlign: TextAlign.right,
                    textScaler: TextScaler.noScaling,
                    style: style.copyWith(color: Ink.number),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: LayoutBuilder(
                    builder: (_, box) => SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: max(box.maxWidth, (size.$2 + 3) * 16 * codeWidth),
                        child: Focus(
                          canRequestFocus: false,
                          skipTraversal: true,
                          onKeyEvent: _key,
                          child: Semantics(
                            label: 'Your version',
                            child: MediaQuery.withNoTextScaling(
                              child: TextField(
                                controller: writing.text,
                                autofocus: true,
                                autocorrect: false,
                                enableSuggestions: false,
                                maxLines: null,
                                style: style,
                                strutStyle: StrutStyle.fromTextStyle(style, forceStrutHeight: true),
                                cursorColor: Ink.plus,
                                cursorWidth: 2,
                                // the spaces that stand for tabs are higher than the line
                                selectionHeightStyle: ui.BoxHeightStyle.strut,
                                scrollPhysics: const NeverScrollableScrollPhysics(),
                                inputFormatters: const [_SameIndent()],
                                decoration: const InputDecoration(isCollapsed: true, border: InputBorder.none),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: _foot,
            child: Padding(
              padding: EdgeInsets.only(left: number + 16),
              child: Row(
                spacing: 8,
                children: [
                  PaperButton('Done', solid: true, onTap: desk.doneWriting),
                  PaperButton('Never mind', onTap: () => desk.stopWriting(keep: false)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Starts a new line as far in as the one before.
class _SameIndent extends TextInputFormatter {
  const _SameIndent();

  @override
  TextEditingValue formatEditUpdate(TextEditingValue old, TextEditingValue now) {
    final at = now.selection.start, was = old.selection;
    if (!was.isValid || !now.selection.isCollapsed || at != was.start + 1 || now.text.length != old.text.length - (was.end - was.start) + 1 || now.text[at - 1] != '\n') return now;
    final line = now.text.substring(0, at - 1).split('\n').last, indent = line.substring(0, line.length - line.trimLeft().length);
    return TextEditingValue(
      text: now.text.replaceRange(at, at, indent),
      selection: TextSelection.collapsed(offset: at + indent.length),
    );
  }
}

/// Opens a file in a merge tool, and says so while it is there.
class _OutsideButton extends StatelessWidget {
  const _OutsideButton(this.shell, this.desk, this.path, {this.again = false});
  final Shell shell;
  final Desk desk;
  final String path;
  final bool again;

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: shell.opener.merger(),
    builder: (context, found) {
      final open = shell.outside(desk, path), name = baseName(found.data?.name ?? 'a merge tool');
      return PaperButton(open != null ? 'Open in ${baseName(open)} now' : '${again ? 'Open again' : 'Open'} in $name', onTap: open != null || desk.busy != null ? null : () => shell.openMerger(path));
    },
  );
}

/// A file that another program settled, with ways to think again.
class _Settled extends StatelessWidget {
  const _Settled(this.shell, this.desk, this.path);
  final Shell shell;
  final Desk desk;
  final String path;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        Text('$path was settled outside of Merganser', style: Type.ui(color: Ink.ink)),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            PaperButton('Edit', onTap: () => shell.edit(path)),
            _OutsideButton(shell, desk, path, again: true),
            PaperButton('Start it over', onTap: desk.busy != null ? null : () => shell.askRestart(path)),
          ],
        ),
      ],
    ),
  );
}

class _Line {
  _Line(this.number, DiffLine this.code, this.tint, this.onTap) : text = '', height = _MergeSheetState._line, writing = null;
  _Line.open(this.text, this.tint, [this.onTap]) : number = 0, code = null, height = _MergeSheetState._open, writing = null;
  _Line.writing(this.number, Writing this.writing, int lines) : text = '', code = null, tint = null, onTap = null, height = _Editor.height(lines);
  final int number;
  final DiffLine? code;
  final String text;
  final Color? tint;
  final double height;

  /// Opens it for writing.
  final VoidCallback? onTap;
  final Writing? writing;
}
