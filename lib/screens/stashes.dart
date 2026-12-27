import 'dart:async';

import 'package:material_ui/material_ui.dart' hide Ink;

import '../engine/api/types.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';
import 'inside.dart';

/// Shows everything that was put aside for later, and what is in it.
Future<void> showStashes(BuildContext context, Shell shell) => showPaper(context, label: 'Stashes', width: 860, builder: (_) => _Stashes(shell));

class _Stashes extends StatefulWidget {
  const _Stashes(this.shell);
  final Shell shell;

  @override
  State<_Stashes> createState() => _StashesState();
}

class _StashesState extends State<_Stashes> {
  /// How many files are in each stash.
  final _counts = <String, int>{};

  /// The stash you're looking into.
  String? _open;

  Shell get shell => widget.shell;
  Desk? get desk => shell.desk;

  @override
  void initState() {
    super.initState();
    shell.addListener(_count);
    _count();
  }

  @override
  void dispose() {
    shell.removeListener(_count);
    super.dispose();
  }

  Future<void> _count() async {
    final ids = [
      for (final s in desk?.state.stashes ?? const <StashInfo>[])
        if (!_counts.containsKey(s.id)) s.id,
    ];
    if (ids.isEmpty) return;
    // asked for once, also while the answer is on its way
    for (final id in ids) {
      _counts[id] = 0;
    }
    try {
      final found = await desk!.session.stashCounts(ids: ids);
      if (mounted) setState(() => _counts.addAll({for (final (i, id) in ids.indexed) id: found[i]}));
    } on Problem catch (_) {
      // the list is of use without the numbers, too
    }
  }

  void _back() => setState(() => _open = null);

  void _close(VoidCallback then) {
    Navigator.of(context).pop();
    then();
  }

  List<MenuEntry> _menu(StashInfo s) => [
    MenuEntry('Bring it back', note: 'And take it off this list', onTap: () => _close(() => desk!.unstash(s))),
    MenuEntry('Bring back a copy', note: 'It stays on this list, too', onTap: () => _close(() => desk!.unstash(s, keep: true))),
    MenuEntry('Open on a new branch', note: 'Starts where you made it, so it always fits', onTap: () => _close(() => shell.askStashBranch(s))),
    MenuEntry('Delete', note: 'You can undo this', onTap: () => _close(() => desk!.deleteStashes([s]))),
  ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: shell,
    builder: (context, _) {
      final desk = this.desk;
      if (desk == null) return const SizedBox();
      final open = desk.state.stashes.where((s) => s.id == _open).firstOrNull;
      return open == null ? _list(desk) : _inside(desk, open);
    },
  );

  static String _about(StashInfo s) => [ago(s.time), if (s.branch != null) 'on ${s.branch}'].join(', ');

  Widget _list(Desk desk) {
    final all = desk.state.stashes, changed = desk.changes?.isNotEmpty ?? false, able = desk.busy == null && !desk.merging;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 24, 28, 18),
          child: Text('Stashes', style: Type.display(28, color: Ink.ink)),
        ),
        Container(height: 1.5, color: Ink.hairline),
        if (all.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
            child: Text('Nothing is put aside here. Stash your changes to get them out of the way, and bring them back later.', style: Type.ui(color: Ink.dim)),
          )
        else
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.all(8),
              itemExtent: 60,
              itemCount: all.length,
              itemBuilder: (_, i) => _line(all[i], first: i == 0),
            ),
          ),
        if (changed || all.length > 1) ...[
          Container(height: 1.5, color: Ink.hairline),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (changed) PaperButton('Stash what\'s changed', onTap: able ? () => _close(shell.askStash) : null),
                if (all.length > 1) PaperButton('Delete all', onTap: able ? () => _close(shell.askDeleteStashes) : null),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _line(StashInfo s, {required bool first}) {
    final n = _counts[s.id] ?? 0, about = _about(s), files = n == 0 ? '' : plural(n, 'file');
    return Row(
      children: [
        Expanded(
          child: Tap(
            onTap: () => setState(() => _open = s.id),
            onRightTap: (at) => showPaperMenu(context, at: at, _menu(s)),
            autofocus: first,
            hover: Ink.soft,
            radius: 16,
            inset: true,
            height: 60,
            label: [s.name, about, if (n > 0) files].join(', '),
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
                      ),
                      Text(
                        about,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Type.ui(size: 14, color: Ink.dim),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Text(files, style: Type.ui(size: 14, color: Ink.dim)),
              ],
            ),
          ),
        ),
        const SizedBox(width: 4),
        Builder(
          builder: (context) => Tap(
            onTap: () => showPaperMenu(context, _menu(s)),
            label: 'What to do with ${s.name}',
            hover: Ink.soft,
            radius: 12,
            height: 44,
            child: const SizedBox(
              width: 44,
              child: Center(child: MarkIcon(Mark.chevron, size: 14, color: Ink.dim)),
            ),
          ),
        ),
        const SizedBox(width: 8),
      ],
    );
  }

  Widget _inside(Desk desk, StashInfo s) {
    final able = desk.busy == null && !desk.merging;
    return Inside(
      shell: shell,
      key: ValueKey(s.id),
      back: 'All stashes',
      onBack: _back,
      title: s.name,
      about: _about(s),
      buttons: [for (final (i, e) in _menu(s).indexed) PaperButton(e.title, solid: i == 0, onTap: able ? e.onTap : null)],
      files: () => desk.session.stashFiles(id: s.id),
      diff: (path, {required all, required loose}) => desk.session.stashDiff(id: s.id, path: path, all: all, loose: loose),
      pictures: (path) => desk.session.stashPictures(id: s.id, path: path),
    );
  }
}
