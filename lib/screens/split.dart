import 'dart:math';

import 'package:flutter/widgets.dart';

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
import 'change_sheet.dart';
import 'commit_sheet.dart';
import 'parts.dart';

/// Lets you take files and lines out of a commit that no server has yet, into one of their own or out of all of them.
Future<void> showSplit(BuildContext context, Shell shell, CommitInfo commit) =>
    showPaper(context, label: 'Split a commit', width: 1080, builder: (_) => _Split(shell, commit, shell.desk!.state.head!));

class _Split extends StatefulWidget {
  const _Split(this.shell, this.commit, this.head);
  final Shell shell;
  final CommitInfo commit;

  /// Where the branch was when this began.
  final String head;

  @override
  State<_Split> createState() => _SplitState();
}

class _SplitState extends State<_Split> {
  final _first = TextEditingController(), _second = TextEditingController();
  final _scroll = ScrollController(), _sideways = Sideways();

  /// What stays, by the path.
  late final _ticks = {for (final f in widget.commit.files) f.path: Ticks()};
  late String _open = widget.commit.files.first.path;
  DiffInfo? _diff;

  /// For every line its number among the changed ones.
  List<int> _count = const [];
  int _digits = 1;
  String? _trouble;

  /// The rest becomes a commit. Otherwise it stays in the files, uncommitted.
  bool _own = true;

  Desk get desk => widget.shell.desk!;

  @override
  void initState() {
    super.initState();
    _read(_open);
    desk.session.messageOf(id: widget.commit.id).then((text) {
      if (mounted && _first.text.isEmpty) _first.text = text;
    }, onError: (Object e) => _fail(e as Problem));
  }

  @override
  void dispose() {
    _first.dispose();
    _second.dispose();
    _scroll.dispose();
    _sideways.dispose();
    super.dispose();
  }

  void _fail(Problem p) {
    if (mounted) setState(() => _trouble = p.message);
  }

  Future<void> _read(String path) async {
    setState(() {
      _open = path;
      _diff = null;
    });
    try {
      // leaving lines out takes all of them
      final diff = await desk.session.commitDiff(id: widget.commit.id, path: path, all: true, loose: false);
      if (!mounted || _open != path) return;
      var n = 0, most = 0;
      final count = [for (final l in diff.lines) isChanged(l) ? n++ : -1];
      for (final l in diff.lines) {
        most = max(most, max(l.oldNo, l.newNo));
      }
      _ticks[path]!.follow(diff);
      if (_scroll.hasClients) _scroll.jumpTo(0);
      _sideways.to(0);
      setState(() {
        _diff = diff;
        _count = count;
        _digits = '$most'.length;
      });
    } on Problem catch (p) {
      _fail(p);
    }
  }

  bool get _any => _ticks.values.any((t) => t.on);
  bool get _some => _ticks.values.any((t) => !t.on || t.partly);

  /// What is missing before it can be done.
  String? get _missing {
    if (!_some) return 'Leave something out first';
    if (!_any) return 'Keep something in it';
    if (_first.text.trim().isEmpty || (_own && _second.text.trim().isEmpty)) return _own ? 'Write both messages first' : 'Write a message first';
    return null;
  }

  void _go() {
    final keep = [
      for (final MapEntry(key: path, value: t) in _ticks.entries)
        if (t.on) desk.pick(path, t),
    ];
    Navigator.of(context).pop();
    desk.splitCommit(widget.commit, head: widget.head, keep: keep, message: _first.text, rest: _own ? _second.text : null);
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context), low = size.height < 700;
    return SizedBox(
      height: size.height - 100,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(28, low ? 14 : 24, 28, low ? 8 : 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Split "${widget.commit.title}"',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.display(low ? 24 : 28, color: Ink.ink),
                ),
                Text('Untick files or click lines that don\'t belong in this commit.', style: Type.ui(color: Ink.dim)),
              ],
            ),
          ),
          Container(height: 1.5, color: Ink.hairline),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: size.width < 900 ? 210 : 300,
                  child: ListView.builder(padding: const EdgeInsets.all(8), itemExtent: 48, itemCount: widget.commit.files.length, itemBuilder: (_, i) => _file(widget.commit.files[i])),
                ),
                Container(width: 1.5, color: Ink.hairline),
                Expanded(child: _lines()),
              ],
            ),
          ),
          Container(height: 1.5, color: Ink.hairline),
          Padding(padding: EdgeInsets.fromLTRB(20, low ? 8 : 14, 20, low ? 10 : 16), child: _bottom(low)),
        ],
      ),
    );
  }

  Widget _file(FileInfo f) {
    final t = _ticks[f.path]!, on = f.path == _open;
    return Row(
      children: [
        Tap(
          onTap: () => setState(() {
            t
              ..on = !t.on
              ..out.clear();
          }),
          label: 'Keep ${f.path} in this commit',
          selected: t.on,
          inset: true,
          radius: 14,
          child: SizedBox(
            width: 46,
            height: 48,
            child: Center(
              child: TickBox(on: t.on, partly: t.partly, onPaper: true),
            ),
          ),
        ),
        Expanded(
          child: Tap(
            onTap: () => _read(f.path),
            selected: on,
            color: on ? Ink.soft : null,
            hover: Ink.soft,
            radius: 12,
            inset: true,
            tip: f.path,
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                baseName(f.path),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.ui(weight: on ? FontWeight.w600 : FontWeight.w400, color: Ink.ink),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _lines() {
    final diff = _diff;
    if (diff == null) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Align(alignment: Alignment.topLeft, child: Reading('Reading the lines')),
      );
    }
    if (diff.note != null) {
      return SingleChildScrollView(padding: const EdgeInsets.all(24), child: DiffNote(diff));
    }
    final t = _ticks[_open]!;
    return SidewaysArea(
      sideways: _sideways,
      child: LayoutBuilder(
        builder: (_, box) {
          _sideways.room(diff.widest * 16 * codeWidth + 32, box.maxWidth - TickLine.numbers(_digits));
          return ListView.builder(
            controller: _scroll,
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemExtent: TickLine.height,
            itemCount: diff.lines.length,
            itemBuilder: (_, i) {
              void flip() => setState(() => t.flip(_count[i], t.lines.length));
              final changed = _count[i] >= 0;
              return TickLine(diff.lines[i], sideways: _sideways, digits: _digits, taken: !changed || t.takes(_count[i]), onTap: changed ? flip : null, onRightTap: (_) {});
            },
          );
        },
      ),
    );
  }

  Widget _bottom(bool low) {
    final free = desk.busy == null;
    Widget message(TextEditingController text, String label, String hint) => Expanded(
      child: FieldFrame(
        child: Field(
          controller: text,
          label: label,
          hint: hint,
          lines: low ? 1 : 2,
          style: Type.ui(size: 16, color: Ink.ink),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        ),
      ),
    );
    return ListenableBuilder(
      listenable: Listenable.merge([_first, _second]),
      builder: (context, _) {
        final missing = _missing;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: low ? 8 : 12,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'What you leave out',
                  style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
                ),
                Choices(const {true: 'Becomes the next commit', false: 'Is uncommitted again'}, value: _own, onPick: (v) => setState(() => _own = v)),
              ],
            ),
            Row(spacing: 12, children: [message(_first, 'Message', 'What stays'), if (_own) message(_second, 'Message of the next commit', 'What you left out')]),
            if (_trouble case final t?)
              Semantics(
                liveRegion: true,
                child: Text(
                  t,
                  style: Type.ui(weight: FontWeight.w600, color: Ink.minus),
                ),
              ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                PaperButton(missing ?? (_own ? 'Split it in two' : 'Take it out'), accent: missing == null, onTap: missing == null && free ? _go : null),
                PaperButton('Cancel', onTap: () => Navigator.of(context).pop()),
              ],
            ),
          ],
        );
      },
    );
  }
}
