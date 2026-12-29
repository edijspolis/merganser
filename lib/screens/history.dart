import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/duck.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/motion.dart';
import '../look/paper_tab.dart';
import '../look/river.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/forge.dart' show Checks;
import '../model/shell.dart';
import '../model/words.dart';
import 'branches.dart';
import 'big.dart';
import 'checks.dart';
import 'hunt.dart';
import 'parts.dart';
import 'signature.dart';

/// The history of a repository as a river, with your duck on it.
class HistoryScreen extends StatelessWidget {
  const HistoryScreen({super.key, required this.shell, required this.desk, required this.list, required this.filter});
  final Shell shell;
  final Desk desk;
  final GlobalKey<RiverListState> list;

  /// The filter, when there is no room for it in the header.
  final Widget? filter;

  @override
  Widget build(BuildContext context) {
    if (desk.count == 0) return _Spring(shell: shell, desk: desk);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BranchPills(shell: shell, desk: desk, list: list, filter: filter),
        if (desk.hunt != null)
          HuntBar(
            desk: desk,
            onShow: (id) {
              desk.select(id);
              list.currentState?.reveal(id);
            },
          ),
        if (desk.partsDue.isNotEmpty && !desk.settling) PartsBar(shell: shell, desk: desk),
        if (desk.bigDue.isNotEmpty && !desk.settling) BigBar(shell: shell, desk: desk),
        // the newest commits are there at once, and the rest of the river follows
        FlowLine(on: !desk.state.complete, height: 3),
        Expanded(
          child: RiverList(key: list, desk: desk, onBoth: (older, newer) => shell.compare?.call(older, newer)),
        ),
      ],
    );
  }
}

/// A repository before its first commit.
class _Spring extends StatelessWidget {
  const _Spring({required this.shell, required this.desk});
  final Shell shell;
  final Desk desk;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(20, 14, 20, 40),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 18,
      children: [
        Text('No commits yet', style: Type.display(36)),
        const Duck(168),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: Text('The river starts with your first commit on ${desk.hereName}.', style: Type.ui(size: 18)),
        ),
        MainButton('Look at your changes', height: 50, onTap: () => shell.goTo(Place.changes)),
      ],
    ),
  );
}

/// The branches as buttons, on two lines at most.
class BranchPills extends StatelessWidget {
  const BranchPills({super.key, required this.shell, required this.desk, required this.list, required this.filter});
  final Shell shell;
  final Desk desk;
  final GlobalKey<RiverListState> list;
  final Widget? filter;

  static final _name = Type.ui(weight: FontWeight.w600), _note = Type.ui(size: 14);
  static final _widths = <String, double>{};
  static const _gap = 8.0, _longest = 230.0;

  static double _wide(String text, TextStyle style, TextScaler scaler) => _widths['${style.fontSize}${scaler.scale(1)}$text'] ??= (TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    textScaler: scaler,
  )..layout()).width.ceilToDouble();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final scaler = MediaQuery.textScalerOf(context), room = box.maxWidth - 40;
      if (_widths.length > 2000) _widths.clear();
      bool going(BranchInfo b) => desk.busy == 'Switching to ${shortName(b)}';
      double width(BranchInfo b) {
        final note = branchNote(b, desk);
        return (b.here ? 15 : 12 + (going(b) ? 20 : 10) + 9) +
            min(_longest, _wide(b.name, _name, scaler)) +
            (note.isEmpty ? 0 : 9 + _wide(note, _note, scaler)) +
            (shell.forges.checksOn(b)?.state == null ? 0 : 9 + 16) +
            15;
      }

      // without a branch, the commit you're on takes the place of its pill
      final loose = desk.state.branch == null && desk.state.head != null;
      final first = loose ? 15 + _wide(desk.hereName, _name, scaler) + 9 + _wide('no branch', _note, scaler) + 15 : 0.0;
      final branches = [
            for (final b in desk.state.branches)
              if (!b.away) b,
          ],
          away = desk.away.length,
          lines = <List<Widget>>[[]];
      var used = 0.0, shown = 0;
      void put(Widget pill, double wide) {
        if (lines.last.isNotEmpty && used + _gap + wide > room) {
          lines.add([]);
          used = 0;
        }
        used += (lines.last.isEmpty ? 0 : _gap) + wide;
        lines.last.add(pill);
      }

      if (loose) put(_Pill(name: desk.hereName, note: 'no branch', here: true, color: Ink.accent, onTap: _showHead), first);
      // the buttons have keys, or one would take over the padding of another and be too wide for a moment
      const tail = 44.0 + _gap + 96;
      for (final b in branches) {
        final wide = width(b), more = shown < branches.length - 1;
        final fits = lines.last.isEmpty || used + _gap + wide <= room;
        // the second line keeps a place for the rest
        if (lines.length == 2 && (!fits || (more && used + _gap + wide + _gap + tail > room))) break;
        put(
          Builder(
            key: ValueKey((b.name, b.here)),
            builder: (context) => _Pill(
              name: b.name,
              note: branchNote(b, desk),
              here: b.here,
              checks: shell.forges.checksOn(b),
              going: going(b),
              color: Ink.lane(b.color),
              onTap: b.here ? _showHead : () => _menu(context, b),
              onRightTap: (at) => _menu(context, b, at: at),
            ),
          ),
          wide,
        );
        shown++;
      }
      final rest = branches.length - shown;
      if (rest > 0) {
        put(
          Tap(
            key: const ValueKey('more'),
            onTap: () => showBranches(context, shell, list),
            color: Ink.pill,
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 15),
            center: true,
            child: Text('$rest more', style: _name),
          ),
          30 + _wide('$rest more', _name, scaler),
        );
      }
      // the ones you hid are only a click away, too
      final all = away > 0 ? '$away hidden' : 'All';
      if (rest == 0 && (branches.length > 1 || away > 0) && used + _gap + 32 + _wide(all, _name, scaler) + _gap + 44 <= room) {
        put(
          Tap(
            key: const ValueKey('all'),
            onTap: () => showBranches(context, shell, list),
            label: away > 0 ? 'All branches, $all' : 'All branches',
            tip: 'All branches (Ctrl+B)',
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 15),
            center: true,
            child: Text(all, style: _name.copyWith(color: Ink.calm)),
          ),
          30 + _wide(all, _name, scaler),
        );
      }
      // there are other ways to start a branch, so it only shows up where it fits
      if (desk.state.head != null && used + _gap + 44 <= room) {
        put(
          Tap(
            key: const ValueKey('new'),
            onTap: shell.askBranch,
            label: 'New branch',
            tip: 'New branch',
            height: 44,
            child: const SizedBox(
              width: 44,
              child: Center(child: MarkIcon(Mark.plus, color: Ink.calm)),
            ),
          ),
          44,
        );
      }
      if (filter != null && used + 16 + 170 > room) lines.add([]);
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 2, 20, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: _gap,
          children: [
            for (final (i, line) in lines.indexed)
              Row(
                spacing: _gap,
                children: [
                  ...line.map((w) => line.length == 1 ? Flexible(child: w) : w),
                  if (filter != null && i == lines.length - 1)
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 250), child: filter),
                      ),
                    ),
                ],
              ),
          ],
        ),
      );
    },
  );

  void _showHead() {
    if (desk.state.head case final id?) {
      desk.select(id);
      list.currentState?.reveal(id);
    }
  }

  void _menu(BuildContext context, BranchInfo b, {Offset? at}) {
    final edge = (list.currentContext?.findRenderObject() as RenderBox?)?.size.width;
    final entries = branchMenu(
      context,
      shell,
      desk,
      b,
      onShow: (id) {
        desk.select(id);
        list.currentState?.reveal(id);
      },
    );
    showPaperMenu(context, at: at, rightEdge: edge == null ? null : edge - 20, entries);
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.name, required this.note, required this.here, this.going = false, this.checks, required this.color, required this.onTap, this.onRightTap});
  final String name, note;
  final bool here;

  /// What the server tried with its newest commit.
  final Checks? checks;

  /// You are on your way there.
  final bool going;
  final Color color;
  final VoidCallback onTap;
  final void Function(Offset)? onRightTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    onRightTap: onRightTap,
    color: here ? Ink.accent : Ink.pill,
    height: 44,
    padding: EdgeInsets.only(left: here ? 15 : 12, right: 15),
    label: '$name, ${here ? 'the branch you are on, ' : ''}$note${checks?.state == null ? '' : ', ${checks!.words}'}',
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 9,
      children: [
        if (going)
          Dots(color: color, size: 4)
        else if (!here)
          Container(
            width: 10,
            height: 22,
            decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(5)),
          ),
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: BranchPills._longest),
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: BranchPills._name.copyWith(color: here ? Ink.onAccent : Ink.foam),
            ),
          ),
        ),
        if (note.isNotEmpty) Text(note, maxLines: 1, style: BranchPills._note.copyWith(color: (here ? Ink.onAccent : Ink.foam).withValues(alpha: .88))),
        if (checks?.state case final s?) CheckMark(s, onPaper: false, color: here ? Ink.onAccent : null),
      ],
    ),
  );
}

/// The commits, newest on top, next to the river they float in.
class RiverList extends StatefulWidget {
  const RiverList({super.key, required this.desk, required this.onBoth});
  final Desk desk;

  /// Two commits were picked, to be compared.
  final void Function(Version older, Version newer) onBoth;

  @override
  State<RiverList> createState() => RiverListState();
}

class RiverListState extends State<RiverList> with TickerProviderStateMixin {
  static const _top = 20.0, _bottom = 70.0;
  static const _swimX = Cubic(.35, 0, .25, 1), _swimY = Cubic(.75, 0, .3, 1), _grow = Cubic(.3, 0, .2, 1);

  final _scroll = ScrollController(), _focus = FocusNode(debugLabel: 'commits');
  late final _laneMove = AnimationController(vsync: this, duration: const Duration(milliseconds: 260), value: 1);
  late final _swim = AnimationController(vsync: this, value: 1);
  late final _moves = Listenable.merge([_scroll, _laneMove, _swim]);

  late Lanes _lanesFrom, _lanesTo;
  int _seen = 0;
  String? _head;
  String _hitsFor = '';

  /// The rows on screen. The topmost of them that is still there holds still while others come and go above it.
  var _anchors = const <(String, int)>[];

  /// Where the duck comes from and goes to, as rows and lanes.
  (double, int) _duckFrom = (0, 0), _duckTo = (0, 0);
  bool _floats = false;

  bool _focused = false;

  Desk get desk => widget.desk;

  @override
  void initState() {
    super.initState();
    _start();
    _scroll.addListener(_scrolled);
    desk.addListener(_changed);
  }

  void _start({double from = 0}) {
    _seen = desk.growth.look;
    _head = desk.state.head;
    if (desk.state.headRow case final r?) _duckFrom = _duckTo = (r.toDouble(), desk.row(r).lane);
    _lanesFrom = _lanesTo = Lanes.stepped(_widest(0, 16));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (from > 0 && _scroll.hasClients) {
        _scroll.jumpTo(min(from, _scroll.position.maxScrollExtent));
      } else if (desk.state.headRow case final r? when r > 8 && _scroll.hasClients) {
        _scroll.jumpTo(_offsetFor(r));
      }
      _scrolled();
    });
  }

  @override
  void didUpdateWidget(RiverList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.desk == desk) return;
    oldWidget.desk.removeListener(_changed);
    desk.addListener(_changed);
    if (_scroll.hasClients) {
      oldWidget.desk.scrolled = _scroll.offset;
      _scroll.jumpTo(0);
    }
    _start(from: desk.scrolled);
  }

  @override
  void dispose() {
    desk.removeListener(_changed);
    _scroll.dispose();
    _focus.dispose();
    _laneMove.dispose();
    _swim.dispose();
    super.dispose();
  }

  Lanes get _lanes => Lanes.lerp(_lanesFrom, _lanesTo, Curves.easeInOut.transform(_laneMove.value));
  double _offset() => (_scroll.hasClients ? _scroll.offset : 0) - _top;

  /// How many lanes the rows need.
  int _widest(int from, int to) {
    var n = 1;
    for (var r = max(0, from); r < min(to, desk.count); r++) {
      final row = desk.row(r);
      n = max(n, row.lane + 1);
      for (final link in row.links) {
        n = max(n, max(linkFrom(link), linkTo(link)) + 1);
      }
    }
    return n;
  }

  (int, int) get _visible {
    final view = _scroll.hasClients && _scroll.position.hasViewportDimension ? _scroll.position.viewportDimension : 800.0;
    final first = (_offset() / rowHeight).floor();
    return (first, first + (view / rowHeight).ceil() + 1);
  }

  void _scrolled() {
    if (desk.count == 0) return;
    final (first, last) = _visible;
    _anchors = [for (var r = first.clamp(0, desk.count - 1); r < desk.count && (r == 0 || r < last); r++) (desk.row(r).id, r)];
    final need = Lanes.stepped(_widest(first - 2, last + 2));
    if (need == _lanesTo) return;
    // the river gets wider at once, and narrower when the scrolling is over
    if (need.gutter >= _lanesTo.gutter && need.gap <= _lanesTo.gap) return _setLanes(need);
    Future.delayed(const Duration(milliseconds: 350), () {
      if (!mounted || desk.count == 0 || (_scroll.hasClients && _scroll.position.isScrollingNotifier.value)) return;
      final (first, last) = _visible;
      final now = Lanes.stepped(_widest(first - 2, last + 2));
      if (now != _lanesTo) _setLanes(now);
    });
  }

  void _setLanes(Lanes next) {
    _lanesFrom = _lanes;
    _lanesTo = next;
    MotionScope.of(context).still ? _laneMove.value = 1 : _laneMove.forward(from: 0);
  }

  /// Something about the repository changed.
  void _changed() {
    if (desk.count == 0) return;
    final still = MotionScope.of(context).still;
    if (desk.hitsFor != _hitsFor) {
      _hitsFor = desk.hitsFor;
      _toFirstHit();
    }
    var grows = false;
    if (_seen != desk.growth.look) {
      _seen = desk.growth.look;
      final more = _anchors.map((a) => (now: desk.rowOf(a.$1), before: a.$2)).where((a) => a.now != null).map((a) => a.now! - a.before).firstOrNull ?? 0;
      if (more != 0 && _scroll.hasClients) {
        final atTop = _scroll.offset < rowHeight / 2;
        if (!atTop) {
          _scroll.jumpTo(max(0, _scroll.offset + more * rowHeight));
        } else if (more > 0 && !still) {
          // new commits push the river down
          grows = true;
          _scroll.jumpTo(min(more, 6) * rowHeight);
          _scroll.animateTo(0, duration: const Duration(milliseconds: 800), curve: _grow);
        }
      }
      WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _scrolled() : null);
    }
    final head = desk.state.head, row = desk.state.headRow;
    if (row != null) {
      final to = (row.toDouble(), desk.row(row).lane);
      if (head != _head) {
        final from = _head == null ? null : desk.rowOf(_head!);
        final start = from == null ? _duckTo.$1 : from.toDouble();
        _duckFrom = (start.clamp(to.$1 - 14, to.$1 + 14), from == null ? _duckTo.$2 : desk.row(from).lane);
        _duckTo = to;
        // a new commit on top: the duck holds still while the river moves on
        _floats = grows && row == 0;
        _swim.duration = Duration(milliseconds: _floats ? 800 : 900);
        still ? _swim.value = 1 : _swim.forward(from: 0);
      } else if (to != _duckTo) {
        // its commit moved, and takes the duck along
        _duckFrom = _duckTo = to;
      }
    }
    if (head != _head && head != null && !grows) reveal(head);
    _head = head;
  }

  double _offsetFor(int row) {
    final view = _scroll.position.viewportDimension, all = _top + desk.count * rowHeight + _bottom;
    return (_top + row * rowHeight - view * .35).clamp(0.0, max(0.0, all - view));
  }

  /// Scrolls until a commit is on screen.
  void reveal(String id) {
    final row = desk.rowOf(id);
    if (row == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _reveal(row);
    });
  }

  void _reveal(int row, {bool barely = false}) {
    final top = _top + row * rowHeight - _scroll.offset, view = _scroll.position.viewportDimension;
    if (top >= 8 && top + rowHeight <= view - 24) return;
    var to = _offsetFor(row);
    if (barely) to = (top < 8 ? _scroll.offset + top - 24 : _scroll.offset + top + rowHeight - view + 40).clamp(0.0, _scroll.position.maxScrollExtent);
    final far = to - _scroll.offset;
    if (MotionScope.of(context).still) return _scroll.jumpTo(to);
    // a long way is shown as its last stretch only
    if (far.abs() > view * 2) _scroll.jumpTo(to - far.sign * view);
    _scroll.animateTo(
      to,
      duration: Duration(milliseconds: barely ? 140 : 500),
      curve: Curves.easeInOut,
    );
  }

  /// Shows the first commit that matches what was just typed, unless another match is on screen.
  void _toFirstHit() {
    final hits = desk.hits;
    if (hits == null || hits.isEmpty) return;
    final (first, last) = _visible;
    if (!hits.any((r) => r >= first && r < last - 2)) reveal(desk.row(hits.first).id);
  }

  /// Selects the next commit that matches the filter, and starts over after the last one.
  void nextHit() {
    final hits = desk.hits;
    if (hits == null || hits.isEmpty) return;
    final now = desk.selectedRow ?? -1;
    _pick(hits.firstWhere((r) => r > now, orElse: () => hits.first));
  }

  void _pick(int row, {bool barely = false}) {
    desk.select(desk.row(row).id);
    _reveal(row, barely: barely);
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent || desk.count == 0) return KeyEventResult.ignored;
    final more = HardwareKeyboard.instance.isShiftPressed, last = desk.count - 1;
    final at = (more && desk.several && desk.edge != null ? desk.rowOf(desk.edge!) : null) ?? desk.selectedRow ?? 0;
    final page = max(1, (_scroll.position.viewportDimension / rowHeight).floor() - 1);
    final to = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowDown => at + 1,
      LogicalKeyboardKey.arrowUp => at - 1,
      LogicalKeyboardKey.pageDown => at + page,
      LogicalKeyboardKey.pageUp => at - page,
      LogicalKeyboardKey.home => 0,
      LogicalKeyboardKey.end => last,
      _ => null,
    };
    if (to == null) return KeyEventResult.ignored;
    _byKeys = true;
    final next = to.clamp(0, last);
    if (next != at && more) {
      desk.pickUpTo(desk.row(next).id);
      _reveal(next, barely: true);
    } else if (next != at) {
      _pick(next, barely: true);
    }
    return KeyEventResult.handled;
  }

  void _menu(BuildContext context, CommitRow c, Offset at) {
    final now = desk.selectedRow, other = now != null && desk.selected != c.id, on = desk.several && desk.isPicked(c.id);
    showPaperMenu(context, at: at, width: 300, [
      if (other || on) MenuEntry(on ? 'Leave this one out' : 'Pick this one, too', note: on ? '' : 'To cherry-pick or revert them together', onTap: () => desk.togglePick(c.id)),
      if (other && !desk.several) MenuEntry('Pick everything up to here', note: 'Or hold Shift and click', onTap: () => desk.pickUpTo(c.id)),
      if (other && !desk.several)
        MenuEntry(
          'Compare with the selected one',
          note: 'Or hold Ctrl and click',
          onTap: () {
            final [older, newer] = [
              for (final r in desk.rowOf(c.id)! > now ? [c, desk.row(now)] : [desk.row(now), c]) Version.commit(r.id, r.summary),
            ];
            widget.onBoth(older, newer);
          },
        ),
      MenuEntry(
        'Copy the hash',
        onTap: () {
          Clipboard.setData(ClipboardData(text: c.id));
          desk.say(Message('Copied ${c.id.substring(0, 7)}'));
        },
      ),
    ]);
  }

  Offset? _duckPlace() {
    if (desk.state.headRow == null) return null;
    final t = _swim.value, lanes = _lanes;
    final x = (_floats ? _grow : _swimX).transform(t), y = (_floats ? _grow : _swimY).transform(t);
    final (r0, l0) = _duckFrom;
    final (r1, l1) = _duckTo;
    return Offset(lanes.x(l0) + (lanes.x(l1) - lanes.x(l0)) * x, (r0 + (r1 - r0) * y) * rowHeight + rowHeight / 2 - _offset());
  }

  @override
  Widget build(BuildContext context) {
    final motion = MotionScope.of(context), state = desk.state, own = desk.here?.color ?? 1;
    final selected = desk.selectedRow;
    return Focus(
      focusNode: _focus,
      onKeyEvent: _key,
      onFocusChange: (v) => setState(() => _focused = v),
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        label: 'Commits',
        child: Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(
              child: CustomPaint(
                painter: RiverPainter(offset: _offset, lanes: () => _lanes, count: desk.count, rowOf: desk.row, own: own, ends: state.complete && !state.shallow, moves: _moves),
              ),
            ),
            RepaintBoundary(
              child: CustomPaint(
                painter: DropsPainter(
                  motion: motion,
                  offset: _offset,
                  lanes: () => _lanes,
                  count: desk.count,
                  rowOf: desk.row,
                  own: own,
                  ends: state.complete && !state.shallow,
                  moves: Listenable.merge([_moves, motion]),
                ),
              ),
            ),
            RawScrollbar(
              controller: _scroll,
              thumbColor: const Color(0x99a9ccc2),
              radius: const Radius.circular(4),
              thickness: 7,
              minThumbLength: 48,
              crossAxisMargin: 4,
              mainAxisMargin: 6,
              child: ScrollConfiguration(
                behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
                child: ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.only(top: _top),
                  itemExtent: rowHeight,
                  itemCount: desk.count + 1,
                  itemBuilder: (context, i) => i == desk.count
                      ? _end()
                      : _Row(
                          desk.row(i),
                          sign: desk.signs[desk.row(i).id]?.state,
                          lanes: _laneMove,
                          lanesNow: () => _lanes,
                          selected: desk.several ? desk.isPicked(desk.row(i).id) : i == selected,
                          onMenu: (at) => _menu(context, desk.row(i), at),
                          ringed: i == selected && _focused && FocusManager.instance.highlightMode == FocusHighlightMode.traditional && _byKeys,
                          faded: !desk.matches(i) || desk.ruledOut(i),
                          mark: desk.markOf(desk.row(i).id),
                          onTap: () {
                            _byKeys = false;
                            _focus.requestFocus();
                            final keys = HardwareKeyboard.instance;
                            if (keys.isShiftPressed && selected != null) return desk.pickUpTo(desk.row(i).id);
                            if (desk.several && (keys.isControlPressed || keys.isMetaPressed)) return desk.togglePick(desk.row(i).id);
                            if (selected != null && selected != i && (keys.isControlPressed || keys.isMetaPressed)) {
                              // newer ones are further up
                              final [older, newer] = [
                                for (final r in [max(i, selected), min(i, selected)]) Version.commit(desk.row(r).id, desk.row(r).summary),
                              ];
                              return widget.onBoth(older, newer);
                            }
                            desk.select(desk.row(i).id);
                          },
                        ),
                ),
              ),
            ),
            IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: SwimmerPainter(motion: motion, place: _duckPlace, moves: _moves),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The last commit was picked with the keyboard, which gets a ring around it.
  bool _byKeys = true;

  /// Where a clone stops that got only the recent part of the history.
  Widget _cut() {
    final from = desk.state.remote, free = desk.busy == null;
    Widget button(String text, int more) => Tap(
      onTap: free ? () => desk.getOlder(more) : null,
      color: Ink.pill,
      height: 40,
      center: true,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Text(
        text,
        style: Type.ui(
          size: 15,
          weight: FontWeight.w600,
          color: Ink.foam.withValues(alpha: free ? 1 : .5),
        ),
      ),
    );
    return Row(
      spacing: 8,
      children: [
        Flexible(
          child: Text(
            from == null ? 'Older commits aren\'t on this computer' : 'Older ones are on $from',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Type.ui(size: 14, color: Ink.haze),
          ),
        ),
        if (from != null) ...[button('Get ${Desk.someOlder} more', Desk.someOlder), button('Get all', 0)],
      ],
    );
  }

  Widget _end() {
    if (desk.state.complete && desk.state.shallow) {
      return ListenableBuilder(
        listenable: _laneMove,
        builder: (_, child) => Padding(padding: EdgeInsets.fromLTRB(_lanes.gutter + 16, 8, 16, 0), child: child),
        child: _cut(),
      );
    }
    final old = desk.state.hidden, away = desk.away.length;
    final missing = [if (away > 0) plural(away, 'hidden branch'), if (old > 0) plural(old, 'old branch')].join(' and ');
    final text = !desk.state.complete ? 'Reading the rest' : (missing.isEmpty ? 'The first commit' : 'The first commit. $missing ${old + away == 1 ? 'isn\'t' : 'aren\'t'} drawn.');
    return ListenableBuilder(
      listenable: _laneMove,
      builder: (_, _) => Padding(
        padding: EdgeInsets.fromLTRB(_lanes.gutter + 16, 18, 16, 0),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Type.ui(size: 14, color: Ink.haze),
        ),
      ),
    );
  }
}

class _Row extends StatefulWidget {
  const _Row(
    this.commit, {
    required this.sign,
    required this.mark,
    required this.lanes,
    required this.lanesNow,
    required this.selected,
    required this.ringed,
    required this.faded,
    required this.onTap,
    required this.onMenu,
  });
  final CommitRow commit;

  /// What came of checking its signature, if it has one and that is done.
  final SignState? sign;

  /// What you found out about it while looking for what broke.
  final HuntMark? mark;
  final Listenable lanes;
  final Lanes Function() lanesNow;
  final bool selected, ringed, faded;
  final VoidCallback onTap;
  final ValueChanged<Offset> onMenu;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.commit, on = widget.selected, dim = on ? Ink.dim : Ink.mist;
    final who = c.you ? 'You' : c.author, when = ago(c.time), hash = c.id.substring(0, 7);
    final text = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          c.summary,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Type.ui(size: 17, weight: FontWeight.w600, height: 24 / 17, color: on ? Ink.ink : Ink.foam),
        ),
        SizedBox(
          height: 23,
          child: LayoutBuilder(
            builder: (_, box) => Row(
              children: [
                if (c.refs.isNotEmpty)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: max(0, box.maxWidth - 110)),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      physics: const NeverScrollableScrollPhysics(),
                      child: Row(
                        children: [
                          for (final r in c.refs)
                            Padding(
                              padding: const EdgeInsets.only(right: 7),
                              child: _Chip(r, on: on),
                            ),
                        ],
                      ),
                    ),
                  ),
                Expanded(
                  child: Text(
                    c.known ? '$who, $when' : when,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Type.ui(size: 14, color: dim),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
    final tab = Container(
      height: 58,
      margin: const EdgeInsets.only(top: 2, bottom: 2),
      padding: const EdgeInsets.only(left: 16, right: 22),
      foregroundDecoration: widget.ringed
          ? BoxDecoration(
              border: Border.all(color: Ink.ringOnPaper, width: 3),
              borderRadius: const BorderRadius.horizontal(left: Radius.circular(18)),
            )
          : null,
      decoration: _hovered && !on
          ? const BoxDecoration(
              color: Color(0x1a96d7c6),
              borderRadius: BorderRadius.horizontal(left: Radius.circular(18)),
            )
          : null,
      child: Row(
        children: [
          Expanded(child: text),
          if (widget.mark case final m?) ...[const SizedBox(width: 12), Tip(HuntSign.word(m), child: HuntSign(m, onPaper: on))],
          if (c.signed != null) ...[const SizedBox(width: 12), Tip(signWord(widget.sign), child: SignMark(widget.sign, onPaper: on))],
          if (MediaQuery.sizeOf(context).width > 1180) ...[const SizedBox(width: 16), Text(hash, style: Type.mono(13, color: dim))],
        ],
      ),
    );
    return Semantics(
      button: true,
      selected: on,
      label:
          '${c.summary}, $who, $when${c.signed == null ? '' : ', ${signWord(widget.sign)}'}${widget.mark == null ? '' : ', ${HuntSign.word(widget.mark!)}'}${c.refs.isEmpty ? '' : ', ${c.refs.map((r) => r.name).join(', ')}'}',
      excludeSemantics: true,
      onTap: widget.onTap,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onSecondaryTapUp: (e) => widget.onMenu(e.globalPosition),
          child: AnimatedOpacity(
            opacity: widget.faded ? .28 : 1,
            duration: MotionScope.time(context, 250),
            child: ListenableBuilder(
              listenable: widget.lanes,
              builder: (_, child) {
                final lanes = widget.lanesNow(), disc = min(32.0, max(16.0, lanes.gap * .95));
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    if (!c.here)
                      Positioned(
                        left: lanes.x(c.lane) - disc / 2,
                        top: rowHeight / 2 - disc / 2,
                        child: _Disc(initials(c.author, you: c.you), Ink.lane(c.color), disc),
                      ),
                    Positioned.fill(left: lanes.gutter, child: child!),
                  ],
                );
              },
              child: on
                  ? Stack(
                      clipBehavior: Clip.none,
                      children: [
                        const Positioned.fill(top: 2, bottom: 2, child: CustomPaint(painter: PaperTab())),
                        tab,
                      ],
                    )
                  : tab,
            ),
          ),
        ),
      ),
    );
  }
}

class _Disc extends StatelessWidget {
  const _Disc(this.text, this.color, this.size);
  final String text;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: Ink.deep,
      shape: BoxShape.circle,
      border: Border.all(color: color, width: 3),
    ),
    child: size < 28
        ? null
        : Text(
            text,
            maxLines: 1,
            softWrap: false,
            textScaler: TextScaler.noScaling,
            style: Type.ui(size: 13, weight: FontWeight.w700, height: 1, color: color),
          ),
  );
}

/// A branch or tag at a commit.
class _Chip extends StatelessWidget {
  const _Chip(this.ref, {required this.on});
  final RefName ref;
  final bool on;

  @override
  Widget build(BuildContext context) {
    final filled = ref.kind == RefKind.local, lane = Ink.lane(ref.color);
    final text = filled ? (on ? Ink.onSolid : Ink.onAccent) : (on ? Ink.ink : Ink.foam);
    return Container(
      constraints: const BoxConstraints(maxWidth: 260),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: filled ? (on ? Ink.solid : lane) : null,
        borderRadius: BorderRadius.circular(7),
        border: filled ? null : Border.all(color: on ? Ink.ink : (ref.kind == RefKind.tag ? Ink.haze : lane), width: 1.5),
      ),
      child: Text(
        ref.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Type.ui(size: 13, weight: FontWeight.w600, height: (filled ? 21 : 18) / 13, color: text),
      ),
    );
  }
}
