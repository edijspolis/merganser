import 'filter.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/session.dart';
import '../engine/api/types.dart';
import 'words.dart';
import 'writing.dart';

enum Place { history, changes, merge }

/// Something the app says at the bottom of the window.
class Message {
  const Message(this.text, {this.action, this.onAction, this.detail = '', this.trouble = false, this.step});
  final String text;

  /// What the button says and does.
  final String? action;
  final VoidCallback? onAction;

  /// What git printed, for those who want to know.
  final String detail;
  final bool trouble;

  /// What the button takes back, when that is what it does.
  final Step? step;
}

/// What has to be as it was for a step to be taken back later.
enum Needs {
  /// Nothing. The engine checks what it touches.
  nothing,

  /// You are on the same branch, at the same commit.
  place,

  /// The same, and no server has got the commits yet.
  unpushed,

  /// It would take newer work along, so only the button in the message does it, right away.
  haste,
}

/// Something you did that can be taken back.
class Step {
  Step(this.what, this._back, this.needs, {this.branch, this.head, this.pushed = false});
  final String what;
  final Future<bool> Function() _back;
  final Needs needs;

  /// Where you were right after it.
  final String? branch, head;

  /// A server had these commits already back then.
  final bool pushed;
  final int time = DateTime.now().millisecondsSinceEpoch ~/ 1000;
}

/// Which parts of a changed file go into the next commit.
class Ticks {
  Ticks({this.on = true, Iterable<int> out = const [], this.stamp = 0}) : out = {...out};

  bool on;

  /// The changed lines that stay behind, counted in the diff with this [stamp].
  final Set<int> out;
  int stamp;

  /// What every changed line says, to find the ones left out again when the file changes.
  List<String> lines = const [];

  bool takes(int line) => on && !out.contains(line);
  bool get partly => on && out.isNotEmpty;

  void flip(int line, int of) {
    if (!on) {
      on = true;
      out.addAll([for (var i = 0; i < of; i++) i]);
    }
    if (!out.remove(line)) out.add(line);
    if (out.length >= of) {
      on = false;
      out.clear();
    }
  }

  /// Carries the lines that were left out over to a newer diff of the file.
  void follow(DiffInfo diff) {
    final now = [
      for (final l in diff.lines)
        if (l.state == LineState.added || l.state == LineState.removed) '${l.state.index}${l.text}',
    ];
    if (out.isNotEmpty && stamp != diff.stamp && lines.isNotEmpty) {
      final places = <String, List<int>>{};
      for (final (i, line) in now.indexed) {
        (places[line] ??= []).add(i);
      }
      final seen = <String, int>{}, moved = <int>{};
      for (final (i, line) in lines.indexed) {
        final nth = seen.update(line, (n) => n + 1, ifAbsent: () => 0);
        final at = places[line];
        if (out.contains(i) && at != null && nth < at.length) moved.add(at[nth]);
      }
      out
        ..clear()
        ..addAll(moved);
    }
    lines = now;
    stamp = diff.stamp;
  }
}

/// One place where two sides disagree.
class Decision {
  Decision(this.file, this.spot);
  final ClashFileInfo file;

  /// The number of this decision within its file.
  final int spot;
  Side? side;
  WhoSaid? ours, theirs;

  /// The part of the file it is about.
  late final int part = () {
    var n = 0;
    return file.parts.indexWhere((p) => p.spot && n++ == spot);
  }();
}

/// Something that can be compared: a branch or a tag as it is now, or a commit.
class Version {
  const Version(this.name, this.id, {this.about, this.commit = false});
  Version.branch(BranchInfo b) : this(b.name, b.id);
  Version.commit(String id, String title) : this(id.substring(0, 7), id, about: title, commit: true);
  final String name, id;

  /// What the commit says.
  final String? about;
  final bool commit;
}

/// An open repository and everything the screens show of it.
class Desk extends ChangeNotifier {
  Desk._(this.session, this._look, this.say, this.noSpaces) : state = _look.state(), path = session.path(), name = session.name() {
    selected = state.head;
  }

  /// Opens the repository around `path`. The newest commits are there at once, the rest follows.
  static Future<Desk> open(String path, {required void Function(Message) say, bool watch = true, bool loose = false}) async {
    final session = await openSession(path: path);
    final desk = Desk._(session, await session.look(limit: 1500), say, loose);
    unawaited(desk._select(desk.selected));
    if (_joins.contains(desk.state.underway)) {
      // what waits for you comes first
      try {
        await desk._readClash();
        desk.place = Place.merge;
      } on Problem catch (_) {
        // the first full look says what is wrong
      }
    }
    if (watch) desk._watch();
    return desk;
  }

  final Session session;
  final String path, name;
  final void Function(Message) say;

  /// Diffs are read as if there were no spaces.
  bool noSpaces;

  Future<void> ignoreSpaces(bool on) async {
    if (noSpaces == on) return;
    noSpaces = on;
    await Future.wait([if (diff case final d? when info != null) openFile(d.path, all: d.hidden == 0 && d.lines.length > 4000), if (changes != null) _readChangeDiff().then((_) => _tell())]);
  }

  /// Told when git doesn't know who is committing, with what to do once it does.
  void Function(VoidCallback again)? onNoIdentity;

  /// What to do when a server wants to know who you are. Says whether it could do anything.
  bool Function(Problem p, VoidCallback again)? onSignIn;

  /// Told when the branch on the server should be replaced, which needs a yes first.
  VoidCallback? onReplace;

  Look _look;
  RepoState state;
  bool _gone = false;

  Place place = Place.history;

  /// How far down the river was when another tab took its place.
  double scrolled = 0;

  void goTo(Place to) {
    if (place == to) return;
    place = to;
    if (to == Place.changes) unawaited(refreshChanges());
    notifyListeners();
  }

  void _tell() {
    if (!_gone) notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    _timer?.cancel();
    if (_quietly) session.stopFetchingQuietly();
    _look.dispose();
    message.dispose();
    fileFilter.dispose();
    writing?.text.dispose();
    super.dispose();
  }

  // ---- keeping up with the repository ----

  Timer? _timer;
  int _pulse = 0;
  Future<void>? _looking, _next;
  DateTime _lookedAt = DateTime(0);
  int _cost = 0;

  /// Whether anyone is looking at the window.
  bool focused = true;

  void _watch() {
    unawaited(refresh());
    _timer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (!focused || _looking != null || busy != null) return;
      final pulse = await session.pulse();
      if (_gone) return;
      final cut = session.cutOff();
      if (cut != cutOff) {
        cutOff = cut;
        _tell();
      }
      // asking for the pulse has tried to connect again already
      if (cut) return;
      if (pulse != _pulse) return unawaited(refresh());
      // nothing here tells that a file was changed in another folder
      if (DateTime.now().difference(_treesAt).inMilliseconds > max(8000, _treesCost * 25)) unawaited(readTrees());
      // looking for changed files costs more, so big repositories are asked less often
      final wait = max(place == Place.changes ? 4000 : 12000, _cost * 25);
      if (DateTime.now().difference(_lookedAt).inMilliseconds > wait) unawaited(refreshChanges());
    });
  }

  /// The server git runs on for this repository, unless that is this computer.
  String? get server => session.server();

  /// The connection to that server is gone, and we are trying to get it back.
  bool cutOff = false;

  static const _joins = {Underway.merge, Underway.cherryPick, Underway.squash, Underway.revert, Underway.rebase, Underway.cleanUp};

  /// Looks at everything again. While it is looking already, this waits for one more look, because the
  /// first may have missed what was just done.
  Future<void> refresh() {
    final now = _looking;
    if (now == null) return _begin(_lookAtAll);
    return _next ??= now.then((_) {
      _next = null;
      return refresh();
    });
  }

  Future<void> refreshChanges() => _looking ?? _begin(_readChanges);

  Future<void> _begin(Future<void> Function() look) {
    final works = _works;
    late final Future<void> mine;
    mine =
        () async {
          try {
            if (!_gone) await look();
          } on Problem catch (p) {
            // files may go away under it when something is done meanwhile, and that ends with another look
            if (works == _works) _report(p);
          }
        }().whenComplete(() {
          if (identical(_looking, mine)) _looking = null;
        });
    return _looking = mine;
  }

  /// Goes up when you arrive on another branch. What was read before that tells how it was, and isn't wanted any more.
  int _arrivals = 0;

  Future<void>? _settling;

  /// You are on another branch already, and its history and changes are still being read.
  bool get settling => _settling != null;

  /// Shows where you are now that git has switched branches, and leaves the rest for afterwards, which can take long.
  /// [copied] is the branch of a server that you may have got your own copy of. With [stashed], your changes went away
  /// or came back.
  Future<void> _arrive({BranchInfo? copied, bool stashed = false}) async {
    _arrivals++;
    final String? branch, head;
    try {
      (branch, head) = await session.here();
    } on Problem catch (_) {
      // the long way says what is wrong
      return refresh();
    }
    if (_gone) return;
    state = _stateAt(branch, head, copied);
    place = Place.history;
    if (stashed) {
      changes = null;
      openChange = null;
      changeDiff = changeLoose = null;
    }
    if (amending != null && _amendingAt != head) stopAmending();
    unawaited(_select(head));
    _settle();
  }

  /// Shows a new commit that took these files in whole, before everything is looked at again.
  void _committed(String id, Set<String> whole) {
    _arrivals++;
    filtering = false;
    fileFilter.clear();
    _files.clear();
    changes = [
      for (final c in changes!)
        if (!whole.contains(c.file.path)) c,
    ];
    if (whole.contains(openChange)) {
      openChange = changes!.firstOrNull?.file.path;
      changeDiff = changeLoose = null;
    }
    place = Place.history;
    unawaited(_select(id));
    _settle();
  }

  /// Looks at everything while you go on.
  void _settle() {
    // no need to wait for a look that began before
    late final Future<void> mine;
    mine = _begin(_lookAtAll).whenComplete(() {
      if (!identical(_settling, mine)) return;
      _settling = null;
      _tell();
    });
    _settling = mine;
    _tell();
  }

  /// What is known already when you are on another branch. Nothing is claimed about how the others compare to it.
  RepoState _stateAt(String? branch, String? head, BranchInfo? copied) {
    final s = state, known = s.branches.any((b) => !b.remoteOnly && b.name == branch);
    BranchInfo at(BranchInfo b) {
      final copy = !known && b.name == copied?.name, here = copy || (!b.remoteOnly && b.name == branch);
      return BranchInfo(
        name: copy ? branch! : b.name,
        short: copy ? branch! : b.short,
        remoteOnly: b.remoteOnly && !copy,
        here: here,
        main: b.main,
        id: b.id,
        row: b.row,
        time: b.time,
        color: b.color,
        upstream: copy ? b.name : b.upstream,
        ahead: b.ahead,
        behind: b.behind,
        rewritten: b.rewritten,
        fresh: 0,
        merged: b.merged,
        hidden: !here,
        away: b.away && !here,
        server: copy ? null : b.server,
      );
    }

    int rank(BranchInfo b) => b.here ? 0 : (b.remoteOnly ? 3 : (b.main ? 1 : 2));
    final branches = [for (final b in s.branches) at(b)]..sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : b.time.compareTo(a.time));
    return RepoState(
      branch: branch,
      head: head,
      headRow: head == null ? null : _look.rowOf(id: head),
      branches: branches,
      remote: s.remote,
      remotes: s.remotes,
      loose: const [],
      underway: s.underway,
      stashes: s.stashes,
      tags: s.tags,
      hidden: s.hidden,
      commits: s.commits,
      complete: s.complete,
      widest: s.widest,
      parts: s.parts,
      big: s.big,
      shallow: s.shallow,
    );
  }

  Future<void> _lookAtAll() async {
    final arrivals = _arrivals;
    try {
      final pulse = await session.pulse();
      if (arrivals != _arrivals) return;
      _pulse = pulse;
      // if both fail, one of them says enough
      final changes = _readChanges()..ignore();
      final next = await session.look(limit: 0);
      if (_gone || arrivals != _arrivals) return next.dispose();
      _take(next);
      await changes;
      if (_gone || arrivals != _arrivals) return;
      if (state.underway == Underway.bisect) {
        final now = await session.hunt(look: _look);
        if (_gone || arrivals != _arrivals) return;
        _setHunt(now);
      } else if (hunt != null) {
        _setHunt(null);
      }
      if (state.parts) {
        final now = await session.parts();
        if (_gone || arrivals != _arrivals) return;
        _setParts(now);
      } else {
        parts = const [];
      }
      final missing = state.big ? await session.bigMissing() : const <BigFile>[];
      if (_gone || arrivals != _arrivals) return;
      bigMissing = missing;
      if (_joins.contains(state.underway) || clashes.isNotEmpty) {
        await _readClash();
      } else if (clash != null) {
        _forgetClash();
      }
      // this may take longer in big folders, and nothing waits for it
      unawaited(readTrees());
      unawaited(readTurns());
      unawaited(_readTaken());
    } finally {
      _tell();
    }
  }

  // ---- branches that came in another way ----

  /// The newest commits of branches whose work the main branch has, and those that the branch [_takenAt] has, although
  /// git doesn't know: they were squashed or rebased.
  Set<String> _takenByMain = const {}, _takenHere = const {};
  String? _takenAt;
  bool _readingTaken = false;

  /// The main branch has everything that is in this one, in its own commits or in others.
  bool isInMain(BranchInfo b) => b.merged || _takenByMain.contains(b.id);

  /// The branch you're on has everything that is in this one.
  bool isHere(BranchInfo b) => !b.hidden && b.fresh == 0 || isTaken(b);

  /// The same, but only by other commits, so git would still merge its own.
  bool isTaken(BranchInfo b) => b.fresh > 0 && _takenAt == state.branch && _takenHere.contains(b.id);

  Future<void> _readTaken() async {
    if (_readingTaken) return;
    _readingTaken = true;
    try {
      while (!_gone) {
        // looking through a long history takes a moment the first time, and there may be a newer look by then
        final look = _look, at = state.branch;
        final now = state.branches.any((b) => !b.main && b.row != null && (b.fresh > 0 || !b.merged)) ? await look.taken() : const AbsorbedInfo(main: [], here: []);
        if (_gone) return;
        if (look != _look) continue;
        final main = now.main.toSet(), here = now.here.toSet();
        if (at == _takenAt && setEquals(main, _takenByMain) && setEquals(here, _takenHere)) return;
        _takenByMain = main;
        _takenHere = here;
        _takenAt = at;
        return _tell();
      }
    } on Problem catch (_) {
      // then they count as they do for git
    } finally {
      _readingTaken = false;
    }
  }

  // ---- what goes on in other folders ----

  /// The other folders of this repository with something that isn't here, the latest first.
  List<TreeWork> trees = const [];
  DateTime _treesAt = DateTime(0);
  int _treesCost = 0;
  bool _readingTrees = false;

  /// Those you don't want to hear about until you open the repository again.
  final _leftTrees = <String>{};

  /// Those whose work you brought here. They stay on the list, as all that is left is to remove them.
  final _brought = <String>{};

  List<TreeWork> get treesDue => [
    for (final w in trees)
      if (!_leftTrees.contains(w.tree.path)) w,
  ];

  void leaveTree(TreeWork w) {
    _leftTrees.add(w.tree.path);
    _tell();
  }

  Future<void> readTrees() async {
    if (_readingTrees) return;
    _readingTrees = true;
    final clock = Stopwatch()..start();
    try {
      final now = [
        for (final w in await session.busyTrees())
          if (w.changed > 0 || w.commits > 0 || _brought.contains(w.tree.path)) w,
      ];
      if (_gone || listEquals(now, trees)) return;
      trees = now;
      _tell();
    } on Problem catch (_) {
      // it is only an offer, and the list of folders says what is wrong
    } finally {
      _treesCost = clock.elapsedMilliseconds;
      _treesAt = DateTime.now();
      _readingTrees = false;
    }
  }

  /// The requests to Claude Code that changed something here, the latest first.
  List<TurnInfo> turns = const [];

  Future<void> readTurns() async {
    try {
      final now = await session.turns();
      if (_gone || listEquals(now, turns)) return;
      turns = now;
      _tell();
    } on Problem catch (_) {
      // an extra, which nobody waits for
    }
  }

  /// Takes back what one request did to the files. What came after it stays.
  Future<void> takeBackTurn(TurnInfo t) async {
    if (_stuck()) return;
    final name = turnName(t);
    await _run('Undoing "$name"', () async {
      final back = await session.takeBackTurn(id: t.id);
      await refresh();
      place = Place.changes;
      final what = 'Undid "$name" in ${plural(back.files, 'file')}';
      say(_done('$what. Nothing is committed yet', () => undo(back.undo), needs: Needs.nothing, what: what));
    });
  }

  /// Merges what was committed in another folder. The rest stays there.
  Future<void> mergeTree(TreeInfo t, BranchInfo b) {
    _brought.add(t.path);
    return merge(b);
  }

  /// Changes your files the way another folder changed them, without a commit.
  Future<void> copyTree(TreeInfo t) async {
    if (_stuck()) return;
    final name = t.branch ?? baseName(t.path);
    await _run('Copying from $name', () async {
      final brought = await session.bringTree(path: t.path);
      _brought.add(t.path);
      await refresh();
      place = Place.changes;
      final what = 'Copied ${plural(brought.files, 'file')} from $name';
      say(_done('$what. Nothing is committed yet', () => undo(brought.undo), needs: Needs.nothing, what: what));
    });
  }

  Future<TreeReview> reviewTree(String path) => session.treeReview(look: _look, path: path);

  Future<void> _report(Problem p) async {
    final about = await _about(p);
    if (!_gone) say(about);
  }

  /// When the folder is gone, that explains every other problem.
  Future<Message> _about(Problem p) async => await _there() ? Message(p.message, detail: p.detail, trouble: true) : Message('The folder ${baseName(path)} is gone', detail: path, trouble: true);

  /// Whether the folder is still there. One on a server that can't be reached may never say.
  Future<bool> _there() => Directory(path).exists().timeout(const Duration(seconds: 3), onTimeout: () => true);

  // ---- history ----

  static const _page = 64;
  final _pages = <int, List<CommitRow>>{};

  int get count => state.commits;

  CommitRow row(int i) {
    final n = i ~/ _page;
    var rows = _pages[n];
    if (rows == null) {
      rows = _pages[n] = _look.rows(start: n * _page, count: _page);
      if (_pages.length > 24) _pages.remove(_pages.keys.first);
      rows.any((r) => !r.known) ? unawaited(_readPage(n)) : _checkPage(n);
    }
    return rows[i % _page];
  }

  /// Reads the texts of a page that is on screen without them. The disk may take its time, and the window goes on.
  Future<void> _readPage(int n) async {
    final look = _look, rows = await look.readRows(start: n * _page, count: _page);
    if (_gone || !identical(look, _look) || !_pages.containsKey(n)) return;
    _pages[n] = rows;
    _checkPage(n);
    _tell();
  }

  /// What came of checking the signatures of commits, by their ids.
  final signs = <String, SignInfo>{};

  /// Pages with signatures nobody has checked, and the commits that had their turn.
  final _unchecked = <int>[], _asked = <String>{};
  bool _checking = false;

  void _checkPage(int n) {
    _unchecked
      ..remove(n)
      ..add(n);
    if (!_checking) unawaited(_checkSigns());
  }

  /// Checks a few signatures at a time, those that came on screen last first.
  Future<void> _checkSigns() async {
    _checking = true;
    while (_unchecked.isNotEmpty && !_gone) {
      final ids = [
        for (final r in _pages[_unchecked.last] ?? const <CommitRow>[])
          if (r.signed != null && !_asked.contains(r.id)) r.id,
      ].take(16).toList();
      if (ids.isEmpty) {
        _unchecked.removeLast();
        continue;
      }
      _asked.addAll(ids);
      try {
        final found = await session.checkSignatures(ids: ids);
        if (_gone) return;
        for (final s in found) {
          signs[s.id] = s;
        }
        _tell();
      } on Problem catch (_) {
        // the badge goes on saying that there is a signature, and no more
      }
    }
    _checking = false;
  }

  /// Checks the signature of the open commit again, as you may have got the key by now.
  Future<void> _checkOpen(CommitInfo c) async {
    try {
      final now = (await session.checkSignatures(ids: [c.id])).firstOrNull, before = signs[c.id];
      if (_gone || now == null) return;
      if (before != null && before.state != now.state) {
        // the same may go for all the others
        signs.clear();
        _asked.clear();
        _pages.keys.toList().forEach(_checkPage);
      }
      signs[c.id] = now;
      if (before == null || before.state != now.state || before.signer != now.signer) _tell();
    } on Problem catch (_) {
      // as above
    }
  }

  /// How many commits came in on top with the last look, and a number that says it was a new one.
  ({int look, int rows}) growth = (look: 0, rows: 0);

  void _take(Look next) {
    if (_gone) return;
    final top = count > 0 ? row(0).id : null, full = state.complete;
    final old = _look;
    _look = next;
    state = next.state();
    old.dispose();
    _pages.clear();
    final came = top == null ? 0 : next.rowOf(id: top) ?? 0;
    // the first full look isn't news, it only adds what is further down
    growth = (look: growth.look + 1, rows: full ? came : 0);
    // someone else moved on, so what was the last commit isn't any more
    if (amending != null && _amendingAt != state.head) stopAmending();
    _picked.removeWhere((id) => next.rowOf(id: id) == null);
    if (!several) _picked.clear();
    if (selected == null || next.rowOf(id: selected!) == null) selected = state.head;
    unawaited(_select(selected, again: true));
    if (filter.isNotEmpty) unawaited(search(filter));
    _tell();
  }

  String? selected;
  int? get selectedRow => selected == null ? null : _look.rowOf(id: selected!);

  CommitInfo? info;
  DiffInfo? diff;

  void select(String id) {
    _picked.clear();
    unawaited(_select(id));
  }

  // ---- several commits ----

  final _picked = <String>{};

  /// More than one commit is picked.
  bool get several => _picked.length > 1;
  bool isPicked(String id) => _picked.contains(id);

  /// The picked commits that are still there, newest first.
  List<CommitRow> get pickedRows => [
    for (final i in [for (final id in _picked) ?rowOf(id)]..sort()) row(i),
  ];

  /// Adds a commit to the picked ones, or leaves it out again.
  void togglePick(String id) {
    if (!several) {
      _picked.clear();
      if (selected case final now?) _picked.add(now);
    }
    if (!_picked.remove(id)) _picked.add(id);
    _settlePicks();
  }

  /// With one commit left, that is simply the selected one.
  void _settlePicks() {
    if (several) {
      if (!_picked.contains(selected)) unawaited(_select(pickedRows.first.id));
      return _tell();
    }
    select(_picked.firstOrNull ?? selected ?? state.head!);
  }

  /// The end of the picked stretch that moves. The other end is the selected commit.
  String? edge;

  /// Picks every commit that is shown between the selected one and this one, whatever branch it is on.
  /// Those that a filter fades out are skipped.
  void pickUpTo(String id) {
    final from = selected == null ? null : rowOf(selected!), to = rowOf(id);
    if (from == null || to == null) return;
    if (from == to) return select(id);
    edge = id;
    _picked
      ..clear()
      ..addAll([
        for (var i = min(from, to); i <= max(from, to); i++)
          if (i == from || i == to || matches(i)) row(i).id,
      ]);
    _tell();
  }

  Future<void> cherryPickAll(List<CommitRow> some) async {
    if (_stuck()) return;
    await _run('Cherry-picking', () async {
      for (final c in some) {
        await _bring(c.id);
      }
      await _joined(
        await session.cherryPick(ids: [for (final c in some) c.id]),
        done: 'Cherry-picked ${plural(some.length, 'commit')} onto $hereName',
        nothing: '$hereName already has those changes',
      );
    });
  }

  /// Undoes these commits, the newest first.
  Future<void> revertAll(List<CommitRow> some) async {
    if (_stuck()) return;
    await _run('Reverting', () async {
      final how = await session.revert(ids: [for (final c in some) c.id], someMerge: some.any((c) => c.parents > 1));
      await _joined(how, done: 'Reverted ${plural(some.length, 'commit')}', nothing: 'There is nothing left of them to revert');
    });
  }

  /// Commits that are being read, and whether another one was selected meanwhile.
  int _selecting = 0;
  bool _selectNext = false;

  /// The file of the open commit whose lines are on their way.
  String? openingFile;

  /// What is on screen isn't what you picked yet.
  bool get readingCommit => _selecting > 0 && info?.id != selected || openingFile != null;

  Future<void> _select(String? id, {bool again = false}) async {
    selected = id;
    if (id == null) {
      info = diff = null;
      return _tell();
    }
    if (!again) _tell();
    // someone who runs through the list doesn't stop at every commit, and a slow disk shouldn't have to
    if (_selecting >= 2) {
      _selectNext = true;
      return;
    }
    _selecting++;
    try {
      await _readCommit(id);
    } finally {
      _selecting--;
      _tell();
    }
    if (_selectNext && !_gone) {
      _selectNext = false;
      unawaited(_select(selected, again: true));
    }
  }

  /// Reads a commit without opening it.
  Future<CommitInfo?> about(String id) async {
    if (info?.id == id) return info;
    try {
      return await session.commitInfo(look: _look, id: id);
    } on Problem catch (p) {
      _report(p);
      return null;
    }
  }

  Future<void> _readCommit(String id) async {
    try {
      final next = await session.commitInfo(look: _look, id: id);
      if (_gone || selected != id) return;
      final same = info?.id == next.id && diff != null;
      info = next;
      if (next.signed != null) unawaited(_checkOpen(next));
      if (same) return _tell();
      if (next.files.isEmpty) {
        diff = null;
        return _tell();
      }
      await openFile(next.files.first.path);
    } on Problem catch (p) {
      if (selected == id) _report(p);
    }
  }

  /// Shows the diff of one file of the selected commit.
  Future<void> openFile(String file, {bool all = false}) async {
    final id = info!.id, how = noSpaces, turn = ++_opened;
    openingFile = file;
    _tell();
    try {
      final next = await session.commitDiff(id: id, path: file, all: all, loose: how);
      if (_gone || turn != _opened) return;
      if (info?.id == id && noSpaces == how) diff = next;
    } on Problem catch (p) {
      if (turn == _opened) _report(p);
    } finally {
      if (turn == _opened) {
        openingFile = null;
        _tell();
      }
    }
  }

  /// Counts the files that were opened, because only the last one matters.
  int _opened = 0;

  /// The commits that changed a file, up to [from] or to where you are.
  Future<FileHistory> fileHistory(String path, {String? from, required int most}) => session.fileHistory(look: _look, path: path, from: from, most: most);

  /// The commits that changed the lines from [first] to [last], as they are counted in the version [from] or in the file as it is now.
  Future<LineHistory> lineHistory(String path, {String? from, required int first, required int last, required int most}) =>
      session.lineHistory(look: _look, path: path, from: from, first: first, last: last, most: most);

  /// Who last changed each line of a file, in the version of a commit or as it is now.
  Future<BlameInfo> blame(String path, {String? at, bool all = false}) => session.blame(look: _look, path: path, at: at, all: all);

  /// The commits on some of the rows, or with [mine] only those of them that are on the current branch.
  List<String> ids(int start, int count, {bool mine = false}) => _look.ids(start: start, count: count, mine: mine);

  /// Those of these commits that added or removed a text.
  Future<List<CodeFind>> searchCode(List<String> ids, String text, {required bool exact}) => session.searchCode(look: _look, ids: ids, text: text, exact: exact);

  /// Where a commit is in the list now.
  int? rowOf(String id) => _look.rowOf(id: id);

  String filter = '';

  /// The rows that match the filter, or nothing when there is none.
  List<int>? hits;

  /// What was typed to find them.
  String hitsFor = '';
  Set<int> _hitSet = const {};
  bool matches(int row) => hits == null || _hitSet.contains(row);

  /// Searches that are still running.
  int _searches = 0;

  /// The hits aren't those of what was typed yet.
  bool get searching => _searches > 0 && hitsFor != filter;

  Future<void> search(String text) async {
    filter = text;
    final what = CommitFilter.parse(text);
    // half a day would show everything, or the wrong commits
    if (what.isEmpty || what.unclear) {
      hits = null;
      hitsFor = '';
      return _tell();
    }
    _searches++;
    _tell();
    try {
      final found = await _look.search(sought: what.sought, finder: false);
      if (_gone || filter != text) return;
      hits = found;
      hitsFor = text;
      _hitSet = found.toSet();
    } on Problem catch (p) {
      // a newer search took its place
      if (p.kind != ProblemKind.stopped) _report(p);
    } finally {
      _searches--;
      _tell();
    }
  }

  /// Commits for the finder, newest first. The next search stops this one.
  Future<List<CommitRow>> find(String text, int most) async {
    final look = _look,
        found = await look.search(
          sought: Sought(words: text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList(), author: '', file: ''),
          finder: true,
        );
    // a newer look came in while searching
    if (!identical(look, _look)) return find(text, most);
    final rows = await [for (final r in found.take(most)) look.readRows(start: r, count: 1)].wait;
    return [for (final r in rows) ...r];
  }

  // ---- changes ----

  List<ChangeInfo>? changes;

  /// Files that wait for a decision, which can't be committed before that.
  List<String> clashes = const [];
  final ticks = <String, Ticks>{};
  String? openChange;
  DiffInfo? changeDiff;

  /// The same without changed spaces, while those are ignored. It is only for looking, as ticks count all lines.
  DiffInfo? changeLoose;
  final message = TextEditingController();

  /// For looking only. What isn't known yet is left for [_readChanges] to decide.
  Ticks ticksOf(ChangeInfo c) => ticks[c.file.path] ?? Ticks();
  Ticks _ticksFor(ChangeInfo c) => ticks[c.file.path] ??= Ticks();

  int get ticked => changes?.where((c) => ticksOf(c).on).length ?? 0;

  Future<void> _readChanges() async {
    final clock = Stopwatch()..start(), arrivals = _arrivals;
    final next = await session.changes();
    _cost = clock.elapsedMilliseconds;
    _lookedAt = DateTime.now();
    await _readStart();
    if (_gone || arrivals != _arrivals) return;
    final before = {for (final c in changes ?? <ChangeInfo>[]) c.file.path: c};
    final anyStaged = next.changes.any((c) => c.staged);
    for (final c in next.changes) {
      final known = ticks[c.file.path], old = before[c.file.path];
      if (known == null || (c.staged && old != null && !old.staged)) {
        // something staged elsewhere says what the next commit is about
        ticks[c.file.path] = Ticks(on: c.staged || (!anyStaged && !c.older), out: c.leftOut, stamp: c.stamp);
      }
    }
    final now = {for (final c in next.changes) c.file.path};
    ticks.removeWhere((path, _) => !now.contains(path));
    final place = shownChanges.indexWhere((c) => c.file.path == openChange);
    changes = next.changes;
    clashes = next.clashes;
    final shown = shownChanges;
    _dropPicks(shown);
    if (!now.contains(openChange)) {
      // the one that took its place in the list
      final near = shown.isEmpty ? changes! : shown;
      openChange = near.isEmpty ? null : near[place.clamp(0, near.length - 1)].file.path;
      changeDiff = null;
    }
    await _readChangeDiff();
    _tell();
  }

  ChangeInfo? get opened => changes?.where((c) => c.file.path == openChange).firstOrNull;

  int _changesRead = 0;

  /// The lines of the changed file you picked are on their way.
  bool get readingChange => _changesRead > 0 && opened != null && changeDiff?.path != openChange;

  Future<void> _readChangeDiff({bool all = false}) async {
    final c = opened, how = noSpaces, arrivals = _arrivals;
    if (c == null) {
      changeDiff = changeLoose = null;
      return;
    }
    _changesRead++;
    try {
      final whole = all || (changeDiff?.path == c.file.path && changeDiff!.hidden == 0 && changeDiff!.lines.length > 4000);
      final next = await session.changeDiff(file: c.file, all: whole, loose: false);
      final other = how ? await session.changeDiff(file: c.file, all: whole, loose: true) : null;
      if (_gone || arrivals != _arrivals || openChange != c.file.path || noSpaces != how) return;
      changeLoose = other;
      // counting lines needs all of them
      if (next.hidden == 0) _ticksFor(c).follow(next);
      changeDiff = next;
    } on Problem catch (p) {
      _report(p);
    } finally {
      _changesRead--;
      if (_changeWaits && !_gone) {
        _changeWaits = false;
        unawaited(_openDiff());
      }
    }
  }

  Future<void> showChange(String file, {bool all = false}) async {
    openChange = file;
    folds.removeWhere((f) => file.startsWith('$f/'));
    _files.clear();
    _tell();
    await _openDiff(all: all);
  }

  /// Someone who runs through the list doesn't stop at every file.
  bool _changeWaits = false;

  Future<void> _openDiff({bool all = false}) async {
    if (_changesRead >= 2 && !all) {
      _changeWaits = true;
      return;
    }
    await _readChangeDiff(all: all);
    _tell();
  }

  void tick(ChangeInfo c, bool on) {
    _ticksFor(c)
      ..on = on
      ..out.clear();
    _tell();
  }

  /// Ticks or unticks every file that the filter shows.
  void tickAll(bool on) {
    for (final c in shownChanges) {
      _ticksFor(c)
        ..on = on
        ..out.clear();
    }
    _tell();
  }

  /// Unticks these files when all of them are ticked, and ticks the missing ones otherwise. Lines that were left out of
  /// a ticked file stay out.
  void flipTicks(List<ChangeInfo> some) {
    final on = some.any((c) => !ticksOf(c).on);
    for (final c in some) {
      if (ticksOf(c).on == on) continue;
      _ticksFor(c)
        ..on = on
        ..out.clear();
    }
    _tell();
  }

  // ---- finding and picking changed files ----

  /// What the names of the files on show have in them.
  final fileFilter = TextEditingController();

  /// You asked for the filter, also when there are only a few files.
  bool filtering = false;

  /// The changed files that match the filter.
  List<ChangeInfo> get shownChanges {
    final all = changes ?? const <ChangeInfo>[], words = fileFilter.text.toLowerCase().split(' ').where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return all;
    bool fits(ChangeInfo c) {
      final names = '${c.file.path}\n${c.file.oldPath ?? ''}'.toLowerCase();
      return words.every(names.contains);
    }

    return [
      for (final c in all)
        if (fits(c)) c,
    ];
  }

  void startFiltering() {
    filtering = true;
    _tell();
  }

  void stopFiltering() {
    filtering = false;
    fileFilter.clear();
    filterFiles();
  }

  /// The filter says something else now. What it hides can't stay picked, as nobody would see what happens to it.
  void filterFiles() {
    _foldsFound.clear();
    final shown = shownChanges;
    _dropPicks(shown);
    if (shown.isNotEmpty && !shown.any((c) => c.file.path == openChange)) {
      openChange = shown.first.file.path;
      unawaited(_openDiff());
    }
    _tell();
  }

  final _folds = <String>{}, _foldsFound = <String>{};

  /// The folders whose files aren't listed. While you filter, all are open until you fold some of what was found.
  Set<String> get folds => fileFilter.text.isEmpty ? _folds : _foldsFound;

  void fold(Iterable<String> folders, bool folded) {
    folded ? folds.addAll(folders) : folds.removeAll(folders);
    _tell();
  }

  void _dropPicks(List<ChangeInfo> shown) {
    if (_files.isEmpty) return;
    final there = {for (final c in shown) c.file.path};
    _files.removeWhere((p) => !there.contains(p));
    if (!severalFiles) _files.clear();
  }

  final _files = <String>{};

  /// The other end of a stretch that you pick with the keyboard.
  String? _fileEdge;
  String? get fileEdge => severalFiles ? _fileEdge : openChange;

  /// Several files are picked, to do something with all of them.
  bool get severalFiles => _files.length > 1;
  bool isFilePicked(String path) => severalFiles && _files.contains(path);
  List<ChangeInfo> get pickedFiles => [
    for (final c in changes ?? const <ChangeInfo>[])
      if (isFilePicked(c.file.path)) c,
  ];

  /// Picks all files from the open one to this one.
  void pickFilesTo(String path) {
    final shown = shownChanges, from = shown.indexWhere((c) => c.file.path == openChange), to = shown.indexWhere((c) => c.file.path == path);
    if (from < 0 || to < 0) return;
    _files
      ..clear()
      ..addAll([for (final c in shown.sublist(min(from, to), max(from, to) + 1)) c.file.path]);
    _fileEdge = path;
    _tell();
  }

  void toggleFile(String path) {
    if (!severalFiles) {
      _files.clear();
      if (opened case final now?) _files.add(now.file.path);
    }
    if (!_files.remove(path)) _files.add(path);
    if (!severalFiles) {
      unawaited(showChange(_files.firstOrNull ?? path));
      return;
    }
    _fileEdge = path;
    if (!_files.contains(openChange)) {
      openChange = pickedFiles.first.file.path;
      unawaited(_openDiff());
    }
    _tell();
  }

  void pickAllFiles() {
    final shown = shownChanges;
    if (shown.isEmpty) return;
    _files
      ..clear()
      ..addAll([for (final c in shown) c.file.path]);
    _fileEdge = shown.last.file.path;
    _tell();
  }

  void dropFilePicks() {
    _files.clear();
    _tell();
  }

  /// Takes a line of the open file in or leaves it out.
  Future<void> flipLine(int line) async {
    final c = opened;
    if (c == null || changeDiff == null) return;
    if (changeDiff!.hidden > 0) await _readChangeDiff(all: true);
    final t = _ticksFor(c);
    t.flip(line, t.lines.length);
    _tell();
  }

  /// The commit that gets a new version, while you're at that, and where the branch was when that began.
  String? amending, _amendingAt;

  /// It isn't the newest one, so those after it are written anew as well.
  bool get amendingOlder => amending != null && amending != _amendingAt;
  String _before = '', _kept = '';

  /// Who else wrote the next commit, and who that was before you began to amend.
  List<Person> partners = const [];
  List<Person> _keptPartners = const [];

  void setPartner(Person p, bool on) {
    partners = [
      for (final o in partners)
        if (o.email.toLowerCase() != p.email.toLowerCase()) o,
      if (on) p,
    ];
    _tell();
  }

  /// The message for a new commit, also while the field shows that of the last one. What a template put there is none.
  String get draft {
    final text = amending == null ? message.text : _kept;
    return _blank(text) ? '' : text;
  }

  /// What the repository says about messages: how they begin, and whether something checks them.
  MessageStart start = const MessageStart(template: '', guide: '', checks: false);

  /// Nobody wrote anything yet.
  bool _blank(String text) => text.trim().isEmpty || text.trim() == start.template.trim();

  Future<void> _readStart() async {
    final MessageStart next;
    try {
      next = await session.messageStart();
    } on Problem {
      // it is only a help
      return;
    }
    if (_gone || next == start) return;
    // an empty field that was emptied by hand stays empty while the template is the same
    final fresh = next.template != start.template, field = amending == null && _blank(message.text), kept = amending != null && _blank(_kept);
    start = next;
    if (fresh && field) _startMessage();
    if (fresh && kept) _kept = next.template;
  }

  /// Puts what every message begins with into the field.
  void _startMessage() => message.value = TextEditingValue(text: start.template, selection: const TextSelection.collapsed(offset: 0));

  /// Takes a message for the next commit from elsewhere, such as an earlier one.
  void useMessage(String text) {
    final before = message.value, own = !_blank(before.text) && before.text != text;
    message.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    if (own) say(Message('Took the place of what you wrote', action: 'Bring it back', onAction: () => message.value = before));
    _tell();
  }

  /// The commit you're on is on the server already.
  bool get published => here?.upstream != null && ahead == 0 && !amendingOlder;

  /// Shows the message of the last commit, or of an older one that no server has, to change it or to add the ticked files.
  Future<void> startAmending([String? older]) async {
    final head = state.head, id = older ?? head;
    if (id == null || busy != null || _stuck()) return;
    if (amending != id) {
      stopAmending();
      try {
        final text = await session.messageOf(id: id);
        if (_gone || state.head != head || amending != null) return;
        _amend(id, text, before: text, at: head!);
      } on Problem catch (p) {
        return _report(p);
      }
    }
    goTo(Place.changes);
    _tell();
  }

  void _amend(String id, String text, {required String before, required String at}) {
    _kept = draft;
    if (amending == null) _keptPartners = partners;
    partners = const [];
    amending = id;
    _amendingAt = at;
    _before = before;
    message.text = text;
  }

  /// Goes back to a new commit, and to what was written for that.
  void stopAmending() {
    if (amending == null) return;
    amending = null;
    message.text = _kept;
    partners = _keptPartners;
    _tell();
  }

  /// Why committing isn't possible right now, if so.
  String? get blocked {
    if (merging) return 'Finish the ${underwayWord(state.underway)} first';
    if (hunt != null) return 'Stop looking for what broke first';
    if (ticked == 0 && amending == null) return 'Tick a file first';
    if (amending == null ? _blank(message.text) : message.text.trim().isEmpty) return 'Write a message first';
    if (ticked == 0 && withPartners(message.text, partners).trim() == _before.trim()) return 'Change the message or tick a file';
    return null;
  }

  TickedFile pick(String path, Ticks t) => TickedFile(path: path, leftOut: Uint32List.fromList(t.out.toList()..sort()), stamp: t.stamp);

  /// What is ticked, down to single lines.
  List<TickedFile> get tickedFiles => [
    for (final c in changes ?? const <ChangeInfo>[])
      if (ticksOf(c).on) pick(c.file.path, ticksOf(c)),
  ];

  /// Something that could be stashed is left out.
  bool get choosy => changes?.any((c) => c.file.state != FileState.submodule && (!ticksOf(c).on || ticksOf(c).partly)) ?? false;

  /// There is a server that a new commit could go to right away.
  bool get canPushAlong => amending == null && here != null && state.remote != null;

  /// Commits what is ticked. With [push], it goes to the server at once. With [skip], the checks of the repository
  /// don't get to say anything about it.
  Future<void> commit({bool push = false, bool skip = false}) async {
    if (blocked != null) return;
    final last = amending, before = _before, at = _amendingAt, older = amendingOlder, after = older ? state.loose.indexOf(last!) : 0;
    final wrote = message.text,
        whom = partners,
        text = withPartners(wrote, whom),
        partly = {
          for (final c in changes!)
            if (ticksOf(c).partly) c.file.path,
        };
    final files = tickedFiles;
    await _run(
      last == null ? 'Committing' : 'Amending',
      () async {
        final done = last == null
            ? await session.commit(files: files, message: text, skip: skip)
            : older
            ? await session.amendOlder(head: at!, id: last, files: files, message: text)
            : await session.amend(last: last, files: files, message: text, skip: skip);
        if (done.kind == JoinKind.nothing) return say(const Message('That commit has all of this already'));
        if (last == null) {
          _startMessage();
          partners = const [];
        } else {
          stopAmending();
        }
        // what was left out on purpose stays out
        for (final path in partly) {
          ticks[path] = Ticks(on: false);
        }
        final title = text.trim().split('\n').first;
        if (last == null) {
          // git is done. Looking at every file again takes longer in a big repository, and needn't be waited for
          _committed(done.id!, {
            for (final f in files)
              if (!partly.contains(f.path)) f.path,
          });
        } else {
          selected = done.id;
          place = Place.history;
          await refresh();
        }
        // the commit is where it was, below those that were written anew
        if (older && after > 0 && after < state.loose.length) select(state.loose[after]);
        say(
          _done(
            last == null
                ? 'Committed to ${state.branch ?? 'no branch'}'
                : rewritten
                ? 'Amended. ${here!.upstream} still has the old version'
                : older
                ? 'Amended "$title"'
                : 'Amended the last commit',
            what: last == null ? 'Committed "$title"' : 'Amended "$title"',
            head: last == null ? done.id : null,
            () => undo(
              done.undo!,
              after: () {
                if (last != null) {
                  _amend(last, text, before: before, at: at!);
                } else if (_blank(message.text)) {
                  message.text = wrote;
                  partners = whom;
                }
                ticks.clear();
                place = Place.changes;
              },
            ),
          ),
        );
        // a branch that was rewritten needs a yes before it replaces the one on the server
        if (push) _afterwards = () => rewritten ? onReplace?.call() : unawaited(this.push());
      },
      instead: (p) => p.kind != ProblemKind.check
          ? null
          : Message(
              p.message,
              detail: p.detail,
              action: push ? 'Commit and push anyway' : 'Commit anyway',
              onAction: () => commit(push: push, skip: true),
              trouble: true,
            ),
    );
  }

  /// Keeps git from seeing files like this new one.
  Future<void> ignore(ChangeInfo c, IgnoreScope scope, {bool onlyHere = false}) => _run('Ignoring files', () async {
    final step = await session.ignore(path: c.file.path, scope: scope, onlyHere: onlyHere);
    await refresh();
    final what = switch (scope) {
      IgnoreScope.file => baseName(c.file.path),
      IgnoreScope.ending => 'all ${endingOf(c.file.path)} files',
      IgnoreScope.folder => folderName(c.file.path),
    };
    say(_done('Git ignores $what from now on${onlyHere ? ', on this computer only' : ''}', () => undo(step), needs: Needs.nothing));
  });

  Future<void> discard(List<ChangeInfo> which) async {
    await _run('Throwing changes away', () async {
      final step = await session.discard(files: [for (final c in which) c.file]);
      await refresh();
      final what = which.length == 1 ? 'the changes to ${baseName(which.first.file.path)}' : 'the changes to ${plural(which.length, 'file')}';
      say(step == null ? const Message('There was nothing to throw away') : _done('Threw away $what', () => undo(step), needs: Needs.nothing));
    });
  }

  /// Throws single changed lines of a file away, by their numbers in this diff.
  Future<void> discardLines(ChangeInfo c, DiffInfo diff, List<int> which) async {
    if (which.isEmpty) return;
    final path = c.file.path, t = _ticksFor(c), gone = which.toSet();
    final before = Ticks(on: t.on, out: t.out, stamp: t.stamp)..lines = t.lines;
    await _run('Throwing lines away', () async {
      final step = await session.discardLines(file: c.file, lines: Uint32List.fromList(which..sort()), stamp: diff.stamp);
      // the others keep their ticks, whatever number they get now
      final kept = [
        for (var i = 0; i < before.lines.length; i++)
          if (!gone.contains(i)) i,
      ];
      t
        ..lines = [for (final i in kept) before.lines[i]]
        ..out.clear()
        ..out.addAll([
          for (final (now, i) in kept.indexed)
            if (before.out.contains(i)) now,
        ]);
      // only what stays out is left of the file
      if (kept.isNotEmpty && t.out.length == kept.length) {
        t.on = false;
        t.out.clear();
      }
      await refresh();
      say(
        _done(
          'Threw away ${plural(which.length, 'changed line')}',
          () => undo(step, after: () => ticks[path] = before),
          needs: Needs.nothing,
          what: 'Threw away ${plural(which.length, 'changed line')} of ${baseName(path)}',
        ),
      );
    });
  }

  // ---- branches ----

  BranchInfo? get here => state.branches.where((b) => b.here).firstOrNull;

  /// What to call the place you're at.
  String get hereName => state.branch ?? (state.head == null ? 'nothing yet' : state.head!.substring(0, 7));

  Future<void> switchTo(BranchInfo b, {bool stashFirst = false}) async {
    if (_stuck()) return;
    if (b.elsewhere case final folder?) {
      return say(Message('${b.name} is open in another folder, ${baseName(folder)}', action: 'Go there', onAction: () => goToFolderOf(b)));
    }
    await _run(
      'Switching to ${shortName(b)}',
      () async {
        await _bring(b.name);
        final step = await session.switchBranch(name: b.name, remoteOnly: b.remoteOnly, stashFirst: stashFirst);
        await _arrive(copied: b.remoteOnly ? b : null, stashed: stashFirst);
        say(
          _done(
            stashFirst ? 'Now on $hereName, your changes are stashed' : 'Now on $hereName',
            () => _switchBack(step, stashed: stashFirst),
            needs: Needs.place,
            what: 'Switched to $hereName',
          ),
        );
      },
      settled: false,
      instead: (p) => p.kind != ProblemKind.localChanges ? null : Message(p.message, action: 'Stash and switch', onAction: () => switchTo(b, stashFirst: true), trouble: true),
    );
  }

  /// Opens the folder where a branch is open.
  Future<void> goToFolderOf(BranchInfo b) async {
    String? near;
    await _run('Looking for the folder', () async {
      final tree = (await session.trees()).where((t) => t.branch == b.name && !t.here).firstOrNull;
      near = tree?.near;
      if (tree == null || tree.gone) {
        near = null;
        say(Message('The folder with ${b.name} is gone. Take it off the list of folders, and the branch is free again.', trouble: true));
      } else if (near == null) {
        say(Message('${b.name} is open in ${tree.path}, which isn\'t mounted here.', trouble: true));
      }
    });
    if (near case final path? when !_gone) onOpen?.call(path);
  }

  /// Opens another repository.
  void Function(String folder)? onOpen;

  /// Makes a folder with a branch in it, a new one when [b] is nothing. Returns the folder.
  Future<String?> addTree(String path, {BranchInfo? b, String? name}) async {
    String? made;
    await _run('Making a folder for ${name ?? shortName(b!)}', () async {
      if (b != null) await _bring(b.name);
      final to = made = await session.addTree(branch: name ?? b!.name, remoteOnly: b?.remoteOnly ?? false, fresh: b == null, path: path);
      await refresh();
      say(Message('${name ?? shortName(b!)} now has a folder, ${baseName(to)}', action: 'Go there', onAction: () => onOpen?.call(to)));
    });
    return made;
  }

  /// Removes a folder. What was changed there is stashed, or lost with [lose].
  Future<bool> removeTree(TreeInfo t, {bool stash = false, bool lose = false}) => _run('Removing ${baseName(t.path)}', () async {
    final stashed = await session.removeTree(path: t.path, stash: stash, lose: lose);
    _brought.remove(t.path);
    await refresh();
    final name = baseName(t.path);
    say(Message(t.gone ? 'Took $name off the list' : (stashed ? 'Removed $name. What was changed there is stashed' : 'Removed $name')));
  });

  Future<bool> _switchBack(int step, {required bool stashed}) => _run('Undoing it', () async {
    await session.undo(step: step);
    await _arrive(stashed: stashed);
  }, settled: false);

  Future<bool> newBranch(String name, {String? at}) async {
    if (_stuck()) return false;
    return _run('Starting $name', () async {
      if (at != null) await _bring(at);
      final step = await session.newBranch(name: name, at: at);
      selected = at ?? state.head;
      await refresh();
      say(
        _done(
          'Started $name',
          () => undo(step, after: () => session.deleteBranch(name: name.trim())),
          needs: Needs.place,
        ),
      );
    });
  }

  /// Gets a pull request from someone's fork and switches to it.
  Future<void> takeRequest({required String from, required String theirs, required String name}) async {
    if (_stuck()) return;
    await _run('Fetching', () async {
      final got = await session.takeRequest(from: from, theirs: theirs, name: name), undo = got.undo;
      await _arrive();
      say(
        undo == null
            ? Message('${got.name} is up to date')
            : _done(
                'Now on ${got.name}',
                () => _run('Undoing it', () async {
                  await session.undo(step: undo);
                  if (got.made) await session.deleteBranch(name: got.name);
                  await _arrive();
                }, settled: false),
                needs: Needs.place,
              ),
      );
    }, settled: false);
  }

  /// Your branches that can go, because the main one has everything that is in them.
  List<BranchInfo> get finished => [
    for (final b in state.branches)
      if (isInMain(b) && !b.here && !b.remoteOnly && b.elsewhere == null) b,
  ];

  /// Those you hid from the river.
  List<BranchInfo> get away => [
    for (final b in state.branches)
      if (b.away) b,
  ];

  /// The branch you're on and the main one always stay.
  static bool canHide(BranchInfo b) => !b.here && !b.main && !b.away;

  /// What goes when only [b] stays, next to the ones that always do.
  List<BranchInfo> besides(BranchInfo b) => [
    for (final o in state.branches)
      if (canHide(o) && o.name != b.name) o,
  ];

  /// Leaves branches out of the river, or brings them back with [hide] off. Nothing happens to the branches themselves.
  Future<void> hideBranches(List<BranchInfo> all, {bool hide = true}) async {
    if (all.isEmpty) return;
    final names = [for (final b in all) 'refs/${b.remoteOnly ? 'remotes' : 'heads'}/${b.name}'];
    final what = all.length == 1 ? shortName(all.single) : plural(all.length, 'branch');
    Future<void> put(bool hide) async {
      await session.hideBranches(names: names, away: hide);
      // a look that began before this still tells how it was
      await _looking;
      await refresh();
    }

    await _run(hide ? 'Hiding $what' : 'Showing $what', () async {
      await put(hide);
      say(_done(hide ? 'Hid $what' : 'Showing $what again', () => _run('Undoing it', () => put(!hide)), needs: Needs.nothing));
    });
  }

  Future<void> renameBranch(BranchInfo b, String name) => _run('Renaming ${b.name}', () async {
    final step = await session.renameBranch(name: b.name, to: name);
    await refresh();
    say(_done('${b.name} is now $name', () => undo(step), needs: Needs.nothing));
  });

  /// Deletes branches, and with [server] also what only they need on the server.
  Future<void> deleteBranches(List<BranchInfo> all, {bool server = false}) async {
    if (_stuck()) return;
    await _run(server ? 'Deleting' : 'Deleting ${all.length == 1 ? all.single.name : plural(all.length, 'branch')}', () async {
      final gone = await session.deleteBranches(
        doomed: [
          for (final b in all)
            // in a group, nobody was asked about commits that only the server has
            DoomedBranch(name: b.name, id: b.id, local: !b.remoteOnly, server: server && (all.length == 1 || b.behind == 0) ? b.server : null),
        ],
      );
      await refresh();
      final trouble = gone.trouble, what = gone.names.length > 2 ? plural(gone.names.length, 'branch') : gone.names.join(' and ');
      say(
        _done(
          trouble == null ? 'Deleted $what' : 'Deleted $what. ${trouble.message}',
          () => undo(gone.undo),
          needs: Needs.nothing,
          what: 'Deleted $what',
          detail: trouble?.detail ?? '',
          trouble: trouble != null,
        ),
      );
    });
  }

  /// Brings a branch up to date while you stay where you are.
  Future<void> pullBranch(BranchInfo b) async {
    if (_stuck()) return;
    await _run('Pulling', () async {
      final step = await session.pullBranch(name: b.name);
      await refresh();
      say(step == null ? Message('Nothing new on ${b.upstream}') : _done('Pulled ${b.name} from ${b.upstream}', () => undo(step), needs: Needs.nothing));
    });
  }

  Future<void> pushBranch(BranchInfo b) => _run(
    'Pushing',
    () async {
      final to = await session.pushBranch(name: b.name);
      await refresh();
      say(Message('Pushed ${b.name} to $to'));
    },
    instead: (p) => p.kind != ProblemKind.behind
        ? null
        : Message('The server has commits on ${b.name} that you don\'t have yet.', detail: p.detail, action: 'Switch to it', onAction: () => switchTo(b), trouble: true),
  );

  /// Puts the commits only your branch has on top of another one.
  Future<void> rebaseOnto(BranchInfo b, {bool stashFirst = false}) async {
    if (_stuck()) return;
    final name = shortName(b), mine = hereName;
    await _run('Rebasing $mine onto $name', () async {
      await _bring(b.name);
      final how = await session.rebase(name: b.name, remoteOnly: b.remoteOnly, stashFirst: stashFirst);
      final done = 'Rebased $mine onto $name';
      await _joined(how, done: done, says: () => rewritten ? '$done. ${here!.upstream} still has the old version' : done, nothing: '$mine is on top of $name already');
      if (how.kind == JoinKind.clash && stashFirst) say(const Message('Your changes are stashed until this is done'));
    }, instead: (p) => p.kind != ProblemKind.localChanges ? null : Message(p.message, action: 'Stash and rebase', onAction: () => rebaseOnto(b, stashFirst: true), trouble: true));
  }

  /// Moves the branch you're on from [head] to another commit. With [keep], your files stay as they are.
  Future<void> moveTo(CommitInfo c, {required String head, required bool keep, bool stashFirst = false}) async {
    if (_stuck()) return;
    await _run(
      'Moving $hereName',
      () async {
        await _bring(c.id);
        final done = await session.moveBranch(head: head, to: c.id, keep: keep, stashFirst: stashFirst);
        if (keep) ticks.clear();
        stopAmending();
        selected = c.id;
        place = Place.history;
        await refresh();
        final says = [
          'Moved $hereName to ${c.short}',
          if (keep) 'The changes are uncommitted now',
          if (done.stashed) 'Your own changes are stashed',
          if (behind > 0) 'The old version is still on ${here!.upstream}',
        ];
        say(_done(says.join('. '), () => undo(done.undo), needs: Needs.place, what: says.first));
      },
      instead: (p) => p.kind != ProblemKind.localChanges
          ? null
          : Message(
              p.message,
              detail: p.detail,
              action: 'Stash and move',
              onAction: () => moveTo(c, head: head, keep: keep, stashFirst: true),
              trouble: true,
            ),
    );
  }

  // ---- big files ----

  /// The big files of this commit that aren't here.
  List<BigFile> bigMissing = const [];

  /// Those you don't want to hear about.
  final _leftBig = <String>{};

  List<BigFile> get bigDue => [
    for (final f in bigMissing)
      if (!_leftBig.contains(f.path)) f,
  ];

  void leaveBig() {
    _leftBig.addAll([for (final f in bigMissing) f.path]);
    _tell();
  }

  /// The commits whose big files needed a sign-in once.
  final _refused = <String>{};

  /// Downloads the big files of a commit before git needs them, where that can be watched and stopped.
  Future<void> _bring(String rev) async {
    if (!state.big) return;
    final word = busy;
    // mostly there is nothing to download
    final slow = Timer(const Duration(milliseconds: 500), () {
      busy = 'Downloading';
      _tell();
    });
    try {
      await session.bringBig(rev: rev);
    } on Problem catch (p) {
      // whoever didn't sign in when asked can still go there, without the files
      if (p.kind != ProblemKind.signIn || p.ask?.wrong == true || _refused.add(rev)) rethrow;
    } finally {
      slow.cancel();
      if (busy != null) busy = word;
      _tell();
    }
  }

  /// Downloads these big files, or all that are missing.
  Future<void> downloadBig(List<String> paths) => _run('Downloading', () async {
    await session.downloadBig(paths: paths);
    await refresh();
    say(
      Message(
        paths.length == 1
            ? 'Downloaded ${baseName(paths.single)}'
            : (bigMissing.isEmpty ? 'The big files are here' : '${plural(bigMissing.length, 'big file')} still missing. Your settings may leave them out.'),
      ),
    );
  });

  Future<void> trackBig(String pattern) => _run('Setting up LFS', () async {
    await session.trackBig(pattern: pattern);
    await refresh();
    say(Message('$pattern files go into LFS from now on. Commit .gitattributes, so that this counts for everyone.'));
  });

  Future<void> untrackBig(String pattern) => _run('Changing .gitattributes', () async {
    await session.untrackBig(pattern: pattern);
    await refresh();
    say(Message('New $pattern files go into the commits again. Commit .gitattributes, so that this counts for everyone.'));
  });

  Future<void> clearBig(BigOld old) => _run('Deleting', () async {
    await session.clearBig();
    say(Message('Cleared ${plural(old.count, 'old version')}, ${old.size}'));
  });

  /// Who has what locked. Nothing, when the server doesn't say.
  Future<List<BigLock>?> bigLocks() async {
    List<BigLock>? all;
    await _run('Looking for locks', () async => all = await session.bigLocks());
    return all;
  }

  Future<bool> lockBig(String path) => _run('Locking ${baseName(path)}', () async {
    await session.lockBig(path: path);
    say(Message('Locked ${baseName(path)}'));
  });

  Future<bool> unlockBig(BigLock lock) => _run('Unlocking ${baseName(lock.path)}', () async {
    await session.unlockBig(id: lock.id, force: !lock.yours);
    say(Message('Unlocked ${baseName(lock.path)}'));
  });

  // ---- submodules ----

  /// The repositories inside this one, and whether they have been looked at.
  List<PartInfo> parts = const [];
  bool partsRead = false;

  /// Those you don't want to hear about: ones you never downloaded, and ones you left as they are.
  final _left = <(String, String?)>{};

  /// It was cloned just now, so nobody decided against its submodules yet.
  bool fresh = false;

  void _setParts(List<PartInfo> now) {
    if (!partsRead && !fresh) {
      _left.addAll([
        for (final p in now)
          if (p.at == null) (p.path, null),
      ]);
    }
    partsRead = true;
    parts = now;
  }

  /// Those that a switch or a pull has left at an older commit, and new ones.
  List<PartInfo> get partsDue => [
    for (final p in parts)
      if (p.at == null ? !_left.contains((p.path, null)) : (!p.known || p.behind > 0) && !_left.contains((p.path, p.wanted))) p,
  ];

  void leaveParts() {
    _left.addAll([for (final p in partsDue) (p.path, p.at == null ? null : p.wanted)]);
    _tell();
  }

  /// Downloads submodules, or moves them to the commits that belong here.
  Future<void> updateParts(List<PartInfo> some) async {
    final all = some.every((p) => p.at == null), what = some.length == 1 ? baseName(some.single.path) : plural(some.length, 'submodule');
    await _run(all ? 'Downloading' : 'Updating', () async {
      final kept = await session.updateParts(paths: [for (final p in some) p.path]);
      await refresh();
      final still = parts.where((p) => some.any((s) => s.path == p.path) && p.at != p.wanted).firstOrNull;
      say(
        still != null
            ? Message('${still.path} stayed as it is. Its settings may tell git to leave it alone.', trouble: true)
            : Message([all ? 'Downloaded $what' : 'Updated $what', for (final k in kept) 'Your commits in ${k.path} are on the branch ${k.branch}'].join('. ')),
      );
    });
  }

  /// Puts another repository inside this one.
  Future<void> addPart(String url, String path) => _run('Downloading', () async {
    final step = await session.addPart(url: url, path: path);
    place = Place.changes;
    await refresh();
    say(_done('Added $path. Commit it, so that others get it, too', () => undo(step), needs: Needs.place, what: 'Added the submodule $path'));
  });

  Future<void> removePart(PartInfo p) => _run('Removing ${baseName(p.path)}', () async {
    final step = await session.removePart(path: p.path);
    place = Place.changes;
    await refresh();
    say(_done('Removed ${p.path}. Commit that, so that it counts for others, too', () => undo(step), needs: Needs.place, what: 'Removed the submodule ${p.path}'));
  });

  /// The latest steps you took, or those of a branch.
  Future<BeenInfo> been({String? branch, required int most}) => session.been(look: _look, branch: branch, most: most);

  // ---- looking for what broke ----

  /// The search for the commit that broke something, while there is one.
  HuntInfo? hunt;
  Set<int> _suspects = const {};
  Map<String, HuntMark> _marks = const {};

  void _setHunt(HuntInfo? h) {
    hunt = h;
    _suspects = {...?h?.rows};
    _marks = {
      if (h != null) ...{for (final id in h.skipped) id: HuntMark.skip, for (final id in h.works) id: HuntMark.works, if (h.found ?? h.broken case final id?) id: HuntMark.broken},
    };
  }

  /// What you found out about a commit in that search.
  HuntMark? markOf(String id) => _marks[id];

  /// This commit can't be the one that broke it.
  bool ruledOut(int row) => _suspects.isNotEmpty && !_suspects.contains(row);

  /// What the button says that ends the search.
  String get goHome {
    final home = hunt?.home ?? '';
    return RegExp(r'^([0-9a-f]{40}|[0-9a-f]{64})$').hasMatch(home) || home.isEmpty ? 'Stop' : 'Go back to $home';
  }

  /// What the engine calls the stash with your changes from before the search.
  static const _aside = 'Before looking for what broke';

  Message? _stashFor(Problem p, String action, VoidCallback again) => p.kind != ProblemKind.localChanges ? null : Message(p.message, detail: p.detail, action: action, onAction: again, trouble: true);

  /// Looks for the commit that broke something, between one that works and one that doesn't.
  Future<void> startHunt(String works, String broken, {bool stashFirst = false}) async {
    if (_stuck()) return;
    await _run('Looking for what broke', () async {
      await session.startHunt(works: works, broken: broken, stashFirst: stashFirst);
      stopAmending();
      selected = null;
      place = Place.history;
      await refresh();
      if (stashFirst) say(const Message('Your changes are stashed until this is done'));
    }, instead: (p) => _stashFor(p, 'Stash and go on', () => startHunt(works, broken, stashFirst: true)));
  }

  /// Says what you found out about a commit, and goes to the next one to try.
  Future<void> markHunt(String id, HuntMark mark, {bool stashFirst = false}) => _run('Going to the next commit', () async {
    await session.markHunt(id: id, mark: mark, stashFirst: stashFirst);
    selected = null;
    await refresh();
    if (hunt?.found case final found?) select(found);
  }, instead: (p) => _stashFor(p, 'Stash and go on', () => markHunt(id, mark, stashFirst: true)));

  Future<void> backHunt() => _run('Taking it back', () async {
    await session.backHunt();
    selected = null;
    await refresh();
  });

  /// Ends the search and goes back to where it began.
  Future<void> stopHunt({bool stashFirst = false}) => _run('Going back', () async {
    final found = hunt?.found;
    await session.stopHunt(stashFirst: stashFirst);
    selected = found;
    await refresh();
    final mine = state.stashes.where((s) => s.name == _aside).firstOrNull;
    say(mine == null ? Message('Back on $hereName') : Message('Back on $hereName. Your changes are still stashed', action: 'Bring them back', onAction: () => unstash(mine)));
  }, instead: (p) => _stashFor(p, 'Stash and go back', () => stopHunt(stashFirst: true)));

  /// What moving the branch to a commit would mean, or nothing when that can't be found out.
  Future<SpanInfo?> span(String id) async {
    try {
      return await session.span(id: id);
    } on Problem catch (p) {
      _report(p);
      return null;
    }
  }

  /// Commits that no branch, tag or server has any more. Going [deep] finds more, and can take a while.
  Future<List<GoneLine>> gone({bool deep = false}) => session.gone(look: _look, deep: deep);

  /// Where you are, unless there is no commit yet.
  Version? get hereVersion => state.head == null ? null : (state.branch == null ? Version(hereName, state.head!, commit: true) : Version(state.branch!, state.head!));

  /// How two commits are related, and what only one of them has.
  Future<Meeting> compare(String left, String right) => session.compare(look: _look, left: left, right: right);

  Future<CommitInfo> commitInfo(String id) => session.commitInfo(look: _look, id: id);

  /// Puts a deleted stash back on the list.
  Future<void> restoreStash(String id, String name) async {
    if (_stuck()) return;
    await _run('Bringing the stash back', () async {
      await session.restoreStash(id: id);
      await refresh();
      final s = state.stashes.where((s) => s.id == id).firstOrNull;
      say(Message('"$name" is with your stashes again', action: s == null ? null : 'Bring it back', onAction: s == null ? null : () => unstash(s)));
    });
  }

  /// The newest commits of this branch that no server has, newest first.
  Future<List<LooseCommit>> loose() => session.looseCommits(look: _look);

  /// Puts commits that no server has in order. The branch still has to end at [head].
  Future<void> tidy(String head, List<TidyStep> steps, {required String done, bool stashFirst = false}) async {
    if (_stuck()) return;
    await _run(
      'Cleaning up commits',
      () async {
        final how = await session.tidy(head: head, steps: steps, stashFirst: stashFirst);
        await _joined(how, done: done, nothing: 'There was nothing to clean up');
        if (how.kind == JoinKind.clash && stashFirst) say(const Message('Your changes are stashed until this is done'));
      },
      instead: (p) => p.kind != ProblemKind.localChanges
          ? null
          : Message(
              p.message,
              action: 'Stash and clean up',
              onAction: () => tidy(head, steps, done: done, stashFirst: true),
              trouble: true,
            ),
    );
  }

  /// Leaves some of what a commit does in it. The rest becomes a commit after it, or is uncommitted again without a message.
  Future<void> splitCommit(CommitInfo c, {required String head, required List<TickedFile> keep, required String message, String? rest}) async {
    if (_stuck()) return;
    final after = state.loose.indexOf(c.id);
    await _run(rest == null ? 'Taking it out' : 'Splitting the commit', () async {
      final how = await session.splitCommit(head: head, id: c.id, keep: keep, message: message, rest: rest);
      stopAmending();
      selected = how.id;
      place = rest == null ? Place.changes : Place.history;
      await refresh();
      // what stayed is below the commit with the rest
      final now = rest == null ? after : after + 1;
      if (after >= 0 && now < state.loose.length) select(state.loose[now]);
      say(
        _done(
          rest == null ? 'Took it out of the commit. It is uncommitted now' : 'Split it into two commits',
          () => undo(how.undo!),
          what: rest == null ? 'Took something out of "${c.title}"' : 'Split "${c.title}" in two',
        ),
      );
    });
  }

  /// Does what a patch file says, as commits or only to the files.
  Future<void> applyPatch(String from, PatchInfo patch, {required bool commits, bool stashFirst = false}) async {
    if (_stuck()) return;
    await _run('Applying the patch', () async {
      final how = await session.applyPatch(from: from, commits: commits, stashFirst: stashFirst);
      if (commits) {
        final done = patch.letters.length == 1 ? 'Added "${patch.letters.single.title}"' : 'Added ${plural(patch.letters.length, 'commit')}';
        return _joined(how, done: stashFirst ? '$done. Your own changes are stashed' : done, nothing: 'There was nothing to add');
      }
      place = Place.changes;
      await refresh();
      say(_done('Changed ${plural(patch.files.length, 'file')}', () => undo(how.undo!), needs: Needs.nothing, what: 'Applied a patch to ${plural(patch.files.length, 'file')}'));
    }, instead: (p) => _stashFor(p, 'Stash and go on', () => applyPatch(from, patch, commits: commits, stashFirst: true)));
  }

  /// Merges a branch into the one you are on. With [apart] there is a merge commit, even when none is needed.
  Future<void> merge(BranchInfo b, {bool apart = false}) async {
    if (_stuck()) return;
    await _run('Merging ${shortName(b)} into $hereName', () async {
      await _bring(b.name);
      final how = await session.merge(name: b.name, remoteOnly: b.remoteOnly, apart: apart);
      await _joined(how, done: 'Merged ${shortName(b)} into $hereName', nothing: '${shortName(b)} is already in $hereName');
    });
  }

  /// The messages of what a branch would bring in, the oldest first.
  Future<List<String>> squashWords(BranchInfo b) => session.squashWords(name: b.name, remoteOnly: b.remoteOnly);

  /// Brings in everything of a branch as one new commit.
  Future<void> squash(BranchInfo b, String message) async {
    if (_stuck()) return;
    final name = shortName(b);
    await _run('Merging $name into $hereName', () async {
      await _bring(b.name);
      final how = await session.squash(name: b.name, remoteOnly: b.remoteOnly, message: message);
      await _joined(how, done: 'Merged $name into $hereName as one commit', nothing: 'Everything in $name is already in $hereName');
    });
  }

  Future<void> cherryPick(String id) async {
    if (_stuck()) return;
    await _run('Cherry-picking', () async {
      await _joined(
        await _bring(id).then((_) => session.cherryPick(ids: [id])),
        done: 'Cherry-picked onto $hereName',
        nothing: '$hereName already has those changes',
      );
    });
  }

  Future<void> revert(String id, {required bool merge}) async {
    if (_stuck()) return;
    final short = id.substring(0, 7);
    await _run('Reverting', () async {
      await _joined(
        await session.revert(ids: [id], someMerge: merge),
        done: 'Reverted $short',
        nothing: 'There is nothing left of $short to revert',
      );
    });
  }

  /// Shows how joining commits went. Afterwards there may be more to say than [done].
  Future<void> _joined(JoinResult how, {required String done, required String nothing, String Function()? says, Needs needs = Needs.unpushed}) async {
    switch (how.kind) {
      case JoinKind.nothing:
        await refresh();
        say(Message(nothing));
      case JoinKind.clash:
        await refresh();
        place = Place.merge;
      case JoinKind.done:
        _picked.clear();
        selected = how.id;
        place = Place.history;
        await refresh();
        say(_done(says?.call() ?? done, () => undo(how.undo!), needs: needs, what: done));
    }
  }

  /// Puts all changes aside. Without a name they get the message you were writing, or their number.
  Future<void> stash([String? name]) async {
    if (_stuck()) return;
    // git leaves repositories inside this one where they are
    final n = changes?.where((c) => c.file.state != FileState.submodule).length ?? 0, text = (name ?? draft).trim();
    await _run('Putting your changes aside', () async {
      final step = await session.stash(message: text.isEmpty ? plural(n, 'changed file') : text);
      await refresh();
      say(step == null ? const Message('There was nothing to stash') : _done('Stashed ${plural(n, 'file')}', () => undo(step), needs: Needs.nothing));
    });
  }

  /// Puts only what is ticked aside, down to single lines.
  Future<void> stashTicked() async {
    if (_stuck()) return;
    final all = changes ?? const <ChangeInfo>[],
        some = [
          for (final c in all)
            if (c.file.state != FileState.submodule && ticksOf(c).on) c,
        ];
    if (some.isEmpty) return say(const Message('Tick what you want to stash first'));
    await _stashSome(some);
  }

  /// Puts all changes to these files aside, ticked or not.
  Future<void> stashFiles(List<ChangeInfo> which) async {
    if (_stuck()) return;
    final some = [
      for (final c in which)
        if (c.file.state != FileState.submodule) c,
    ];
    if (some.isNotEmpty) await _stashSome(some, whole: true);
  }

  Future<void> _stashSome(List<ChangeInfo> some, {bool whole = false}) async {
    final before = {for (final c in some) c.file.path: ticks[c.file.path]}, text = draft.trim();
    await _run('Putting your changes aside', () async {
      final step = await session.stashSome(
        files: [for (final c in some) pick(c.file.path, whole ? Ticks() : ticksOf(c))],
        message: text.isEmpty ? (some.length == 1 ? 'Changes to ${baseName(some.single.file.path)}' : plural(some.length, 'changed file')) : text,
      );
      // what stays was left out on purpose
      for (final c in some) {
        if (!whole && ticksOf(c).partly) ticks[c.file.path] = Ticks(on: false);
      }
      await refresh();
      final part = !whole && some.any((c) => before[c.file.path]?.partly ?? false);
      say(
        _done(
          part ? 'Stashed what was ticked' : 'Stashed ${plural(some.length, 'file')}',
          () => undo(step, after: () => before.forEach((path, t) => t == null ? null : ticks[path] = t)),
          needs: Needs.nothing,
        ),
      );
    });
  }

  /// Brings a stash back, and with [keep] leaves it on the list, too.
  Future<void> unstash(StashInfo s, {bool keep = false}) async {
    if (_stuck()) return;
    await _run('Bringing the stash back', () async {
      final step = await session.unstash(id: s.id, keep: keep);
      if (!keep) ticks.clear();
      place = Place.changes;
      await refresh();
      final done = keep ? 'A copy of "${s.name}" is here' : '"${s.name}" is back';
      say(step == null ? Message(done) : _done(done, () => undo(step), needs: Needs.haste));
    }, instead: (p) => p.kind != ProblemKind.stale ? null : Message(p.message, action: 'Open it on a new branch', onAction: () => stashBranch(s), trouble: true));
  }

  /// Opens a stash on a branch of its own, where it always fits.
  Future<void> stashBranch(StashInfo s, {String? name}) async {
    if (_stuck()) return;
    await _run('Bringing the stash back', () async {
      var branch = name ?? 'stash';
      for (var n = 2; name == null && state.branches.any((b) => b.name == branch); n++) {
        branch = 'stash-$n';
      }
      await session.stashBranch(id: s.id, name: branch);
      place = Place.changes;
      selected = null;
      await refresh();
      say(Message('"${s.name}" is back, on the new branch $branch'));
    });
  }

  Future<void> deleteStashes(List<StashInfo> all) async {
    if (_stuck()) return;
    await _run('Deleting ${plural(all.length, 'stash')}', () async {
      final step = await session.deleteStashes(ids: [for (final s in all) s.id]);
      await refresh();
      say(_done(all.length == 1 ? 'Deleted "${all.single.name}"' : 'Deleted ${grouped(all.length)} stashes', () => undo(step), needs: Needs.nothing));
    });
  }

  // ---- tags ----

  /// The tags the server has and what they point to, once you asked for them.
  Map<String, String>? serverTags;

  /// Tags a commit, and with [push] sends the tag to the server as well.
  Future<void> newTag(String name, {required String at, String message = '', bool push = false}) async {
    int? step;
    await _run(push ? 'Pushing' : 'Tagging it', () async {
      // after signing in this runs again, and by then the tag is there
      step ??= await session.newTag(name: name, commit: at, message: message);
      await refresh();
      if (!push) return say(_done('Tagged it $name', () => undo(step!), needs: Needs.nothing));
      await session.pushTags(server: state.remote!, names: [name]);
      say(Message('Tagged it $name and pushed that to ${state.remote}'));
    }, instead: (p) => step == null ? null : Message('Tagged it $name, but it isn\'t on ${state.remote}. ${p.message}', detail: p.detail, trouble: true));
  }

  /// Deletes a tag, and with [server] also there.
  Future<void> deleteTag(TagInfo t, {bool server = false}) => _run(server ? 'Deleting' : 'Deleting ${t.name}', () async {
    final gone = await session.deleteTag(name: t.name, id: t.id, server: server ? state.remote : null);
    await refresh();
    final trouble = gone.trouble, what = gone.names.join(' and ');
    say(
      _done(
        trouble == null ? 'Deleted $what' : 'Deleted $what. ${trouble.message}',
        () => undo(gone.undo),
        needs: Needs.nothing,
        what: 'Deleted $what',
        detail: trouble?.detail ?? '',
        trouble: trouble != null,
      ),
    );
  });

  Future<void> pushTags(List<String> names) => _run('Pushing', () async {
    final to = state.remote!;
    await session.pushTags(server: to, names: names);
    say(Message('Pushed ${names.length == 1 ? names.single : plural(names.length, 'tag')} to $to'));
  });

  Future<void> fetchTags() => _run('Fetching', () async {
    final from = state.remote!, before = state.tags;
    await session.fetchTags(server: from);
    await refresh();
    say(Message(state.tags > before ? 'Got ${plural(state.tags - before, 'tag')} from $from' : 'No new tags on $from'));
  });

  /// Asks the server which tags it has. False when there is no answer yet.
  Future<bool> compareTags() => _run('Asking ${state.remote} for its tags', () async {
    serverTags = {for (final t in await session.serverTags(server: state.remote!)) t.name: t.id};
  });

  // ---- the server ----

  int get ahead => here?.ahead ?? 0;
  int get behind => here?.behind ?? 0;

  /// The server only has older versions of commits you amended or rebased. Pulling would bring those back.
  bool get rewritten => here?.rewritten ?? false;

  /// The branch has a server to go to but isn't there yet.
  bool get unpublished => state.remote != null && here != null && here!.upstream == null && state.head != null;

  Future<void> sync() async {
    if (rewritten) return onReplace?.call();
    if (behind > 0) return pull();
    if (ahead > 0 || unpublished) return unawaited(push());
    return fetch();
  }

  Future<void> fetch() => _run('Fetching', () async {
    await session.fetch();
    fetchedAt = DateTime.now();
    await refresh();
    say(
      Message(
        behind > 0 ? '${plural(behind, 'new commit')} on ${here!.upstream}' : (state.remotes.length > 1 ? 'Fetched from ${plural(state.remotes.length, 'remote')}' : 'Nothing new on ${state.remote}'),
      ),
    );
  });

  /// When every server was last asked what is new.
  DateTime? fetchedAt;

  /// Why that didn't work the last time, when nobody asked for it.
  Problem? fetchTrouble;
  bool _quietly = false;

  /// Gets [more] older commits of each branch that the clone left on the server, or all there are.
  Future<void> getOlder([int more = 0]) => _run('Fetching', () async {
    final before = count;
    await session.older(more: more);
    await refresh();
    final came = count - before;
    say(Message(state.shallow ? 'Got ${plural(max(0, came), 'older commit')}' : 'The whole history is here now'));
  });

  /// How many older commits of each branch come at a time.
  static const someOlder = 500;

  /// A server turned us away. Asking again and again could lock you out, so that waits until you have talked to it yourself.
  bool get fetchWaits => switch (fetchTrouble) {
    Problem(kind: ProblemKind.signIn, :final ask) => ask == null || ask.wrong || ask.denied,
    _ => false,
  };

  /// Asks every server what is new without a word about it: what came in shows up in the river and on the button at the
  /// top. False when this wasn't the time for it.
  Future<bool> fetchQuietly() async {
    if (_quietly || _gone || busy != null || state.remotes.isEmpty || fetchWaits) return false;
    _quietly = true;
    try {
      await session.fetchQuietly();
      fetchedAt = DateTime.now();
      fetchTrouble = null;
    } on Problem catch (p) {
      // something you did came first
      if (p.kind == ProblemKind.stopped) return false;
      fetchTrouble = p;
    } finally {
      _quietly = false;
    }
    if (_gone) return true;
    // of several servers, some may have answered
    await refresh();
    _tell();
    return true;
  }

  // ---- the list of servers ----

  /// Goes up when an address may have changed.
  int remoteEdits = 0;

  /// Adds a server and gets its branches. Says what is wrong if it can't be added.
  Future<String?> addRemote(String name, String url) async {
    if (busy != null) return 'Merganser is still busy with something else. Try again in a moment.';
    final int step;
    try {
      step = await session.addRemote(name: name, url: url);
    } on Problem catch (p) {
      return p.message;
    }
    await refresh();
    Future<bool> back() => undo(step);
    unawaited(
      _run('Fetching', () async {
        await session.fetchRemote(name: name);
        await refresh();
        final n = (await session.remotes()).where((r) => r.name == name).firstOrNull?.branches ?? 0;
        say(_done(n == 0 ? 'Added $name, which has no branches yet' : 'Added $name with ${plural(n, 'branch')}', back, needs: Needs.nothing, what: 'Added the remote $name'));
      }, instead: (p) => _done('Added $name, but its branches aren\'t here yet. ${p.message}', back, needs: Needs.nothing, what: 'Added the remote $name', detail: p.detail, trouble: true)),
    );
    return null;
  }

  /// Gives a server another name or other addresses. Says what is wrong if that doesn't work.
  Future<String?> editRemote(RemoteInfo r, {required String name, required String url, required String pushUrl}) async {
    if (busy != null) return 'Merganser is still busy with something else. Try again in a moment.';
    final int step;
    try {
      step = await session.editRemote(name: r.name, to: name, url: url, pushUrl: pushUrl);
      remoteEdits++;
    } on Problem catch (p) {
      return p.message;
    }
    await refresh();
    say(_done(name == r.name ? 'Changed the address of $name' : '${r.name} is now $name', () => undo(step), needs: Needs.nothing));
    return null;
  }

  Future<void> removeRemote(String name) => _run('Removing $name', () async {
    final step = await session.removeRemote(name: name);
    await refresh();
    say(_done('Removed $name', () => undo(step), needs: Needs.nothing, what: 'Removed the remote $name'));
  });

  Future<bool> fetchRemote(String name) => _run('Fetching', () async {
    await session.fetchRemote(name: name);
    await refresh();
    say(Message('Fetched from $name'));
  });

  /// Fetches because something changed over there, and says what that was.
  Future<void> hear(String? remote, Message news) async {
    if (remote == null || busy != null) return say(news);
    await _run('Fetching', () async {
      await session.fetchRemote(name: remote);
      await refresh();
      say(news);
    }, instead: (_) => news);
  }

  /// Fetches, and forgets the branches that were deleted over there.
  Future<void> pruneRemote(String name) => _run('Fetching', () async {
    final gone = await session.pruneRemote(name: name), n = gone.names.length;
    await refresh();
    say(n == 0 ? Message('Nothing was deleted on $name') : _done('Forgot ${n > 2 ? plural(n, 'deleted branch') : gone.names.join(' and ')}', () => undo(gone.undo), needs: Needs.nothing));
  });

  /// Sends the current branch to a server of your choice.
  Future<void> pushTo(String name) => _run('Pushing', () async {
    final to = await session.pushTo(remote: name);
    await refresh();
    say(Message('Pushed to $to'));
  }, instead: (p) => p.kind != ProblemKind.behind ? null : Message('$name has commits on this branch that yours lacks, so nothing was pushed.', detail: p.detail, trouble: true));

  Future<bool> push() => _run('Pushing', () async {
    final to = await session.push();
    await refresh();
    say(Message('Pushed to $to'));
  }, instead: (p) => p.kind != ProblemKind.behind ? null : Message(p.message, detail: p.detail, action: 'Pull', onAction: pull, trouble: true));

  /// What the server would lose by [pushOver], or nothing when that can't be found out.
  Future<LostInfo?> lost() async {
    try {
      return await session.lost(look: _look);
    } on Problem catch (p) {
      _report(p);
      return null;
    }
  }

  /// Puts your branch in the place of the one on the server, while that one still ends at [tip].
  Future<void> pushOver(String tip) => _run('Pushing', () async {
    final to = await session.pushOver(tip: tip);
    await refresh();
    say(Message('Replaced $to with yours'));
  }, instead: (p) => p.kind != ProblemKind.stale ? null : Message(p.message, detail: p.detail, action: 'Fetch', onAction: fetch, trouble: true));

  Future<void> pull() async {
    if (_stuck()) return;
    await _run('Pulling', () async {
      final from = here?.upstream ?? state.remote ?? 'the server';
      await _joined(await session.pull(), done: 'Pulled from $from', nothing: 'Nothing new on $from', needs: Needs.place);
    });
  }

  // ---- merging ----

  ClashInfo? clash;

  /// A merge or something like it waits to be finished.
  bool get merging => clash != null;
  List<Decision> decisions = [];
  int spot = 0;

  /// These decisions are carried out, so they don't answer the questions of the next step.
  bool _finished = false;

  Decision? get decision => spot < decisions.length ? decisions[spot] : null;
  int get undecided => decisions.where((d) => !settled(d)).length;
  bool settled(Decision d) => d.side != null || ownOf(d) != null;

  Future<void> _readClash() async {
    final next = await session.clash();
    if (_gone) return;
    final before = {
      if (!_finished)
        for (final d in decisions) (d.file.path, d.file.stamp, d.spot): d,
    };
    if (_finished) _dropWritten();
    _finished = false;
    clash = next;
    decisions = [
      for (final f in next.files)
        for (var i = 0; i < f.spots; i++)
          Decision(f, i)
            ..side = before[(f.path, f.stamp, i)]?.side
            ..ours = before[(f.path, f.stamp, i)]?.ours
            ..theirs = before[(f.path, f.stamp, i)]?.theirs,
    ];
    _keepWritten(next);
    spot = min(spot, max(0, decisions.length - 1));
    unawaited(_askWho());
  }

  void _forgetClash() {
    _finished = false;
    _dropWritten();
    clash = null;
    decisions = [];
    spot = 0;
    if (place == Place.merge) place = Place.history;
  }

  // ---- writing into the merged file ----

  /// For each file, by its path and stamp, what you wrote into it, in order.
  final _written = <(String, int), List<Stretch>>{};

  /// What you are writing right now.
  Writing? writing;

  List<Stretch> writtenIn(ClashFileInfo f) => _written[(f.path, f.stamp)] ?? const [];

  /// What you wrote in the place of a decision.
  Stretch? ownOf(Decision d) => d.file.kind != DecisionKind.lines ? null : writtenIn(d.file).where((s) => s.part == d.part).firstOrNull;

  ((String, int), List<PlainPart>)? _plain;
  int _asks = 0;

  /// The lines you want to change are on their way, which takes a moment from a server.
  bool readingLines = false;

  /// The lines of a file as they really are. What is on screen has its tabs opened up.
  Future<List<PlainPart>?> _plainOf(ClashFileInfo f) async {
    final key = (f.path, f.stamp);
    if (_plain case (final k, final parts) when k == key) return parts;
    final ask = ++_asks;
    readingLines = true;
    _tell();
    try {
      final parts = await session.plainParts(path: f.path, stamp: f.stamp);
      if (_gone || ask != _asks || !(clash?.files.any((x) => (x.path, x.stamp) == key) ?? false)) return null;
      _plain = (key, parts);
      return parts;
    } on Problem catch (p) {
      if (ask == _asks) _report(p);
      return null;
    } finally {
      if (ask == _asks) {
        readingLines = false;
        _tell();
      }
    }
  }

  /// Opens the lines of a decision. It starts with the side that you picked, or with both.
  Future<void> writeDecision(Decision d) async {
    if (busy != null || d.file.kind != DecisionKind.lines) return;
    stopWriting();
    final parts = await _plainOf(d.file);
    if (parts == null || writing != null || busy != null) return;
    final p = parts[d.part];
    final lines = ownOf(d)?.lines ?? [if (d.side != Side.theirs) ...p.ours, if (d.side != Side.ours) ...p.theirs];
    writing = Writing(d.file, d.part, 0, 0, parts, spot: d.spot, lines: lines);
    final at = decisions.indexWhere((x) => x.file.path == d.file.path && x.spot == d.spot);
    if (at >= 0 && at != spot) return goToSpot(at, writing: true);
    _tell();
  }

  /// How many lines around the one you click are open for writing, too.
  static const _around = 10;

  /// Opens the lines around one that needed no decision, which is `line` of the original ones or a line of what you wrote.
  Future<void> writeAround(ClashFileInfo f, int part, int line, {Stretch? within}) async {
    if (busy != null) return;
    stopWriting();
    final parts = await _plainOf(f);
    if (parts == null || writing != null || busy != null) return;
    final text = parts[part].text, mine = writtenIn(f).where((s) => s.part == part).toList();
    var a = max(0, (within?.from ?? line) - _around), b = min(text.length, (within?.to ?? line + 1) + _around);
    // what you wrote before is never cut in two
    for (final s in [...mine, ...mine.reversed]) {
      if (s.from > b || s.to < a) continue;
      a = min(a, s.from);
      b = max(b, s.to);
    }
    final lines = <String>[];
    var at = a, caret = 0;
    void plain(int to) {
      if (within == null && line >= at && line < to) caret = lines.length + line - at;
      lines.addAll(text.getRange(at, to));
    }

    for (final s in mine) {
      if (s.from < a || s.to > b) continue;
      plain(s.from);
      // stopping may have joined it with others
      if (within != null && s.from <= within.from && s.to >= within.to) caret = lines.length + (s == within ? line : 0);
      lines.addAll(s.lines);
      at = s.to;
    }
    plain(b);
    writing = Writing(f, part, a, b, parts, lines: lines, caret: caret);
    _tell();
  }

  /// Says that the lines are fine as they are, also when you typed nothing.
  void doneWriting() => stopWriting(done: true);

  /// Closes what is open for writing. It counts from now on, unless you don't want to [keep] it. Without a change, a
  /// decision stays open unless you are [done] with it.
  void stopWriting({bool keep = true, bool done = false}) {
    final w = writing;
    if (w == null) return;
    writing = null;
    // the field still draws it once more
    WidgetsBinding.instance.addPostFrameCallback((_) => w.text.dispose());
    if (keep) _write(w, done: done);
    _tell();
  }

  void _write(Writing w, {required bool done}) {
    final key = (w.file.path, w.file.stamp), all = _written[key] ?? const <Stretch>[];
    if (w.spot case final spot?) {
      final d = decisions.where((d) => w.isFor(d.file) && d.spot == spot).firstOrNull;
      if (d == null) return;
      if (w.text.text == w.start) {
        // it began with both sides. What was settled stays as it was: a single blank line looks like no line in the field
        if (done && !settled(d)) d.side = Side.both;
        return;
      }
      final p = w.plain[w.part], now = w.lines;
      bool same(List<String> a) => a.length == now.length && a.indexed.every((x) => x.$2 == now[x.$1]);
      // what one of the buttons does as well needs no words
      final side = same(p.ours) ? Side.ours : (same(p.theirs) ? Side.theirs : (same([...p.ours, ...p.theirs]) ? Side.both : null));
      d.side = side;
      _setWritten(key, [
        for (final s in all)
          if (s.part != w.part) s,
        if (side == null) Stretch(w.file.path, w.part, 0, 0, now),
      ]);
    } else if (w.text.text != w.start) {
      _setWritten(key, [
        for (final s in all)
          if (s.part != w.part || s.to < w.from || s.from > w.to) s,
        ?w.stretch(),
      ]);
    }
  }

  void _setWritten((String, int) key, List<Stretch> all) {
    all.sort((a, b) => a.part != b.part ? a.part.compareTo(b.part) : a.from.compareTo(b.from));
    all.isEmpty ? _written.remove(key) : _written[key] = all;
  }

  void _dropWritten() {
    final w = writing;
    writing = null;
    if (w != null) WidgetsBinding.instance.addPostFrameCallback((_) => w.text.dispose());
    _written.clear();
    _plain = null;
  }

  /// Someone may have changed or settled files elsewhere, and what you wrote doesn't fit those any more.
  void _keepWritten(ClashInfo now) {
    final there = {for (final f in now.files) (f.path, f.stamp)};
    final gone = [
      for (final k in {..._written.keys, if (writing case final w?) (w.file.path, w.file.stamp)})
        if (!there.contains(k)) k,
    ];
    if (gone.isEmpty) return;
    final text = _allWritten(gone);
    for (final k in gone) {
      _written.remove(k);
    }
    if (writing case final w? when gone.contains((w.file.path, w.file.stamp))) stopWriting(keep: false);
    if (text == null) return;
    say(
      Message(
        '${gone.length == 1 ? baseName(gone.first.$1) : '${gone.length} files'} changed elsewhere, so what you wrote there doesn\'t fit any more',
        action: 'Copy it',
        onAction: () => _copyWritten(text),
      ),
    );
  }

  /// You wrote lines in a merge that isn't finished, and they are nowhere but here.
  bool get wrote => _written.isNotEmpty || (writing != null && writing!.text.text != writing!.start);

  /// Everything you wrote into these files, or nothing if that is so.
  String? _allWritten(Iterable<(String, int)> keys) {
    final w = writing;
    final all = [
      for (final k in keys) ...[
        for (final s in _written[k] ?? const <Stretch>[])
          if (w == null || k != (w.file.path, w.file.stamp) || s.part != w.part || s.to < w.from || s.from > w.to) s.lines.join('\n'),
        if (w != null && k == (w.file.path, w.file.stamp) && w.text.text != w.start) w.text.text,
      ],
    ].where((t) => t.trim().isNotEmpty);
    return all.isEmpty ? null : all.join('\n\n');
  }

  void _copyWritten(String text) {
    Clipboard.setData(ClipboardData(text: text));
    say(const Message('Copied what you wrote'));
  }

  void goToSpot(int n, {bool writing = false}) {
    if (!writing) stopWriting();
    spot = n;
    _tell();
    unawaited(_askWho());
  }

  /// Finds out who wrote the two sides of the decision on screen.
  Future<void> _askWho() async {
    final d = decision;
    if (d == null || d.ours != null || d.theirs != null) return;
    try {
      Future<WhoSaid?> ask(bool theirs) => session.whoSaid(look: _look, path: d.file.path, spot: d.spot, theirs: theirs);
      final (ours, theirs) = await (ask(false), ask(true)).wait;
      d.ours = ours;
      d.theirs = theirs;
      _tell();
    } on ParallelWaitError {
      // the card shows the code all the same
    }
  }

  void decide(Side side) {
    stopWriting();
    final d = decision;
    if (d == null) return;
    final own = ownOf(d), key = (d.file.path, d.file.stamp);
    d.side = side;
    if (own != null) {
      _setWritten(key, [...writtenIn(d.file)]..remove(own));
      void back() {
        final now = decisions.where((x) => (x.file.path, x.file.stamp) == key && x.spot == d.spot).firstOrNull;
        if (now == null || ownOf(now) != null) return;
        stopWriting();
        now.side = null;
        _setWritten(key, [...writtenIn(now.file), own]);
        _tell();
      }

      say(Message('This side is in the place of what you wrote', action: 'Undo', onAction: back));
    }
    _tell();
  }

  void nextDecision() {
    final open = decisions.indexWhere((d) => !settled(d), spot + 1);
    goToSpot(open >= 0 ? open : max(0, decisions.indexWhere((d) => !settled(d))));
  }

  /// The one before or after this one, around the ends.
  void stepSpot(int by) {
    if (decisions.length > 1) goToSpot((spot + by) % decisions.length);
  }

  /// What the large button does: done with writing, the next decision that is open, or the end of it.
  void goOn() {
    if (busy != null) return;
    if (writing != null) return doneWriting();
    if (undecided == 0) {
      unawaited(finish());
    } else if (decision case final d? when settled(d)) {
      nextDecision();
    }
  }

  Future<void> finish() async {
    stopWriting();
    if (undecided > 0) return;
    final c = clash!, word = underwayWord(state.underway);
    await _run('Finishing the $word', () async {
      final how = await session.finish(
        decided: [
          for (final f in c.files)
            if (f.spots > 0)
              Decided(
                path: f.path,
                sides: [
                  for (final d in decisions)
                    if (d.file.path == f.path) d.side ?? Side.ours,
                ],
                written: [for (final s in writtenIn(f)) Written(piece: s.part, from: s.from, to: s.to, lines: s.lines)],
                stamp: f.stamp,
              ),
        ],
      );
      final done = switch (state.underway) {
        Underway.merge => 'Merged ${c.theirs} into ${c.ours}',
        Underway.cherryPick => 'Cherry-picked ${c.theirs} onto ${c.ours}',
        Underway.squash => 'Merged ${c.theirs} into ${c.ours} as one commit',
        Underway.revert => 'Reverted ${c.theirs}',
        Underway.rebase => 'Moved ${c.theirs} onto ${c.ours}',
        Underway.cleanUp => 'Cleaned up your commits',
        _ => 'All settled',
      };
      _finished = true;
      await _joined(how, done: done, nothing: 'The $word is done, and nothing changed');
    });
  }

  /// Puts a file that was settled elsewhere back to how git left it.
  Future<void> restartFile(String path) => _run('Starting over with ${baseName(path)}', () async {
    await session.restartFile(path: path);
    await refresh();
    final first = decisions.indexWhere((d) => d.file.path == path);
    if (first >= 0) goToSpot(first);
  });

  Future<void> cancelMerge() async {
    final word = underwayWord(state.underway), wrote = _allWritten({..._written.keys, if (writing case final w?) (w.file.path, w.file.stamp)});
    await _run('Cancelling the $word', () async {
      await session.cancel();
      place = Place.history;
      await refresh();
      say(Message('Cancelled the $word, everything is as it was', action: wrote == null ? null : 'Copy what you wrote', onAction: wrote == null ? null : () => _copyWritten(wrote)));
    });
  }

  // ---- running things ----

  /// What the app is doing for you right now.
  String? busy;

  /// Work with a server, which the button at the top shows, with how far it is.
  bool get talking => const {'Pushing', 'Fetching', 'Pulling', 'Deleting', 'Downloading', 'Updating'}.contains(busy);

  /// You asked for another look.
  bool looking = false;

  Future<void> lookAgain() async {
    looking = true;
    _tell();
    await refresh();
    looking = false;
    _tell();
  }

  double get progress => session.progress();

  bool _stuck() {
    if (hunt != null) {
      say(Message('You\'re still looking for what broke', action: goHome, onAction: stopHunt));
      return true;
    }
    if (!merging) return false;
    say(Message('Finish or cancel the ${underwayWord(state.underway)} first', action: 'Show it', onAction: () => goTo(Place.merge)));
    return true;
  }

  /// Counts what was done.
  int _works = 0;

  /// What follows once the work under way is done.
  VoidCallback? _afterwards;

  Future<bool> _run(String word, Future<void> Function() work, {Message? Function(Problem)? instead, bool settled = true}) async {
    if (busy != null) return false;
    busy = word;
    _works++;
    _tell();
    try {
      // what this works with may still be about the branch you came from
      if (settled) await _settling;
      if (_gone) return false;
      await work();
      if (const {'Fetching', 'Pulling', 'Pushing'}.contains(word)) fetchTrouble = null;
      return true;
    } on Problem catch (p) {
      if (_gone || p.kind == ProblemKind.stopped) return false;
      void again() => unawaited(_run(word, work, instead: instead, settled: settled));
      if (p.kind == ProblemKind.noIdentity && onNoIdentity != null) {
        onNoIdentity!(again);
      } else if (!(onSignIn?.call(p, again) ?? false)) {
        say(instead?.call(p) ?? await _about(p));
      }
      unawaited(refresh());
      return false;
    } finally {
      busy = null;
      _tell();
      final next = _afterwards;
      _afterwards = null;
      if (!_gone) next?.call();
    }
  }

  // ---- taking things back ----

  /// More steps than this aren't kept.
  static const _mostSteps = 50;

  /// What can be taken back since this repository was opened, the newest first.
  final steps = <Step>[];

  /// Says what was done, with a button that takes it back. Unless [needs] is haste, that can be done later, too.
  Message _done(String text, Future<bool> Function() back, {Needs needs = Needs.unpushed, String? what, String? head, String detail = '', bool trouble = false}) {
    final step = Step(what ?? text, back, needs, branch: state.branch, head: head ?? state.head, pushed: head == null && here?.upstream != null && ahead == 0);
    if (needs != Needs.haste) {
      steps.insert(0, step);
      if (steps.length > _mostSteps) steps.removeLast();
    }
    return Message(text, detail: detail, trouble: trouble, action: 'Undo', onAction: () => unawaited(takeBack(step)), step: step);
  }

  /// Why a step can't be taken back as things are, or nothing when it can.
  String? held(Step s) {
    if (s.needs == Needs.nothing) return null;
    if (state.branch != s.branch) return s.branch == null ? 'You weren\'t on a branch then' : 'You were on ${s.branch} then';
    if (state.head != s.head) return 'There are other commits since';
    if (s.needs == Needs.unpushed && !s.pushed && here?.upstream != null && ahead == 0) return 'It is on ${here!.upstream} by now';
    return null;
  }

  /// Takes a step back, unless too much has changed since. With [tell], says so when it worked.
  Future<void> takeBack(Step s, {bool tell = false}) async {
    // where you are may still be on its way
    await _settling;
    if (_gone || busy != null) return;
    if (held(s) case final why?) return say(Message('That can\'t be undone here. $why.', trouble: true));
    if (!await s._back()) return;
    steps.remove(s);
    if (tell) say(Message('Undone: ${s.what}'));
    _tell();
  }

  Future<bool> undo(int step, {FutureOr<void> Function()? after}) => _run('Undoing it', () async {
    await session.undo(step: step);
    remoteEdits++;
    // a look that began before this still tells how it was
    await _looking;
    await after?.call();
    selected = null;
    await refresh();
  });
}

/// A branch's name without the server it is on, unless another branch has that name, too.
String shortName(BranchInfo b) => b.short;

String underwayWord(Underway? u) => switch (u) {
  Underway.merge => 'merge',
  Underway.cherryPick => 'cherry-pick',
  Underway.squash => 'merge',
  Underway.revert => 'revert',
  Underway.rebase => 'rebase',
  Underway.cleanUp => 'clean-up',
  Underway.bisect => 'search',
  _ => 'work',
};
