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

/// Lets you put the commits in order that no server has yet. [at] is the one you came from.
Future<void> showTidy(BuildContext context, Shell shell, {String? at}) => showPaper(context, label: 'Clean up commits', width: 760, builder: (_) => _Tidy(shell, at));

enum _Fate { stays, squashed, dropped }

/// A commit and what is to become of it.
class _Piece {
  _Piece(this.commit) : text = commit.message;
  final LooseCommit commit;

  /// Its message, and that of what is squashed into it once you changed it.
  String text;
  _Fate fate = _Fate.stays;

  /// Its own message isn't added to that of the commit it is squashed into.
  bool silent = false;
}

/// What you plan to do with the commits, newest first.
class _Plan {
  _Plan(this.old) : all = [for (final c in old) _Piece(c)];
  final List<LooseCommit> old;
  final List<_Piece> all;

  /// The commit this one is squashed into, or would be: the next older one that stays.
  _Piece? below(_Piece p) => all.skip(all.indexOf(p) + 1).where((o) => o.fate == _Fate.stays).firstOrNull;

  /// What goes into this one, oldest first.
  List<_Piece> into(_Piece p) => [
    for (final o in all.take(all.indexOf(p)).toList().reversed.takeWhile((o) => o.fate != _Fate.stays))
      if (o.fate == _Fate.squashed) o,
  ];

  String message(_Piece p) => [
    p.text.trim(),
    for (final o in into(p))
      if (!o.silent) o.text.trim(),
  ].join('\n\n');

  void reword(_Piece p, String text) {
    for (final o in into(p)) {
      o.silent = true;
    }
    p.text = text;
  }

  void squash(_Piece p, {required bool silent}) {
    p
      ..silent = silent
      ..fate = _Fate.squashed;
  }

  void drop(_Piece p) {
    // what was squashed into it doesn't go with it
    for (final o in into(p)) {
      o.fate = _Fate.stays;
    }
    p.fate = _Fate.dropped;
  }

  void move(int from, int to) {
    all.insert(to, all.removeAt(from));
    // nothing is left below to be squashed into
    for (final p in all) {
      if (p.fate == _Fate.squashed && below(p) == null) p.fate = _Fate.stays;
    }
  }

  int get left => all.where((p) => p.fate == _Fate.stays).length;

  /// Oldest first, the way git makes them.
  List<TidyStep> get steps => [
    for (final p in all.reversed)
      if (p.fate == _Fate.stays) TidyStep(ids: [p.commit.id, for (final o in into(p)) o.commit.id], message: message(p) == p.commit.message.trim() ? null : message(p)),
  ];

  bool get changed => all.indexed.any((e) => e.$2.commit != old[e.$1] || e.$2.fate != _Fate.stays || e.$2.text.trim() != e.$2.commit.message.trim());
}

class _Tidy extends StatefulWidget {
  const _Tidy(this.shell, this.at);
  final Shell shell;
  final String? at;

  @override
  State<_Tidy> createState() => _TidyState();
}

class _TidyState extends State<_Tidy> {
  final _text = TextEditingController(), _focus = FocusNode();
  _Plan? _plan;
  String? _trouble;
  _Piece? _editing;

  Desk get desk => widget.shell.desk!;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    try {
      final all = await desk.loose();
      if (mounted) setState(() => _plan = _Plan(all));
    } on Problem catch (p) {
      if (mounted) setState(() => _trouble = p.message);
    }
  }

  void _edit(_Piece p) {
    if (!_keep()) return;
    setState(() {
      _editing = p;
      _text.text = _plan!.message(p);
    });
    _focus.requestFocus();
  }

  /// Takes the message you are writing over. False when that isn't one.
  bool _keep() {
    final p = _editing;
    if (p == null) return true;
    final text = _text.text.trim();
    if (text.isEmpty) {
      setState(() => _trouble = 'Write a message first.');
      return false;
    }
    setState(() {
      if (text != _plan!.message(p).trim()) _plan!.reword(p, text);
      _editing = null;
      _trouble = null;
    });
    return true;
  }

  void _change(void Function(_Plan plan) how) {
    if (_keep()) setState(() => how(_plan!));
  }

  void _go() {
    if (!_keep() || !_plan!.changed) return;
    final plan = _plan!, was = plan.old.length, now = plan.left;
    Navigator.of(context).pop();
    desk.tidy(plan.old.first.id, plan.steps, done: was == now ? 'Cleaned up your commits' : 'Made ${plural(was, 'commit')} into ${grouped(now)}');
  }

  void _menu(BuildContext context, _Piece p, {Offset? at}) {
    final plan = _plan!, below = plan.below(p), title = below == null ? '' : _title(below);
    showPaperMenu(context, at: at, [
      if (p.fate == _Fate.stays) ...[
        MenuEntry('Reword', note: 'Change its message', onTap: () => _edit(p)),
        if (below != null) ...[
          MenuEntry('Squash into the one below', note: '"$title" gets both messages', onTap: () => _change((plan) => plan.squash(p, silent: false))),
          MenuEntry('Squash and forget its message', note: 'Good for small corrections', onTap: () => _change((plan) => plan.squash(p, silent: true))),
        ],
        if (plan.left > 1) MenuEntry('Drop', note: 'The commit goes away, and its changes with it', onTap: () => _change((plan) => plan.drop(p))),
      ] else
        MenuEntry(p.fate == _Fate.squashed ? 'Keep it separate' : 'Bring it back', onTap: () => _change((_) => p.fate = _Fate.stays)),
    ]);
  }

  String _title(_Piece p) {
    final line = (p.fate == _Fate.stays ? _plan!.message(p) : p.text).trim().split('\n').first;
    return line.isEmpty ? 'No message' : line;
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan, none = plan == null || plan.all.isEmpty;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 24, 28, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Clean up commits', style: Type.display(28, color: Ink.ink)),
              const SizedBox(height: 6),
              if (plan == null && _trouble == null)
                const Reading('Reading the commits')
              else
                Text(
                  plan == null
                      ? ''
                      : none
                      ? 'Every commit on ${desk.hereName} is on a server already, or part of a merge.'
                      : 'No server has these yet, so you can still change them. Drag them into another order, newest on top.',
                  style: Type.ui(color: Ink.dim),
                ),
            ],
          ),
        ),
        if (!none)
          Flexible(
            child: ReorderableList(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              itemCount: plan.all.length,
              onReorderItem: (from, to) => _change((plan) => plan.move(from, to)),
              proxyDecorator: (child, _, _) => DecoratedBox(
                decoration: BoxDecoration(
                  color: Ink.paper,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Ink.outline, width: 1.5),
                  boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 24, offset: Offset(0, 8))],
                ),
                child: DefaultTextStyle(
                  style: Type.ui(color: Ink.ink),
                  child: Ground(paper: true, child: child),
                ),
              ),
              itemBuilder: (_, i) => KeyedSubtree(key: ObjectKey(plan.all[i]), child: _line(plan, plan.all[i], i)),
            ),
          ),
        Container(height: 1.5, color: Ink.hairline),
        if (_trouble ?? _note(plan) case final text?)
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 14, 28, 0),
            child: Semantics(
              liveRegion: true,
              child: Text(
                text,
                style: _trouble == null ? Type.ui(size: 15, color: Ink.dim) : Type.ui(weight: FontWeight.w600, color: Ink.minus),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!none && (plan.changed || _editing != null)) PaperButton('Clean up', accent: true, onTap: _go),
              PaperButton(none || !plan.changed ? 'Close' : 'Cancel', onTap: () => Navigator.of(context).pop()),
              if (!none && plan.changed)
                QuietButton(
                  'Start over',
                  height: 44,
                  onTap: () => setState(() {
                    _plan = _Plan(plan.old);
                    _editing = _trouble = null;
                  }),
                ),
              if (!none && plan.left != plan.old.length)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text('${plural(plan.old.length, 'commit')} will be ${grouped(plan.left)}', style: Type.ui(size: 15, color: Ink.dim)),
                ),
            ],
          ),
        ),
      ],
    );
  }

  String? _note(_Plan? plan) => plan == null || !plan.changed || !plan.old.any((c) => c.shared) ? null : 'Some of these are on another branch of yours, too. That one keeps them as they are.';

  Widget _line(_Plan plan, _Piece p, int i) {
    if (p == _editing) return _editor();
    final c = p.commit, title = _title(p), stays = p.fate == _Fate.stays, gone = p.fate == _Fate.dropped, more = plan.into(p).length;
    final about = switch (p.fate) {
      _Fate.stays => [c.you ? 'You' : c.author, ago(c.time), c.id.substring(0, 7), if (more > 0) '$more squashed into it', if (c.shared) 'also on another branch'].join(', '),
      _Fate.squashed => 'Goes into "${_title(plan.below(p)!)}"',
      _Fate.dropped => 'Dropped, and its changes with it',
    };
    Widget small(String label, Mark mark, VoidCallback? onTap) => Tap(
      onTap: onTap,
      label: '$label $title',
      hover: Ink.soft,
      radius: 12,
      height: 40,
      child: SizedBox(
        width: 36,
        child: Center(child: MarkIcon(mark, size: 14, color: onTap == null ? Ink.hairline : Ink.dim)),
      ),
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapUp: (d) => _menu(context, p, at: d.globalPosition),
      child: Container(
        height: 62,
        decoration: BoxDecoration(color: c.id == widget.at ? Ink.blank : null, borderRadius: BorderRadius.circular(16)),
        padding: EdgeInsets.only(left: stays ? 4 : 32, right: 8),
        child: Row(
          children: [
            Expanded(
              child: ReorderableDragStartListener(
                index: i,
                child: MouseRegion(
                  cursor: SystemMouseCursors.grab,
                  child: Semantics(
                    label: '$title, $about',
                    excludeSemantics: true,
                    child: Row(
                      children: [
                        const SizedBox(
                          width: 40,
                          child: Center(child: MarkIcon(Mark.grip, size: 16, width: 1.8, color: Ink.outline)),
                        ),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Type.ui(weight: stays ? FontWeight.w600 : FontWeight.w400, color: stays ? Ink.ink : Ink.dim).copyWith(decoration: gone ? TextDecoration.lineThrough : null),
                              ),
                              Text(
                                about,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Type.ui(size: 14, color: gone ? Ink.minus : Ink.dim),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            small('Move up', Mark.up, i == 0 ? null : () => _change((plan) => plan.move(i, i - 1))),
            small('Move down', Mark.chevron, i == plan.all.length - 1 ? null : () => _change((plan) => plan.move(i, i + 1))),
            Builder(builder: (context) => small('What to do with', Mark.more, () => _menu(context, p))),
          ],
        ),
      ),
    );
  }

  Widget _editor() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, e) {
            if (e is! KeyDownEvent) return KeyEventResult.ignored;
            // the first Escape only leaves the message as it was
            if (e.logicalKey == LogicalKeyboardKey.escape) {
              setState(() => _editing = _trouble = null);
              return KeyEventResult.handled;
            }
            if (e.logicalKey == LogicalKeyboardKey.enter && (HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed)) {
              _keep();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: FieldFrame(
            child: Field(
              controller: _text,
              focus: _focus,
              label: 'Message',
              lines: min(8, max(4, '\n'.allMatches(_text.text).length + 1)),
              style: Type.ui(size: 16, color: Ink.ink),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            PaperButton('Use this message', solid: true, onTap: _keep),
            QuietButton('Leave it as it was', height: 44, onTap: () => setState(() => _editing = _trouble = null)),
          ],
        ),
      ],
    ),
  );
}
