import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';

/// Shows the folders of this repository, each with a branch of its own.
Future<void> showTrees(BuildContext context, Shell shell) => showPaper(context, label: 'Folders', width: 720, builder: (_) => _Trees(shell));

class _Trees extends StatefulWidget {
  const _Trees(this.shell);
  final Shell shell;

  @override
  State<_Trees> createState() => _TreesState();
}

class _TreesState extends State<_Trees> {
  List<TreeInfo>? _all;
  final _stakes = <String, TreeStake>{};
  String? _trouble;
  RepoState? _readFor;

  Shell get shell => widget.shell;

  @override
  void initState() {
    super.initState();
    shell.addListener(_read);
    _read();
  }

  @override
  void dispose() {
    shell.removeListener(_read);
    super.dispose();
  }

  /// Reads the list, and then how much was changed in each folder, which takes longer.
  Future<void> _read() async {
    final desk = shell.desk, state = desk?.state;
    if (state == null || identical(state, _readFor)) return;
    _readFor = state;
    try {
      final all = await desk!.session.trees();
      if (!mounted || !identical(state, _readFor)) return;
      setState(() => _all = all);
      for (final t in all.where((t) => !t.gone)) {
        unawaited(_count(desk, t.path));
      }
    } on Problem catch (p) {
      if (mounted) setState(() => _trouble = p.message);
    }
  }

  Future<void> _count(Desk desk, String path) async {
    try {
      final stake = await desk.session.treeStake(path: path);
      if (mounted) setState(() => _stakes[path] = stake);
    } on Problem {
      // the row then says nothing about changes
    }
  }

  void _close(VoidCallback then) {
    Navigator.of(context).pop();
    then();
  }

  void _menu(BuildContext context, TreeInfo t, {Offset? at}) {
    final near = t.near, name = baseName(t.path), hidden = near == null ? 'It isn\'t in a folder that is mounted here' : '';
    showPaperMenu(context, at: at, [
      if (!t.here && !t.gone) MenuEntry('Review $name', note: 'Everything it has that isn\'t here, committed or not', onTap: () => _close(() => shell.reviewTree?.call(t))),
      if (!t.here && !t.gone && near != null) MenuEntry('Open $name', note: 'In this window', onTap: () => _close(() => unawaited(shell.open(near)))),
      MenuEntry(
        'Copy the path',
        note: hidden,
        onTap: () => _close(() {
          Clipboard.setData(ClipboardData(text: near ?? t.path));
          shell.say(const Message('Copied the path'));
        }),
      ),
      if (!t.main && !t.here)
        t.gone
            ? MenuEntry('Take it off the list', note: 'The folder is gone. If it is on a drive that isn\'t connected, leave it.', onTap: () => _close(() => unawaited(shell.askRemoveTree(t))))
            : MenuEntry('Remove $name', note: t.locked ? 'It is locked' : 'Deletes the folder. The branch stays.', onTap: () => _close(() => unawaited(shell.askRemoveTree(t)))),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final all = _all, desk = shell.desk;
    if (desk == null) return const SizedBox();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 24, 28, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Folders', style: Type.display(28, color: Ink.ink)),
              const SizedBox(height: 6),
              Text(
                'A branch can have a folder of its own, so that you can work on two at once. They share their commits, branches and stashes. Git calls them worktrees.',
                style: Type.ui(color: Ink.dim),
              ),
            ],
          ),
        ),
        if (all == null)
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 0, 28, 24),
            child: _trouble == null ? const Reading('Reading the folders') : Text(_trouble!, style: Type.ui(color: Ink.minus)),
          )
        else
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [for (final t in all) _line(t)]),
            ),
          ),
        Container(height: 1.5, color: Ink.hairline),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              PaperButton('New folder', onTap: desk.state.head == null ? null : () => _close(shell.askTree)),
              PaperButton('Close', onTap: () => Navigator.of(context).pop()),
            ],
          ),
        ),
      ],
    );
  }

  /// The end of a long path, which is where the folders differ.
  static String _end(String path) {
    final parts = path.split('/');
    var n = parts.length;
    while (n > 3 && parts.skip(parts.length - n).join('/').length > 60) {
      n--;
    }
    return n == parts.length ? path : '…/${parts.skip(parts.length - n + 1).join('/')}';
  }

  Widget _line(TreeInfo t) {
    final stake = _stakes[t.path], changed = stake?.changed.length ?? 0;
    final about = [
      if (t.here) 'you are here',
      if (t.gone) 'the folder is gone',
      if (t.locked) 'locked',
      if (stake != null) changed == 0 ? 'nothing changed' : plural(changed, 'change'),
      if (stake?.doing ?? false) 'something isn\'t finished',
      if (stake != null && stake.loose > 0) '${plural(stake.loose, 'commit')} on no branch',
    ].join(', ');
    final branch = t.branch ?? (t.id == null ? 'no commits yet' : 'at ${t.id!.substring(0, 7)}, no branch');
    Widget small(String text, TextStyle style) => Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
    return Builder(
      builder: (context) => Tap(
        onTap: () => _menu(context, t),
        onRightTap: (at) => _menu(context, t, at: at),
        label: [branch, t.near ?? t.path, about].join(', '),
        hover: Ink.soft,
        radius: 16,
        inset: true,
        padding: const EdgeInsets.fromLTRB(20, 11, 22, 11),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  small(branch, Type.ui(size: 17, weight: FontWeight.w600, color: Ink.ink)),
                  const SizedBox(height: 2),
                  small(_end(t.near ?? t.path), Type.mono(13, height: 1.5, color: Ink.dim)),
                  const SizedBox(height: 2),
                  small(about, Type.ui(size: 14, color: t.gone ? Ink.minus : Ink.dim)),
                ],
              ),
            ),
            const SizedBox(width: 16),
            MarkIcon(Mark.chevron, size: 14, color: Ink.dim),
          ],
        ),
      ),
    );
  }
}
