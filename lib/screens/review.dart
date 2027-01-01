import 'dart:async';

import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'compare.dart';
import 'commit_sheet.dart';
import 'inside.dart';
import 'notes.dart';
import 'trees.dart';

/// What to call a folder: by its branch, if it has one.
String treeName(TreeInfo t) => t.branch ?? baseName(t.path);

/// What is new in a folder, such as "3 files changed, 2 commits".
String treeWork(TreeWork w) => [if (w.changed > 0) '${plural(w.changed, 'file')} changed', if (w.commits > 0) plural(w.commits, 'commit')].join(', ');

/// Work in other folders of this repository, over the river. Programs that write code often do that in a folder of
/// their own, and nobody would know.
class TreesBar extends StatelessWidget {
  const TreesBar({super.key, required this.shell, required this.desk});
  final Shell shell;
  final Desk desk;

  static const _most = 3;

  @override
  Widget build(BuildContext context) {
    final due = desk.treesDue, shown = due.length <= _most ? due : due.take(_most - 1).toList();
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 6, 20, 6),
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: Ink.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Ink.fieldLine, width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final w in shown) _line(w),
          if (shown.length < due.length)
            Tap(
              onTap: () => showTrees(context, shell),
              radius: 15,
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 13),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '${due.length - shown.length} more folders',
                  style: Type.ui(size: 15, weight: FontWeight.w600, color: Ink.calm),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _line(TreeWork w) {
    final name = treeName(w.tree), able = w.same && !w.tree.main;
    final about = w.same ? 'Everything in it is here' : '${treeWork(w)}${w.time > 0 ? ', ${ago(w.time)}' : ''}';
    return Row(
      key: ValueKey(w.tree.path),
      children: [
        Expanded(
          child: Tap(
            onTap: () => shell.reviewTree?.call(w.tree),
            label: 'Review $name: $about, in another folder',
            tip: w.tree.near ?? w.tree.path,
            radius: 15,
            padding: const EdgeInsets.fromLTRB(13, 7, 13, 7),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(size: 15, weight: FontWeight.w600),
                ),
                Text(
                  w.same ? '$about, too' : '$about, in another folder',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(size: 14, color: Ink.calm),
                ),
              ],
            ),
          ),
        ),
        Tap(
          // once it is all here, the folder is only in the way
          onTap: able ? () => shell.askRemoveTree(w.tree) : () => shell.reviewTree?.call(w.tree),
          label: able ? 'Remove the folder of $name' : 'Review $name',
          color: Ink.tile,
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          center: true,
          child: Text(able ? 'Remove' : 'Review', style: Type.ui(size: 15, weight: FontWeight.w600)),
        ),
        Tap(
          onTap: () => desk.leaveTree(w),
          label: 'Not now, $name',
          tip: 'Not now. It comes back when you open the repository again.',
          height: 40,
          child: const SizedBox(
            width: 40,
            child: Center(child: MarkIcon(Mark.close, size: 14, color: Ink.calm)),
          ),
        ),
      ],
    );
  }
}

/// Shows everything a folder has that the branch here lacks, committed or not. Nothing changes by looking.
Future<void> showReview(BuildContext context, Shell shell, TreeInfo tree) => showPaper(context, label: 'Review', width: 1120, builder: (_) => _Review(shell, tree));

class _Review extends StatefulWidget {
  const _Review(this.shell, this.tree);
  final Shell shell;
  final TreeInfo tree;

  @override
  State<_Review> createState() => _ReviewState();
}

class _ReviewState extends State<_Review> {
  TreeReview? _read;
  String? _trouble, _last;

  /// What was known about the folder when it was read, to tell when that is old.
  TreeWork? _then;
  int _times = 0;
  late final Desk _desk = widget.shell.desk!;

  Shell get shell => widget.shell;

  TreeWork? get _now => _desk.trees.where((w) => w.tree.path == widget.tree.path).firstOrNull;

  @override
  void initState() {
    super.initState();
    unawaited(_look());
  }

  Future<void> _look() async {
    final turn = ++_times;
    setState(() => _trouble = null);
    try {
      // first this, so that what changes meanwhile is noticed
      await _desk.readTrees();
      final then = _now, next = await _desk.reviewTree(widget.tree.path);
      if (!mounted || turn != _times) return;
      setState(() {
        _read = next;
        _then = then;
      });
    } on Problem catch (p) {
      if (mounted && turn == _times) {
        setState(() {
          _read = null;
          _trouble = p.message;
        });
      }
    }
  }

  /// What it takes to have this work here.
  List<MenuEntry> _ways(TreeReview r) {
    final t = widget.tree, name = treeName(t), here = _desk.hereName;
    final branch = _desk.state.branches.where((b) => !b.remoteOnly && b.name == t.branch).firstOrNull;
    void go(VoidCallback way) {
      Navigator.of(context).pop();
      way();
    }

    return [
      if (branch != null && r.count > 0 && _desk.state.head != null)
        MenuEntry(
          'Merge $name into $here',
          note: 'Brings ${plural(r.count, 'commit')}.${r.open > 0 ? ' The ${plural(r.open, 'file')} not committed yet ${r.open == 1 ? 'stays' : 'stay'} there.' : ''}',
          onTap: () => go(() => unawaited(_desk.mergeTree(t, branch))),
        ),
      if (r.missing > 0)
        MenuEntry('Copy ${plural(r.missing, 'file')} here', note: 'Everything you see, as changes that aren\'t committed. You can undo it.', onTap: () => go(() => unawaited(_desk.copyTree(t)))),
    ];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: shell,
    builder: (context, _) {
      if (shell.desk != _desk) return const SizedBox();
      final r = _read, t = widget.tree, name = treeName(t), here = _desk.hereName, near = t.near;
      final parts = [if (r != null && r.count > 0) plural(r.count, 'commit'), if (r != null && r.open > 0) '${plural(r.open, 'file')} not committed yet'];
      return Inside(
        key: ValueKey((r, _trouble)),
        shell: shell,
        back: 'Close',
        onBack: () => Navigator.of(context).pop(),
        title: 'What $name has that $here lacks',
        about:
            _trouble ??
            [
              if (parts.isNotEmpty) 'Shows ${parts.join(' and ')}, together.',
              if (r != null && r.missing == 0 && r.files.isNotEmpty) 'All of it is in your files here already.',
              'The folder is ${near ?? t.path}.',
              if (r != null && _now != _then) 'Something changed there since you opened this.',
            ].join(' '),
        buttons: [
          if (r != null && _ways(r).isNotEmpty) Builder(builder: (at) => PaperButton('Bring it here', solid: true, onTap: _desk.busy != null ? null : () => showPaperMenu(at, _ways(r), width: 380))),
          PaperButton('Look again', onTap: _look),
          if (near != null)
            PaperButton(
              'Open the folder',
              onTap: () {
                Navigator.of(context).pop();
                unawaited(shell.open(near));
              },
            ),
          if (r != null && !t.main)
            PaperButton(
              'Remove the folder',
              onTap: () {
                Navigator.of(context).pop();
                unawaited(shell.askRemoveTree(t));
              },
            ),
        ],
        more: r == null || r.count == 0
            ? null
            : SideCommits(
                'Only in $name',
                r.commits,
                r.count,
                desk: _desk,
                onShow: (id) {
                  Navigator.of(context).pop();
                  shell.showCommit?.call(id);
                },
              ),
        nothing: _trouble != null ? '' : 'It has nothing that isn\'t here.',
        first: _last,
        files: r == null ? (_trouble == null ? null : () async => const []) : () async => r.files,
        diff: (path, {required all, required loose}) {
          _last = path;
          return _desk.session.treeDiff(path: t.path, since: r!.since, file: _file(path), all: all, loose: loose);
        },
        pictures: (path) => _desk.session.treePictures(path: t.path, since: r!.since, file: _file(path)),
        notes: (diff) => notesOn(shell, diff, where: 'the folder ${near ?? t.path}'),
      );
    },
  );

  FileInfo _file(String path) => _read!.files.firstWhere((f) => f.path == path);
}
