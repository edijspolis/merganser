import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/field.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../model/desk.dart';
import '../model/own.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'own.dart';
import 'been.dart';
import 'big.dart';
import 'commit_sheet.dart';
import 'history.dart';
import 'parts.dart';
import 'recover.dart';
import 'remotes.dart';
import 'tags.dart';
import 'trees.dart';

/// Where a branch stands, in two or three words.
String branchNote(BranchInfo b, Desk desk) {
  if (b.away) return 'hidden';
  if (b.rewritten) return 'rewritten';
  if (b.behind > 0) return '${grouped(b.behind)} to pull';
  if (b.ahead > 0) return '${grouped(b.ahead)} to push';
  if (b.elsewhere != null) return 'in another folder';
  if (b.here) return b.upstream != null ? 'in sync' : (desk.state.remote == null ? '' : 'not published');
  if (desk.settling) return '';
  if (b.hidden) return 'old';
  return desk.isHere(b) ? 'merged' : '${grouped(b.fresh)} new';
}

/// Everything that can be done to a branch.
List<MenuEntry> branchMenu(BuildContext context, Shell shell, Desk desk, BranchInfo b, {required void Function(String id) onShow}) {
  final here = desk.hereName, name = shortName(b), on = desk.state.branch != null, others = desk.besides(b);
  final stay = {
        name,
        here,
        for (final o in desk.state.branches)
          if (o.main && !o.remoteOnly) o.name,
      }.toList(),
      last = stay.removeLast();
  return [
    if (!b.here) ...[
      if (b.elsewhere case final folder?) ...[
        MenuEntry('Go to its folder', note: folder, onTap: () => desk.goToFolderOf(b)),
        MenuEntry('Review its folder', note: 'Everything changed there, committed or not', onTap: () => shell.reviewAt(folder)),
      ] else ...[
        MenuEntry('Switch to $name', note: b.remoteOnly ? 'Makes your own copy of ${b.name}' : 'Your files change to match it', onTap: () => desk.switchTo(b)),
        MenuEntry('Open in its own folder', note: 'Next to this one, which stays as it is', onTap: () => shell.askTree(b)),
      ],
      if (b.behind > 0 && b.ahead == 0 && b.elsewhere == null) MenuEntry('Pull $name', note: 'Brings in ${plural(b.behind, 'commit')}, and you stay on $here', onTap: () => desk.pullBranch(b)),
      if (b.ahead > 0 && b.behind == 0) MenuEntry('Push $name', note: 'Sends ${plural(b.ahead, 'commit')} to ${b.upstream}', onTap: () => desk.pushBranch(b)),
      if (!b.remoteOnly && b.upstream == null && desk.state.remote != null) MenuEntry('Publish $name', note: 'It isn\'t on ${desk.state.remote} yet', onTap: () => desk.pushBranch(b)),
      MenuEntry(
        'Merge into $here',
        note: b.hidden
            ? 'Brings in what $here lacks'
            : desk.isTaken(b)
            ? 'What it changed is in $here already'
            : b.fresh > 0
            ? 'Brings in ${plural(b.fresh, 'commit')}'
            : 'Nothing new to bring in',
        onTap: () => desk.merge(b),
      ),
      if (!desk.isHere(b))
        MenuEntry.ways('Merge another way', note: 'As one commit, for example', [
          MenuEntry('Merge as one commit', note: 'Everything $name changed, in a single new commit on $here', onTap: () => shell.askSquash(b)),
          MenuEntry('Merge with a merge commit', note: 'Even when $here could just move forward to $name', onTap: () => desk.merge(b, apart: true)),
        ]),
      if (on && !desk.here!.main && (b.fresh > 0 || b.hidden))
        MenuEntry(
          'Rebase $here onto $name',
          note: desk.here!.upstream == null ? 'Puts your own commits on top of it' : 'Puts your own commits on top of it. You\'ll have to force push after that.',
          onTap: () => desk.rebaseOnto(b),
        ),
    ],
    if (desk.hereVersion case final now?)
      b.here
          ? MenuEntry('Compare $name', note: 'With another branch, a tag or a commit', onTap: () => shell.compare?.call(null, now))
          : MenuEntry('Compare with $here', note: 'Which commits and files differ', onTap: () => shell.compare?.call(now, Version.branch(b))),
    if (b.here && !b.main && shell.forges.home != null) MenuEntry('New ${shell.forges.home!.kind.request}', note: 'Asks ${shell.forges.home!.path} to merge $name', onTap: shell.askPropose),
    if (b.row != null) ...[
      MenuEntry(
        'Show it in the river',
        note: 'Its newest commit is from ${ago(b.time)}',
        onTap: () {
          shell.enlarge(false);
          onShow(b.id);
        },
      ),
      MenuEntry(
        'Open it large',
        note: 'Its newest commit, over the whole window',
        onTap: () {
          onShow(b.id);
          shell.enlarge(true);
        },
      ),
    ],
    if (b.away)
      MenuEntry('Stop hiding $name', note: 'It comes back into the river', onTap: () => desk.hideBranches([b], hide: false))
    else if (Desk.canHide(b))
      MenuEntry('Hide $name', note: b.merged ? 'Only its name goes, as its commits are in the main branch' : 'It leaves the river until you show it again', onTap: () => desk.hideBranches([b])),
    if (others.length > 1 && !b.away) MenuEntry('Hide all others', note: 'Leaves only ${stay.isEmpty ? last : '${stay.join(', ')} and $last'}', onTap: () => desk.hideBranches(others)),
    if (!b.remoteOnly)
      MenuEntry(
        'Where it has been',
        note: 'Every step git wrote down, to go back to',
        onTap: () => showBeen(context, shell, branch: b.name),
      ),
    if (!b.remoteOnly) MenuEntry('Rename $name', onTap: () => shell.askRename(b)),
    if (!b.here && !b.main && b.elsewhere == null)
      MenuEntry(
        b.remoteOnly ? 'Delete ${b.name}' : 'Delete $name',
        note: b.hidden
            ? 'You can undo this'
            : desk.isTaken(b)
            ? 'What it changed is in $here already. You can undo this.'
            : b.fresh > 0
            ? '${plural(b.fresh, 'commit')} ${b.fresh == 1 ? 'isn\'t' : 'aren\'t'} in $here. You can undo this.'
            : 'Everything in it is in $here already',
        onTap: () => shell.askDelete(b),
      ),
    ...ownEntries(shell, Spot.branch, branch: b.name, commit: b.id),
  ];
}

/// Shows every branch there is, yours and the server's.
Future<void> showBranches(BuildContext context, Shell shell, GlobalKey<RiverListState> list) => showPaper(
  context,
  label: 'Branches',
  width: 720,
  builder: (_) => _Branches(shell: shell, list: list),
);

class _Branches extends StatefulWidget {
  const _Branches({required this.shell, required this.list});
  final Shell shell;
  final GlobalKey<RiverListState> list;

  @override
  State<_Branches> createState() => _BranchesState();
}

class _BranchesState extends State<_Branches> {
  static const _tall = 60.0, _title = 38.0;
  final _text = TextEditingController(), _scroll = ScrollController(), _focus = FocusNode();
  int _at = 0;

  Shell get shell => widget.shell;

  @override
  void dispose() {
    _text.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _show(String id) {
    shell.goTo(Place.history);
    shell.desk!.select(id);
    widget.list.currentState?.reveal(id);
  }

  void _close(VoidCallback then) {
    Navigator.of(context).pop();
    then();
  }

  void _go(BranchInfo b) => _close(() => b.here ? _show(b.id) : shell.desk!.switchTo(b));

  void _menu(BuildContext context, BranchInfo b, {Offset? at}) => showPaperMenu(context, at: at, [for (final e in branchMenu(this.context, shell, shell.desk!, b, onShow: _show)) e.inside(_close)]);

  /// Moves the choice and keeps it in sight.
  void _step(int by, int count, int own) {
    if (count == 0) return;
    setState(() => _at = (_at + by) % count);
    if (!_scroll.hasClients) return;
    final top = 8 + _at * _tall + (own > 0 ? _title : 0) + (_at >= own ? _title : 0), view = _scroll.position;
    if (top < view.pixels + _title) {
      _scroll.jumpTo((top - _title - 8).clamp(0, view.maxScrollExtent));
    } else if (top + _tall > view.pixels + view.viewportDimension) {
      _scroll.jumpTo((top + _tall + 8 - view.viewportDimension).clamp(0, view.maxScrollExtent));
    }
  }

  KeyEventResult _key(List<BranchInfo> all, int own, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    switch (e.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        _step(1, all.length, own);
      case LogicalKeyboardKey.arrowUp:
        _step(-1, all.length, own);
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
      final desk = shell.desk;
      if (desk == null) return const SizedBox();
      final words = _text.text.toLowerCase().split(' ').where((w) => w.isNotEmpty);
      final fitting = desk.state.branches.where((b) => words.every('${b.name} ${b.upstream ?? ''}'.toLowerCase().contains)).toList();
      final own = fitting.where((b) => !b.remoteOnly).toList(), all = [...own, ...fitting.where((b) => b.remoteOnly)];
      if (_at >= all.length) _at = 0;
      final done = desk.finished.length, away = desk.away;
      // what stands between the rows: nothing but a title for each of the two groups
      final rows = <Widget>[
        if (own.isNotEmpty) _group('Yours, ${own.length}'),
        for (final (i, b) in own.indexed) _line(desk, b, i),
        if (all.length > own.length) _group('${desk.state.remotes.length > 1 ? 'On the servers' : 'Only on the server'}, ${all.length - own.length}'),
        for (final (i, b) in all.indexed.skip(own.length)) _line(desk, b, i),
      ];
      return Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, e) => _key(all, own.length, e),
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
                  label: 'Find a branch',
                  hint: 'Which branch?',
                  style: Type.display(26, weight: FontWeight.w500, height: 1.3, color: Ink.ink),
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  onChanged: (_) => setState(() => _at = 0),
                ),
              ),
            ),
            Container(height: 1.5, color: Ink.hairline),
            Flexible(
              child: all.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
                      child: Text('Nothing matches that.', style: Type.ui(color: Ink.dim)),
                    )
                  : ListView.builder(controller: _scroll, shrinkWrap: true, padding: const EdgeInsets.all(8), itemCount: rows.length, itemBuilder: (_, i) => rows[i]),
            ),
            Container(height: 1.5, color: Ink.hairline),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (away.isNotEmpty) PaperButton('Show ${away.length} hidden', onTap: () => desk.hideBranches(away, hide: false)),
                  if (desk.state.head != null) PaperButton('New branch', onTap: () => _close(shell.askBranch)),
                  PaperButton(desk.state.tags == 0 ? 'Tags' : plural(desk.state.tags, 'tag'), onTap: () => _close(() => showTags(context, shell))),
                  PaperButton(desk.state.remotes.isEmpty ? 'Remotes' : plural(desk.state.remotes.length, 'remote'), onTap: () => _close(() => showRemotes(context, shell))),
                  if (desk.state.head != null) PaperButton('Folders', onTap: () => _close(() => showTrees(context, shell))),
                  if (desk.parts.isNotEmpty) PaperButton(plural(desk.parts.length, 'submodule'), onTap: () => _close(() => showParts(context, shell))),
                  if (desk.state.big) PaperButton('Big files', onTap: () => _close(() => showBig(context, shell))),
                  PaperButton('Lost commits', onTap: () => _close(() => showRecover(context, shell))),
                  if (desk.state.head != null) PaperButton('Where you\'ve been', onTap: () => _close(() => showBeen(context, shell))),
                  if (done > 0) PaperButton('Clean up $done merged', onTap: () => _close(shell.askCleanUp)),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _group(String text) => SizedBox(
    height: _title,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: Text(
        text,
        style: Type.ui(size: 14, weight: FontWeight.w600, color: Ink.dim),
      ),
    ),
  );

  Widget _line(Desk desk, BranchInfo b, int i) {
    final on = i == _at, note = branchNote(b, desk), about = [ago(b.time), if (b.upstream != null && !b.upstream!.endsWith('/${b.name}')) 'follows ${b.upstream}'].join(', ');
    return MouseRegion(
      onEnter: (_) => setState(() => _at = i),
      child: Container(
        height: _tall,
        decoration: BoxDecoration(color: on ? Ink.soft : null, borderRadius: BorderRadius.circular(16)),
        child: Row(
          children: [
            Expanded(
              child: ExcludeFocus(
                child: Tap(
                  onTap: () => _go(b),
                  onRightTap: (at) => _menu(context, b, at: at),
                  hover: const Color(0x00000000),
                  radius: 16,
                  height: _tall,
                  selected: on,
                  label: '${b.name}, ${b.here ? 'the branch you are on, ' : ''}$note, $about',
                  padding: const EdgeInsets.only(left: 20, right: 8),
                  child: Row(
                    children: [
                      Container(
                        width: 10,
                        height: 26,
                        decoration: BoxDecoration(color: b.here ? Ink.accent : (b.color == 0 || b.away ? Ink.dim : Ink.lane(b.color)), borderRadius: BorderRadius.circular(5)),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              b.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Type.ui(weight: FontWeight.w600, color: b.away ? Ink.dim : Ink.ink),
                            ),
                            Text(
                              b.here ? 'You are here, $about' : about,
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
            if (b.away || Desk.canHide(b))
              Tap(
                onTap: () => desk.hideBranches([b], hide: !b.away),
                label: b.away ? 'Show ${b.name} in the river' : 'Hide ${b.name} from the river',
                tip: b.away ? 'Show it in the river' : 'Hide it from the river',
                hover: Ink.paper,
                radius: 12,
                height: 44,
                child: SizedBox(
                  width: 44,
                  child: Center(child: MarkIcon(b.away ? Mark.eyeShut : Mark.eye, size: 18, width: 1.8, color: Ink.dim)),
                ),
              )
            else
              const SizedBox(width: 44),
            Builder(
              builder: (context) => Tap(
                onTap: () => _menu(context, b),
                label: 'What to do with ${b.name}',
                hover: Ink.paper,
                radius: 12,
                height: 44,
                child: SizedBox(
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
