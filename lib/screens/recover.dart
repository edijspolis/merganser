import 'dart:async';
import 'dart:math';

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

/// Shows commits that no branch has any more, and brings them back.
Future<void> showRecover(BuildContext context, Shell shell) => showPaper(context, label: 'Lost commits', width: 860, builder: (_) => _Recover(shell));

class _Recover extends StatefulWidget {
  const _Recover(this.shell);
  final Shell shell;

  @override
  State<_Recover> createState() => _RecoverState();
}

class _RecoverState extends State<_Recover> {
  /// How many commits of a line are listed at first.
  static const _few = 5;

  List<GoneLine>? _all;
  bool _deep = false, _searching = false, _every = false;
  String? _trouble;
  GoneLine? _open;

  /// The one of its commits that you're looking at.
  GoneCommit? _at;
  CommitInfo? _info;

  Shell get shell => widget.shell;

  @override
  void initState() {
    super.initState();
    _find();
  }

  Future<void> _find({bool deep = false}) async {
    final desk = shell.desk;
    if (desk == null) return;
    setState(() {
      _searching = true;
      _trouble = null;
    });
    try {
      final all = await desk.gone(deep: deep);
      if (!mounted) return;
      _all = all;
      _deep = deep;
    } on Problem catch (p) {
      _trouble = p.message;
    }
    if (mounted) setState(() => _searching = false);
  }

  void _look(GoneLine line, GoneCommit commit) => setState(() {
    if (_open != line) _every = false;
    _open = line;
    _at = commit;
    _info = null;
  });

  void _close(VoidCallback then) {
    Navigator.of(context).pop();
    then();
  }

  /// How it got lost.
  static String _why(GoneLine l) {
    final b = l.branch ?? 'the branch';
    return switch (l.why) {
      GoneWhy.amended => l.branch == null ? 'Before it was amended' : 'Before it was amended on $b',
      GoneWhy.rewritten => 'On $b, before its commits were rewritten',
      GoneWhy.moved => 'On $b, before that was moved',
      GoneWhy.deleted => 'On $b, which is deleted',
      GoneWhy.loose => 'Made on no branch',
      GoneWhy.replaced => 'On $b, before that was replaced',
      GoneWhy.stash => l.branch == null ? 'A deleted stash' : 'A deleted stash from $b',
      GoneWhy.unknown => 'On no branch',
    };
  }

  static String _about(GoneLine l) => '${_why(l)}, ${ago(l.left)}';

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: shell,
    builder: (context, _) {
      final desk = shell.desk, open = _open;
      if (desk == null) return const SizedBox();
      return open == null ? _list() : _inside(desk, open, _at!);
    },
  );

  Widget _list() {
    final all = _all;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 24, 28, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Lost commits', style: Type.display(28, color: Ink.ink)),
              const SizedBox(height: 6),
              Text('These are on no branch, tag or server any more. Git usually clears them away after a few weeks.', style: Type.ui(color: Ink.dim)),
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
            child: all == null ? const Reading('Searching') : Text('Nothing is lost, as far as git knows.', style: Type.ui(color: Ink.dim)),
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
        Container(height: 1.5, color: Ink.hairline),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!_deep) PaperButton(_searching && all != null ? 'Searching' : 'Search everywhere', onTap: _searching ? null : () => _find(deep: true)),
              PaperButton('Close', onTap: () => Navigator.of(context).pop()),
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(
                  _deep ? ((_all?.length ?? 0) < 200 ? 'This is everything git still has.' : 'These are the latest 200.') : 'That also finds deleted stashes, and can take a while.',
                  style: Type.ui(size: 15, color: Ink.dim),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _line(GoneLine l, {required bool first}) {
    final top = l.commits.first, about = _about(l), many = l.count > 1 ? plural(l.count, 'commit') : '';
    return Tap(
      onTap: () => _look(l, top),
      autofocus: first,
      hover: Ink.soft,
      radius: 16,
      inset: true,
      height: 60,
      label: [top.title, about, if (many.isNotEmpty) many].join(', '),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  top.title,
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
          Text(many, style: Type.ui(size: 14, color: Ink.dim)),
        ],
      ),
    );
  }

  Widget _inside(Desk desk, GoneLine l, GoneCommit c) {
    final able = desk.busy == null && !desk.merging, info = _info, stash = l.why == GoneWhy.stash;
    void copy() {
      Clipboard.setData(ClipboardData(text: c.id));
      shell.say(Message('Copied ${c.id.substring(0, 7)}'));
    }

    return Inside(
      shell: shell,
      key: ValueKey(c.id),
      back: 'All lost commits',
      onBack: () => setState(() => _open = _at = _info = null),
      title: c.title,
      about: stash ? _about(l) : '${c.you ? 'You' : c.author}, ${ago(c.time)}, ${c.id.substring(0, 7)}. ${_why(l)}.',
      buttons: [
        if (stash)
          PaperButton('Put it back with your stashes', solid: true, onTap: able ? () => _close(() => desk.restoreStash(c.id, c.title)) : null)
        else ...[
          PaperButton(
            'Branch from here',
            solid: true,
            onTap: able ? () => _close(() => shell.askBranch(at: c.id, from: c.title, name: l.why == GoneWhy.deleted ? l.branch : null)) : null,
          ),
          if (desk.state.head != null && (info == null || info.parents.length < 2))
            PaperButton('Cherry-pick onto ${desk.hereName}', onTap: able && info != null ? () => _close(() => desk.cherryPick(info)) : null),
          if (desk.state.branch != null && desk.state.head != null) PaperButton('Move ${desk.hereName} here', onTap: able && info != null ? () => _close(() => unawaited(shell.askMove(info))) : null),
        ],
        PaperButton('Copy hash', onTap: copy),
      ],
      more: l.commits.length < 2 ? null : _commits(l, c),
      files: () async {
        if (stash) return desk.session.stashFiles(id: c.id);
        final info = await desk.commitInfo(c.id);
        if (mounted && _at == c) setState(() => _info = info);
        return info.files;
      },
      diff: (path, {required all, required loose}) =>
          stash ? desk.session.stashDiff(id: c.id, path: path, all: all, loose: loose) : desk.session.commitDiff(id: c.id, path: path, all: all, loose: loose),
      pictures: (path) => stash ? desk.session.stashPictures(id: c.id, path: path) : desk.session.commitPictures(id: c.id, path: path),
    );
  }

  /// The commits that got lost together. Taking an older one leaves out those above it.
  Widget _commits(GoneLine l, GoneCommit at) {
    // the one you look at is always there
    final n = _every ? l.commits.length : min(l.commits.length, max(_few, l.commits.indexOf(at) + 1));
    return Transform.translate(
      offset: const Offset(-12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final c in l.commits.take(n))
            Tap(
              onTap: c == at ? null : () => _look(l, c),
              label: '${c.title}, ${ago(c.time)}',
              selected: c == at,
              color: c == at ? Ink.blank : null,
              hover: Ink.soft,
              radius: 12,
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      c.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Type.ui(size: 15, weight: c == at ? FontWeight.w600 : FontWeight.w400, color: Ink.ink),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Text(ago(c.time), style: Type.ui(size: 14, color: Ink.dim)),
                ],
              ),
            ),
          if (n < l.commits.length)
            Align(
              alignment: Alignment.centerLeft,
              child: QuietButton('Show ${plural(l.commits.length - n, 'more commit')}', height: 40, onTap: () => setState(() => _every = true)),
            )
          else if (l.count > l.commits.length)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Text('And ${grouped(l.count - l.commits.length)} older ones', style: Type.ui(size: 14, color: Ink.dim)),
            ),
        ],
      ),
    );
  }
}
