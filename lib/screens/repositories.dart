import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/duck.dart';
import '../look/field.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/motion.dart';
import '../look/river.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/settings.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'online.dart';

/// Every repository the app knows, each with a sketch of its river.
class RepositoriesScreen extends StatefulWidget {
  const RepositoriesScreen({super.key, required this.shell, required this.filterFocus});
  final Shell shell;
  final FocusNode filterFocus;

  /// With fewer, all of them are easy to see.
  static const filterFrom = 6;

  @override
  State<RepositoriesScreen> createState() => _RepositoriesScreenState();
}

class _RepositoriesScreenState extends State<RepositoriesScreen> {
  final _filter = TextEditingController();

  Shell get shell => widget.shell;

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  /// Those with all the words in their name, their folder or the name of the branch they are on.
  List<Known> _fitting(List<Known> all) {
    final words = _filter.text.toLowerCase().split(' ').where((w) => w.isNotEmpty);
    if (words.isEmpty || all.length < RepositoriesScreen.filterFrom) return all;
    return [
      for (final r in all)
        if ('${r.path} ${shell.peeks[r.path]?.branch ?? ''}'.toLowerCase() case final it when words.every(it.contains)) r,
    ];
  }

  void _clear() {
    setState(_filter.clear);
    widget.filterFocus.unfocus();
  }

  Widget _field(List<Known> found) => Padding(
    padding: const EdgeInsets.fromLTRB(32, 0, 32, 20),
    child: Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: FieldFrame(
          height: 48,
          padding: const EdgeInsets.only(left: 16, right: 6),
          child: Row(
            spacing: 10,
            children: [
              const MarkIcon(Mark.funnel, size: 16, color: Ink.calm),
              Expanded(
                child: Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onKeyEvent: (_, e) {
                    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
                    _clear();
                    return KeyEventResult.handled;
                  },
                  child: Field(
                    controller: _filter,
                    focus: widget.filterFocus,
                    label: 'Filter repositories',
                    hint: 'Filter repositories',
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => _filter.text.trim().isEmpty || found.isEmpty ? null : shell.open(found.first.path),
                  ),
                ),
              ),
              if (_filter.text.isNotEmpty)
                Tap(
                  onTap: _clear,
                  label: 'Show all repositories',
                  radius: 99,
                  height: 36,
                  child: const SizedBox(
                    width: 36,
                    child: Center(child: MarkIcon(Mark.close, size: 12, color: Ink.calm)),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final all = shell.settings.repositories, found = _fitting(all);
    return LayoutBuilder(
      builder: (context, box) => CustomScrollView(
        slivers: [
          SliverToBoxAdapter(child: _top(context, box.maxWidth, all.length)),
          if (all.length >= RepositoriesScreen.filterFrom) SliverToBoxAdapter(child: _field(found)),
          SliverList.builder(
            itemCount: found.length,
            itemBuilder: (_, i) => _Repository(shell: shell, known: found[i]),
          ),
          if (all.isNotEmpty && found.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(32, 8, 32, 0),
                child: Text('No repository here is called that.', style: Type.ui(size: 18, color: Ink.calm)),
              ),
            ),
          if (all.isEmpty)
            SliverToBoxAdapter(
              child: Container(
                padding: const EdgeInsets.fromLTRB(32, 28, 32, 0),
                decoration: const BoxDecoration(
                  border: Border(top: BorderSide(color: Ink.rule, width: 1.5)),
                ),
                child: Text('Your repositories line up here. Open one, open a folder that has some inside, or look around in the sample first.', style: Type.ui(size: 18, color: Ink.calm)),
              ),
            ),
          const SliverPadding(padding: EdgeInsets.only(bottom: 40)),
        ],
      ),
    );
  }

  Widget _top(BuildContext context, double width, int count) {
    final big = (MediaQuery.sizeOf(context).width * .06).clamp(44.0, 76.0), motion = MotionScope.of(context);
    final name = Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        CustomPaint(size: const Size(186, 118), painter: SwimmerSolo(motion, 186)),
        const SizedBox(width: 24),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  'Merganser',
                  maxLines: 1,
                  style: Type.display(big, weight: FontWeight.w700, height: .95, spacing: -.02 * big),
                ),
              ),
              const SizedBox(height: 12),
              Text(count == 0 ? 'A git client that goes with the flow' : '${plural(count, 'repository')} on this computer', style: Type.ui(size: 18, color: Ink.calm)),
            ],
          ),
        ),
      ],
    );
    final sample = shell.settings.repositories.any((r) => r.path.startsWith(shell.settings.folder));
    final buttons = Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        _Side('Open a folder', shell.chooseFolder),
        _Side('Yours on GitHub and GitLab', () => showOnline(context, shell)),
        if (!sample) _Side(shell.making ? 'Making it' : 'Try a sample repository', shell.making ? null : shell.openSample),
      ],
    );
    final clone = _Clone(shell);
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 6, 32, 30),
      child: width >= 940
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [name, const SizedBox(height: 22), buttons]),
                ),
                const SizedBox(width: 56),
                SizedBox(width: min(560, 360 + (width - 940) / 2), child: clone),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                name,
                const SizedBox(height: 22),
                buttons,
                const SizedBox(height: 26),
                ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560), child: clone),
              ],
            ),
    );
  }
}

/// A large duck, just floating.
class SwimmerSolo extends CustomPainter {
  SwimmerSolo(this.motion, this.width) : super(repaint: motion);
  final Motion motion;
  final double width;

  @override
  void paint(Canvas canvas, Size size) => SwimmerPainter.paintDuck(canvas, width, motion, rings: false);

  @override
  bool shouldRepaint(SwimmerSolo old) => old.width != width;
}

class _Side extends StatelessWidget {
  const _Side(this.text, this.onTap);
  final String text;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    color: Ink.pill,
    radius: 16,
    height: 48,
    center: true,
    padding: const EdgeInsets.symmetric(horizontal: 20),
    child: Text(text, style: Type.ui(weight: FontWeight.w600)),
  );
}

class _Clone extends StatelessWidget {
  const _Clone(this.shell);
  final Shell shell;

  @override
  Widget build(BuildContext context) {
    final busy = shell.cloning != null;
    var into = shell.cloneInto;
    final home = Settings.home();
    if (into == home) into = 'your home folder';
    if (into.startsWith('$home/')) into = '~${into.substring(home.length)}';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Clone from a web address', style: Type.ui(weight: FontWeight.w600)),
        const SizedBox(height: 8),
        Row(
          spacing: 8,
          children: [
            Expanded(
              child: FieldFrame(
                height: 52,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Center(
                  child: Field(controller: shell.url, label: 'Clone from a web address', hint: 'https://', enabled: !busy, onSubmitted: (_) => shell.clone()),
                ),
              ),
            ),
            Tap(
              onTap: shell.clone,
              color: Ink.accent,
              radius: 16,
              height: 52,
              center: true,
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Text(
                busy ? 'Stop' : 'Clone',
                style: Type.ui(weight: FontWeight.w700, color: Ink.onAccent),
              ),
            ),
          ],
        ),
        SizedBox(
          height: 48,
          child: busy
              ? Semantics(
                  label: 'Cloning, ${(shell.cloned * 100).round()} percent',
                  child: TweenAnimationBuilder(
                    tween: Tween<double>(end: shell.cloned),
                    duration: MotionScope.time(context, 400),
                    builder: (_, t, _) => Stack(
                      children: [
                        Positioned.fill(child: CustomPaint(painter: _Swim(t))),
                        // before the server answers, there is nothing to measure
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 6,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: FlowLine(on: shell.cloned == 0, height: 8),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Tap(
                          onTap: shell.chooseCloneInto,
                          radius: 10,
                          tip: 'Choose another folder',
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text.rich(
                            TextSpan(
                              children: [
                                const TextSpan(text: 'Into '),
                                TextSpan(
                                  text: into,
                                  style: const TextStyle(decoration: TextDecoration.underline, decorationColor: Ink.fieldLine, color: Ink.calm),
                                ),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Type.ui(size: 15, color: Ink.haze),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Tap(
                      onTap: () => shell.cloneOnlyRecent(!shell.settings.cloneRecent),
                      radius: 10,
                      selected: shell.settings.cloneRecent,
                      tip: 'Much quicker with a big repository. You can get the rest at any time.',
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 10,
                        children: [
                          TickBox(on: shell.settings.cloneRecent, onPaper: false),
                          Text('Only recent history', style: Type.ui(size: 15, color: Ink.calm)),
                        ],
                      ),
                    ),
                  ],
                ),
        ),
      ],
    );
  }
}

/// How far a clone is: a duck that swims along the bar.
class _Swim extends CustomPainter {
  _Swim(this.part);
  final double part;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height - 14, x = 54 + (size.width - 54) * part;
    RRect bar(double w) => RRect.fromLTRBR(0, y, w, y + 8, const Radius.circular(4));
    canvas.drawRRect(bar(size.width), Paint()..color = Ink.idle);
    canvas.drawRRect(bar(x), Paint()..color = Ink.lane(2));
    canvas.translate(x - 54, y - 30);
    DuckDrawing.paint(canvas, 54);
  }

  @override
  bool shouldRepaint(_Swim old) => old.part != part;
}

class _Repository extends StatelessWidget {
  const _Repository({required this.shell, required this.known});
  final Shell shell;
  final Known known;

  @override
  Widget build(BuildContext context) {
    final path = known.path, peek = shell.peeks[path], lost = shell.lost[path], open = shell.desk?.path == path;
    final status = shell.opening == path
        ? 'Opening'
        : lost ??
              (peek == null
                  ? 'Having a look'
                  : peek.underway != null
                  ? '${switch (peek.underway!) {
                      Underway.merge || Underway.squash => 'A merge',
                      Underway.cherryPick => 'A cherry-pick',
                      Underway.revert => 'A revert',
                      Underway.rebase => 'A rebase',
                      Underway.cleanUp => 'A clean-up of commits',
                      Underway.bisect => 'A search for a broken commit',
                      _ => 'Something',
                    }} is half finished'
                  : [
                      if (peek.changes > 0) '${plural(peek.changes, 'file')} changed',
                      if (peek.ahead > 0) '${plural(peek.ahead, 'commit')} to push',
                      if (peek.behind > 0) '${plural(peek.behind, 'commit')} to pull',
                    ].join(', '));
    final when = open ? 'open now' : (known.opened == 0 ? 'not opened yet' : 'opened ${ago(known.opened)}');
    void menu(Offset at) => showPaperMenu(context, at: at, width: 300, [MenuEntry('Take it off this list', note: 'The folder and everything in it stays', onTap: () => shell.forget(path))]);
    return Tap(
      onTap: () => shell.open(path),
      onRightTap: menu,
      inset: true,
      radius: 0,
      color: open ? Ink.pill : null,
      hover: open ? null : const Color(0x0d96d7c6),
      child: Container(
        constraints: const BoxConstraints(minHeight: 108),
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: Ink.rule, width: 1.5)),
        ),
        child: Stack(
          children: [
            if (peek != null && peek.rows.isNotEmpty)
              Positioned.fill(
                child: FractionallySizedBox(
                  alignment: Alignment.centerRight,
                  widthFactor: .46,
                  child: RepaintBoundary(child: CustomPaint(painter: _Sketch(peek.rows))),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 20),
              child: FractionallySizedBox(
                widthFactor: .5,
                alignment: Alignment.centerLeft,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Tip(
                      path,
                      child: Text(baseName(path), maxLines: 1, overflow: TextOverflow.ellipsis, style: Type.display(28, height: 1.1)),
                    ),
                    const SizedBox(height: 6),
                    if (shell.opening == path || (lost == null && peek == null))
                      Reading(status, style: Type.ui(size: 17, color: Ink.foam))
                    else
                      Text(
                        status.isEmpty ? 'Up to date' : status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Type.ui(size: 17, color: lost != null ? Ink.minusOnWater : Ink.foam),
                      ),
                    Text(
                      lost != null
                          ? path
                          : peek?.branch == null
                          ? when[0].toUpperCase() + when.substring(1)
                          : 'On ${peek!.branch}, $when',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Type.ui(size: 15, color: Ink.haze),
                    ),
                  ],
                ),
              ),
            ),
            if (lost != null)
              Positioned(
                right: 32,
                top: 30,
                child: Tap(
                  onTap: () => shell.forget(path),
                  line: Ink.fieldLine,
                  height: 48,
                  center: true,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Text('Take it off this list', style: Type.ui(weight: FontWeight.w600)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The newest commits as a river that flows to the right.
class _Sketch extends CustomPainter {
  _Sketch(this.rows);
  final List<PeekRow> rows;

  @override
  void paint(Canvas canvas, Size size) {
    var most = 0;
    for (final r in rows) {
      most = max(most, r.lane);
      for (final l in r.links) {
        most = max(most, max(linkFrom(l), linkTo(l)));
      }
    }
    final half = size.height / 2, sides = max(1, (most + 1) ~/ 2), gap = min(34.0, (half - 12) / sides);
    // the main lane in the middle, the others above and below in turn
    double y(int lane) => half + (lane + 1) ~/ 2 * gap * (lane.isOdd ? -1 : 1);
    final n = rows.length, step = min(size.width / max(1, n - .5), 64.0);
    double x(int row) => size.width - row * step;
    final paths = <int, Path>{};
    Path of(int color) => paths[color] ??= Path();
    final busy = <int>{};
    for (final (i, r) in rows.indexed) {
      // a branch that is still going flows off the edge
      if (busy.add(r.lane)) {
        of(r.color)
          ..moveTo(size.width + 6, y(r.lane))
          ..lineTo(x(i), y(r.lane));
      }
      for (final l in r.links) {
        busy.add(linkTo(l));
      }
      for (final l in r.links) {
        final a = y(linkFrom(l)), b = y(linkTo(l)), x0 = x(i), x1 = x(i + 1);
        final p = of(linkColor(l))..moveTo(x0, a);
        a == b ? p.lineTo(x1, b) : p.cubicTo(x0 - step * .6, a, x1 + step * .4, b, x1, b);
      }
    }
    canvas.clipRect(Offset.zero & size);
    final colors = paths.keys.toList()..sort((a, b) => b - a);
    for (final c in colors) {
      canvas.drawPath(
        paths[c]!,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 8
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = Ink.lane(c),
      );
    }
  }

  @override
  bool shouldRepaint(_Sketch old) => old.rows != rows;
}
