import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';
import 'inside.dart';

/// Shows where you have been, or where a [branch] has been.
Future<void> showBeen(BuildContext context, Shell shell, {String? branch}) => showPaper(context, label: 'Where you\'ve been', width: 860, builder: (_) => _Been(shell, branch));

/// A step in words.
String beenWords(BeenStep s) => switch (s.what) {
  BeenWhat.committed => 'Committed "${s.commit.title}"',
  BeenWhat.amended => 'Amended it to "${s.commit.title}"',
  BeenWhat.switched => s.name == null ? 'Switched' : 'Switched to ${s.name}',
  BeenWhat.merged => s.name == null ? 'Merged' : 'Merged ${s.name}',
  BeenWhat.pulled => 'Pulled',
  BeenWhat.rebased => 'Rebased',
  BeenWhat.tidied => 'Cleaned up commits',
  BeenWhat.cherryPicked => 'Cherry-picked "${s.commit.title}"',
  BeenWhat.reverted => 'Committed "${s.commit.title}"',
  BeenWhat.moved => 'Moved to "${s.commit.title}"',
  BeenWhat.undone => 'Undid something',
  BeenWhat.started => s.from == null || s.from == 'HEAD' ? 'Started the branch' : 'Started the branch at ${s.from}',
  BeenWhat.renamed => s.name == null ? 'Renamed it' : 'Renamed ${s.from} to ${s.name}',
  BeenWhat.cloned => 'Cloned the repository',
  BeenWhat.other => s.name == null ? 'Went to "${s.commit.title}"' : 'Went here by "${s.name}"',
};

class _Been extends StatefulWidget {
  const _Been(this.shell, this.branch);
  final Shell shell;
  final String? branch;

  @override
  State<_Been> createState() => _BeenState();
}

class _BeenState extends State<_Been> {
  static const _page = 200;
  late String? _branch = widget.branch;
  BeenInfo? _all;
  bool _reading = false;
  String? _trouble;
  BeenStep? _open;
  CommitInfo? _info;

  Shell get shell => widget.shell;

  @override
  void initState() {
    super.initState();
    _read(_page);
  }

  Future<void> _read(int most) async {
    final desk = shell.desk, branch = _branch;
    if (desk == null) return;
    setState(() {
      _reading = true;
      _trouble = null;
    });
    try {
      final all = await desk.been(branch: branch, most: most);
      if (!mounted || branch != _branch) return;
      _all = all;
    } on Problem catch (p) {
      if (branch == _branch) _trouble = p.message;
    }
    if (mounted && branch == _branch) setState(() => _reading = false);
  }

  void _pick(String? branch) {
    if (branch == _branch) return;
    _branch = branch;
    _all = null;
    _read(_page);
  }

  void _close(VoidCallback then) {
    Navigator.of(context).pop();
    then();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: shell,
    builder: (context, _) {
      final desk = shell.desk, open = _open;
      if (desk == null) return const SizedBox();
      return open == null ? _list(desk) : _inside(desk, open);
    },
  );

  Widget _list(Desk desk) {
    final all = _all?.steps, more = _all?.more ?? false;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 24, 28, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _branch == null ? 'Where you\'ve been' : 'Where $_branch has been',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Type.display(28, color: Ink.ink),
              ),
              const SizedBox(height: 6),
              Text('Every step git wrote down in this folder. Pick one to look at it, or to go back there.', style: Type.ui(color: Ink.dim)),
            ],
          ),
        ),
        Container(height: 1.5, color: Ink.hairline),
        if (_trouble case final text?)
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
            child: Text(
              text,
              style: Type.ui(weight: FontWeight.w600, color: Ink.minus),
            ),
          )
        else if (all == null || all.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
            child: all == null ? const Reading('Reading what git wrote down') : Text('Git wrote nothing down here.', style: Type.ui(color: Ink.dim)),
          )
        else
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.all(8),
              itemExtent: 60,
              itemCount: all.length + (more ? 1 : 0),
              itemBuilder: (_, i) => i < all.length
                  ? _line(desk, all[i], first: i == 0)
                  : Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: QuietButton(_reading ? 'Reading' : 'Show older ones', height: 44, onTap: _reading ? null : () => _read(all.length + 5 * _page)),
                      ),
                    ),
            ),
          ),
        Container(height: 1.5, color: Ink.hairline),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              Builder(
                builder: (context) => PaperButton(
                  _branch == null ? 'Of one branch' : 'Another branch',
                  onTap: () => showPaperMenu(context, [
                    if (_branch != null) MenuEntry('Yours', note: 'On every branch', onTap: () => _pick(null)),
                    for (final b in desk.state.branches)
                      if (!b.remoteOnly && b.name != _branch) MenuEntry(b.name, note: b.here ? 'You are here' : '', onTap: () => _pick(b.name)),
                  ]),
                ),
              ),
              PaperButton('Close', onTap: () => Navigator.of(context).pop()),
            ],
          ),
        ),
      ],
    );
  }

  Widget _line(Desk desk, BeenStep s, {required bool first}) {
    final words = beenWords(s), lost = desk.state.complete && desk.state.hidden == 0 && desk.away.isEmpty && !desk.state.shallow && desk.rowOf(s.commit.id) == null;
    final about = [if (!words.contains('"')) s.commit.title, s.commit.id.substring(0, 7), ago(s.time), if (s.what == BeenWhat.switched && s.from != null) 'from ${s.from}'].join(', ');
    return Tap(
      onTap: () => setState(() {
        _open = s;
        _info = null;
      }),
      autofocus: first,
      hover: Ink.soft,
      radius: 16,
      inset: true,
      height: 60,
      label: [words, about, if (lost) 'on no branch any more'].join(', '),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  words,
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
          if (lost) ...[const SizedBox(width: 16), Text('on no branch', style: Type.ui(size: 14, color: Ink.dim))],
        ],
      ),
    );
  }

  Widget _inside(Desk desk, BeenStep s) {
    final c = s.commit, able = desk.busy == null && !desk.merging && desk.hunt == null, info = _info;
    return Inside(
      shell: shell,
      key: ValueKey((c.id, s.time)),
      back: _branch == null ? 'Where you\'ve been' : 'Where $_branch has been',
      onBack: () => setState(() => _open = _info = null),
      title: c.title,
      about: '${c.you ? 'You' : c.author}, ${c.id.substring(0, 7)}. ${beenWords(s)}, ${ago(s.time)}.',
      buttons: [
        PaperButton(
          'Branch from here',
          solid: true,
          onTap: able ? () => _close(() => shell.askBranch(at: c.id, from: c.title)) : null,
        ),
        if (desk.state.branch != null && desk.state.head != null && desk.state.head != c.id)
          PaperButton('Move ${desk.hereName} here', onTap: able && info != null ? () => _close(() => unawaited(shell.askMove(info))) : null),
        if (desk.rowOf(c.id) != null) PaperButton('Show it in the river', onTap: () => _close(() => shell.showCommit?.call(c.id))),
        PaperButton(
          'Copy hash',
          onTap: () {
            Clipboard.setData(ClipboardData(text: c.id));
            shell.say(Message('Copied ${c.id.substring(0, 7)}'));
          },
        ),
      ],
      files: () async {
        final info = await desk.commitInfo(c.id);
        if (mounted && _open == s) setState(() => _info = info);
        return info.files;
      },
      diff: (path, {required all, required loose}) => desk.session.commitDiff(id: c.id, path: path, all: all, loose: loose),
      pictures: (path) => desk.session.commitPictures(id: c.id, path: path),
    );
  }
}
