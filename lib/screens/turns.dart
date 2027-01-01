import 'dart:async';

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
import 'notes.dart';

/// Lists the requests to Claude Code that changed something, and shows what.
Future<void> showTurns(BuildContext context, Shell shell) => showPaper(context, label: 'Requests to Claude', width: 1000, builder: (_) => _Turns(shell));

/// What one did, such as "3 files, 5 minutes ago".
String _about(TurnInfo t) => t.done == null ? 'Not done yet, asked ${ago(t.asked)}' : [plural(t.files, 'file'), ago(t.done!)].join(', ');

/// The latest request, above the changed files.
class TurnsBar extends StatelessWidget {
  const TurnsBar(this.shell, this.desk, {super.key});
  final Shell shell;
  final Desk desk;

  /// Whether there is a request from today to speak of.
  static bool due(Desk desk) => desk.turns.isNotEmpty && DateTime.now().millisecondsSinceEpoch ~/ 1000 - desk.turns.first.asked < 86400;

  @override
  Widget build(BuildContext context) {
    final t = desk.turns.first, name = turnName(t), about = _about(t);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Tap(
        onTap: () => showTurns(context, shell),
        label: 'Requests to Claude. The latest: $name, $about',
        tip: 'What each request to Claude changed',
        color: Ink.card,
        radius: 16,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        child: Row(
          children: [
            Expanded(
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
                    'Claude, $about',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Type.ui(size: 14, color: Ink.calm),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Text(
              desk.turns.length == 1 ? 'Look' : 'All ${desk.turns.length}',
              style: Type.ui(size: 15, weight: FontWeight.w600, color: Ink.calm),
            ),
          ],
        ),
      ),
    );
  }
}

class _Turns extends StatefulWidget {
  const _Turns(this.shell);
  final Shell shell;

  @override
  State<_Turns> createState() => _TurnsState();
}

class _TurnsState extends State<_Turns> {
  late final Desk _desk = widget.shell.desk!;

  /// The one you're looking at, as it was when it was read.
  TurnInfo? _open;
  TurnView? _view;
  String? _trouble, _last;
  int _times = 0;
  bool _switching = false;

  Shell get shell => widget.shell;

  @override
  void initState() {
    super.initState();
    shell.addListener(_follow);
    unawaited(_desk.readTurns());
    unawaited(shell.claude.look().then((_) => mounted ? setState(() {}) : null));
  }

  @override
  void dispose() {
    shell.removeListener(_follow);
    super.dispose();
  }

  /// Reads it again once it is done.
  void _follow() {
    final open = _open;
    if (open == null) return;
    final now = _desk.turns.where((t) => t.id == open.id).firstOrNull;
    if (now != null && now != open) unawaited(_look(now));
  }

  Future<void> _look(TurnInfo t) async {
    final turn = ++_times;
    setState(() {
      if (_open?.id != t.id) _view = _last = null;
      _open = t;
      _trouble = null;
    });
    try {
      final next = await _desk.session.turnView(id: t.id);
      if (mounted && turn == _times) setState(() => _view = next);
    } on Problem catch (p) {
      if (mounted && turn == _times) setState(() => _trouble = p.message);
    }
  }

  void _back() => setState(() {
    _times++;
    _open = _view = null;
  });

  Future<void> _switch(bool on) async {
    setState(() {
      _switching = true;
      _trouble = null;
    });
    final trouble = await shell.claude.set(on);
    if (!mounted) return;
    setState(() {
      _switching = false;
      _trouble = trouble;
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: shell,
    builder: (context, _) {
      if (shell.desk != _desk) return const SizedBox();
      final open = _open;
      return open == null ? _list() : _inside(open);
    },
  );

  Widget _list() {
    final all = _desk.turns, on = shell.claude.on, far = _desk.server != null;
    final hint = far
        ? 'This works for folders on this computer only, and git runs on ${_desk.server} for this one.'
        : !on
        ? 'When this is on, Merganser remembers how your files look when you ask Claude Code for something, and when it is done. '
              'So you see what each request changed, and can undo just that one. It adds two entries to the settings of Claude Code.'
        : all.isEmpty
        ? 'Nothing yet. Ask Claude Code for something in this folder, and what it changes shows up here.'
        : null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 24, 28, 18),
          child: Text('Requests to Claude', style: Type.display(28, color: Ink.ink)),
        ),
        Container(height: 1.5, color: Ink.hairline),
        if (hint != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 20, 28, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 16,
              children: [
                Text(hint, style: Type.ui(color: Ink.dim)),
                if (!on && !far && shell.claude.able) PaperButton('Switch it on', solid: true, onTap: _switching ? null : () => _switch(true)),
                if (_trouble case final why?) Text(why, style: Type.ui(color: Ink.minus)),
              ],
            ),
          ),
        if (all.isNotEmpty)
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.all(8),
              itemExtent: 60,
              itemCount: all.length,
              itemBuilder: (_, i) => _line(all[i], first: i == 0),
            ),
          ),
      ],
    );
  }

  Widget _line(TurnInfo t, {required bool first}) {
    final name = turnName(t), about = _about(t);
    return Tap(
      key: ValueKey(t.id),
      onTap: () => _look(t),
      autofocus: first,
      hover: Ink.soft,
      radius: 16,
      inset: true,
      height: 60,
      label: '$name, $about',
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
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
          if (t.done == null) Dots(color: Ink.dim),
        ],
      ),
    );
  }

  Widget _inside(TurnInfo t) {
    final v = _view, clash = v?.clash ?? const <String>[];
    final rest = t.text.trim().split('\n').skip(1).join(' ').trim();
    final more = clash.length - 1;
    final about = [
      if (rest.isNotEmpty) rest,
      [
        '${_about(t)}.',
        if (t.again) 'Claude went on with this by itself.',
        if (t.done == null) 'Claude is still at it, or was stopped.',
        if (t.beside) 'Another session worked here at the same time, so some of this may be from there.',
        if (t.switched) 'It ended on another branch, so this also shows how the two differ, and can\'t be undone.',
        if (v != null && v.nothing && v.files.isNotEmpty) 'None of it is left in your files.',
        if (clash.isNotEmpty)
          '${clash.first}${more > 0 ? ' and ${'$more more ${more == 1 ? 'file' : 'files'}'}' : ''} ${more > 0 ? 'were' : 'was'} changed again later at the same place, so this can\'t be undone by itself. Undo the later request first.',
        if (v != null && v.parts) 'Undoing this leaves submodules as they are.',
      ].join(' '),
    ].join('\n');
    final never = t.switched || clash.isNotEmpty || v != null && (v.nothing || v.files.isEmpty);
    final able = v != null && !never && _desk.busy == null && !_desk.merging;
    return Inside(
      key: ValueKey((t.id, v, _trouble)),
      shell: shell,
      back: 'All requests',
      onBack: _back,
      title: turnName(t),
      about: _trouble ?? about,
      buttons: [
        if (!never)
          PaperButton(
            'Undo this request',
            solid: true,
            onTap: able
                ? () {
                    Navigator.of(context).pop();
                    unawaited(_desk.takeBackTurn(t));
                  }
                : null,
          ),
        if (t.done == null) PaperButton('Look again', onTap: () => _look(t)),
      ],
      nothing: _trouble != null ? '' : 'It has changed nothing so far.',
      first: _last,
      files: v == null ? (_trouble == null ? null : () async => const []) : () async => v.files,
      diff: (path, {required all, required loose}) {
        _last = path;
        return _desk.session.diffBetween(from: v!.from, to: v.to, path: path, all: all, loose: loose);
      },
      pictures: (path) => _desk.session.picturesBetween(from: v!.from, to: v.to, path: path),
      notes: (diff) => notesOn(shell, diff),
    );
  }
}
