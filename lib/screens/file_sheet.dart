import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Ink;

import '../engine/api/types.dart';
import '../look/code.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';

/// Shows the story of one file: the commits that changed it, or who last changed each line.
/// It ends at the commit [at], or at the file as it is now.
Future<void> showFile(BuildContext context, Shell shell, String path, {String? at, bool blame = false}) =>
    showPaper(context, label: 'The story of ${baseName(path)}', width: 1240, builder: (_) => _FileStory(shell, shell.desk!, path, at, blame));

/// The same for a file you changed. When it was renamed or deleted, that is about the file in the last commit.
void showChanged(BuildContext context, Shell shell, FileInfo f, {bool blame = false}) {
  final there = f.oldPath == null && f.state != FileState.deleted;
  showFile(context, shell, f.oldPath ?? f.path, at: there ? null : shell.desk!.state.head, blame: blame);
}

/// Whether git knows the file already.
bool hasStory(FileInfo f) => f.state != FileState.new_ || f.oldPath != null;

/// What is told about a commit next to the file's lines.
typedef _Change = ({String id, String path, String summary, String author, bool you, int time});

class _FileStory extends StatefulWidget {
  const _FileStory(this.shell, this.desk, this.path, this.at, this.blame);
  final Shell shell;
  final Desk desk;
  final String path;
  final String? at;
  final bool blame;

  @override
  State<_FileStory> createState() => _FileStoryState();
}

class _FileStoryState extends State<_FileStory> {
  static const _tall = 64.0;
  final _listScroll = ScrollController(), _diffScroll = ScrollController(), _blameScroll = ScrollController();
  final _diffSideways = Sideways(), _blameSideways = Sideways();
  final _listFocus = FocusNode();
  late bool _blaming = widget.blame;

  /// The version that is looked at, and what the file is called in it.
  late String _path = widget.path;
  late String? _at = widget.at;

  FileHistory? _history;
  int _most = 200;
  _Change? _change;
  DiffInfo? _diff;
  BlameInfo? _blame;

  /// The lines you picked by their numbers, and the one you started with.
  (int, int)? _marked;
  int _markedFrom = 0;

  /// The history is only about these lines, and this is what each commit did to them.
  (int, int)? _only;
  Map<String, DiffInfo> _did = const {};

  /// The origin of the lines you clicked on.
  int? _picked;
  String? _trouble, _diffTrouble;

  /// Counts what was asked for, because only the last answer matters.
  int _asked = 0;

  Shell get shell => widget.shell;
  Desk get desk => widget.desk;

  @override
  void initState() {
    super.initState();
    shell.addListener(_ways);
    _load();
  }

  @override
  void dispose() {
    shell.removeListener(_ways);
    // git may still be busy with a long story that nobody waits for any more
    if (identical(shell.desk, desk)) unawaited(desk.session.stopReading());
    for (final c in [_listScroll, _diffScroll, _blameScroll, _diffSideways, _blameSideways, _listFocus]) {
      c.dispose();
    }
    super.dispose();
  }

  late bool _loose = shell.settings.ignoreSpaces;

  /// Shows the open change another way.
  void _ways() {
    final loose = shell.settings.ignoreSpaces, c = _change, d = _diff;
    setState(() {});
    if (loose == _loose) return;
    _loose = loose;
    if (c != null) unawaited(_open(c, all: d != null && d.hidden == 0 && d.lines.length > 4000, again: true));
  }

  /// Reads what the open side needs and doesn't have yet.
  Future<void> _load() async {
    if (_blaming ? _blame != null : _history != null) return;
    if (_blaming) return _readBlame();
    return _readHistory();
  }

  Future<void> _reading(Future<void> Function(bool Function() current) work) async {
    final n = ++_asked;
    bool current() => mounted && n == _asked;
    setState(() => _trouble = null);
    try {
      await work(current);
    } on Problem catch (p) {
      if (current() && p.kind != ProblemKind.stopped) setState(() => _trouble = p.message);
    }
  }

  Future<void> _readHistory() => _reading((current) async {
    final FileHistory next;
    var did = const <String, DiffInfo>{};
    if (_only case (final first, final last)?) {
      final found = await desk.lineHistory(_path, from: _at, first: first, last: last, most: _most);
      next = FileHistory(steps: [for (final s in found.steps) s.step], more: found.more);
      did = {for (final s in found.steps) s.step.id: ?s.diff};
    } else {
      next = await desk.fileHistory(_path, from: _at, most: _most);
    }
    if (!current()) return;
    setState(() {
      _history = next;
      _did = did;
    });
    if (_change == null && next.steps.isNotEmpty) _open(_of(next.steps.first));
  });

  Future<void> _readBlame({bool all = false}) => _reading((current) async {
    final next = await desk.blame(_path, at: _at, all: all);
    if (current()) setState(() => _blame = next);
  });

  static _Change _of(FileStep s) => (id: s.id, path: s.path, summary: s.summary, author: s.author, you: s.you, time: s.time);

  Future<void> _open(_Change c, {bool all = false, bool again = false}) async {
    final how = _loose;
    setState(() {
      if (!all && !again) _diff = null;
      _change = c;
      _diffTrouble = null;
    });
    try {
      final next = _did[c.id] ?? await desk.session.commitDiff(id: c.id, path: c.path, all: all, loose: how);
      if (!mounted || _change != c || _loose != how) return;
      if (!all && !again) {
        _diffSideways.to(0);
        if (_diffScroll.hasClients) _diffScroll.jumpTo(0);
      }
      setState(() => _diff = next);
    } on Problem catch (p) {
      if (mounted && _change == c) setState(() => _diffTrouble = p.message);
    }
  }

  void _side(bool blaming) {
    if (blaming == _blaming) return;
    setState(() => _blaming = blaming);
    unawaited(_load());
  }

  /// Shows the commits that changed these lines, or with none all that changed the file.
  void _follow((int, int)? lines) {
    setState(() {
      _only = lines;
      _blaming = false;
      _history = null;
      _did = const {};
      _change = null;
      _diff = null;
      _most = 200;
    });
    unawaited(_load());
  }

  /// Picks a line, or all from the one before up to it.
  void _mark(int line, {required bool more}) {
    final to = line.clamp(1, _blame!.lines.length);
    if (!more || _marked == null) _markedFrom = to;
    final next = (min(_markedFrom, to), max(_markedFrom, to));
    if (next != _marked) setState(() => _marked = next);
  }

  static String _named((int, int) lines) => lines.$1 == lines.$2 ? 'line ${lines.$1}' : 'lines ${lines.$1} to ${lines.$2}';

  /// Looks at another version of the file.
  void _goTo(String path, String? at, {required bool blaming}) {
    setState(() {
      _path = path;
      _at = at;
      _blaming = blaming;
      _history = null;
      _blame = null;
      _change = null;
      _diff = null;
      _picked = null;
      _marked = _only = null;
      _did = const {};
      _most = 200;
    });
    _blameSideways.to(0);
    unawaited(_load());
  }

  void _show(String id) {
    Navigator.of(context).popUntil((r) => r.isFirst);
    shell.showCommit?.call(id);
  }

  void _step(int by) {
    final steps = _history?.steps ?? const [];
    if (steps.isEmpty) return;
    final at = steps.indexWhere((s) => s.id == _change?.id), next = (at + by).clamp(0, steps.length - 1);
    if (next == at) return;
    _open(_of(steps[next]));
    final view = _listScroll.position, top = 8 + next * _tall;
    if (top < view.pixels) {
      _listScroll.jumpTo(max(0, top - 8));
    } else if (top + _tall > view.pixels + view.viewportDimension) {
      _listScroll.jumpTo(min(view.maxScrollExtent, top + _tall + 8 - view.viewportDimension));
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(padding: const EdgeInsets.fromLTRB(28, 22, 20, 18), child: _head()),
      Container(height: 1.5, color: Ink.hairline),
      if (!_blaming)
        if (_only case final only?) ...[
          _strip('Only ${_named(only)}', [PaperButton('The whole file', onTap: () => _follow(null))]),
          Container(height: 1.5, color: Ink.hairline),
        ],
      Expanded(child: LayoutBuilder(builder: (_, box) => _blaming ? _lines(box.maxWidth) : _story(box))),
      if (_blaming)
        if (_marked case final marked?) ...[
          Container(height: 1.5, color: Ink.hairline),
          _strip(_named(marked).replaceFirst('l', 'L'), [
            PaperButton('History of ${marked.$1 == marked.$2 ? 'this line' : 'these lines'}', solid: true, onTap: () => _follow(marked)),
            PaperButton('Pick none', onTap: () => setState(() => _marked = null)),
          ]),
        ],
    ],
  );

  Widget _strip(String text, List<Widget> buttons) => Padding(
    padding: const EdgeInsets.fromLTRB(28, 10, 20, 10),
    child: Row(
      spacing: 8,
      children: [
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
          ),
        ),
        ...buttons,
      ],
    ),
  );

  Widget _head() {
    final folder = folderName(_path), here = _at == null ? null : desk.rowOf(_at!), version = _at == null ? null : 'as of ${here == null ? _at!.substring(0, 7) : '"${desk.row(here).summary}"'}';
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Tip(
                _path,
                child: Text(
                  baseName(_path),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.display(28, color: Ink.ink),
                ),
              ),
              Text(
                [if (folder.isNotEmpty) folder, version ?? 'as it is now'].join(', '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.ui(size: 14, color: Ink.dim),
              ),
            ],
          ),
        ),
        const SizedBox(width: 16),
        if (_at != null)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: PaperButton('Up to now', onTap: () => _goTo(_path, null, blaming: _blaming)),
          ),
        Semantics(
          container: true,
          explicitChildNodes: true,
          label: 'What to show',
          child: Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(color: Ink.soft, borderRadius: BorderRadius.circular(16)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [_way('History', 'The commits that changed this file', false), _way('Blame', 'Who last changed each line', true)]),
          ),
        ),
      ],
    );
  }

  Widget _way(String text, String tip, bool blaming) => Tap(
    onTap: () => _side(blaming),
    selected: _blaming == blaming,
    tip: tip,
    color: _blaming == blaming ? Ink.chosen : null,
    radius: 13,
    height: 40,
    center: true,
    padding: const EdgeInsets.symmetric(horizontal: 18),
    child: Text(
      text,
      style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
    ),
  );

  Widget _says(String text) => Align(
    alignment: Alignment.topLeft,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(28, 22, 28, 22),
      child: Text(text, style: Type.ui(color: Ink.dim)),
    ),
  );

  Widget _reads(String text) => Align(
    alignment: Alignment.topLeft,
    child: Padding(padding: const EdgeInsets.fromLTRB(28, 22, 28, 22), child: Reading(text)),
  );

  static String _who(bool you, String author, int time) => '${you ? 'You' : author}, ${ago(time)}';

  // ---- the commits ----

  Widget _story(BoxConstraints box) {
    final history = _history;
    if (_trouble case final text? when history == null) return _says(text);
    if (history == null && _change == null) return _reads('Reading the history');
    if (history != null && history.steps.isEmpty && _change == null) return _says('No commit has this file yet.');
    final list = history == null ? _reads('Reading the history') : _steps(history);
    if (box.maxWidth < 820) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(height: box.maxHeight * .36, child: list),
          Container(height: 1.5, color: Ink.hairline),
          Expanded(child: _oneChange()),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: 350, child: list),
        Container(width: 1.5, color: Ink.hairline),
        Expanded(child: _oneChange()),
      ],
    );
  }

  Widget _steps(FileHistory history) => Focus(
    focusNode: _listFocus,
    autofocus: true,
    onKeyEvent: (_, e) {
      final by = e is KeyUpEvent ? 0 : (e.logicalKey == LogicalKeyboardKey.arrowDown ? 1 : (e.logicalKey == LogicalKeyboardKey.arrowUp ? -1 : 0));
      if (by == 0 || !_listFocus.hasPrimaryFocus) return KeyEventResult.ignored;
      _step(by);
      return KeyEventResult.handled;
    },
    child: ListView.builder(
      controller: _listScroll,
      padding: const EdgeInsets.all(8),
      itemExtent: _tall,
      itemCount: history.steps.length + (history.more ? 1 : 0),
      itemBuilder: (_, i) {
        if (i == history.steps.length) {
          return Center(
            child: PaperButton(
              'Show older ones',
              onTap: () {
                _most *= 10;
                _readHistory();
              },
            ),
          );
        }
        final s = history.steps[i], on = s.id == _change?.id;
        final did = switch (s.state) {
          FileState.new_ => 'added',
          FileState.deleted => 'deleted',
          FileState.renamed => 'renamed',
          _ => null,
        };
        return ExcludeFocus(
          child: Tap(
            onTap: () {
              _listFocus.requestFocus();
              _open(_of(s));
            },
            selected: on,
            color: on ? Ink.soft : null,
            hover: Ink.soft,
            radius: 14,
            tip: s.oldPath == null ? null : 'It was ${s.oldPath} before',
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.summary.isEmpty ? 'No message' : s.summary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
                ),
                Text(
                  [_who(s.you, s.author, s.time), ?did].join(', '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(size: 14, color: Ink.dim),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );

  Widget _oneChange() {
    final c = _change, diff = _diff;
    if (c == null) return const SizedBox();
    return SelectionArea(
      child: SidewaysArea(
        sideways: _diffSideways,
        on: !shell.settings.sideBySide && diff?.note == null,
        child: CustomScrollView(
          controller: _diffScroll,
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(28, 20, 28, 14),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(c.summary.isEmpty ? 'No message' : c.summary, style: Type.display(22, color: Ink.ink)),
                    const SizedBox(height: 4),
                    Text('${_who(c.you, c.author, c.time)}, ${c.id.substring(0, 7)}${c.path == _path ? '' : ', in ${c.path}'}', style: Type.ui(size: 15, color: Ink.dim)),
                    const SizedBox(height: 14),
                    SelectionOff(
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (desk.rowOf(c.id) != null) PaperButton('Show the whole commit', onTap: () => _show(c.id)),
                          PaperButton('Blame this version', onTap: () => _goTo(c.path, c.id, blaming: true)),
                          if (!(diff?.picture ?? false)) DiffWays(shell, spaces: _did[c.id] == null),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.only(bottom: 6),
              sliver: SliverToBoxAdapter(
                child: SizedBox(height: 1.5, child: ColoredBox(color: Ink.hairline)),
              ),
            ),
            if (_diffTrouble case final text?)
              SliverToBoxAdapter(child: _says(text))
            else if (diff != null)
              DiffLines(
                diff: diff,
                sideways: _diffSideways,
                split: shell.settings.sideBySide,
                onAll: () => _open(c, all: true),
                pictures: () => desk.session.commitPictures(id: c.id, path: c.path),
              ),
            if (diff == null && _diffTrouble == null) SliverToBoxAdapter(child: _reads('Reading the change')),
            const SliverPadding(padding: EdgeInsets.only(bottom: 32)),
          ],
        ),
      ),
    );
  }

  // ---- the lines ----

  List<MenuEntry> _menu(LineOrigin o, (int, int) lines) => [
    MenuEntry(
      'Show this change',
      note: o.summary,
      onTap: () {
        if (_only != null) _follow(null);
        _side(false);
        _open((id: o.id!, path: o.path, summary: o.summary, author: o.author, you: o.you, time: o.time));
      },
    ),
    MenuEntry('History of ${lines.$1 == lines.$2 ? 'this line' : 'these lines'}', note: 'Every commit that changed ${lines.$1 == lines.$2 ? 'it' : 'them'}', onTap: () => _follow(lines)),
    if (o.before case final before?) MenuEntry('Look before this change', note: 'Who changed these lines earlier', onTap: () => _goTo(o.beforePath, before, blaming: true)),
    if (desk.rowOf(o.id!) != null) MenuEntry('Show the whole commit', onTap: () => _show(o.id!)),
    MenuEntry(
      'Copy hash',
      onTap: () {
        Clipboard.setData(ClipboardData(text: o.id!));
        shell.say(Message('Copied ${o.id!.substring(0, 7)}'));
      },
    ),
  ];

  Widget _lines(double width) {
    final blame = _blame;
    if (blame == null) return _trouble == null ? _reads('Finding out who changed each line') : _says(_trouble!);
    if (blame.note case final note?) return _says(note);
    final digits = '${blame.lines.length + blame.hidden}'.length, numbers = max(34.0, 10 + digits * 14 * codeWidth), told = width < 820 ? 170.0 : 330.0;
    final times = [
      for (final o in blame.origins)
        if (o.id != null) o.time,
    ];
    final oldest = times.fold(times.firstOrNull ?? 0, min), newest = times.fold(oldest, max);
    // newer lines have a stronger colour at their side
    Color age(LineOrigin o) => o.id == null ? Ink.accent : Color.lerp(Ink.hairline, Ink.plus, newest == oldest ? 1 : (o.time - oldest) / (newest - oldest))!;
    _blameSideways.room(blame.widest * 14 * codeWidth + 14, width - told - numbers - 26);
    return SelectionArea(
      child: SidewaysArea(
        sideways: _blameSideways,
        child: CustomScrollView(
          controller: _blameScroll,
          slivers: [
            const SliverPadding(padding: EdgeInsets.only(bottom: 6)),
            SliverFixedExtentList.builder(
              itemExtent: PlainDiffLine.height,
              itemCount: blame.lines.length,
              itemBuilder: (_, i) {
                final n = blame.from[i], o = blame.origins[n];
                return _BlameLine(
                  line: blame.lines[i],
                  origin: o,
                  first: i == 0 || blame.from[i - 1] != n,
                  picked: _marked == null ? n == _picked : i + 1 >= _marked!.$1 && i + 1 <= _marked!.$2,
                  onMark: _mark,
                  hint: _marked == null,
                  age: age(o),
                  told: told,
                  numbers: numbers,
                  sideways: _blameSideways,
                  onTap: o.id == null
                      ? null
                      : (context, at) {
                          setState(() {
                            _picked = n;
                            _marked = null;
                          });
                          var (first, last) = (i, i);
                          while (first > 0 && blame.from[first - 1] == n) {
                            first--;
                          }
                          while (last + 1 < blame.from.length && blame.from[last + 1] == n) {
                            last++;
                          }
                          showPaperMenu(context, _menu(o, (first + 1, last + 1)), at: at);
                        },
                );
              },
            ),
            if (blame.hidden > 0) SliverToBoxAdapter(child: RestButton(blame.hidden, () => _readBlame(all: true))),
            const SliverPadding(padding: EdgeInsets.only(bottom: 32)),
          ],
        ),
      ),
    );
  }
}

/// A line of the file, and in front of it the commit it comes from. That is only told on the first of a few.
class _BlameLine extends StatelessWidget {
  const _BlameLine({
    required this.line,
    required this.origin,
    required this.first,
    required this.picked,
    required this.age,
    required this.told,
    required this.numbers,
    required this.sideways,
    required this.onTap,
    required this.onMark,
    required this.hint,
  });
  final DiffLine line;
  final LineOrigin origin;
  final bool first, picked;

  /// Tells what the numbers are for, as long as nothing is picked.
  final bool hint;
  final Color age;

  /// How wide the text about the commit and the line number are.
  final double told, numbers;
  final Sideways sideways;
  final void Function(BuildContext context, Offset? at)? onTap;

  /// Picks this line by its number, or [more] lines up to one.
  final void Function(int line, {required bool more}) onMark;

  @override
  Widget build(BuildContext context) {
    final style = Type.mono(14, height: PlainDiffLine.height / 14), o = origin;
    final number = SizedBox(
      width: numbers,
      child: Text(
        '${line.newNo}',
        textAlign: TextAlign.right,
        style: style.copyWith(color: picked ? Ink.ink : Ink.number),
      ),
    );
    final summary = o.id == null ? 'Not committed yet' : (o.summary.isEmpty ? 'No message' : o.summary);
    final about = Row(
      children: [
        Container(width: 5, color: age),
        const SizedBox(width: 12),
        if (first) ...[
          Expanded(
            child: Text(
              summary,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Type.ui(size: 14, color: Ink.ink),
            ),
          ),
          if (o.id != null && told > 300) ...[
            const SizedBox(width: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 130),
              child: Text(
                o.you ? 'You' : o.author,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.ui(size: 14, color: Ink.dim),
              ),
            ),
          ],
          const SizedBox(width: 10),
        ],
      ],
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: picked ? Ink.open.withValues(alpha: .45) : null,
        border: first ? Border(top: BorderSide(color: Ink.hairline)) : null,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SelectionOff(
            child: SizedBox(
              width: told,
              child: first
                  ? Builder(
                      builder: (context) => Tap(
                        onTap: onTap == null ? null : () => onTap!(context, null),
                        hover: Ink.soft,
                        radius: 0,
                        inset: true,
                        label: '$summary, ${o.you ? 'you' : o.author}, ${ago(o.time)}',
                        tip: o.id == null ? null : '${o.you ? 'You' : o.author}, ${ago(o.time)}: $summary',
                        child: about,
                      ),
                    )
                  : GestureDetector(behavior: HitTestBehavior.opaque, excludeFromSemantics: true, onTapUp: onTap == null ? null : (d) => onTap!(context, d.globalPosition), child: about),
            ),
          ),
          SelectionOff(
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onPanDown: (_) => onMark(line.newNo, more: HardwareKeyboard.instance.isShiftPressed),
                onPanUpdate: (d) => onMark(line.newNo + (d.localPosition.dy / PlainDiffLine.height).floor(), more: true),
                // further in, as a drag goes on while the hint goes away
                child: hint ? Tip('Click or drag to pick lines, for their history', child: number) : number,
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: SidewaysLine(
              sideways: sideways,
              child: Text.rich(codeSpan(line, style), softWrap: false, maxLines: 1, textScaler: TextScaler.noScaling),
            ),
          ),
          // see PlainDiffLine
          SizedBox(width: 0, child: Text('\n', style: style, softWrap: false, maxLines: 1)),
        ],
      ),
    );
  }
}
