import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart' hide Ink;

import '../engine/api/types.dart';
import '../look/code.dart';
import '../look/field.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/split.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';
import 'shelf.dart';
import 'walk.dart';

/// Finds the commits that added or removed a piece of code.
Future<void> showDig(BuildContext context, Shell shell, {String text = ''}) =>
    showPaper(context, label: 'Search the code of all commits', width: 1240, builder: (_) => _Dig(shell, shell.desk!, text.trim()));

/// The places where a text is in a line. Ends and starts by turns, as the marks of a line are.
Uint32List placesOf(RegExp text, String line) => Uint32List.fromList([
  for (final m in text.allMatches(line)) ...[m.start, m.end],
]);

class _Dig extends StatefulWidget {
  const _Dig(this.shell, this.desk, this.text);
  final Shell shell;
  final Desk desk;
  final String text;

  @override
  State<_Dig> createState() => _DigState();
}

class _DigState extends State<_Dig> {
  /// The search takes a break after this many finds.
  static const _many = 300;
  late final _text = TextEditingController(text: widget.text);
  final _focus = FocusNode(), _list = GlobalKey<WalkState>();
  final _scroll = ScrollController(), _sideways = Sideways();
  Timer? _soon;
  ModalRoute<Object?>? _route;

  /// Only the current branch, and only with the same capital letters.
  bool _mine = false, _exact = false;

  /// What is searched for, and what came of it so far.
  String _for = '';
  final _finds = <CodeFind>[];
  bool _going = false;
  int _done = 0, _room = _many;
  String? _trouble;

  /// Counts the searches, because only the last one matters.
  int _turn = 0;

  int _at = -1;
  CodePlace? _place;
  DiffInfo? _diff;
  String? _diffTrouble;

  Shell get shell => widget.shell;
  Desk get desk => widget.desk;
  RegExp get _pattern => RegExp(RegExp.escape(_for), caseSensitive: _exact, unicode: true);

  @override
  void initState() {
    super.initState();
    shell.addListener(_ways);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final first = _route == null;
    _route = ModalRoute.of(context);
    if (first && widget.text.isNotEmpty) _start();
  }

  @override
  void dispose() {
    _turn++;
    _soon?.cancel();
    shell.removeListener(_ways);
    if (_going && identical(shell.desk, desk)) unawaited(desk.session.stopReading());
    for (final c in [_text, _focus, _scroll, _sideways]) {
      c.dispose();
    }
    super.dispose();
  }

  void _ways() => setState(() {});

  void _type(String text) {
    _soon?.cancel();
    if (text.trim() == _for) return;
    // a single letter is everywhere, so that takes an Enter
    _soon = Timer(const Duration(milliseconds: 450), () => text.trim().length == 1 ? null : _start());
  }

  void _start() {
    _soon?.cancel();
    final turn = ++_turn;
    if (_going) unawaited(desk.session.stopReading());
    setState(() {
      _for = _text.text.trim();
      _finds.clear();
      _done = 0;
      _room = _many;
      _at = -1;
      _place = null;
      _diff = null;
      _trouble = _diffTrouble = null;
      _going = _for.isNotEmpty;
    });
    _list.currentState?.toTop();
    if (_going) unawaited(_go(turn));
  }

  void _goOn() {
    setState(() {
      _going = true;
      _trouble = null;
      _room = _finds.length + _many;
    });
    unawaited(_go(++_turn));
  }

  void _halt() {
    _turn++;
    unawaited(desk.session.stopReading());
    setState(() => _going = false);
  }

  /// Searches a stretch of commits after the other, so that what is found shows up right away.
  Future<void> _go(int turn) async {
    bool current() => mounted && turn == _turn;
    var stretch = 250;
    String? last;
    try {
      while (current() && (_done < desk.count || !desk.state.complete) && _finds.length < _room) {
        // a window over this one may read a file, and each such reading ends the one before
        if (_route?.isCurrent == false) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          continue;
        }
        // the river may have grown or shrunk meanwhile
        if (last != null) _done = (desk.rowOf(last) ?? _done - 1) + 1;
        if (_done >= desk.count) {
          // the older commits are still being read
          if (desk.state.complete) break;
          await Future<void>.delayed(const Duration(milliseconds: 60));
          continue;
        }
        final to = min(_done + stretch, desk.count), end = desk.ids(to - 1, 1).single, ids = desk.ids(_done, to - _done, mine: _mine);
        final clock = Stopwatch()..start();
        try {
          final found = ids.isEmpty ? const <CodeFind>[] : await desk.searchCode(ids, _for, exact: _exact);
          if (!current()) return;
          setState(() {
            _finds.addAll(found);
            _done = to;
          });
          last = end;
        } on Problem catch (p) {
          // something else was read about a file, so this stretch comes again
          if (p.kind != ProblemKind.stopped) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 60));
          continue;
        }
        if (_at < 0 && _finds.isNotEmpty) _open(0);
        if (clock.elapsedMilliseconds < 200) stretch = min(stretch * 2, 8000);
        if (clock.elapsedMilliseconds > 700) stretch = max(stretch ~/ 2, 50);
      }
    } on Problem catch (p) {
      if (current()) setState(() => _trouble = p.message);
    }
    if (current()) setState(() => _going = false);
  }

  void _open(int i, [CodePlace? place]) {
    setState(() {
      _at = i;
      _place = place ?? _finds[i].places.first;
      _diff = null;
      _diffTrouble = null;
    });
    unawaited(_read());
  }

  Future<void> _read({bool all = false}) async {
    final find = _finds[_at], place = _place!, text = _for;
    bool current() => mounted && _place == place && _for == text && _at >= 0 && _at < _finds.length && identical(_finds[_at], find);
    try {
      final d = await desk.session.commitDiff(id: find.commit.id, path: place.path, all: all, loose: false);
      if (!current()) return;
      final pattern = _pattern;
      var first = -1;
      final lines = <DiffLine>[];
      for (final (i, l) in d.lines.indexed) {
        final marks = isChanged(l) ? placesOf(pattern, l.text) : Uint32List(0);
        if (first < 0 && marks.isNotEmpty) first = i;
        lines.add(DiffLine(state: l.state, oldNo: l.oldNo, newNo: l.newNo, text: l.text, spans: l.spans, marks: marks, mate: l.mate));
      }
      // it is further down than what is sent of a long file
      if (first < 0 && d.hidden > 0 && !all) return await _read(all: true);
      setState(
        () => _diff = DiffInfo(path: d.path, oldPath: d.oldPath, state: d.state, lines: lines, hidden: d.hidden, widest: d.widest, note: d.note, picture: d.picture, stamp: d.stamp, moved: d.moved),
      );
      _sideways.to(0);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!current() || !_scroll.hasClients) return;
        final row = first < 0 ? 0 : (shell.settings.sideBySide ? pairUp(lines).indexWhere((p) => p.$1 == first || p.$2 == first) : first);
        _scroll.jumpTo((row * PlainDiffLine.height - 80).clamp(0, _scroll.position.maxScrollExtent));
      });
    } on Problem catch (p) {
      if (current()) setState(() => _diffTrouble = p.message);
    }
  }

  void _show(String id) {
    Navigator.of(context).popUntil((r) => r.isFirst);
    shell.showCommit?.call(id);
  }

  /// Whether the text came or went.
  static String _did(CodeFind f) {
    final came = f.places.any((p) => p.after > p.before), went = f.places.any((p) => p.after < p.before);
    return came && went ? 'added and removed' : (came ? 'added' : 'removed');
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, e) => _list.currentState?.key(e) ?? false ? KeyEventResult.handled : KeyEventResult.ignored,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 76,
          child: Row(
            children: [
              Expanded(
                child: Field(
                  controller: _text,
                  focus: _focus,
                  autofocus: true,
                  label: 'Code that was added or removed',
                  hint: 'Code that was added or removed',
                  style: Type.display(26, weight: FontWeight.w500, height: 1.3, color: Ink.ink),
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  onChanged: _type,
                  onSubmitted: (_) {
                    if (_text.text.trim() != _for) _start();
                    _focus.requestFocus();
                  },
                ),
              ),
              if (_going)
                Padding(
                  padding: const EdgeInsets.only(right: 28),
                  child: Dots(color: Ink.dim, size: 6),
                ),
            ],
          ),
        ),
        Container(height: 1.5, color: Ink.hairline),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              Choices(
                {false: 'All branches', true: desk.state.branch == null ? 'Only what is here' : 'Only ${desk.hereName}'},
                value: _mine,
                onPick: (v) {
                  if (v == _mine) return;
                  _mine = v;
                  _start();
                },
              ),
              Choices(
                const {false: 'Any case', true: 'Match case'},
                value: _exact,
                onPick: (v) {
                  if (v == _exact) return;
                  _exact = v;
                  _start();
                },
              ),
            ],
          ),
        ),
        Container(height: 1.5, color: Ink.hairline),
        Expanded(child: LayoutBuilder(builder: (_, box) => _body(box))),
      ],
    ),
  );

  Widget _body(BoxConstraints box) {
    if (_for.isEmpty) {
      return _says('Type a name, a value or any other piece of code. You\'ll see every commit after which it is there more or less often than before, newest first.');
    }
    if (_finds.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(28, 22, 28, 22),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [_status(), const SizedBox(height: 14), ?_button()]),
      );
    }
    final list = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(28, 14, 20, 6), child: _status()),
        Expanded(
          child: Walk(
            key: _list,
            count: _finds.length,
            at: _at,
            onGo: _open,
            line: (i) {
              final f = _finds[i], c = f.commit;
              return WalkLine(c.title.isEmpty ? 'No message' : c.title, '${c.you ? 'You' : c.author}, ${ago(c.time)}, ${_did(f)}');
            },
            last: switch (_button()) {
              final b? => Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                child: Align(alignment: Alignment.centerLeft, child: b),
              ),
              _ => null,
            },
          ),
        ),
      ],
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: box.maxWidth < 1000 ? 290 : 370, child: list),
        Container(width: 1.5, color: Ink.hairline),
        Expanded(child: _change()),
      ],
    );
  }

  Widget? _button() {
    if (_going) return _done < 3000 && _finds.isEmpty ? null : PaperButton('Stop', onTap: _halt);
    if (_trouble != null) return PaperButton('Try again', onTap: _goOn);
    return _done < desk.count ? PaperButton('Go on', onTap: _goOn) : null;
  }

  Widget _status() {
    final found = _finds.isEmpty ? '' : '${plural(_finds.length, 'commit')} found';
    final text = switch ((_going, _trouble)) {
      (_, final trouble?) => trouble,
      (true, _) => [if (found.isNotEmpty) found, 'searched ${grouped(_done)} of ${grouped(desk.count)}'].join(', '),
      _ when _done < desk.count => '${found.isEmpty ? 'Nothing found' : found} in the newest ${grouped(_done)} commits',
      _ when _finds.isEmpty => 'No commit ${_mine ? 'on ${desk.hereName} ' : ''}added or removed this.',
      _ => found,
    };
    return Semantics(
      liveRegion: !_going,
      child: Text(text.replaceRange(0, 1, text[0].toUpperCase()), style: Type.ui(size: 15, color: _trouble == null ? Ink.dim : Ink.minus)),
    );
  }

  Widget _says(String text) => Align(
    alignment: Alignment.topLeft,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(28, 22, 28, 22),
      child: Text(text, style: Type.ui(color: Ink.dim)),
    ),
  );

  Widget _change() {
    if (_at < 0) return const SizedBox();
    final find = _finds[_at], c = find.commit, place = _place!, diff = _diff;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 18, 28, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                c.title.isEmpty ? 'No message' : c.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Type.display(22, color: Ink.ink),
              ),
              const SizedBox(height: 4),
              Text(
                '${c.you ? 'You' : c.author}, ${ago(c.time)}, ${c.id.substring(0, 7)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.ui(size: 15, color: Ink.dim),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (desk.rowOf(c.id) != null) PaperButton('Show the whole commit', onTap: () => _show(c.id)),
                  PaperButton('Browse files', onTap: () => showShelf(context, shell, c.id, c.title, open: diff == null || diff.state == FileState.deleted ? null : place.path)),
                  if (find.places.length > 1)
                    Builder(
                      builder: (context) => PaperButton(
                        '${plural(find.places.length, 'file')} with it',
                        onTap: () => showPaperMenu(context, [
                          for (final p in find.places.take(40))
                            MenuEntry(baseName(p.path), note: [if (folderName(p.path).isNotEmpty) folderName(p.path), _times(p)].join(', '), onTap: () => _open(_at, p)),
                          if (find.places.length > 40) MenuEntry('Show the whole commit', note: 'It has ${find.places.length - 40} more', onTap: () => _show(c.id)),
                        ], width: 380),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${place.path}, ${_times(place)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Type.ui(size: 14, color: Ink.dim),
                    ),
                  ),
                  QuietButton(shell.settings.sideBySide ? 'Unified' : 'Side by side', onTap: () => shell.showDiffs(sideBySide: !shell.settings.sideBySide)),
                ],
              ),
            ],
          ),
        ),
        Container(height: 1.5, color: Ink.hairline),
        Expanded(
          child: _diffTrouble != null
              ? _says(_diffTrouble!)
              : diff == null
              ? const Align(
                  alignment: Alignment.topLeft,
                  child: Padding(padding: EdgeInsets.fromLTRB(28, 22, 28, 22), child: Reading('Reading the change')),
                )
              : SelectionArea(
                  child: SidewaysArea(
                    sideways: _sideways,
                    on: !shell.settings.sideBySide && diff.note == null,
                    child: CustomScrollView(
                      controller: _scroll,
                      slivers: [
                        DiffLines(
                          diff: diff,
                          sideways: _sideways,
                          split: shell.settings.sideBySide,
                          onAll: () => _read(all: true),
                          pictures: () => desk.session.commitPictures(id: c.id, path: place.path),
                        ),
                        const SliverPadding(padding: EdgeInsets.only(bottom: 32)),
                      ],
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  /// `added`, or `3 before, 1 after`.
  static String _times(CodePlace p) => p.before == 0 ? 'added' : (p.after == 0 ? 'removed' : 'there ${times(p.before)} before, ${times(p.after)} after');
}
