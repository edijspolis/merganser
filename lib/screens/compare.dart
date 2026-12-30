import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/field.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';
import 'inside.dart';

/// Shows two versions next to each other. Without [from], it asks for that first.
Future<void> showCompare(BuildContext context, Shell shell, {Version? from, required Version to}) => showPaper(
  context,
  label: 'Compare',
  width: 1120,
  builder: (_) => _Compare(shell: shell, from: from, to: to),
);

class _Compare extends StatefulWidget {
  const _Compare({required this.shell, required this.from, required this.to});
  final Shell shell;
  final Version? from;
  final Version to;

  @override
  State<_Compare> createState() => _CompareState();
}

enum _Side { from, to }

class _CompareState extends State<_Compare> {
  late Version? _from = widget.from;
  late Version _to = widget.to;

  /// The side that you're picking something else for.
  late _Side? _picking = widget.from == null ? _Side.from : null;
  Meeting? _met;
  String? _trouble;

  /// Every difference is shown, and not only what is new on one side.
  bool _every = false;

  Shell get shell => widget.shell;

  @override
  void initState() {
    super.initState();
    if (_from != null) unawaited(_meet(turn: true));
  }

  /// Finds out how the two are related. With [turn], it starts from the side that has something new.
  Future<void> _meet({bool turn = false}) async {
    final from = _from!, to = _to, desk = shell.desk;
    if (desk == null) return;
    setState(() => _met = _trouble = null);
    try {
      final met = await desk.compare(from.id, to.id);
      if (!mounted || _from != from || _to != to) return;
      setState(() {
        _met = met;
        if (turn && met.rightCount == 0 && met.leftCount > 0) _turn();
      });
    } on Problem catch (p) {
      if (mounted && _from == from && _to == to) setState(() => _trouble = p.message);
    }
  }

  void _pick(Version v) {
    final first = _from == null;
    setState(() {
      _picking == _Side.from ? _from = v : _to = v;
      _picking = null;
      _every = false;
    });
    unawaited(_meet(turn: first));
  }

  void _turn() {
    final from = _from!, met = _met!;
    _from = _to;
    _to = from;
    _met = Meeting(base: met.base, left: met.right, right: met.left, leftCount: met.rightCount, rightCount: met.leftCount);
  }

  void _show(String id) {
    Navigator.of(context).pop();
    shell.showCommit?.call(id);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: shell,
    builder: (context, _) {
      final desk = shell.desk;
      if (desk == null) return const SizedBox();
      if (_picking case final side?) {
        final other = side == _Side.from ? _to : _from!;
        return _Picker(key: ValueKey(side), desk: desk, other: other, onPick: _pick, onBack: _from == null ? null : () => setState(() => _picking = null));
      }
      return _both(desk, _from!, _to);
    },
  );

  Widget _both(Desk desk, Version from, Version to) {
    final met = _met, same = from.id == to.id;
    final choice = met != null && met.base != null && met.leftCount > 0 && met.rightCount > 0;
    // when only one side went on, both ways of looking show the same
    final every = met != null && (met.base == null || met.rightCount == 0 || (choice && _every));
    final start = met == null ? null : (every ? from.id : met.base!);
    final String title, about;
    if (_trouble != null || met == null) {
      (title, about) = ('${from.name} and ${to.name}', _trouble ?? '');
    } else if (same) {
      (title, about) = ('${from.name} and ${to.name}', 'These are the same commit.');
    } else if (every) {
      final apart = met.base == null ? (shell.desk!.state.shallow ? 'The commit where they parted isn\'t on this computer. ' : 'They have no commits in common. ') : '';
      (title, about) = ('Everything that differs between ${from.name} and ${to.name}', '${apart}Red lines are only in ${from.name}, green ones only in ${to.name}.');
    } else {
      final behind = met.leftCount > 0 ? ' ${plural(met.leftCount, 'commit')} that only ${from.name} has ${met.leftCount == 1 ? 'isn\'t' : 'aren\'t'} counted here.' : '';
      (title, about) = ('What ${to.name} has that ${from.name} lacks', '${plural(met.rightCount, 'commit')}.$behind');
    }
    return Inside(
      // the files are read again when what is compared changes
      key: ValueKey((start, to.id, met == null)),
      shell: shell,
      back: 'Close',
      onBack: () => Navigator.of(context).pop(),
      title: title,
      about: about,
      buttons: [
        _side(from, _Side.from),
        _side(to, _Side.to),
        if (met != null && !same) PaperButton('Swap', onTap: () => setState(_turn)),
        if (met != null && met.rightCount > 1 && shell.desk!.hunt == null && !shell.desk!.merging)
          PaperButton(
            'Find what broke in between',
            onTap: () {
              Navigator.of(context).pop();
              shell.askHunt(works: from, broken: to);
            },
          ),
        if (choice) Choices(const {false: 'What\'s new', true: 'Every difference'}, value: _every, onPick: (v) => setState(() => _every = v)),
      ],
      more: met == null || same
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 14,
              children: [
                if (met.rightCount > 0) SideCommits(key: ValueKey(('to', to.id, from.id)), 'Only in ${to.name}', met.right, met.rightCount, desk: desk, onShow: _show),
                if (every && met.leftCount > 0) SideCommits(key: ValueKey(('from', from.id, to.id)), 'Only in ${from.name}', met.left, met.leftCount, desk: desk, onShow: _show),
              ],
            ),
      nothing: _trouble != null ? '' : 'All files are the same in both.',
      files: met == null ? (_trouble != null ? () async => const [] : null) : () => desk.session.filesBetween(from: start!, to: to.id),
      diff: (path, {required all, required loose}) => desk.session.diffBetween(from: start!, to: to.id, path: path, all: all, loose: loose),
      pictures: (path) => desk.session.picturesBetween(from: start!, to: to.id, path: path),
    );
  }

  Widget _side(Version v, _Side side) => Tap(
    onTap: () => setState(() => _picking = side),
    label: '${side == _Side.from ? 'Compared from' : 'Compared to'} ${v.name}, pick another',
    tip: v.about ?? 'Pick another',
    hover: Ink.soft,
    line: Ink.outline,
    height: 44,
    padding: const EdgeInsets.symmetric(horizontal: 18),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 10,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: side == _Side.from ? Ink.minus : Ink.plus, shape: BoxShape.circle),
        ),
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 300),
            child: Text(
              v.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
            ),
          ),
        ),
        MarkIcon(Mark.chevron, size: 12, color: Ink.dim),
      ],
    ),
  );
}

/// The commits that only one side has.
class SideCommits extends StatefulWidget {
  const SideCommits(this.title, this.commits, this.count, {super.key, required this.desk, required this.onShow});
  final String title;
  final List<BareCommit> commits;
  final int count;
  final Desk desk;
  final ValueChanged<String> onShow;

  @override
  State<SideCommits> createState() => _SideCommitsState();
}

class _SideCommitsState extends State<SideCommits> {
  static const _few = 4;
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final commits = widget.commits;
    // one more takes no more room than a line that says so
    final n = _all || commits.length <= _few + 1 ? commits.length : _few;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '${widget.title}, ${plural(widget.count, 'commit')}',
          style: Type.ui(size: 14, weight: FontWeight.w600, color: Ink.dim),
        ),
        const SizedBox(height: 4),
        Transform.translate(
          offset: const Offset(-12, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // commits of old branches aren't drawn in the river, so there is nowhere to go
              for (final c in commits.take(n)) CommitLine(c, who: true, onTap: widget.desk.rowOf(c.id) == null ? null : () => widget.onShow(c.id)),
              if (n < commits.length)
                Align(
                  alignment: Alignment.centerLeft,
                  child: QuietButton('Show ${plural(commits.length - n, 'more commit')}', height: 40, onTap: () => setState(() => _all = true)),
                )
              else if (widget.count > commits.length)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: Text('And ${grouped(widget.count - commits.length)} older ones', style: Type.ui(size: 14, color: Ink.dim)),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Picks a branch, a tag or a commit.
class _Picker extends StatefulWidget {
  const _Picker({super.key, required this.desk, required this.other, required this.onPick, required this.onBack});
  final Desk desk;

  /// What it will be compared with.
  final Version other;
  final ValueChanged<Version> onPick;
  final VoidCallback? onBack;

  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  static const _tall = 52.0;
  final _text = TextEditingController(), _scroll = ScrollController();
  List<TagInfo> _tags = const [];
  List<CommitRow> _commits = const [];
  bool _looking = false;
  int _at = 0;

  Desk get desk => widget.desk;

  @override
  void initState() {
    super.initState();
    unawaited(_readTags());
  }

  @override
  void dispose() {
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _readTags() async {
    if (desk.state.tags == 0) return;
    try {
      final all = await desk.session.tags();
      if (mounted) setState(() => _tags = all);
    } on Problem catch (_) {
      // the rest can still be picked
    }
  }

  Future<void> _type(String text) async {
    final words = text.trim();
    setState(() {
      _at = 0;
      _looking = words.isNotEmpty;
      _commits = const [];
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    if (words.isEmpty) return;
    try {
      final found = await desk.find(words, 30);
      if (mounted && _text.text == text) _commits = found;
    } on Problem catch (_) {
      // a newer search took its place
    }
    if (mounted && _text.text == text) setState(() => _looking = false);
  }

  List<(Version, String)> _all() {
    final words = _text.text.toLowerCase().split(' ').where((w) => w.isNotEmpty);
    bool fits(String text) => words.every(text.toLowerCase().contains);
    final own = desk.state.branches.where((b) => !b.remoteOnly), theirs = desk.state.branches.where((b) => b.remoteOnly);
    return [
      for (final b in [...own, ...theirs])
        if (fits(b.name) && b.name != widget.other.name) (Version.branch(b), b.here ? 'You are here' : (b.remoteOnly ? 'On the server' : 'Branch')),
      for (final t in _tags)
        if (fits(t.name) && t.name != widget.other.name) (Version(t.name, t.commit, about: t.summary), 'Tag'),
      if (words.isEmpty)
        for (var i = 0; i < min(30, desk.count); i++) _commit(desk.row(i))
      else
        for (final c in _commits) _commit(c),
    ];
  }

  (Version, String) _commit(CommitRow c) => (Version.commit(c.id, c.summary), '${c.you ? 'You' : c.author}, ${ago(c.time)}');

  void _step(int by, int count) {
    if (count == 0) return;
    setState(() => _at = (_at + by) % count);
    if (!_scroll.hasClients) return;
    final top = 8 + _at * _tall, view = _scroll.position;
    if (top < view.pixels) {
      _scroll.jumpTo((top - 8).clamp(0, view.maxScrollExtent));
    } else if (top + _tall > view.pixels + view.viewportDimension) {
      _scroll.jumpTo((top + _tall + 8 - view.viewportDimension).clamp(0, view.maxScrollExtent));
    }
  }

  KeyEventResult _key(List<(Version, String)> all, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    switch (e.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        _step(1, all.length);
      case LogicalKeyboardKey.arrowUp:
        _step(-1, all.length);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
        if (_at < all.length) widget.onPick(all[_at].$1);
      case LogicalKeyboardKey.escape when widget.onBack != null:
        widget.onBack!();
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final all = _all();
    if (_at >= all.length) _at = 0;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, e) => _key(all, e),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 76,
            child: Row(
              children: [
                Expanded(
                  child: Field(
                    controller: _text,
                    autofocus: true,
                    label: 'Compare ${widget.other.name} with a branch, tag or commit',
                    hint: 'Compare ${widget.other.name} with which branch, tag or commit?',
                    style: Type.display(26, weight: FontWeight.w500, height: 1.3, color: Ink.ink),
                    padding: const EdgeInsets.symmetric(horizontal: 28),
                    onChanged: _type,
                  ),
                ),
                if (_looking)
                  Padding(
                    padding: EdgeInsets.only(right: 28),
                    child: Dots(color: Ink.dim, size: 6),
                  ),
              ],
            ),
          ),
          Container(height: 1.5, color: Ink.hairline),
          Flexible(
            child: all.isEmpty
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
                    child: Text(_looking ? 'Searching' : 'Nothing matches that.', style: Type.ui(color: Ink.dim)),
                  )
                : ListView.builder(controller: _scroll, shrinkWrap: true, padding: const EdgeInsets.all(8), itemExtent: _tall, itemCount: all.length, itemBuilder: (_, i) => _line(all[i], i)),
          ),
        ],
      ),
    );
  }

  Widget _line((Version, String) item, int i) {
    final (v, kind) = item;
    return MouseRegion(
      onEnter: (_) => setState(() => _at = i),
      child: ExcludeFocus(
        child: Tap(
          onTap: () => widget.onPick(v),
          color: i == _at ? Ink.soft : null,
          hover: Ink.soft,
          radius: 16,
          selected: i == _at,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  v.commit ? v.about! : v.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
                ),
              ),
              const SizedBox(width: 16),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 280),
                child: Text(
                  v.commit ? '$kind, ${v.name}' : kind,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(size: 14, color: Ink.dim),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
