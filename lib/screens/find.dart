import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/field.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/motion.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/own.dart';
import '../model/settings.dart';
import '../model/notes.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'been.dart';
import 'big.dart';
import 'branches.dart';
import 'checks.dart';
import 'commit_sheet.dart';
import 'dig.dart';
import 'file_sheet.dart';
import 'history.dart';
import 'keys.dart';
import 'online.dart';
import 'names.dart';
import 'notes.dart';
import 'own.dart';
import 'partners.dart';
import 'parts.dart';
import 'patch.dart';
import 'recover.dart';
import 'remotes.dart';
import 'requests.dart';
import 'settings.dart';
import 'split.dart';
import 'shelf.dart';
import 'stashes.dart';
import 'steps.dart';
import 'tags.dart';
import 'updates.dart';
import 'tidy.dart';
import 'told.dart';
import 'review.dart';
import 'trees.dart';
import 'turns.dart';

/// Finds commits, branches and things to do.
Future<void> showFind(BuildContext context, Shell shell, GlobalKey<RiverListState> list) => showPaper(
  context,
  label: 'Find',
  builder: (_) => _Find(shell: shell, list: list),
);

class _Item {
  const _Item(this.title, this.kind, this.run, {this.also = ''});
  final String title, kind, also;
  final VoidCallback run;

  bool fits(List<String> words) {
    final all = '$title $kind $also'.toLowerCase();
    return words.every(all.contains);
  }
}

class _Find extends StatefulWidget {
  const _Find({required this.shell, required this.list});
  final Shell shell;
  final GlobalKey<RiverListState> list;

  @override
  State<_Find> createState() => _FindState();
}

class _FindState extends State<_Find> {
  static const _most = 7;
  final _text = TextEditingController();
  final _focus = FocusNode();
  List<_Item> _commits = const [], _files = const [];
  List<TagInfo> _tags = const [];
  int _at = 0;

  /// Commits and files are still being searched.
  bool _looking = false;

  Desk? get desk => widget.shell.desk;

  @override
  void initState() {
    super.initState();
    _type('');
    _readTags();
  }

  Future<void> _readTags() async {
    if ((desk?.state.tags ?? 0) == 0) return;
    try {
      final all = await desk!.session.tags();
      if (mounted) setState(() => _tags = all);
    } on Problem catch (_) {
      // the rest can still be found
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _type(String text) async {
    setState(() => _at = 0);
    final d = desk;
    if (d == null) return;
    final empty = text.trim().isEmpty;
    setState(() => _looking = !empty);
    var found = const <CommitRow>[];
    try {
      found = empty ? [for (var i = 0; i < _most && i < d.count; i++) d.row(i)] : await d.find(text.trim(), _most);
    } on Problem catch (_) {
      // a newer search took its place, or the rest can still be found
    }
    if (!mounted || _text.text != text) return;
    setState(() => _commits = [for (final c in found) _Item(c.summary, c.you ? 'You' : c.author, () => _show(c.id))]);
    if (text.trim().isEmpty) return setState(() => _files = const []);
    try {
      final files = await d.session.findFiles(text: text.trim(), most: 3);
      if (!mounted || _text.text != text) return;
      setState(() => _files = [for (final f in files) _Item(baseName(f), folderName(f).isEmpty ? 'File' : folderName(f), () => showFile(context, widget.shell, f))]);
    } on Problem catch (_) {
      // the rest can still be found
    } finally {
      if (mounted && _text.text == text) setState(() => _looking = false);
    }
  }

  void _show(String id) {
    widget.shell.goTo(Place.history);
    desk!.select(id);
    widget.list.currentState?.reveal(id);
  }

  List<_Item> _items() {
    final d = desk, shell = widget.shell, motion = MotionScope.of(context), words = _text.text.toLowerCase().split(' ').where((w) => w.isNotEmpty).toList();
    final all = <_Item>[];
    if (d != null) {
      final others = d.state.branches.where((b) => !b.here), changed = d.changes?.length ?? 0;
      all.addAll([
        _Item(changed > 0 ? 'Commit ${plural(changed, 'changed file')}' : 'Look at changes', 'Action', () => shell.goTo(Place.changes)),
        if (d.merging) _Item('Go on with the ${underwayWord(d.state.underway)}', 'Action', () => shell.goTo(Place.merge)),
        // without commits of your own this is rare, but it is how a server learns that a branch was moved back
        if (d.behind > 0 && (d.ahead > 0 || words.isNotEmpty)) _Item('Force push ${d.hereName}', 'Action', shell.askReplace, also: 'replace overwrite'),
        if (d.behind > 0) _Item('Pull ${plural(d.behind, 'commit')}', 'Action', d.pull),
        if (d.ahead > 0 && !d.rewritten) _Item('Push ${plural(d.ahead, 'commit')}', 'Action', d.push) else if (d.unpublished) _Item('Publish ${d.hereName} on ${d.state.remote}', 'Action', d.push),
        if (d.state.remote != null && (d.ahead == 0 || words.isNotEmpty))
          _Item(d.state.remotes.length > 1 ? 'Fetch from all ${d.state.remotes.length} remotes' : 'Fetch from ${d.state.remote}', 'Action', d.fetch),
        if (d.state.remotes.length > 1 && words.isNotEmpty)
          for (final r in d.state.remotes) _Item('Fetch from $r', 'Remote', () => d.fetchRemote(r)),
        for (final b in others)
          b.elsewhere == null
              ? _Item('Switch to ${shortName(b)}', b.remoteOnly ? b.name : 'Branch', () => d.switchTo(b))
              : _Item('Go to the folder of ${b.name}', 'Branch', () => d.goToFolderOf(b), also: 'switch worktree'),
        for (final b in others) _Item('Merge ${shortName(b)} into ${d.hereName}', b.remoteOnly ? b.name : 'Branch', () => d.merge(b)),
        if (words.isNotEmpty && !d.merging)
          for (final b in others)
            if (!d.isHere(b)) ...[
              _Item('Merge ${shortName(b)} into ${d.hereName} as one commit', b.remoteOnly ? b.name : 'Branch', () => shell.askSquash(b), also: 'squash'),
              _Item('Merge ${shortName(b)} into ${d.hereName} with a merge commit', b.remoteOnly ? b.name : 'Branch', () => d.merge(b, apart: true), also: 'no fast-forward ff'),
            ],
        if (d.state.head != null && !d.merging) _Item('Amend the last commit', 'Action', d.startAmending, also: 'edit change message'),
        if (d.info case final c? when words.isNotEmpty && d.state.branch != null && c.id != d.state.head && !d.merging)
          _Item('Move ${d.hereName} to ${c.short}', c.title, () => shell.askMove(c), also: 'reset hard soft branch back'),
        if (d.state.loose.isNotEmpty && !d.merging)
          _Item('Clean up commits before you push', 'Action', () => showTidy(context, shell), also: 'squash fixup reorder reword drop edit message order interactive rebase'),
        if (others.isNotEmpty) _Item('Look at all branches', 'Action', () => showBranches(context, shell, widget.list), also: 'list'),
        if (d.finished.isNotEmpty) _Item('Clean up ${plural(d.finished.length, 'merged branch')}', 'Action', shell.askCleanUp, also: 'delete'),
        if (d.here case final here? when !here.main && !d.merging)
          for (final b in others)
            if (b.fresh > 0) _Item('Rebase ${here.name} onto ${shortName(b)}', b.remoteOnly ? b.name : 'Branch', () => d.rebaseOnto(b)),
        if (d.hereVersion case final now? when words.isNotEmpty) ...[
          _Item('Compare ${d.hereName} with something', 'Action', () => shell.compare?.call(null, now), also: 'diff difference between two branches commits tags'),
          for (final b in others) _Item('Compare ${shortName(b)} with ${d.hereName}', b.remoteOnly ? b.name : 'Branch', () => shell.compare?.call(now, Version.branch(b)), also: 'diff difference'),
        ],
        if (words.isNotEmpty) _Item('Find lost commits', 'Action', () => showRecover(context, shell), also: 'recover restore undo deleted branch stash back missing'),
        if (words.isNotEmpty && d.state.head != null) _Item('Look at where you\'ve been', 'Action', () => showBeen(context, shell), also: 'reflog steps back history of head'),
        if (words.isNotEmpty && d.state.head != null) _Item('Look at the folders of this repository', 'Action', () => showTrees(context, shell), also: 'worktree worktrees list branch folder'),
        if (words.isNotEmpty && shell.claude.program != null || d.turns.isNotEmpty)
          _Item('See what each request to Claude changed', 'Action', () => showTurns(context, shell), also: 'claude code agent ai prompt undo session snapshot'),
        if (words.isNotEmpty || shell.notes.isNotEmpty)
          _Item('Notes for Claude', shell.notes.isEmpty ? 'Action' : noteCount(shell.notes.length), () => showNotes(context, shell), also: 'comment line review feedback copy agent ai'),
        for (final w in d.trees) _Item('Review what is new in ${treeName(w.tree)}', 'Folder', () => shell.reviewTree?.call(w.tree), also: 'worktree claude agent changes folder'),
        if (words.isNotEmpty)
          for (final b in others)
            if (b.elsewhere == null) _Item('Open ${shortName(b)} in its own folder', b.remoteOnly ? b.name : 'Branch', () => shell.askTree(b), also: 'worktree new folder'),
        if (words.isNotEmpty) ...[
          for (final b in others)
            if (b.away)
              _Item('Stop hiding ${shortName(b)}', b.remoteOnly ? b.name : 'Branch', () => d.hideBranches([b], hide: false), also: 'show branch river graph')
            else if (Desk.canHide(b))
              _Item('Hide ${shortName(b)}', b.remoteOnly ? b.name : 'Branch', () => d.hideBranches([b]), also: 'branch river graph'),
          if (d.away.isNotEmpty) _Item('Show ${plural(d.away.length, 'hidden branch')}', 'Action', () => d.hideBranches(d.away, hide: false), also: 'all river graph stop hiding'),
        ],
        if (d.state.shallow && d.state.remote != null && words.isNotEmpty) ...[
          _Item('Get the whole history', 'Action', d.getOlder, also: 'older commits rest all unshallow fetch'),
          _Item('Get ${Desk.someOlder} older commits', 'Action', () => d.getOlder(Desk.someOlder), also: 'history more deepen shallow fetch'),
        ],
        if (d.parts.isNotEmpty) ...[
          if (d.partsDue.isNotEmpty) _Item('Update ${plural(d.partsDue.length, 'submodule')}', 'Action', () => d.updateParts(d.partsDue), also: 'download pull init'),
          if (words.isNotEmpty) _Item('Look at ${plural(d.parts.length, 'submodule')}', 'Action', () => showParts(context, shell), also: 'submodules repositories inside'),
        ],
        if (d.bigDue.isNotEmpty) _Item('Download ${plural(d.bigDue.length, 'big file')}', 'Action', () => d.downloadBig(const []), also: 'lfs pull'),
        if (words.isNotEmpty) _Item('Look at big files', 'Action', () => showBig(context, shell), also: 'lfs large storage track lock prune'),
        if (d.hunt != null) _Item('Stop looking for what broke', 'Action', d.stopHunt, also: 'bisect end reset'),
        if (d.info case final c? when words.isNotEmpty && d.hunt == null && !d.merging && c.mine && c.id != d.state.head && d.hereVersion != null)
          _Item(
            'Find what broke since ${c.short}',
            c.title,
            () => shell.askHunt(works: Version.commit(c.id, c.title), broken: d.hereVersion!),
            also: 'bisect search bug commit',
          ),
        if (d.state.head != null) _Item('Start a new branch', 'Action', shell.askBranch, also: 'create'),
        if (d.state.head != null) _Item('Tag the last commit', 'Action', shell.askTag, also: 'new create version release'),
        if (d.state.tags > 0 && words.isNotEmpty) _Item('Look at ${plural(d.state.tags, 'tag')}', 'Action', () => showTags(context, shell), also: 'all list tags'),
        if (words.isNotEmpty && shell.closedTab != null) _Item('Reopen ${baseName(shell.closedTab!)}', 'Repository', shell.reopenTab, also: 'closed tab back last'),
        if (d.state.remotes.isEmpty || words.isNotEmpty) _Item('Add a remote', 'Action', shell.askAddRemote, also: 'server origin upstream github publish connect'),
        if (d.state.remotes.isNotEmpty && words.isNotEmpty)
          _Item('Look at ${plural(d.state.remotes.length, 'remote')}', 'Action', () => showRemotes(context, shell), also: 'remotes servers origin address url'),
        if (words.isNotEmpty) ...[
          if (shell.forges.home case final p?) ...[
            _Item('Look at ${p.kind.request}s', p.path, () => showRequests(context, shell), also: 'pull merge requests pr mr review github gitlab'),
            _Item('Look at issues', p.path, () => showRequests(context, shell, issues: true), also: 'bugs tickets github gitlab'),
            if (d.here != null) _Item('New ${p.kind.request} from ${d.hereName}', 'Action', shell.askPropose, also: 'open create pr mr propose'),
            _Item('New issue', 'Action', () => shell.askIssue(p), also: 'open create report bug'),
          ] else if (shell.forges.unknown != null)
            _Item('Look at pull requests and issues', 'Action', () => showRequests(context, shell), also: 'merge requests pr mr github gitlab'),
          if (d.info case final c? when shell.forges.home != null)
            _Item('Look at the checks of ${c.short}', c.title, () => showChecks(context, shell, c.id), also: 'ci tests pipeline status build actions'),
        ],
        if (words.isNotEmpty) ...[
          if (d.state.head != null) _Item('Search the code of all commits', 'Action', () => showDig(context, shell), also: 'history find when added removed pickaxe grep text'),
          if (d.info case final c?) _Item('Look through all files at ${c.short}', c.title, () => showShelf(context, shell, c.id, c.title), also: 'browse old version tree folder snapshot save'),
          _Item('Open ${d.name} in your editor', 'Action', () => shell.edit(null), also: 'code ide external program'),
          _Item('Undo something you did', 'Action', () => showSteps(context, shell), also: 'take back revert last steps ctrl+z'),
          _Item('Git commands that Merganser ran', 'Action', () => showTold(context, shell), also: 'log console history output show'),
          _Item('Open a terminal here', 'Action', shell.openTerminal, also: 'shell console command line'),
          _Item('Show ${d.name} in the file manager', 'Action', () => shell.showFolder(null), also: 'explorer finder folder reveal'),
          _Item(Ink.dark ? 'Use the light look' : 'Use the dark look', 'Action', () => shell.setLight(Ink.dark ? Light.day : Light.night), also: 'dark mode light mode night day theme colours colors'),
          _Item('Add a co-author', 'Action', () => showPartners(context, shell), also: 'pair with partner'),
        ],
        for (final r in shell.runs) _Item(r.running ? 'Look at ${r.name}, which is running' : 'See what ${r.name} printed', 'Action', () => shell.showRun?.call(r), also: 'output command own'),
        for (final c in shell.settings.own)
          if (c.spot == Spot.repository)
            _Item(c.name, 'Your command', () => shell.runOwn(c), also: '${c.command} run own custom')
          else if (c.spot == Spot.branch && d.here != null)
            _Item('${c.name}: ${d.hereName}', 'Your command', () => shell.runOwn(c), also: '${c.command} run own custom')
          else if (c.spot == Spot.commit && d.info != null)
            _Item('${c.name}: ${d.info!.short}', d.info!.title, () => shell.runOwn(c, commit: d.info!.id), also: '${c.command} run own custom')
          else if (c.spot == Spot.file && shell.screen == Screen.changes && d.openChange != null)
            _Item('${c.name}: ${baseName(d.openChange!)}', 'Your command', () => shell.runOwn(c, file: d.openChange), also: '${c.command} run own custom'),
        if (words.isNotEmpty) _Item('Your names and email addresses', 'Action', () => showNames(context, shell), also: 'identity account work private user author who commits'),
        if (words.isNotEmpty) _Item('Your own commands', 'Action', () => showOwn(context, shell), also: 'custom actions scripts menu add'),
        if (changed > 0) _Item('Stash everything for later', 'Action', d.stash),
        if (words.isNotEmpty) ...[
          if (d.ticked > 0 && d.choosy && !d.merging) _Item('Stash what is ticked', 'Action', d.stashTicked, also: 'some lines files part of the changes put aside'),
          if (d.ticked > 0) _Item('Save what is ticked as a patch', 'Action', () => shell.savePatch(d, name: '${d.name} changes'), also: 'diff file export send'),
          _Item('Apply a patch', 'Action', () => choosePatch(context, shell), also: 'diff file import am mail'),
          if (d.info case final c? when c.parents.length < 2 && c.files.isNotEmpty) ...[
            _Item(
              'Save ${c.short} as a patch',
              c.title,
              () => shell.savePatch(d, ids: [c.id], name: c.title),
              also: 'diff file export send format',
            ),
            if (d.state.loose.contains(c.id) && !d.merging && d.hunt == null) ...[
              _Item('Split ${c.short} in two', c.title, () => showSplit(context, shell, c), also: 'commit edit take out lines apart'),
              if (c.id != d.state.head) _Item('Amend ${c.short}', c.title, () => d.startAmending(c.id), also: 'edit older commit fixup add changes message'),
            ],
          ],
          if (!d.merging) _Item('Add a submodule', 'Action', shell.askAddPart, also: 'repository inside nested'),
        ],
        if (d.state.stashes case [final s, ...]) ...[
          _Item('Bring back the stash', s.name, () => d.unstash(s)),
          _Item('Look at ${plural(d.state.stashes.length, 'stash')}', 'Action', () => showStashes(context, shell), also: 'list stashes'),
        ],
      ]);
    }
    if (words.isNotEmpty) all.addAll([for (final t in _tags) _Item(t.name, 'Tag', () => _show(t.commit))]);
    all.addAll([
      _Item('Open another repository', 'Action', shell.showLibrary),
      _Item('Open a folder', 'Action', shell.chooseFolder),
      if (words.isNotEmpty) _Item('Clone one of yours from GitHub or GitLab', 'Action', () => showOnline(context, shell), also: 'online repositories sign in list'),
      if (words.isNotEmpty && (shell.large || shell.canEnlarge))
        _Item(shell.large ? 'Make the details small again' : 'Open the details large', 'Action', () => shell.enlarge(!shell.large), also: 'branch commit info bigger full window expand'),
      if (words.isNotEmpty) ...[
        if (shell.settings.textSize < Settings.textSizes.last) _Item('Larger text', 'Action', () => shell.stepText(1), also: 'font size zoom in bigger'),
        if (shell.settings.textSize > Settings.textSizes.first) _Item('Smaller text', 'Action', () => shell.stepText(-1), also: 'font size zoom out'),
      ],
      if (d != null && words.isNotEmpty) ...[
        _Item(shell.settings.sideBySide ? 'Show changes unified' : 'Show changes side by side', 'Action', () => shell.showDiffs(sideBySide: !shell.settings.sideBySide), also: 'diff split view'),
        _Item('Filter commits by author, date or file', 'Action', () => shell.filterForm?.call(), also: 'search history who when path person'),
        for (final (rows, title) in const [
          (FileRows.roomy, 'Give changed files more room'),
          (FileRows.compact, 'Show changed files in compact rows'),
          (FileRows.folders, 'Show changed files in folders'),
        ])
          if (shell.settings.rows != rows) _Item(title, 'Action', () => shell.showRows(rows), also: 'dense list density small roomy view tree group by folder'),
        _Item(
          shell.settings.ignoreSpaces ? 'Show changed spaces' : 'Ignore spaces in changes',
          'Action',
          () => shell.showDiffs(ignoreSpaces: !shell.settings.ignoreSpaces),
          also: 'diff whitespace view',
        ),
      ],
      if (shell.updates.installed case final v?)
        _Item('Restart to use Merganser $v', 'Action', shell.restart, also: 'update upgrade new version')
      else if (shell.updates.found case final u?)
        _Item('Get Merganser ${u.version}', 'Action', () => showUpdate(context, shell), also: 'update upgrade new version'),
      if (words.isNotEmpty) _Item('Look at all keys', 'F1', () => showKeys(context), also: 'keyboard shortcuts hotkeys help list'),
      if (words.isNotEmpty) _Item('Settings', 'Action', () => showSettings(context, shell), also: 'preferences options configure fetch background name email identity'),
      if (words.isNotEmpty)
        _Item(motion.still ? 'Let the water flow' : 'Still the water', 'Action', () {
          shell.settings.stillWater = motion.still = !motion.still;
          shell.settings.save();
        }, also: 'animation motion stop'),
      for (final r in shell.settings.repositories)
        if (r.path != d?.path) _Item('Open ${baseName(r.path)}', 'Repository', () => shell.open(r.path)),
    ]);
    final fitting = words.isEmpty ? all : all.where((i) => i.fits(words)).toList();
    // what you can do comes first, with room left for commits
    // until the search is done, what an earlier one found only counts if it fits
    List<_Item> found(List<_Item> all) => _looking ? all.where((i) => i.fits(words)).toList() : all;
    final commits = found(_commits), files = words.isEmpty ? const <_Item>[] : found(_files);
    final some = fitting.take((commits.isEmpty ? _most : (words.isEmpty ? _most - 3 : _most - 2)) - files.length).toList();
    return [...some, ...commits.take(_most - some.length - files.length), ...files];
  }

  void _run(_Item item) {
    Navigator.of(context).pop();
    item.run();
  }

  KeyEventResult _key(List<_Item> items, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final step = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowDown => 1,
      LogicalKeyboardKey.arrowUp => -1,
      _ => 0,
    };
    if (step != 0) {
      if (items.isNotEmpty) setState(() => _at = (_at + step) % items.length);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter) {
      if (_at < items.length) _run(items[_at]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final items = _items();
    if (_at >= items.length) _at = 0;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, e) => _key(items, e),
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
                    focus: _focus,
                    autofocus: true,
                    label: 'Find a commit, branch, tag, file or action',
                    hint: 'Commit, branch, tag, file or action',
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
            child: items.isEmpty
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
                    child: Text(_looking ? 'Searching' : 'Nothing matches that.', style: Type.ui(color: Ink.dim)),
                  )
                : ListView.builder(shrinkWrap: true, padding: const EdgeInsets.all(8), itemCount: items.length, itemBuilder: (_, i) => _line(items[i], i)),
          ),
        ],
      ),
    );
  }

  Widget _line(_Item item, int i) => MouseRegion(
    onEnter: (_) => setState(() => _at = i),
    child: ExcludeFocus(
      child: Tap(
        onTap: () => _run(item),
        color: i == _at ? Ink.soft : null,
        hover: Ink.soft,
        radius: 16,
        selected: i == _at,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 38),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
                ),
              ),
              const SizedBox(width: 16),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 220),
                child: Text(
                  item.kind,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(size: 14, color: Ink.dim),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Shows a question in a dialog.
Future<void> showQuestion(BuildContext context, Question question) => showPaper(context, label: question.title, width: 520, builder: (_) => _Ask(question));

class _Ask extends StatefulWidget {
  const _Ask(this.question);
  final Question question;

  @override
  State<_Ask> createState() => _AskState();
}

class _AskState extends State<_Ask> {
  late final _fields = [for (final (_, text) in widget.question.fields) TextEditingController(text: text)];
  late final _focus = [for (final _ in _fields) FocusNode()];
  String? _wrong;
  late bool _checked = widget.question.checked;
  bool _busy = false;

  @override
  void dispose() {
    for (final f in _fields) {
      f.dispose();
    }
    for (final f in _focus) {
      f.dispose();
    }
    super.dispose();
  }

  Future<void> _done() async {
    if (_busy) return;
    setState(() => _busy = true);
    final wrong = await widget.question.onDone([for (final f in _fields) f.text], _checked);
    if (!mounted) return;
    if (wrong == null) return Navigator.of(context).pop();
    setState(() {
      _busy = false;
      _wrong = wrong;
    });
  }

  @override
  Widget build(BuildContext context) {
    final q = widget.question;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 28, 28, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(q.title, style: Type.display(28, color: Ink.ink)),
          if (q.note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(q.note, style: Type.ui(color: Ink.dim)),
            ),
          for (final (i, (label, _)) in q.fields.indexed) ...[
            const SizedBox(height: 18),
            Text(
              label,
              style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
            ),
            const SizedBox(height: 6),
            FieldFrame(
              child: Field(
                controller: _fields[i],
                focus: _focus[i],
                label: label,
                autofocus: i == max(0, q.fields.indexWhere((f) => f.$2.isEmpty)),
                lines: q.long && i == q.fields.length - 1 ? 6 : 1,
                secret: q.secret && i == q.fields.length - 1,
                style: Type.ui(size: 17, color: Ink.ink),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                onSubmitted: (_) => i == q.fields.length - 1 ? _done() : _focus[i + 1].requestFocus(),
              ),
            ),
          ],
          if (_wrong != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _wrong!,
                  style: Type.ui(weight: FontWeight.w600, color: Ink.minus),
                ),
              ),
            ),
          if (q.check != null)
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Tap(
                onTap: () => setState(() => _checked = !_checked),
                selected: _checked,
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    TickBox(on: _checked, onPaper: true),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(q.check!, style: Type.ui(color: Ink.ink)),
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 22),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              PaperButton(q.button, accent: true, height: 48, onTap: _busy ? null : _done),
              if (q.other case (final text, final onTap)?)
                PaperButton(
                  text,
                  height: 48,
                  onTap: _busy
                      ? null
                      : () {
                          onTap();
                          Navigator.of(context).pop();
                        },
                ),
              PaperButton('Cancel', height: 48, onTap: () => Navigator.of(context).pop()),
              if (_busy)
                SizedBox(
                  height: 48,
                  width: 50,
                  child: Center(child: Dots(color: Ink.dim, size: 6)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The search icon and word of the button that opens the finder.
class FindLabel extends StatelessWidget {
  const FindLabel({super.key});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 9,
    children: [
      const MarkIcon(Mark.search, size: 17),
      Text(
        'Find',
        style: DefaultTextStyle.of(context).style.merge(const TextStyle(fontWeight: FontWeight.w600, fontVariations: [FontVariation('wght', 600)])),
      ),
    ],
  );
}
