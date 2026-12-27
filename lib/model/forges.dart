import 'dart:async';

import '../engine/api/library.dart' as engine show signOut;
import '../engine/api/types.dart';
import 'desk.dart';
import 'forge.dart';
import 'settings.dart';

/// Who you are on a server. This is only ever in memory.
class Account {
  const Account(this.kind, this.token, this.name, {required this.git});
  final ForgeKind kind;
  final String token, name;

  /// Git may use it, too, to fetch and push.
  final bool git;
}

/// A server that a remote points to, of which nobody said yet whether it is GitHub or GitLab.
typedef Unknown = ({String server, String path});

class _Known {
  Checks? checks;
  DateTime at = DateTime(0);

  /// How often there was nothing in a row.
  int empty = 0;
}

/// GitHub and GitLab, as far as they have to do with the open repository.
class Forges {
  Forges(this.settings, {required this.tell, required this.say});
  final Settings settings;
  final void Function() tell;
  final void Function(Message) say;

  /// Shows what was tried with a commit; set by the window.
  void Function(String commit)? onChecks;

  /// By server.
  final accounts = <String, Account>{};

  static const usual = {'https://github.com': ForgeKind.gitHub, 'https://gitlab.com': ForgeKind.gitLab};

  ForgeKind? kindOf(String server) => usual[server] ?? ForgeKind.values.where((k) => k.name == settings.forges[server]).firstOrNull;

  Access access(ForgeKind kind, String server) => Access(kind, server, token: accounts[server]?.token);
  Access to(Project p) => access(p.kind, p.server);

  // ---- the open repository ----

  Desk? _desk;
  String _readFor = '';
  RemoteInfo? _aRemote;

  /// Where the open repository is on such servers, with the project it was forked from first.
  List<Project> places = const [];
  Unknown? unknown;

  /// The one whose pull requests and issues are meant.
  Project? get home => places.firstOrNull;

  bool _gone = false;

  void dispose() {
    _gone = true;
    _soon?.cancel();
  }

  /// Hears about everything that happens to the open repository.
  void follow(Desk? d) {
    if (_gone) return;
    if (!identical(d, _desk)) {
      _desk = d;
      _readFor = '';
      places = const [];
      unknown = null;
      _known.clear();
      _refused = null;
    }
    if (d == null) return;
    final now = '${d.remoteEdits} ${d.state.remotes.join('\n')}';
    if (now != _readFor) {
      _readFor = now;
      unawaited(_readPlaces(d));
    }
    _wake();
  }

  Future<void> _readPlaces(Desk d) async {
    final List<RemoteInfo> all;
    try {
      all = d.state.remotes.isEmpty ? const [] : await d.session.remotes();
    } on Problem catch (_) {
      return;
    }
    if (_gone || !identical(d, _desk)) return;
    _aRemote = all.firstOrNull;
    final found = <Project>[];
    unknown = null;
    for (final r in all) {
      final it = readAddress(r.url);
      if (it == null) continue;
      final server = it.web ?? settings.forges.keys.where((s) => Uri.tryParse(s)?.host == it.host).firstOrNull ?? 'https://${it.host}', kind = kindOf(server);
      if (kind == null) {
        unknown ??= (server: server, path: it.path);
      } else if (!found.any((p) => p.same(Project(kind, server, it.path)))) {
        found.add(Project(kind, server, it.path, remote: r.name));
      }
    }
    // what a fork came from is where its pull requests go
    places = [...found.where((p) => p.remote == 'upstream'), ...found.where((p) => p.remote != 'upstream')];
    _parents.clear();
    tell();
    _wake();
  }

  /// Tells what runs on a server of your own.
  void name(String server, ForgeKind kind) {
    settings
      ..forges[server] = kind.name
      ..save();
    if (_desk case final d?) unawaited(_readPlaces(d));
  }

  final _parents = <String>{};

  /// What a repository is like over there. The project it was forked from joins the [places], in front.
  Future<About> about(Project p) async {
    final it = await aboutPlace(to(p), p.path);
    final up = it.parent == null ? null : Project(p.kind, p.server, it.parent!);
    if (up != null && !_gone && places.contains(p) && !places.any(up.same) && _parents.add(up.path)) {
      places = [up, ...places];
      tell();
    }
    return it;
  }

  /// Where git gets things from this place: the remote, or an address like that of the others.
  String source(Project p) {
    if (p.remote case final r?) return r;
    final like = _aRemote?.url ?? '';
    if (like.startsWith('http') || like.isEmpty) return '${p.web}.git';
    return 'git@${Uri.parse(p.server).host}:${p.path}.git';
  }

  // ---- signing in ----

  /// Checks a token and remembers it until the app closes. Returns what is wrong with it.
  Future<String?> signIn(ForgeKind kind, String server, String token, {required bool git}) async {
    final String name;
    try {
      name = await whoAmI(Access(kind, server, token: token));
    } on ForgeTrouble catch (t) {
      return t.message;
    }
    if (_gone) return null;
    if (name.isEmpty) return 'That doesn\'t seem to be ${kind.title}.';
    accounts[server] = Account(kind, token, name, git: git);
    _refused = null;
    if (kindOf(server) == null) this.name(server, kind);
    tell();
    _wake();
    return null;
  }

  void signOut(String server) {
    accounts.remove(server);
    // git may have got the same token
    engine.signOut(server: server);
    _known.clear();
    tell();
  }

  /// Git was given a password. When that is a token of a server we know, there is no need to ask for it twice.
  Future<void> adopt(String server, String token) async {
    final kind = kindOf(server);
    if (kind == null || accounts.containsKey(server)) return;
    await signIn(kind, server, token, git: true);
  }

  // ---- what was tried with commits ----

  final _known = <String, _Known>{};
  Timer? _soon;
  bool _asking = false;

  /// Until when nothing is asked, and why the server turned us away.
  DateTime _rest = DateTime(0);
  ForgeTrouble? _refused;

  Checks? checks(String? commit) => _known[commit]?.checks;

  /// What was tried with the newest commit of a branch, when the server has that commit.
  Checks? checksOn(BranchInfo b) => _onServer(b) ? checks(b.id) : null;

  static bool _onServer(BranchInfo b) => b.remoteOnly || (b.upstream != null && b.ahead == 0 && !b.rewritten);

  /// Looks in a moment, so that running through a list of commits doesn't ask about each of them.
  void _wake() {
    if (_gone || home == null || settings.fetchEvery == 0 || (_soon?.isActive ?? false)) return;
    _soon = Timer(const Duration(milliseconds: 500), () => unawaited(look()));
  }

  bool _due(String commit, {required bool here, required bool signed}) {
    final k = _known[commit];
    if (k == null) return true;
    final wait = switch (k.checks?.state) {
      CheckState.running => signed ? const Duration(seconds: 30) : const Duration(minutes: 5),
      // right after a push it takes a moment until something starts
      null => Duration(seconds: k.empty > 5 ? 1800 : 45 << k.empty),
      _ => here ? const Duration(minutes: 10) : const Duration(hours: 1),
    };
    return DateTime.now().difference(k.at) >= wait;
  }

  /// Asks about the commits on screen that are due. Without an account the servers allow little, so then it is only
  /// the branch you are on.
  Future<void> look() async {
    final d = _desk, p = home;
    if (d == null || p == null || _asking || _gone || !d.focused || settings.fetchEvery == 0 || _refused != null || DateTime.now().isBefore(_rest)) return;
    final signed = accounts.containsKey(p.server), here = d.here;
    final wanted = <String>{
      if (here != null && _onServer(here)) here.id,
      if (signed) ...[
        if (d.info case final c? when !d.settling && !d.state.loose.contains(c.id)) c.id,
        ...d.state.branches.where((b) => !b.hidden && !b.remoteOnly && _onServer(b)).take(12).map((b) => b.id),
      ],
    }.where((c) => _due(c, here: c == here?.id, signed: signed)).take(6).toList();
    if (wanted.isEmpty) return;
    _asking = true;
    try {
      for (final c in wanted) {
        final before = checks(c)?.state;
        final now = await read(c);
        if (_gone || !identical(d, _desk)) return;
        if (before == CheckState.running && now.state == CheckState.failed && c == d.here?.id) {
          say(Message('${now.words} on ${d.hereName}', action: 'Show them', onAction: () => onChecks?.call(c), trouble: true));
        }
      }
    } on ForgeTrouble catch (t) {
      // nobody asked, so nobody has to hear about it
      if (t.kind == ForgeProblem.limited) {
        _rest = t.until ?? DateTime.now().add(const Duration(minutes: 5));
      } else if (t.kind == ForgeProblem.offline || t.kind == ForgeProblem.other) {
        _rest = DateTime.now().add(const Duration(minutes: 2));
      } else {
        _refused = t;
      }
    } finally {
      _asking = false;
    }
    if (!_gone && identical(d, _desk)) _wake();
  }

  /// Asks what was tried with a commit, in every place that may know.
  Future<Checks> read(String commit) async {
    final d = _desk;
    var found = Checks(const []);
    ForgeTrouble? trouble;
    for (final p in places.take(3)) {
      try {
        found = await checksOf(to(p), p.path, commit);
      } on ForgeTrouble catch (t) {
        trouble = t;
      }
      if (found.all.isNotEmpty) break;
    }
    if (found.all.isEmpty && trouble != null) throw trouble;
    if (!_gone && identical(d, _desk)) {
      final k = _known[commit] ??= _Known();
      k
        ..checks = found
        ..empty = found.all.isEmpty ? k.empty + 1 : 0
        ..at = DateTime.now();
      tell();
    }
    return found;
  }
}
