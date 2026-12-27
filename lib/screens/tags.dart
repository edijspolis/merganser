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

/// Shows all tags, or those that fit [find].
Future<void> showTags(BuildContext context, Shell shell, {String find = ''}) => showPaper(context, label: 'Tags', width: 720, builder: (_) => _Tags(shell, find));

class _Tags extends StatefulWidget {
  const _Tags(this.shell, this.find);
  final Shell shell;
  final String find;

  @override
  State<_Tags> createState() => _TagsState();
}

class _TagsState extends State<_Tags> {
  static const _tall = 60.0;
  late final _text = TextEditingController(text: widget.find);
  final _scroll = ScrollController(), _focus = FocusNode();
  int _at = 0;
  List<TagInfo>? _all;
  String? _trouble;

  /// What the list was read for.
  RepoState? _readFor;

  Shell get shell => widget.shell;
  Desk? get desk => shell.desk;

  @override
  void initState() {
    super.initState();
    // what the server had some time ago may not be so any more
    desk?.serverTags = null;
    shell.addListener(_read);
    _read();
  }

  @override
  void dispose() {
    shell.removeListener(_read);
    _text.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Reads the list, and again whenever the repository has changed.
  Future<void> _read() async {
    final state = desk?.state;
    if (state == null || identical(state, _readFor)) return;
    _readFor = state;
    try {
      final all = await desk!.session.tags();
      if (mounted && identical(state, _readFor)) setState(() => _all = all);
    } on Problem catch (p) {
      if (mounted) setState(() => _trouble = p.message);
    }
  }

  Future<void> _compare() async {
    setState(() => _trouble = null);
    final said = shell.said, done = await desk!.compareTags();
    // the message is under this dialog, so it is repeated here
    if (mounted && !done && shell.said != said) setState(() => _trouble = shell.message?.text);
  }

  void _close(VoidCallback then) {
    Navigator.of(context).pop();
    then();
  }

  void _go(TagInfo t) => _close(() => shell.showCommit?.call(t.commit));

  void _menu(BuildContext context, TagInfo t, {Offset? at}) {
    final d = desk!, remote = d.state.remote, there = d.serverTags;
    showPaperMenu(context, at: at, [
      MenuEntry('Show it in the river', note: t.summary, onTap: () => _go(t)),
      MenuEntry(
        'Branch from here',
        note: 'Starts a branch at this version',
        onTap: () => _close(() => shell.askBranch(at: t.commit, from: t.name)),
      ),
      if (d.hereVersion case final now?)
        MenuEntry(
          'Compare with ${d.hereName}',
          note: 'What changed since this version',
          onTap: () => _close(() => shell.compare?.call(Version(t.name, t.commit, about: t.summary), now)),
        ),
      if (remote != null && !(there?.containsKey(t.name) ?? false)) MenuEntry('Push it to $remote', note: 'Pushing a branch leaves tags behind', onTap: () => _close(() => d.pushTags([t.name]))),
      MenuEntry('Delete ${t.name}', note: 'The commit stays. You can undo this.', onTap: () => _close(() => shell.askDeleteTag(t))),
    ]);
  }

  /// Moves the choice and keeps it in sight.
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

  KeyEventResult _key(List<TagInfo> all, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    switch (e.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        _step(1, all.length);
      case LogicalKeyboardKey.arrowUp:
        _step(-1, all.length);
      // on a button, Enter presses that button
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when _focus.hasFocus:
        if (_at < all.length) _go(all[_at]);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: shell,
    builder: (context, _) {
      final desk = this.desk, all = _all;
      if (desk == null) return const SizedBox();
      final words = _text.text.toLowerCase().split(' ').where((w) => w.isNotEmpty);
      final fitting = [
        for (final t in all ?? const <TagInfo>[])
          if (words.every('${t.name} ${t.message ?? ''} ${t.summary}'.toLowerCase().contains)) t,
      ];
      if (_at >= fitting.length) _at = 0;
      return Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, e) => _key(fitting, e),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 76,
              child: Center(
                child: Field(
                  controller: _text,
                  focus: _focus,
                  autofocus: true,
                  label: 'Find a tag',
                  hint: 'Which tag?',
                  style: Type.display(26, weight: FontWeight.w500, height: 1.3, color: Ink.ink),
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  onChanged: (_) => setState(() => _at = 0),
                ),
              ),
            ),
            Container(height: 1.5, color: Ink.hairline),
            if (fitting.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
                child: all == null && _trouble == null
                    ? const Reading('Reading the tags')
                    : Text(
                        all == null
                            ? ''
                            : all.isEmpty
                            ? 'There are no tags yet. A tag is a name for a commit that stays where it is, such as a version you released.'
                            : 'Nothing matches that.',
                        style: Type.ui(color: Ink.dim),
                      ),
              )
            else
              Flexible(
                child: ListView.builder(
                  controller: _scroll,
                  shrinkWrap: true,
                  padding: const EdgeInsets.all(8),
                  itemExtent: _tall,
                  itemCount: fitting.length,
                  itemBuilder: (_, i) => _line(desk, fitting[i], i),
                ),
              ),
            Container(height: 1.5, color: Ink.hairline),
            if (_trouble case final text?)
              Padding(
                padding: const EdgeInsets.fromLTRB(28, 14, 28, 0),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    text,
                    style: Type.ui(weight: FontWeight.w600, color: Ink.minus),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
              child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: _buttons(desk, all ?? const [])),
            ),
          ],
        ),
      );
    },
  );

  List<Widget> _buttons(Desk desk, List<TagInfo> all) {
    final remote = desk.state.remote, there = desk.serverTags, able = desk.busy == null, mine = {for (final t in all) t.name};
    final only = [
      for (final t in all)
        if (there != null && !there.containsKey(t.name)) t.name,
    ];
    final missing = there?.keys.where((n) => !mine.contains(n)).length ?? 0;
    return [
      if (desk.state.head != null) PaperButton('Tag the last commit', onTap: able ? () => _close(shell.askTag) : null),
      if (remote != null && there == null) PaperButton(able ? 'Compare with $remote' : 'Asking $remote', onTap: able ? _compare : null),
      if (only.isNotEmpty) PaperButton('Push ${plural(only.length, 'tag')} to $remote', onTap: able ? () => _close(() => desk.pushTags(only)) : null),
      if (missing > 0) PaperButton('Get ${plural(missing, 'tag')} from $remote', onTap: able ? () => _close(desk.fetchTags) : null),
      if (there != null && only.isEmpty && missing == 0) Text('$remote has the same tags', style: Type.ui(size: 14, color: Ink.dim)),
    ];
  }

  Widget _line(Desk desk, TagInfo t, int i) {
    final on = i == _at, there = desk.serverTags, remote = desk.state.remote;
    final note = there == null
        ? ''
        : switch (there[t.name]) {
            null => 'only here',
            final id when id == t.id => 'on $remote',
            _ => 'another one on $remote',
          };
    final about = '${ago(t.time)}, ${(t.message ?? t.summary).split('\n').first}';
    return MouseRegion(
      onEnter: (_) => setState(() => _at = i),
      child: Container(
        decoration: BoxDecoration(color: on ? Ink.soft : null, borderRadius: BorderRadius.circular(16)),
        child: Row(
          children: [
            Expanded(
              child: ExcludeFocus(
                child: Tap(
                  onTap: () => _go(t),
                  onRightTap: (at) => _menu(context, t, at: at),
                  hover: const Color(0x00000000),
                  radius: 16,
                  height: _tall,
                  selected: on,
                  label: [t.name, about, if (note.isNotEmpty) note].join(', '),
                  padding: const EdgeInsets.only(left: 20, right: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t.name,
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
                      Text(note, style: Type.ui(size: 14, color: Ink.dim)),
                    ],
                  ),
                ),
              ),
            ),
            Builder(
              builder: (context) => Tap(
                onTap: () => _menu(context, t),
                label: 'What to do with ${t.name}',
                hover: Ink.paper,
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
        ),
      ),
    );
  }
}
