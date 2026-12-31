import 'dart:async';
import 'dart:math';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Ink;

import '../look/ink.dart';
import '../look/motion.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/water.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/filter.dart';
import '../model/shell.dart';
import 'branches.dart';
import 'change_sheet.dart';
import 'changes.dart';
import 'checks.dart';
import 'compare.dart';
import 'review.dart';
import 'commit_sheet.dart';
import 'dig.dart';
import 'find.dart';
import 'header.dart';
import 'history.dart';
import 'keys.dart';
import 'merge.dart';
import 'own.dart';
import 'repositories.dart';
import 'requests.dart';
import 'settings.dart';
import 'several.dart';
import 'tabs.dart';
import 'tags.dart';
import 'steps.dart';
import 'sieve.dart';
import 'told.dart';
import 'updates.dart';

/// The whole window: water on the left, a sheet of paper on the right that is as wide as the screen needs.
class Frame extends StatefulWidget {
  const Frame({super.key, required this.shell});
  final Shell shell;

  @override
  State<Frame> createState() => _FrameState();
}

class _FrameState extends State<Frame> with SingleTickerProviderStateMixin {
  static const _curve = Cubic(.6, 0, .2, 1);
  late final _slide = AnimationController(vsync: this, value: 1);
  late final AppLifecycleListener _life;
  final _list = GlobalKey<RiverListState>();
  final _filter = TextEditingController(), _filterFocus = FocusNode(), _filesFocus = FocusNode(), _reposFocus = FocusNode();
  final _mergeKeys = MergeKeys();

  Shell get shell => widget.shell;
  late Screen _screen = shell.screen;
  late bool _large = shell.large;
  Desk? _desk;

  /// The share of the window the sheet had when it started to move, and the one it has now.
  double _from = 0, _share = 0;

  /// How narrow and how wide the details of a commit can be: from a third to half of the window.
  static (double, double) _room(double w) {
    final least = max(w / 3, 400.0);
    return (least, max(w / 2, least));
  }

  double _details(double w) {
    final (least, most) = _room(w);
    final own = shell.settings.details;
    return (own == null ? min(w * .41, 700.0) : w * own).clamp(least, most);
  }

  /// Gives the details of a commit another width, or the usual one.
  void _widen(double? to, double w) {
    final (least, most) = _room(w);
    setState(() => shell.settings.details = to == null ? null : to.clamp(least, most) / w);
    shell.settings.save();
  }

  double _wide(Screen s, double w) => switch (s) {
    Screen.history => _details(w),
    Screen.changes => min(w * .64, w - 340),
    Screen.merge => min(w * .5, w - 420),
    Screen.repositories => 0,
  };

  @override
  void initState() {
    super.initState();
    shell
      ..addListener(_changed)
      ..ask = ((q) => showQuestion(context, q))
      ..compare = ((from, to) => showCompare(context, shell, from: from, to: to))
      ..reviewTree = ((tree) => showReview(context, shell, tree))
      ..showRun = ((run) => showRun(context, shell, run))
      ..filterForm = () {
        final desk = shell.desk;
        if (desk == null || desk.count == 0) return;
        if (_large) shell.enlarge(false);
        shell.goTo(Place.history);
        showSieve(context, desk, _filter);
      }
      ..forges.onChecks = ((id) => showChecks(context, shell, id))
      ..showCommit = (id) {
        shell.goTo(Place.history);
        shell.desk!.select(id);
        _list.currentState?.reveal(id);
      };
    _life = AppLifecycleListener(
      onResume: () => shell.focus(true),
      onInactive: () => shell.focus(false),
      onExitRequested: () async => await shell.mayLeave() ? AppExitResponse.exit : AppExitResponse.cancel,
    );
    HardwareKeyboard.instance.addHandler(_key);
    _drops.setMethodCallHandler(_dropped);
    _changed();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    _drops.setMethodCallHandler(null);
    _life.dispose();
    shell.removeListener(_changed);
    _slide.dispose();
    _filter.dispose();
    _filterFocus.dispose();
    _filesFocus.dispose();
    _reposFocus.dispose();
    super.dispose();
  }

  /// The window of each system tells here what is dragged over it. See `linux/runner/drops.cc` and its likes.
  static const _drops = MethodChannel('merganser/drops');

  /// Something is being held over the window.
  bool _held = false;

  Future<void> _dropped(MethodCall call) async {
    if (!mounted) return;
    // a question on screen has to be answered first
    final free = ModalRoute.of(context)?.isCurrent ?? false;
    final held = free && call.method == 'over' && call.arguments == true;
    if (held != _held) setState(() => _held = held);
    if (free && call.method == 'drop') unawaited(shell.dropped((call.arguments as List).cast<String>()));
  }

  void _changed() {
    if (_desk != shell.desk) {
      _desk = shell.desk;
      _filter.text = _desk?.filter ?? '';
    }
    if (shell.screen != _screen || shell.large != _large) {
      _screen = shell.screen;
      _large = shell.large;
      _from = _share;
      _slide.duration = MotionScope.time(context, 320);
      _slide.forward(from: 0);
      // typing shouldn't go to a field that is out of sight
      FocusManager.instance.primaryFocus?.unfocus();
    }
    if (mounted) setState(() {});
  }

  bool _key(KeyEvent e) {
    if (e is! KeyDownEvent || !mounted || ModalRoute.of(context)?.isCurrent != true) return false;
    final keys = HardwareKeyboard.instance, held = Theme.of(context).platform == TargetPlatform.macOS ? keys.isMetaPressed : keys.isControlPressed;
    if (e.logicalKey == LogicalKeyboardKey.f5) {
      keys.isShiftPressed && shell.desk != null && _screen != Screen.repositories ? shell.fetch() : shell.desk?.lookAgain();
      return true;
    }
    if (e.logicalKey == LogicalKeyboardKey.f1) {
      showKeys(context);
      return true;
    }
    if (e.logicalKey == LogicalKeyboardKey.escape) {
      if (_screen == Screen.merge && shell.desk?.writing != null) {
        // nothing you typed gets lost
        shell.desk!.stopWriting();
        return true;
      }
      if (_large) {
        shell.enlarge(false);
        return true;
      }
      if (_filterFocus.hasFocus || (_screen == Screen.history && _filter.text.isNotEmpty)) {
        _filter.clear();
        shell.desk?.search('');
        _filterFocus.unfocus();
        return true;
      }
      if (_screen == Screen.history && (shell.desk?.several ?? false)) {
        shell.desk!.select(shell.desk!.selected!);
        return true;
      }
      if (shell.desk case final d? when _screen == Screen.changes) {
        if (d.severalFiles) {
          d.dropFilePicks();
          return true;
        }
        if (d.filtering || d.fileFilter.text.isNotEmpty) {
          d.stopFiltering();
          _filesFocus.unfocus();
          return true;
        }
      }
      if (shell.message != null) {
        shell.hush();
        return true;
      }
      return false;
    }
    // Cmd+Tab belongs to macOS, so this is Ctrl everywhere
    if (e.logicalKey == LogicalKeyboardKey.tab && keys.isControlPressed && !keys.isAltPressed && shell.tabs.isNotEmpty) {
      shell.walkTabs(keys.isShiftPressed ? -1 : 1);
      return true;
    }
    if (!held || keys.isAltPressed) return false;
    final desk = shell.desk;
    if (keys.isShiftPressed && [LogicalKeyboardKey.keyP, LogicalKeyboardKey.keyL, LogicalKeyboardKey.keyB].contains(e.logicalKey)) {
      // these change something, so only where you see in which repository
      if (desk == null || _screen == Screen.repositories) return true;
      switch (e.logicalKey) {
        case LogicalKeyboardKey.keyP:
          shell.push();
        case LogicalKeyboardKey.keyL:
          shell.pull();
        default:
          if (desk.busy == null && desk.state.head != null) shell.askBranch();
      }
      return true;
    }
    switch (e.logicalKey) {
      case LogicalKeyboardKey.keyK || LogicalKeyboardKey.keyP:
        showFind(context, shell, _list);
      case LogicalKeyboardKey.keyF when keys.isShiftPressed:
        if (desk?.state.head != null) showDig(context, shell);
      case LogicalKeyboardKey.keyF when _screen == Screen.changes && !_large && (desk?.changes?.isNotEmpty ?? false):
        desk!.startFiltering();
        _filesFocus.requestFocus();
      case LogicalKeyboardKey.keyF when _screen == Screen.repositories && shell.settings.repositories.length >= RepositoriesScreen.filterFrom:
        _reposFocus.requestFocus();
      case LogicalKeyboardKey.keyF:
        _screen == Screen.history && !_large && desk!.count > 0 ? _filterFocus.requestFocus() : showFind(context, shell, _list);
      case LogicalKeyboardKey.keyB when desk != null && desk.state.branches.isNotEmpty:
        showBranches(context, shell, _list);
      case LogicalKeyboardKey.keyT when keys.isShiftPressed:
        unawaited(shell.reopenTab());
      case LogicalKeyboardKey.keyT when desk?.state.head != null:
        showTags(context, shell);
      case LogicalKeyboardKey.keyR when desk != null:
        showRequests(context, shell);
      case LogicalKeyboardKey.keyE when _large || shell.canEnlarge:
        shell.enlarge(!_large);
      case LogicalKeyboardKey.equal || LogicalKeyboardKey.add || LogicalKeyboardKey.numpadAdd:
        shell.stepText(1);
      case LogicalKeyboardKey.minus || LogicalKeyboardKey.numpadSubtract:
        shell.stepText(-1);
      case LogicalKeyboardKey.comma:
        showSettings(context, shell);
      case LogicalKeyboardKey.keyO:
        shell.chooseFolder();
      case LogicalKeyboardKey.keyW when shell.tab != null:
        shell.closeTab(shell.tab!);
      case LogicalKeyboardKey.keyZ when desk != null && _screen != Screen.repositories && !keys.isShiftPressed:
        // in a field, this takes back what you typed
        if (FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() != null) return false;
        if (shell.message?.step case final step? when step.needs == Needs.haste || desk.steps.contains(step)) {
          shell.hush();
          unawaited(desk.takeBack(step, tell: true));
        } else {
          // nothing on the screen says what it would be, so you see it first
          showSteps(context, shell);
        }
      case LogicalKeyboardKey.keyL when desk != null:
        showTold(context, shell);
      case LogicalKeyboardKey.digit1 when desk != null:
        shell.goTo(Place.history);
      case LogicalKeyboardKey.digit2 when desk != null:
        shell.goTo(Place.changes);
      case LogicalKeyboardKey.digit3 when desk?.merging ?? false:
        shell.goTo(Place.merge);
      case LogicalKeyboardKey.digit0:
        shell.showLibrary();
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when _screen == Screen.merge:
        desk!.goOn();
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when _screen == Screen.changes:
        // what is ticked and the message are next to the details
        _large ? shell.enlarge(false) : desk!.commit(push: keys.isShiftPressed && desk.canPushAlong);
      default:
        return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (shell.tabs.length > 1) TabStrip(shell, key: const ValueKey('tabs')),
      Expanded(
        key: const ValueKey('window'),
        child: Stack(fit: StackFit.expand, children: [_window(), if (_held) const _DropHere()]),
      ),
    ],
  );

  Widget _window() => LayoutBuilder(
    builder: (context, box) {
      final size = box.biggest, side = _wide(_screen, size.width), sheet = _large ? size.width : side, desk = shell.desk, narrow = size.width <= narrowWindow;
      Widget? filter;
      if (desk != null && _screen == Screen.history && desk.count > 0) {
        filter = FilterField(
          desk: desk,
          controller: _filter,
          focus: _filterFocus,
          onNext: () => _list.currentState?.nextHit(),
          onCode: () => showDig(context, shell, text: CommitFilter.parse(_filter.text).words.join(' ')),
          onForm: () => showSieve(context, desk, _filter),
          height: narrow ? 44 : 48,
        );
      }
      return Stack(
        children: [
          const Positioned.fill(child: Water()),
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            // large details only cover it, so that everything is in its place afterwards
            width: size.width - side + 1,
            child: _Covered(
              covered: _large,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Header(shell: shell, filter: narrow ? null : filter),
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        // stays alive behind the other screens, so the river can move on when you come back
                        if (desk != null)
                          _Hidden(
                            hidden: _screen != Screen.history,
                            child: HistoryScreen(shell: shell, desk: desk, list: _list, filter: narrow ? filter : null),
                          ),
                        switch (_screen) {
                          Screen.changes => Rise(
                            key: ValueKey(('changes', desk)),
                            ms: 250,
                            child: ChangesScreen(shell: shell, desk: desk!, filterFocus: _filesFocus),
                          ),
                          Screen.merge => Rise(
                            key: ValueKey(('merge', desk)),
                            ms: 250,
                            child: MergeScreen(desk: desk!, keys: _mergeKeys),
                          ),
                          Screen.repositories => Rise(
                            key: const ValueKey('repositories'),
                            ms: 250,
                            child: RepositoriesScreen(shell: shell, filterFocus: _reposFocus),
                          ),
                          Screen.history => const SizedBox(),
                        },
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          AnimatedBuilder(
            animation: _slide,
            builder: (_, child) {
              _share = _from + (sheet / size.width - _from) * _curve.transform(_slide.value);
              return Positioned(top: 0, bottom: 0, right: 0, width: _share * size.width, child: child!);
            },
            child: ClipRect(
              child: ColoredBox(
                color: Ink.paper,
                child: OverflowBox(
                  alignment: Alignment.topRight,
                  minWidth: sheet,
                  maxWidth: sheet,
                  child: Ground(
                    paper: true,
                    child: FocusTraversalGroup(
                      child: desk == null
                          ? const SizedBox()
                          : Stack(
                              // what one repository had open says nothing about the next
                              key: ObjectKey(desk),
                              fit: StackFit.expand,
                              children: [
                                switch (_screen) {
                                  Screen.history => desk.several ? SeveralSheet(shell: shell, desk: desk) : CommitSheet(shell: shell, desk: desk),
                                  Screen.changes => ChangeSheet(shell: shell, desk: desk),
                                  Screen.merge => MergeSheet(shell: shell, desk: desk, keys: _mergeKeys),
                                  Screen.repositories => const SizedBox(),
                                },
                                const _Veil(),
                                Align(
                                  alignment: Alignment.topCenter,
                                  child: FlowLine(
                                    on: (_screen == Screen.history && desk.readingCommit) || (_screen == Screen.changes && desk.readingChange) || (_screen == Screen.merge && desk.readingLines),
                                  ),
                                ),
                                if (_large || shell.canEnlarge) Positioned(left: 40, top: 20, child: _Size(shell)),
                              ],
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (desk != null && _screen == Screen.history && !_large && _room(size.width).$2 > _room(size.width).$1)
            Positioned(
              top: 0,
              bottom: 0,
              // mostly on the paper, as the bar that scrolls the river is next to it
              right: side - _Edge.width + 2,
              width: _Edge.width,
              child: _Edge(wide: side, window: size.width, onWide: (to) => _widen(to, size.width)),
            ),
          Align(
            alignment: Alignment.topCenter,
            child: FlowLine(on: shell.doing != null || (desk?.looking ?? false) || (desk?.settling ?? false)),
          ),
          Positioned(
            top: 20,
            right: 28,
            child: _Actions(shell: shell, list: _list, roomy: sheet == 0 || sheet >= 520),
          ),
          Positioned(
            right: 28,
            bottom: 28,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              spacing: 10,
              children: [
                ?UpdateNews.of(context, shell),
                if (shell.message case final m?) _Say(key: ValueKey(shell.said), shell: shell, message: m),
                if (shell.doing case final text?) _Doing(text, key: const ValueKey('doing')),
              ],
            ),
          ),
        ],
      );
    },
  );
}

/// The edge of the paper, which you can drag to make the details wider. A double click gives them their usual width.
class _Edge extends StatefulWidget {
  const _Edge({required this.wide, required this.window, required this.onWide});
  final double wide, window;
  final ValueChanged<double?> onWide;

  static const width = 12.0;

  @override
  State<_Edge> createState() => _EdgeState();
}

class _EdgeState extends State<_Edge> {
  bool _over = false, _held = false;

  /// How far from the edge it was taken hold of.
  double _grip = 0;

  @override
  Widget build(BuildContext context) {
    final on = _over || _held;
    void step(double by) => widget.onWide(widget.wide + by * widget.window);
    return Semantics(
      slider: true,
      label: 'Width of the details',
      value: '${(widget.wide / widget.window * 100).round()}%',
      increasedValue: 'Wider',
      decreasedValue: 'Narrower',
      onIncrease: () => step(.03),
      onDecrease: () => step(-.03),
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        onEnter: (_) => setState(() => _over = true),
        onExit: (_) => setState(() => _over = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onDoubleTap: () => widget.onWide(null),
          onHorizontalDragStart: (d) => setState(() {
            _held = true;
            _grip = widget.wide + d.globalPosition.dx;
          }),
          onHorizontalDragUpdate: (d) => widget.onWide(_grip - d.globalPosition.dx),
          onHorizontalDragEnd: (_) => setState(() => _held = false),
          onHorizontalDragCancel: () => setState(() => _held = false),
          child: Align(
            alignment: const Alignment(-.2, 0),
            child: AnimatedContainer(
              duration: MotionScope.time(context, 120),
              width: 4,
              height: on ? 72 : 40,
              decoration: BoxDecoration(color: on ? Ink.ringOnPaper : Ink.outline, borderRadius: BorderRadius.circular(2)),
            ),
          ),
        ),
      ),
    );
  }
}

/// Gives the details the whole window, and takes it back.
class _Size extends StatelessWidget {
  const _Size(this.shell);
  final Shell shell;

  @override
  Widget build(BuildContext context) {
    final large = shell.large;
    return Tap(
      onTap: () => shell.enlarge(!large),
      label: large ? 'Back' : 'Open it large',
      tip: large ? 'Back (Esc)' : 'Open it large (Ctrl+E)',
      line: Ink.ink,
      hover: Ink.ink.withValues(alpha: .1),
      radius: 99,
      height: 48,
      padding: large ? const EdgeInsets.only(left: 16, right: 20) : EdgeInsets.zero,
      center: true,
      child: large
          ? Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 9,
              children: [
                MarkIcon(Mark.back, color: Ink.ink),
                Text(
                  'Back',
                  style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
                ),
              ],
            )
          : SizedBox(
              width: 48,
              child: Center(child: MarkIcon(Mark.expand, color: Ink.ink)),
            ),
    );
  }
}

/// Keeps what lies under large details out of reach.
class _Covered extends StatelessWidget {
  const _Covered({required this.covered, required this.child});
  final bool covered;
  final Widget child;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    excluding: covered,
    child: ExcludeFocus(
      excluding: covered,
      child: FocusTraversalGroup(child: child),
    ),
  );
}

/// Keeps a screen alive but out of sight, out of reach and at rest.
class _Hidden extends StatelessWidget {
  const _Hidden({required this.hidden, required this.child});
  final bool hidden;
  final Widget child;

  @override
  Widget build(BuildContext context) => Offstage(
    offstage: hidden,
    child: TickerMode(
      enabled: !hidden,
      child: ExcludeFocus(excluding: hidden, child: child),
    ),
  );
}

/// Lets what scrolls under the buttons fade away.
class _Veil extends StatelessWidget {
  const _Veil();

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: IgnorePointer(
      child: SizedBox(
        height: 92,
        width: double.infinity,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Ink.paper, Ink.paper, Ink.paper.withValues(alpha: 0)], stops: [0, .78, 1]),
          ),
        ),
      ),
    ),
  );
}

/// Find, and whatever there is to do with the server.
class _Actions extends StatelessWidget {
  const _Actions({required this.shell, required this.list, required this.roomy});
  final Shell shell;

  /// Whether there is a place for the settings, too. Without it, they are one click away with the repositories.
  final bool roomy;
  final GlobalKey<RiverListState> list;

  @override
  Widget build(BuildContext context) {
    final screen = shell.screen, desk = shell.desk, water = screen == Screen.repositories, ink = water ? Ink.foam : Ink.ink;
    return Ground(
      paper: !water,
      child: Row(
        spacing: 10,
        children: [
          if (roomy && !water && shell.forges.home != null)
            Tap(
              onTap: () => showRequests(context, shell),
              label: '${requestsTitle(shell.forges.home!.kind)} and issues',
              tip: '${requestsTitle(shell.forges.home!.kind)} and issues (Ctrl+R)',
              line: ink,
              hover: ink.withValues(alpha: .1),
              radius: 99,
              height: 48,
              center: true,
              child: SizedBox(
                width: 48,
                child: Center(child: MarkIcon(Mark.proposal, size: 18, width: 1.8, color: ink)),
              ),
            ),
          if (roomy)
            Tap(
              onTap: () => showSettings(context, shell),
              label: 'Settings',
              tip: 'Settings (Ctrl+,)',
              line: ink,
              hover: ink.withValues(alpha: .1),
              radius: 99,
              height: 48,
              center: true,
              child: SizedBox(
                width: 48,
                child: Center(child: MarkIcon(Mark.sliders, width: 2, color: ink)),
              ),
            ),
          Tap(
            onTap: () => showFind(context, shell, list),
            label: 'Find',
            line: ink,
            hover: ink.withValues(alpha: .1),
            radius: 99,
            height: 48,
            padding: const EdgeInsets.only(left: 15, right: 18),
            center: true,
            child: DefaultTextStyle(
              style: Type.ui(color: ink),
              child: const FindLabel(),
            ),
          ),
          if (desk != null && desk.state.remote != null && (screen == Screen.history || screen == Screen.changes)) _Sync(desk),
        ],
      ),
    );
  }
}

class _Sync extends StatelessWidget {
  const _Sync(this.desk);
  final Desk desk;

  @override
  Widget build(BuildContext context) {
    final busy = desk.talking, hot = busy || desk.ahead > 0 || desk.behind > 0 || desk.unpublished;
    final text = busy
        ? desk.busy!
        : desk.rewritten
        ? 'Force push'
        : desk.behind > 0
        ? 'Pull ${desk.behind}'
        : desk.ahead > 0
        ? 'Push ${desk.ahead}'
        : desk.unpublished
        ? 'Publish'
        : 'Fetch';
    final tip = busy
        ? 'Click to stop'
        : desk.rewritten
        ? '${desk.here!.upstream} still has the old version of your commits'
        : desk.behind > 0 && desk.ahead > 0
        ? '${desk.ahead} of yours to push after that'
        : null;
    return Tip(
      tip ?? (desk.here?.upstream ?? desk.state.remote!),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(99),
        child: Stack(
          children: [
            Tap(
              onTap: busy ? desk.session.stop : (desk.busy != null ? null : desk.sync),
              color: hot ? Ink.accent : Ink.pill,
              radius: 99,
              height: 48,
              inset: true,
              padding: const EdgeInsets.symmetric(horizontal: 22),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 60),
                child: Center(
                  widthFactor: 1,
                  child: Text(
                    text,
                    style: Type.ui(weight: FontWeight.w700, color: hot ? Ink.onAccent : Ink.foam),
                  ),
                ),
              ),
            ),
            if (busy) Positioned(left: 0, right: 0, bottom: 0, height: 6, child: _Progress(() => desk.progress)),
          ],
        ),
      ),
    );
  }
}

/// A bar that follows the real progress, and keeps creeping while there is no news.
class _Progress extends StatefulWidget {
  const _Progress(this.value);
  final double Function() value;

  @override
  State<_Progress> createState() => _ProgressState();
}

class _ProgressState extends State<_Progress> with SingleTickerProviderStateMixin {
  late final _time = AnimationController(vsync: this, duration: const Duration(minutes: 2))..forward();
  double _at = 0;

  @override
  void dispose() {
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _time,
    builder: (_, _) {
      final s = _time.value * 120, creep = .7 * (1 - exp(-s / 2.5));
      _at += (max(max(_at, creep), widget.value()) - _at) * .2;
      return FractionallySizedBox(
        alignment: Alignment.centerLeft,
        widthFactor: _at.clamp(0, 1),
        child: const ColoredBox(color: Ink.night),
      );
    },
  );
}

/// What the app is doing, where it says afterwards how that went.
class _Doing extends StatelessWidget {
  const _Doing(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Late(
    child: Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        constraints: BoxConstraints(maxWidth: min(620, MediaQuery.sizeOf(context).width - 56)),
        height: 60,
        padding: const EdgeInsets.symmetric(horizontal: 22),
        decoration: BoxDecoration(
          color: Ink.night,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Ink.fieldLine, width: 1.5),
          boxShadow: const [BoxShadow(color: Color(0x59000000), blurRadius: 44, offset: Offset(0, 16))],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 14,
          children: [
            Flexible(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.ui(weight: FontWeight.w600, color: Ink.foam),
              ),
            ),
            const Dots(color: Ink.accent, size: 6),
          ],
        ),
      ),
    ),
  );
}

/// What the app has to say, with a way to take it back.
class _Say extends StatefulWidget {
  const _Say({super.key, required this.shell, required this.message});
  final Shell shell;
  final Message message;

  @override
  State<_Say> createState() => _SayState();
}

class _SayState extends State<_Say> {
  bool _details = false;

  @override
  Widget build(BuildContext context) {
    final m = widget.message, room = MediaQuery.sizeOf(context).width - 56;
    void act() {
      widget.shell.hush();
      m.onAction!();
    }

    return Rise(
      ms: 300,
      child: MouseRegion(
        onEnter: (_) => widget.shell.hold(true),
        onExit: (_) => widget.shell.hold(false),
        child: Semantics(
          liveRegion: true,
          container: true,
          child: Container(
            constraints: BoxConstraints(maxWidth: min(620, room), minHeight: 60),
            padding: const EdgeInsets.fromLTRB(22, 8, 8, 8),
            decoration: BoxDecoration(
              color: Ink.night,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Ink.fieldLine, width: 1.5),
              boxShadow: const [BoxShadow(color: Color(0x59000000), blurRadius: 44, offset: Offset(0, 16))],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 8, bottom: 8, right: 14),
                        child: Text(
                          m.text,
                          style: Type.ui(weight: FontWeight.w600, color: Ink.foam),
                        ),
                      ),
                    ),
                    if (m.detail.isNotEmpty)
                      Tap(
                        onTap: () => setState(() => _details = !_details),
                        height: 44,
                        center: true,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        child: Text(
                          _details ? 'Less' : 'Details',
                          style: Type.ui(weight: FontWeight.w600, color: Ink.calm),
                        ),
                      ),
                    if (m.action != null)
                      Tap(
                        onTap: act,
                        color: Ink.accent,
                        height: 44,
                        center: true,
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        child: Text(
                          m.action!,
                          style: Type.ui(weight: FontWeight.w700, color: Ink.onAccent),
                        ),
                      ),
                    if (m.trouble)
                      Tap(
                        onTap: widget.shell.hush,
                        label: 'Close',
                        height: 44,
                        child: const SizedBox(
                          width: 44,
                          child: Center(child: MarkIcon(Mark.close, size: 14, color: Ink.calm)),
                        ),
                      )
                    else if (m.action == null)
                      const SizedBox(width: 6),
                  ],
                ),
                if (_details)
                  Container(
                    constraints: const BoxConstraints(maxHeight: 220),
                    margin: const EdgeInsets.only(right: 14, bottom: 10, top: 4),
                    child: SingleChildScrollView(
                      child: SelectableText(m.detail, style: Type.mono(13, height: 1.5, color: Ink.calm)),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Covers the window while a folder is held over it.
class _DropHere extends StatelessWidget {
  const _DropHere();

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Container(
      color: Ink.night.withValues(alpha: .86),
      padding: const EdgeInsets.all(28),
      child: Container(
        alignment: Alignment.center,
        decoration: BoxDecoration(
          border: Border.all(color: Ink.accent, width: 3),
          borderRadius: BorderRadius.circular(28),
        ),
        child: Text('Drop a folder to open it', style: Type.display(40, color: Ink.foam)),
      ),
    ),
  );
}
