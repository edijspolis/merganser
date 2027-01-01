import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/library.dart';
import '../engine/api/types.dart';
import '../look/zoom.dart';
import 'claude.dart';
import 'desk.dart';
import 'forge.dart';
import 'forges.dart';
import 'names.dart';
import 'notes.dart';
import 'opener.dart';
import 'own.dart';
import 'settings.dart';
import 'updates.dart';
import 'words.dart';

enum Screen { history, changes, merge, repositories }

/// Something the app has to know before it can go on, asked in a small dialog.
class Question {
  const Question({
    required this.title,
    this.note = '',
    required this.fields,
    this.secret = false,
    this.long = false,
    this.check,
    this.checked = true,
    required this.button,
    this.other,
    required this.onDone,
  });
  final String title, note, button;

  /// What each field is called and what is in it already.
  final List<(String, String)> fields;

  /// Nobody may read along in the last field.
  final bool secret;

  /// The last field takes several lines.
  final bool long;

  /// The text of a box to tick, if there is one.
  final String? check;

  /// Whether that box is ticked to begin with.
  final bool checked;

  /// Another answer, next to the button.
  final (String, VoidCallback)? other;

  /// Does it, and returns what is wrong if that didn't work.
  final Future<String?> Function(List<String> answers, bool checked) onDone;
}

/// A repository that stays open next to others. Those from last time are only read once you go there.
class RepoTab {
  RepoTab(this.path);
  final String path;
  Desk? desk;

  String get name => desk?.name ?? baseName(path);
}

/// The app around the open repository: the ones it knows, what it says, and what is on screen.
class Shell extends ChangeNotifier {
  Shell(this.settings, {this.watch = true}) {
    settings.servers.forEach((host, on) => useServer(host: host, on_: on));
    tabs.addAll([for (final t in settings.tabs) RepoTab(t)]);
    unawaited(peekAll());
    if (watch) {
      _rounds = Timer.periodic(const Duration(seconds: 15), (_) {
        unawaited(fetchIfDue());
        unawaited(forges.look());
        unawaited(updates.lookIfDue());
        unawaited(updates.lookAround());
      });
    }
  }

  final Settings settings;

  /// The other programs that open files.
  late final opener = Opener(settings);

  /// How we hear of requests to Claude Code.
  Claude claude = Claude();

  /// GitHub, GitLab and your accounts there.
  late final forges = Forges(settings, tell: _tell, say: say);

  /// Your names, and which one each repository gets.
  late final names = Names(settings, tell: _tell, say: say, all: () => tabs.map((t) => t.desk).nonNulls);

  /// New versions of this program.
  late final updates = Updates(settings, opener, tell: _tell);

  /// Whether to keep looking for changes made by other programs.
  final bool watch;

  /// The one on screen, or the last one that was.
  Desk? desk;
  bool _library = true, _gone = false;

  Screen get screen => _library || desk == null
      ? Screen.repositories
      : switch (desk!.place) {
          Place.history => Screen.history,
          Place.changes => Screen.changes,
          Place.merge => Screen.merge,
        };

  bool _large = false;

  /// Whether the details of a commit or a changed file take the whole window.
  bool get large => _large && (screen == Screen.history || screen == Screen.changes);

  /// Whether there are such details on screen.
  bool get canEnlarge => switch (screen) {
    Screen.history => desk!.info != null,
    Screen.changes => desk!.opened != null,
    _ => false,
  };

  /// Gives them the whole window, or their own side of it.
  void enlarge(bool on) {
    if (on == _large) return;
    _large = on;
    _tell();
  }

  void setLight(Light light) {
    settings
      ..light = light
      ..save();
    _tell();
  }

  /// Makes everything in the window larger or smaller, in percent.
  void showTextSize(int percent) {
    settings
      ..textSize = percent
      ..save();
    ZoomBinding.it?.wanted = percent / 100;
    _tell();
  }

  /// The next larger or smaller size.
  void stepText(int by) {
    const all = Settings.textSizes;
    showTextSize(all[(all.indexOf(settings.textSize) + by).clamp(0, all.length - 1)]);
  }

  /// What the list was like before it was in folders.
  FileRows _flat = FileRows.roomy;

  /// Lists files in their folders, or the way it was before.
  void showFolders(bool on) => showRows(on ? FileRows.folders : _flat);

  /// Chooses how changed files are listed.
  void showRows(FileRows rows) {
    if (settings.rows != FileRows.folders) _flat = settings.rows;
    settings
      ..rows = rows
      ..save();
    _tell();
  }

  /// Chooses how diffs are shown, everywhere and from now on.
  void showDiffs({bool? sideBySide, bool? ignoreSpaces}) {
    settings
      ..sideBySide = sideBySide ?? settings.sideBySide
      ..ignoreSpaces = ignoreSpaces ?? settings.ignoreSpaces
      ..save();
    if (ignoreSpaces != null) {
      for (final t in tabs) {
        unawaited(t.desk?.ignoreSpaces(ignoreSpaces));
      }
    }
    _tell();
  }

  void _tell() {
    if (!_gone) notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    _fade?.cancel();
    _clock?.cancel();
    _rounds?.cancel();
    settings.saveNow();
    forges.dispose();
    names.dispose();
    updates.dispose();
    for (final r in runs) {
      r.dispose();
    }
    for (final t in tabs) {
      t.desk?.dispose();
    }
    _clearHanded(all: true);
    url.dispose();
    super.dispose();
  }

  void showLibrary() {
    _library = true;
    _large = false;
    _tell();
    unawaited(peekAll());
  }

  void goTo(Place place) {
    _library = false;
    if (place == Place.merge) _large = false;
    desk?.goTo(place);
    _tell();
  }

  bool _front = true;

  /// The window came to the front or went to the back.
  void focus(bool on) {
    _front = on;
    desk?.focused = on;
    if (!on) return;
    unawaited(updates.lookAround());
    unawaited(desk?.refresh());
    unawaited(forges.look());
    if (screen == Screen.repositories) unawaited(peekAll());
  }

  /// Starts the version of Merganser that was installed meanwhile. Messages you began to write are kept like when you
  /// close the window.
  Future<void> restart() async {
    final open = {?desk, for (final t in tabs) ?t.desk};
    if (open.where((d) => d.busy != null).firstOrNull case final d?) return say(Message('Wait until ${d.name} is done with this: ${d.busy}'));
    if (!await mayLeave(restart: true)) return;
    try {
      await updates.restart();
    } on ProcessException catch (e) {
      say(Message('It didn\'t start. ${e.message}', trouble: true));
    }
  }

  bool _leaving = false;

  /// Asks before the app closes when that would lose something. A second try while the question is open changes nothing.
  Future<bool> mayLeave({bool restart = false}) async {
    if (_leaving) return false;
    final wrote = [
      for (final d in {?desk, for (final t in tabs) ?t.desk})
        if (d.wrote) d.name,
    ];
    final going = [
      for (final r in runs)
        if (r.running) r.name,
    ];
    if ((wrote.isEmpty && going.isEmpty) || ask == null) return true;
    _leaving = true;
    var sure = false;
    try {
      await ask!(
        Question(
          title: restart ? 'Restart Merganser?' : 'Close Merganser?',
          note: [
            if (wrote.isNotEmpty) 'You wrote lines in the merge of ${listed(wrote)}. They are lost if you leave before you finish it.',
            if (going.isNotEmpty) '${listed(going)} ${going.length == 1 ? 'is' : 'are'} still running, and may stop halfway.',
          ].join('\n\n'),
          fields: const [],
          button: restart ? 'Restart anyway' : 'Close anyway',
          onDone: (_, _) async {
            sure = true;
            return null;
          },
        ),
      );
    } finally {
      _leaving = false;
    }
    return sure && !_gone;
  }

  // ---- fetching by itself ----

  Timer? _rounds;

  /// When each repository was last fetched, by itself or by you.
  final _fetched = <String, DateTime>{};

  /// Fetches the open repository if it is time to.
  Future<void> fetchIfDue() async {
    final d = desk, every = settings.fetchEvery, now = DateTime.now();
    if (d == null || every == 0) return;
    for (final last in [_fetched[d.path], d.fetchedAt]) {
      // a clock that was set back doesn't keep anyone waiting
      if (last != null && !last.isAfter(now) && now.difference(last).inMinutes < every) return;
    }
    if (await d.fetchQuietly()) _fetched[d.path] = now;
  }

  void setFetchEvery(int minutes) {
    settings
      ..fetchEvery = minutes
      ..save();
    _tell();
  }

  // ---- what is going on ----

  /// What nothing else on screen tells about.
  String? _waiting;

  Future<T> _wait<T>(String text, Future<T> work) async {
    _waiting = text;
    _tell();
    try {
      return await work;
    } finally {
      if (_waiting == text) _waiting = null;
      _tell();
    }
  }

  /// What the app is busy with, for the corner of the window. Views with a sign of their own aren't in here.
  String? get doing {
    if (opening case final path?) return 'Opening ${baseName(path)}';
    if (_waiting != null) return _waiting;
    if (making) return 'Making the sample repository';
    final d = desk, water = screen == Screen.repositories;
    if (d != null && d.busy != null && (!d.talking || screen == Screen.merge || water)) return d.busy;
    if (cloning != null && !water) return 'Cloning ${cloneName(url: url.text.trim()) ?? ''}';
    return null;
  }

  // ---- messages ----

  Message? message;

  /// Counts the messages, so that the same words twice are two messages.
  int said = 0;
  Timer? _fade;

  void say(Message m) {
    if (_gone) return;
    message = m;
    said++;
    hold(false);
    _tell();
  }

  void hush() {
    _fade?.cancel();
    message = null;
    _tell();
  }

  /// A message stays for as long as the mouse is on it.
  void hold(bool on) {
    _fade?.cancel();
    final m = message;
    if (on || m == null) return;
    _fade = Timer(Duration(seconds: m.trouble ? 20 : (m.action == null ? 7 : 9)), hush);
  }

  // ---- questions ----

  /// Shows a commit in the history; set by the window.
  void Function(String id)? showCommit;

  /// Shows two versions next to each other, and asks for the first one if there is none; set by the window.
  void Function(Version? from, Version to)? compare;

  /// Shows everything another folder has that isn't here; set by the window.
  void Function(TreeInfo tree)? reviewTree;

  /// Opens the form that filters the history.
  VoidCallback? filterForm;

  /// Shows a dialog; set by the window.
  Future<void> Function(Question)? ask;

  /// Asks for a name and an email address, then goes on with what needed them.
  void askWho(VoidCallback again) => ask?.call(
    Question(
      title: 'Who is committing?',
      note: 'Git writes a name and an email address into every commit. It doesn\'t have yours yet.',
      fields: const [('Name', ''), ('Email', '')],
      check: 'Use this for all my repositories',
      button: 'Save',
      onDone: (answers, everywhere) async {
        final [name, email] = answers;
        if (name.trim().isEmpty) return 'Write your name first.';
        if (!email.contains('@')) return 'That doesn\'t look like an email address.';
        try {
          await desk!.session.setIdentity(name: name.trim(), email: email.trim(), everywhere: everywhere);
          unawaited(names.settle(desk!));
        } on Problem catch (p) {
          return p.message;
        }
        again();
        return null;
      },
    ),
  );

  /// Asks for the name and email address git usually writes into commits.
  void askIdentity(Identity now, VoidCallback then) => ask?.call(
    Question(
      title: 'Your name and email',
      note: 'Git writes them into every commit you make from now on. Commits you made before stay as they are.',
      fields: [('Name', now.name), ('Email', now.email)],
      button: 'Save',
      onDone: (answers, _) async {
        final [name, email] = answers.map((a) => a.trim()).toList();
        if (name.isEmpty) return 'Write your name first.';
        if (!email.contains('@')) return 'That doesn\'t look like an email address.';
        try {
          await setGitIdentity(name: name, email: email);
          unawaited(names.settleAll());
        } on Problem catch (p) {
          return p.message;
        }
        then();
        return null;
      },
    ),
  );

  /// Asks for a username and password for a server, then goes on with what needed them.
  /// [on] is the computer git runs on, if it isn't this one.
  void askSignIn(SignInAsk who, VoidCallback again, {String? on}) {
    final host = who.server.substring(who.server.indexOf('://') + 3);
    ask?.call(
      Question(
        title: 'Sign in to $host',
        note: [
          if (who.wrong) 'The server didn\'t accept that username and password.',
          if (host == 'github.com')
            'GitHub wants a personal access token here, not the password of your account. You can make one on its website, under Settings, Developer settings.'
          else if (who.wrong)
            'Some servers want an access token in place of your password.',
          if (who.server.startsWith('http://')) 'The connection isn\'t encrypted, so others on the network could read your password.',
          if (on != null) 'Git runs on $on, so that is where Merganser sends it.',
          if (!who.canKeep) 'Merganser forgets it when you close it.',
        ].join('\n\n'),
        fields: [('Username', who.user), (host == 'github.com' ? 'Personal access token' : 'Password', '')],
        secret: true,
        check: who.canKeep ? 'Let git${on == null ? '' : ' on $on'} remember it' : null,
        button: 'Sign in',
        onDone: (answers, keep) async {
          final [user, password] = answers;
          if (user.trim().isEmpty) return 'Write your username first.';
          if (password.isEmpty) return host == 'github.com' ? 'Paste your token first.' : 'Write your password first.';
          try {
            signIn(server: who.server, user: user.trim(), password: password, keep: who.canKeep && keep);
          } on Problem catch (p) {
            return p.message;
          }
          again();
          unawaited(forges.adopt(who.server, password));
          return null;
        },
      ),
    );
  }

  /// Asks for a token, and goes on once it works.
  void askToken(ForgeKind kind, {String? server, VoidCallback? then}) {
    final own = server == null, name = server == null ? 'your own ${kind.title}' : server.substring(server.indexOf('://') + 3);
    ask?.call(
      Question(
        title: 'Sign in to $name',
        note: [
          switch (kind) {
            ForgeKind.gitHub => 'Merganser needs a personal access token. You make one on the website, under Settings, Developer settings. A classic one needs the scope "repo". A fine-grained one needs these permissions: Contents, Pull requests, Issues, Actions and Commit statuses.',
            ForgeKind.gitLab => 'Merganser needs a personal access token with the scope "api". You make one on the website, under Preferences, Access tokens.',
          },
          if (server?.startsWith('http://') ?? false) 'The connection isn\'t encrypted, so others on the network could read your token.',
          'Merganser forgets it when you close it.',
        ].join('\n\n'),
        fields: [if (own) ('Address', 'https://'), const ('Personal access token', '')],
        secret: true,
        check: 'Use it to fetch and push over https, too',
        button: 'Sign in',
        onDone: (answers, git) async {
          final token = answers.last.trim(), typed = own ? Uri.tryParse(answers.first.trim()) : null;
          if (own && (typed == null || !isWebLink('$typed'))) return 'Write the address of the server first, such as https://git.example.com.';
          if (token.isEmpty) return 'Paste your token first.';
          if (token.contains(RegExp(r'\s'))) return 'That doesn\'t look like a token.';
          final to = server ?? typed!.origin, wrong = await forges.signIn(kind, to, token, git: git);
          if (wrong != null) return wrong;
          try {
            if (git) signIn(server: to, user: forges.accounts[to]?.name ?? 'git', password: token, keep: false);
          } on Problem catch (p) {
            return p.message;
          }
          then?.call();
          return null;
        },
      ),
    );
  }

  /// Asks what the one commit should say that a branch becomes.
  Future<void> askSquash(BranchInfo b) async {
    final d = desk!, name = shortName(b), here = d.hereName, at = d.state.head;
    if (d.merging || d.busy != null) return unawaited(d.squash(b, ''));
    final List<String> words;
    try {
      words = await _wait('Reading the commits of $name', d.squashWords(b));
    } on Problem catch (p) {
      return say(Message(p.message, detail: p.detail, trouble: true));
    }
    if (_gone || desk != d) return;
    final short = b.name.split('/').last, spaced = short.replaceAll(RegExp('[-_]+'), ' ').trim(), plain = spaced.isEmpty ? short : spaced;
    final (title, body) = switch (words) {
      [final one] => (one.split('\n').first, one.split('\n').skip(1).join('\n').trim()),
      _ => ('${plain.substring(0, 1).toUpperCase()}${plain.substring(1)}', [for (final w in words) '- ${w.split('\n').first}'].join('\n')),
    };
    ask?.call(
      Question(
        title: 'Merge $name as one commit',
        note:
            'Puts ${words.length < 2 ? 'everything $name changed' : 'what ${plural(words.length, 'commit')} of $name changed'} into a single new commit on $here. '
            '$name stays as it is. Git itself won\'t know that it is merged, but Merganser does.',
        fields: [('Title', title), ('Description, if you like', body)],
        long: true,
        button: 'Merge',
        onDone: (answers, _) async {
          final [title, body] = answers.map((a) => a.trim()).toList();
          if (title.isEmpty) return 'Write a title first.';
          if (desk != d || d.state.head != at) return 'You\'re at another commit now. Look at it again.';
          unawaited(d.squash(b, body.isEmpty ? title : '$title\n\n$body'));
          return null;
        },
      ),
    );
  }

  /// Proposes to merge the branch you are on, and pushes it first when the server lacks something of it.
  Future<void> askPropose() async {
    final d = desk!, here = d.here, into = forges.home;
    if (here == null || into == null) return;
    final what = into.kind.request;
    if (!forges.accounts.containsKey(into.server)) return askToken(into.kind, server: into.server, then: () => unawaited(askPropose()));
    if (d.rewritten || d.behind > 0) return say(Message('The server has another version of ${here.name}. ${d.rewritten ? 'Force push' : 'Pull'} first.', trouble: true));
    final remote = here.upstream == null ? d.state.remote : d.state.remotes.where((r) => here.upstream!.startsWith('$r/')).fold<String?>(null, (a, r) => a == null || r.length > a.length ? r : a);
    final from = forges.places.where((p) => p.remote == remote).firstOrNull;
    if (from == null || from.server != into.server) return say(Message('${here.name} isn\'t on ${into.server.split('://').last}, so there is nothing to propose.', trouble: true));
    final About about;
    final String first;
    try {
      about = await _wait('Asking ${into.kind.title}', forges.about(into));
      first = d.state.head == null ? '' : (await d.commitInfo(d.state.head!)).title;
    } on ForgeTrouble catch (t) {
      return say(Message(t.message, trouble: true));
    } on Problem catch (p) {
      return say(Message(p.message, detail: p.detail, trouble: true));
    }
    if (_gone || desk != d) return;
    // it turned out to be a fork
    if (!into.same(forges.home!)) return askPropose();
    final branch = here.upstream?.substring(remote!.length + 1) ?? here.name;
    if (from.same(into) && branch == about.main) return say(Message('You\'re on $branch itself. Start a branch for your commits first.', action: 'New branch', onAction: askBranch));
    final push = d.unpublished || d.ahead > 0;
    ask?.call(
      Question(
        title: 'New $what',
        note: '${push ? 'Pushes ${here.name}, then asks' : 'Asks'} ${into.path} to merge it. Everyone who can see that project can read this.',
        fields: [('Title', first), ('Merge into', about.main), const ('Description, if you like', '')],
        long: true,
        check: 'It\'s a draft',
        checked: false,
        button: push ? 'Push and create' : 'Create',
        onDone: (answers, draft) async {
          final [title, base, body] = answers.map((a) => a.trim()).toList();
          if (title.isEmpty) return 'Write a title first.';
          if (base.isEmpty) return 'Write the name of a branch first.';
          if (desk != d || d.state.branch != here.name) return 'You\'re on another branch now.';
          if ((d.unpublished || d.ahead > 0) && !await d.push()) return '${here.name} couldn\'t be pushed. ${(message?.trouble ?? false) ? message!.text : ''}'.trim();
          final String page;
          try {
            page = await propose(forges.to(into), from: from, branch: branch, into: into, base: base, title: title, body: body, draft: draft);
          } on ForgeTrouble catch (t) {
            return t.message;
          }
          say(Message('Created the $what', action: 'Open it', onAction: () => unawaited(browse(page))));
          return null;
        },
      ),
    );
  }

  /// Asks for a new issue.
  void askIssue(Project p, {VoidCallback? then}) {
    if (!forges.accounts.containsKey(p.server)) {
      void again() => askIssue(p, then: then);
      return askToken(p.kind, server: p.server, then: again);
    }
    ask?.call(
      Question(
        title: 'New issue',
        note: 'Everyone who can see ${p.path} can read this.',
        fields: const [('Title', ''), ('Description, if you like', '')],
        long: true,
        button: 'Create',
        onDone: (answers, _) async {
          final [title, body] = answers.map((a) => a.trim()).toList();
          if (title.isEmpty) return 'Write a title first.';
          final String page;
          try {
            page = await report(forges.to(p), p, title: title, body: body);
          } on ForgeTrouble catch (t) {
            return t.message;
          }
          say(Message('Created the issue', action: 'Open it', onAction: () => unawaited(browse(page))));
          then?.call();
          return null;
        },
      ),
    );
  }

  /// Goes on when you are signed in where this is, and asks for that first.
  void _known(Topic t, VoidCallback go) => forges.accounts.containsKey(t.place.server) ? go() : askToken(t.place.kind, server: t.place.server, then: go);

  Future<String?> _tryIt(Future<void> Function() work, VoidCallback then) async {
    try {
      await work();
    } on ForgeTrouble catch (t) {
      return t.message;
    }
    then();
    return null;
  }

  /// Asks for a comment on a pull request or an issue: on all of it, on a line, or as an answer.
  void askComment(Topic t, {Line? on, String head = '', Standing? now, Talk? to, required VoidCallback then}) => _known(
    t,
    () => ask?.call(
      Question(
        title: to != null
            ? (to.remarks.first.who == forges.accounts[t.place.server]?.name ? 'Add to your comment' : 'Answer ${to.remarks.first.who}')
            : (on == null ? 'Comment on ${t.name}' : 'Comment on ${on.spot.old ? 'old ' : ''}line ${on.spot.line}'),
        note: '${on == null ? '' : '${on.path}. '}Everyone who can see ${t.place.path} can read this.',
        fields: const [('What you want to say', '')],
        long: true,
        button: 'Send',
        onDone: (answers, _) async {
          final text = answers.single.trim();
          if (text.isEmpty) return 'Write something first.';
          final a = forges.to(t.place);
          return _tryIt(() => to != null ? answer(a, t, to, text) : comment(a, t, text, spot: on, head: head, now: now), then);
        },
      ),
    ),
  );

  // ---- notes on lines ----

  /// What you wrote about lines in this repository.
  List<Note> get notes => settings.notes[desk?.path] ?? const [];

  void _keepNotes(String path, List<Note> all) {
    all.isEmpty ? settings.notes.remove(path) : settings.notes[path] = all;
    settings.save();
    _tell();
  }

  /// Asks what you want to say about some lines of a diff, one after the other.
  void askNote(DiffInfo diff, List<DiffLine> lines, {String where = ''}) {
    final path = desk?.path;
    if (path == null || lines.isEmpty || lines.any((l) => l.state == LineState.gap)) return;
    final it = Note.on(diff.path, lines, where: where);
    _askNote(it, 'Write a note', (text) {
      _keepNotes(path, [
        for (final n in settings.notes[path] ?? const <Note>[])
          if (!n.copied) n,
        it.copy(text: text),
      ]);
    });
  }

  void changeNote(Note it) {
    final path = desk?.path;
    if (path == null) return;
    _askNote(it, 'Change the note', (text) {
      _keepNotes(path, [for (final n in settings.notes[path] ?? const <Note>[]) identical(n, it) ? it.copy(text: text, copied: false) : n]);
    });
  }

  void _askNote(Note it, String title, void Function(String text) then) => ask?.call(
    Question(
      title: title,
      note: '${it.spot}. Only you see it, until you copy your notes and paste them to Claude.',
      fields: [('What should be different, or what you want to know', it.text)],
      long: true,
      button: 'Keep',
      onDone: (answers, _) async {
        final text = answers.single.trim();
        if (text.isEmpty) return 'Write something first.';
        then(text);
        return null;
      },
    ),
  );

  void removeNotes(List<Note> some) {
    final path = desk?.path, before = notes;
    if (path == null || some.isEmpty) return;
    _keepNotes(path, [
      for (final n in before)
        if (!some.any((s) => identical(s, n))) n,
    ]);
    say(
      Message(
        'Removed ${noteCount(some.length)}',
        action: 'Undo',
        onAction: () => _keepNotes(path, [
          for (final n in before)
            if (some.any((s) => identical(s, n)) || (settings.notes[path] ?? const []).any((s) => identical(s, n))) n,
          for (final n in settings.notes[path] ?? const <Note>[])
            if (!before.any((b) => identical(b, n))) n,
        ]),
      ),
    );
  }

  /// Copies the notes that weren't copied before, or all of them when there are none.
  void copyNotes() {
    final path = desk?.path, all = notes, fresh = all.where((n) => !n.copied).toList(), some = fresh.isEmpty ? all : fresh;
    if (path == null || some.isEmpty) return;
    Clipboard.setData(ClipboardData(text: notesText(some)));
    _keepNotes(path, [for (final n in all) n.copied ? n : n.copy(copied: true)]);
    say(Message('Copied ${noteCount(some.length)}. Paste ${some.length == 1 ? 'it' : 'them'} to Claude'));
  }

  /// Asks whether to approve a pull request, or what should change.
  void askReview(Topic t, {required bool approve, required VoidCallback then}) => _known(
    t,
    () => ask?.call(
      Question(
        title: approve ? 'Approve ${t.name}' : 'Ask for changes to ${t.name}',
        note: 'Everyone who can see ${t.place.path} can read this. It counts for the version you opened, ${t.request!.head.substring(0, 7)}.',
        fields: [(approve ? 'A comment, if you like' : 'What should change', '')],
        long: true,
        button: approve ? 'Approve' : 'Ask for changes',
        onDone: (answers, _) async {
          final text = answers.single.trim();
          if (!approve && text.isEmpty) return 'Write what should change first.';
          return _tryIt(() => review(forges.to(t.place), t, approve: approve, text: text), () {
            say(Message(approve ? 'Approved ${t.name}' : 'Asked for changes to ${t.name}'));
            then();
          });
        },
      ),
    ),
  );

  /// Asks whether to merge a pull request on its server.
  void askMerge(Standing now, MergeWay way, {required VoidCallback then}) {
    final t = now.topic, r = t.request!, title = t.place.kind.title;
    ask?.call(
      Question(
        title: 'Merge ${t.name}',
        note: [
          'Merges ${r.from} into ${r.into} of ${t.place.path} on $title. ${switch (way) {
            MergeWay.merge => 'Its commits stay as they are.',
            MergeWay.squash => 'Everything in it becomes a single commit.',
            MergeWay.rebase => 'Its commits go on top of ${r.into}, without a merge commit.',
          }} Merganser can\'t undo that.',
          if (now.against.isNotEmpty) '${now.against.join(' and ')} asked for changes.',
          if (now.hint.isNotEmpty) now.hint,
        ].join('\n\n'),
        fields: const [],
        check: now.leaves == null ? null : 'Delete the branch ${r.from} on $title afterwards',
        checked: now.leaves == false,
        button: 'Merge',
        onDone: (_, drop) async {
          final d = desk;
          final String left;
          try {
            left = await mergeRequest(forges.to(t.place), t, way, dropBranch: now.leaves != null && drop);
          } on ForgeTrouble catch (e) {
            return e.message;
          }
          then();
          final news = left.isEmpty ? Message('Merged ${t.name} into ${r.into}') : Message('Merged ${t.name}, but ${r.from} is still there', detail: left, trouble: true);
          final at = forges.places.where((p) => p.same(t.place)).firstOrNull?.remote;
          d != null && desk == d ? unawaited(d.hear(at, news)) : say(news);
          return null;
        },
      ),
    );
  }

  /// Where a server keeps the commits of a pull request.
  static String _kept(Topic t) => t.place.kind == ForgeKind.gitHub ? 'refs/pull/${t.number}/head' : 'refs/merge-requests/${t.number}/head';

  /// Gets the commits of a pull request, only to look at them.
  Future<Ends> peek(Topic t) => desk!.session.peekRequest(from: forges.source(t.place), theirs: _kept(t), into: t.request!.into, base: t.request!.base);

  /// Switches to the branch of a pull request, and gets it first.
  Future<void> checkOut(Topic t) async {
    final d = desk!, r = t.request!;
    // a branch in a place that is a remote already is one like any other
    final place = r.home == null ? null : forges.places.where((p) => p.remote != null && p.same(Project(t.place.kind, t.place.server, r.home!))).firstOrNull;
    if (place != null) {
      if (!await d.fetchRemote(place.remote!) || desk != d) return;
      final full = '${place.remote}/${r.from}';
      final b = d.state.branches.where((b) => !b.remoteOnly && b.upstream == full).firstOrNull ?? d.state.branches.where((b) => b.remoteOnly && b.name == full).firstOrNull;
      if (b != null) return b.here ? say(Message('You\'re on ${b.name} already')) : d.switchTo(b);
    }
    // its name may be that of a branch of yours, such as main
    await d.takeRequest(from: forges.source(t.place), theirs: _kept(t), name: '${r.from}-${t.number}');
  }

  /// Opens something in another program.
  Future<void> _open(String name, String kind, Future<Program?> Function() which, Future<void> Function(Program) go) async {
    final p = await which();
    if (p == null) return say(Message('There is no $kind that Merganser knows. Settings has a place for the command of yours.', trouble: true));
    try {
      await go(p);
      say(Message('Opening $name${p.name == 'The usual one' ? '' : ' in ${p.name}'}'));
    } on Exception catch (e) {
      say(Message('${p.name} didn\'t start. Settings lets you choose another $kind.', detail: '$e', trouble: true));
    }
  }

  /// Opens a file of this repository in your editor, or the whole folder.
  Future<void> edit(String? path) async {
    final folder = desk!.path, full = path == null ? folder : '$folder/$path';
    if (path != null && !await File(full).exists()) return say(Message('${baseName(path)} isn\'t in your files any more', trouble: true));
    await _open(path == null ? desk!.name : baseName(path), 'editor', opener.editor, (p) => opener.edit(p, full, folder));
  }

  Future<void> openTerminal() => _open('a terminal', 'terminal', opener.terminal, (p) => opener.terminalIn(p, desk!.path));

  /// Shows the folder a file is in, or that of the repository.
  Future<void> showFolder(String? path) async {
    final folder = path == null || folderName(path).isEmpty ? desk!.path : '${desk!.path}/${folderName(path)}';
    try {
      await opener.show(folder);
    } on Exception catch (e) {
      say(Message('The file manager didn\'t open', detail: '$e', trouble: true));
    }
  }

  /// The commands of your own that run, and the last few that did.
  final runs = <OwnRun>[];

  /// Shows what one of them prints; set by the window.
  void Function(OwnRun)? showRun;

  /// Runs a command of your own on a branch, a commit or a file, or on where you are.
  void runOwn(OwnCommand c, {String? branch, String? commit, String? file}) {
    final d = desk!;
    final names = {
      'BRANCH': ?(branch ?? d.state.branch),
      'COMMIT': ?(commit ?? d.state.head),
      // a name that begins with a dash would look like an option
      if (file != null) 'FILE': file.startsWith('-') ? './$file' : file,
    };
    final List<String> words;
    try {
      words = c.filled(names, home: Settings.home());
    } on Unfit catch (e) {
      return say(Message('${c.name} didn\'t run. ${e.why}', trouble: true));
    }
    if (!c.asks) return unawaited(_runOwn(d, c.name, words, names));
    ask?.call(
      Question(
        title: '${c.name}?',
        note: 'This runs in ${d.name}:\n${words.join(' ')}',
        fields: const [],
        button: 'Run it',
        onDone: (_, _) async {
          // the question has to close first, or it would close the window of the command
          Timer.run(() => unawaited(_runOwn(d, c.name, words, names)));
          return null;
        },
      ),
    );
  }

  Future<void> _runOwn(Desk d, String name, List<String> words, Map<String, String> names) async {
    if (_gone) return;
    final run = OwnRun(name, words, d.path, opener.errand(words, d.path, names));
    runs.insert(0, run);
    final old = runs.where((r) => !r.running && !r.watched).skip(4).toList();
    runs.removeWhere(old.contains);
    for (final r in old) {
      r.dispose();
    }
    showRun?.call(run);
    await run.over;
    if (_gone) return;
    if (!run.watched) {
      say(Message(run.well ? '$name is done' : (run.stopping ? '$name was stopped' : '$name failed'), action: 'Show it', onAction: () => showRun?.call(run), trouble: !run.well && !run.stopping));
    }
    // it may have changed anything
    await d.refresh();
  }

  /// Asks for the command of a program that isn't on the list.
  void askProgram(String kind, String? now, void Function(String) then) => ask?.call(
    Question(
      title: 'Another $kind',
      note:
          'The command that starts it. ${switch (kind) {
            'editor' => 'The file comes at the end',
            'terminal' => 'It starts in the folder of the repository',
            _ => r'Write $LOCAL for your version, $REMOTE for theirs, $BASE for the one before both, and $MERGED for the file it saves',
          }}. Put quotes around words with spaces in them.',
      fields: [(kind == 'merge tool' ? r'Command, such as meld $LOCAL $MERGED $REMOTE' : 'Command, such as /opt/idea/bin/idea.sh', now ?? '')],
      button: 'Use it',
      onDone: (answers, _) async {
        final text = answers.single.trim();
        if (Opener.words(text).isEmpty) return 'Write a command first.';
        if (kind == 'merge tool' && !text.contains(r'$MERGED')) return r'Write $MERGED too, so that it knows which file to save.';
        then(text);
        return null;
      },
    ),
  );

  /// Asks for a co-author who hasn't written anything here yet.
  void askPartner() => ask?.call(
    Question(
      title: 'Who wrote this with you?',
      note: 'GitHub and GitLab know people by the email address of their account there.',
      fields: const [('Name', ''), ('Email', '')],
      button: 'Add them',
      onDone: (answers, _) async {
        final [name, email] = answers.map((a) => a.trim()).toList();
        if (name.isEmpty || name.contains(RegExp('[<>]'))) return 'Write a name first.';
        if (!RegExp(r'^[^\s<>@]+@[^\s<>@]+$').hasMatch(email)) return 'That doesn\'t look like an email address.';
        desk?.setPartner(Person(name: name, email: email), true);
        return null;
      },
    ),
  );

  /// Opens a page in the browser. The tests put something harmless here.
  Future<bool> Function(String url) toBrowser = openPage;

  Future<void> browse(String url) async {
    if (!await toBrowser(url)) say(Message('No browser opened for this address', detail: url, trouble: true));
  }

  /// Deals with a server that wants to know who you are. False when a username and password can't help.
  bool _signIn(Problem p, VoidCallback again, {String? on}) {
    final who = p.ask;
    if (who == null) return false;
    // you are signed in, so only you know whether another account would do better
    who.denied
        ? say(
            Message(
              p.message,
              detail: p.detail,
              action: 'Use another account',
              onAction: () => askSignIn(who, again, on: on),
              trouble: true,
            ),
          )
        : askSignIn(who, again, on: on);
    return true;
  }

  /// Asks for the name of a new branch, which starts here or at another commit.
  void askBranch({String? at, String? from, String? name}) => ask?.call(
    Question(
      title: 'Name the new branch',
      note: 'It starts at ${from == null ? 'the last commit on ${desk!.hereName}' : '"$from"'}, and you switch to it.',
      fields: [('Name', name ?? '')],
      button: 'Start the branch',
      onDone: (answers, _) async {
        final name = answers.single.trim().replaceAll(RegExp(r'\s+'), '-');
        if (name.isEmpty) return 'Write a name first.';
        if (desk!.state.branches.any((b) => !b.remoteOnly && b.name == name)) return 'There already is a branch called $name.';
        await desk!.newBranch(name, at: at);
        return null;
      },
    ),
  );

  /// Asks which files should be kept in LFS.
  void askBigKind([String pattern = '']) => ask?.call(
    Question(
      title: 'Keep files in LFS',
      note: 'New versions of these files go to the server as they are, and the commits only point to them. Everyone who works on this then needs git-lfs. Files that were committed before stay as they are until you change them.',
      fields: [('Which files, such as *.psd', pattern)],
      button: 'Keep them in LFS',
      onDone: (answers, _) async {
        final kind = answers.single.trim();
        if (kind.isEmpty) return 'Write which files first.';
        unawaited(desk!.trackBig(kind));
        return null;
      },
    ),
  );

  /// Says how much room old versions of big files take, and clears them after a yes.
  Future<void> askClearBig() async {
    final d = desk!;
    final BigOld old;
    try {
      old = await _wait('Looking for old versions', d.session.oldBig());
    } on Problem catch (p) {
      return say(Message(p.message, detail: p.detail, trouble: true));
    }
    if (_gone || desk != d) return;
    if (old.count == 0) return say(const Message('There is nothing to clear. Recent versions, and those that no server has, always stay.'));
    ask?.call(
      Question(
        title: 'Clear ${old.size}?',
        note:
            '${plural(old.count, 'old version')} of big files can go from this computer. The server is asked first whether it has each of them, and git downloads one again when you need it. '
            'The versions you work with stay.',
        fields: const [],
        button: 'Clear them',
        onDone: (_, _) async {
          unawaited(d.clearBig(old));
          return null;
        },
      ),
    );
  }

  /// Shows what is new in the folder at a path, as git calls it.
  Future<void> reviewAt(String path) async {
    final d = desk!;
    try {
      final tree = (await d.session.trees()).where((t) => t.path == path).firstOrNull;
      if (_gone || desk != d) return;
      tree == null ? say(const Message('This folder isn\'t on the list any more', trouble: true)) : reviewTree?.call(tree);
    } on Problem catch (p) {
      say(Message(p.message, detail: p.detail, trouble: true));
    }
  }

  /// Asks where a branch should get a folder of its own. Without one, also for which branch.
  void askTree([BranchInfo? b]) {
    final d = desk!, slash = d.path.contains(r'\') ? r'\' : '/', at = d.path.lastIndexOf(slash);
    String folder(String branch) => '${d.path.substring(0, at + 1)}${baseName(d.path)}-${branch.replaceAll(RegExp(r'[/\\:*?"<>|\s]+'), '-')}';
    ask?.call(
      Question(
        title: b == null ? 'A folder of its own' : 'Open ${shortName(b)} in its own folder',
        note: b == null
            ? 'For a branch you have, or a new one that starts at the last commit on ${d.hereName}. This folder stays as it is.'
            : 'The files of ${shortName(b)} go into a new folder, and this one stays as it is. Files that git ignores, such as builds and downloaded packages, aren\'t in it.',
        fields: [if (b == null) const ('Branch', ''), ('New folder', b == null ? '' : folder(shortName(b)))],
        button: 'Make the folder',
        onDone: (answers, _) async {
          final path = answers.last.trim();
          final name = b == null ? answers.first.trim().replaceAll(RegExp(r'\s+'), '-') : b.name;
          if (name.isEmpty) return 'Write the name of a branch first.';
          final has = b ?? d.state.branches.where((o) => o.name == name).firstOrNull ?? d.state.branches.where((o) => o.short == name).firstOrNull;
          if (has != null && has.here) return 'You\'re on $name here. It can only be open in one folder.';
          if (has?.elsewhere case final other?) return '$name is open in $other already.';
          unawaited(d.addTree(path.isEmpty ? folder(has == null ? name : shortName(has)) : path, b: has, name: has == null ? name : null));
          return null;
        },
      ),
    );
  }

  /// Removes a folder of this repository, after saying what would go with it.
  Future<void> askRemoveTree(TreeInfo t) async {
    final d = desk!, name = baseName(t.path);
    final TreeStake s;
    final TreeWork? work;
    try {
      s = await _wait('Looking for changes in $name', d.session.treeStake(path: t.path));
      // what is here as well needs no stash
      work = t.gone ? null : (await d.session.busyTrees()).where((w) => w.tree.path == t.path).firstOrNull;
    } on Problem catch (p) {
      return say(Message(p.message, detail: p.detail, trouble: true));
    }
    if (_gone || desk != d) return;
    final n = s.changed.length, one = n == 1, grave = s.doing || s.loose > 0 || s.nested, same = work?.same ?? false;
    final fresh = work != null && work.time > 0 && DateTime.now().millisecondsSinceEpoch ~/ 1000 - work.time < 600;
    ask?.call(
      Question(
        title: t.gone ? 'Take $name off the list?' : 'Remove $name?',
        note: [
          t.gone
              ? 'The folder isn\'t there any more. If it is on a drive that isn\'t connected, leave it on the list.'
              : 'This deletes the folder ${t.near ?? t.path}, with the files that git ignores.',
          if (t.branch != null) '${t.branch} stays, with all its commits.',
          if (n > 0 && same) 'What isn\'t committed there is in this folder, too.' else if (n > 0) 'You haven\'t committed ${s.changed.take(3).join(', ')}${n > 3 ? ' and ${n - 3} more' : ''}.',
          if (fresh) 'The last change there was ${ago(work.time)}, so make sure that no program is still working in it.',
          if (s.loose > 0)
            '${plural(s.loose, 'commit')} there ${s.loose == 1 ? 'is' : 'are'} on no branch and would be lost. To keep ${s.loose == 1 ? 'it' : 'them'}, open the folder and start a branch first.',
          if (s.doing) 'Something there isn\'t finished, and would be lost.',
          if (s.nested) 'Its submodules go, too, with any commits in them that you haven\'t pushed.',
        ].join(' '),
        fields: const [],
        check: grave
            ? 'Remove it anyway, and lose that'
            : n > 0
            ? 'Stash ${one ? 'that change' : 'those changes'} first'
            : null,
        checked: !grave && !same,
        button: t.gone ? 'Take it off' : 'Remove it',
        onDone: (_, ticked) async {
          if (grave && !ticked) return 'Tick the box if you want that.';
          if (await d.removeTree(t, stash: !grave && n > 0 && ticked, lose: grave || (n > 0 && !ticked))) {
            if (t.near case final near?) forget(near);
          }
          return null;
        },
      ),
    );
  }

  /// Asks for the name of a tag, for the last commit or another one.
  void askTag({String? at, String? from}) {
    final d = desk!, commit = at ?? d.state.head, remote = d.state.remote;
    if (commit == null) return;
    ask?.call(
      Question(
        title: from == null ? 'Tag the last commit' : 'Tag this commit',
        note: from == null ? 'The name stays on this commit, also when you go on from here.' : 'The name stays on "$from".',
        fields: const [('Name', ''), ('Message, if you like', '')],
        check: remote == null ? null : 'Push it to $remote, too',
        checked: false,
        button: 'Tag it',
        onDone: (answers, push) async {
          final name = answers.first.trim().replaceAll(RegExp(r'\s+'), '-');
          if (name.isEmpty) return 'Write a name first.';
          try {
            if ((await d.session.tags()).any((t) => t.name == name)) return 'There already is a tag called $name.';
          } on Problem catch (p) {
            return p.message;
          }
          unawaited(d.newTag(name, at: commit, message: answers.last.trim(), push: push));
          return null;
        },
      ),
    );
  }

  /// Deletes a tag. When there is a server, you decide about the tag there first.
  void askDeleteTag(TagInfo t) {
    final d = desk!, remote = d.state.remote;
    if (remote == null) return unawaited(d.deleteTag(t));
    ask?.call(
      Question(
        title: 'Delete ${t.name}?',
        note: 'Only the name goes away, and the commit stays. You can undo this right after.',
        fields: const [],
        check: 'Delete it on $remote, too, for everyone',
        checked: false,
        button: 'Delete',
        onDone: (_, there) async {
          unawaited(d.deleteTag(t, server: there));
          return null;
        },
      ),
    );
  }

  /// Asks for the name and address of another server.
  void askAddRemote() {
    final d = desk!, known = d.state.remotes;
    ask?.call(
      Question(
        title: 'Add a remote',
        note: known.isEmpty
            ? 'Another place for this repository, such as an empty one you made on GitHub.'
            : 'Another place for this repository, such as the project you forked. Its branches show up in the river.',
        fields: [
          ('Name', ['origin', 'upstream'].where((n) => !known.contains(n)).firstOrNull ?? ''),
          ('Address', ''),
        ],
        button: 'Add',
        onDone: (answers, _) async {
          final [name, url] = answers.map((a) => a.trim()).toList();
          return name.isEmpty ? 'Write a name first.' : d.addRemote(name, url);
        },
      ),
    );
  }

  void askAddPart() {
    final d = desk!;
    ask?.call(
      Question(
        title: 'Add a submodule',
        note: 'Another repository inside this one. Each commit here then says which of its commits belongs to it.',
        fields: [('Address', ''), ('Folder in ${d.name}, if it isn\'t called the same', '')],
        button: 'Add',
        onDone: (answers, _) async {
          final [url, to] = answers.map((a) => a.trim()).toList();
          final path = to.isEmpty ? cloneName(url: url) ?? '' : to;
          if (url.isEmpty) return 'Paste the address of a repository first.';
          if (path.isEmpty) return 'Write what the folder should be called.';
          if (d.busy != null) return 'Merganser is still busy with something else. Try again in a moment.';
          unawaited(d.addPart(url, path));
          return null;
        },
      ),
    );
  }

  void askRemovePart(PartInfo p) => ask?.call(
    Question(
      title: 'Remove ${baseName(p.path)}?',
      note: 'The folder ${p.path} goes away, with everything git ignores in it. Its commits stay on this computer, so you can undo this.',
      fields: const [],
      button: 'Remove it',
      onDone: (_, _) async {
        unawaited(desk!.removePart(p));
        return null;
      },
    ),
  );

  void askEditRemote(RemoteInfo r) => ask?.call(
    Question(
      title: 'Change ${r.name}',
      note: r.secret ? 'There is a password in the address, which isn\'t shown here. It stays unless you change that address.' : '',
      fields: [('Name', r.name), ('Address', r.url), ('Address for pushing, if it\'s another one', r.pushUrl ?? '')],
      button: 'Save',
      onDone: (answers, _) async {
        final [name, url, push] = answers.map((a) => a.trim()).toList();
        if (name.isEmpty) return 'Write a name first.';
        if (name == r.name && url == r.url && push == (r.pushUrl ?? '')) return null;
        return desk!.editRemote(r, name: name, url: url, pushUrl: push);
      },
    ),
  );

  void askRemoveRemote(RemoteInfo r) => ask?.call(
    Question(
      title: 'Remove ${r.name}?',
      note: [
        'Nothing changes on the server.',
        if (r.branches > 0) 'Its ${plural(r.branches, 'branch')} ${r.branches == 1 ? 'goes' : 'go'} out of the river.',
        if (r.followers.isNotEmpty) '${r.followers.length > 3 ? plural(r.followers.length, 'branch') : r.followers.join(', ')} of yours won\'t follow anything after that.',
        'You can undo this right after.',
      ].join(' '),
      fields: const [],
      button: 'Remove',
      onDone: (_, _) async {
        unawaited(desk!.removeRemote(r.name));
        return null;
      },
    ),
  );

  void askRename(BranchInfo b) => ask?.call(
    Question(
      title: 'Rename ${b.name}',
      note: b.upstream == null ? '' : 'Only yours gets the new name. On the server it stays ${b.upstream}.',
      fields: [('Name', b.name)],
      button: 'Rename',
      onDone: (answers, _) async {
        final name = answers.single.trim().replaceAll(RegExp(r'\s+'), '-');
        if (name.isEmpty) return 'Write a name first.';
        if (name == b.name) return null;
        if (desk!.state.branches.any((o) => !o.remoteOnly && o.name == name)) return 'There already is a branch called $name.';
        await desk!.renameBranch(b, name);
        return null;
      },
    ),
  );

  /// Deletes a branch. When the server has it too, you decide about that first.
  void askDelete(BranchInfo b) {
    final d = desk!, server = b.server;
    if (server == null) return unawaited(d.deleteBranches([b]));
    ask?.call(
      Question(
        title: 'Delete ${b.name}?',
        note: [
          if (!b.hidden)
            if (d.isTaken(b))
              'What it changed is in ${d.hereName} already, in other commits.'
            else
              b.fresh > 0 ? '${plural(b.fresh, 'commit')} in it ${b.fresh == 1 ? 'isn\'t' : 'aren\'t'} in ${d.hereName}.' : 'Everything in it is in ${d.hereName} already.',
          if (b.behind > 0) '$server has ${plural(b.behind, 'commit')} that yours lacks.',
          if (b.remoteOnly) 'It goes away for everyone who uses this server.',
          'You can undo this right after.',
        ].join(' '),
        fields: const [],
        check: b.remoteOnly ? null : 'Delete $server on the server, too, for everyone',
        checked: false,
        button: 'Delete',
        onDone: (_, there) async {
          unawaited(d.deleteBranches([b], server: b.remoteOnly || there));
          return null;
        },
      ),
    );
  }

  /// Puts all changes aside under a name.
  void askStash() => ask?.call(
    Question(
      title: 'Stash what\'s changed',
      note: 'Your files go back to the last commit, and the changes wait on the list of stashes.',
      fields: [('Name', desk!.draft.trim().split('\n').first)],
      button: 'Stash',
      onDone: (answers, _) async {
        unawaited(desk!.stash(answers.single));
        return null;
      },
    ),
  );

  void askStashBranch(StashInfo s) => ask?.call(
    Question(
      title: 'Open it on a new branch',
      note: 'The branch starts at the commit where you made "${s.name}".',
      fields: const [('Name of the branch', '')],
      button: 'Open',
      onDone: (answers, _) async {
        final name = answers.single.trim().replaceAll(RegExp(r'\s+'), '-');
        if (name.isEmpty) return 'Write a name first.';
        if (desk!.state.branches.any((b) => !b.remoteOnly && b.name == name)) return 'There already is a branch called $name.';
        unawaited(desk!.stashBranch(s, name: name));
        return null;
      },
    ),
  );

  void askDeleteStashes() {
    final all = desk!.state.stashes;
    ask?.call(
      Question(
        title: 'Delete ${plural(all.length, 'stash')}?',
        note: 'Whatever you didn\'t bring back is only in there. You can undo this right after.',
        fields: const [],
        button: 'Delete all',
        onDone: (_, _) async {
          unawaited(desk!.deleteStashes(all));
          return null;
        },
      ),
    );
  }

  /// Deletes all your branches that the main one has everything of.
  void askCleanUp() {
    final d = desk!, all = d.finished, main = d.state.branches.where((b) => b.main).firstOrNull?.name ?? 'the main branch';
    if (all.isEmpty) return say(const Message('There is nothing to clean up'));
    final there = [
      for (final b in all)
        if (b.server != null && b.behind == 0) b.server!,
    ];
    final taken = [
      for (final b in all)
        if (!b.merged) b.name,
    ];
    String some(List<String> names) => [...names.take(12), if (names.length > 12) '${names.length - 12} more'].join(', ');
    ask?.call(
      Question(
        title: 'Clean up ${plural(all.length, 'branch')}?',
        note: [
          'Everything in ${all.length == 1 ? 'it' : 'them'} is in $main already: ${some([for (final b in all) b.name])}.',
          if (taken.isNotEmpty) '${some(taken)} came in as other commits, squashed into one or rebased.',
          if (there.isNotEmpty) 'The server still has ${some(there)}.',
          'You can undo this right after.',
        ].join('\n\n'),
        fields: const [],
        check: there.isEmpty ? null : 'Delete ${there.length == 1 ? 'that one' : 'those'} on the server, too, for everyone',
        checked: false,
        button: 'Clean up',
        onDone: (_, server) async {
          unawaited(d.deleteBranches(all, server: there.isNotEmpty && server));
          return null;
        },
      ),
    );
  }

  /// Says what moving the branch to a commit means, and does it after a yes.
  Future<void> askMove(CommitInfo c) async {
    final d = desk!, head = d.state.head, span = await _wait('Counting commits', d.span(c.id));
    if (head == null || span == null || _gone || desk != d || d.state.head != head) return;
    final n = span.leaves, up = d.here?.upstream, one = n == 1;
    ask?.call(
      Question(
        title: 'Move ${d.hereName} here?',
        note: [
          '"${c.title}" becomes its newest commit.',
          if (n > 0) '${plural(n, 'commit')} ${one ? 'leaves' : 'leave'} the branch.',
          if (span.only > 0)
            span.only == n ? 'No other branch, tag or server has ${one ? 'it' : 'them'}.' : '${grouped(span.only)} of them ${span.only == 1 ? 'is' : 'are'} on no other branch, tag or server.',
          if (span.joins > 0) '${plural(span.joins, 'commit')} ${span.joins == 1 ? 'comes' : 'come'} in.',
          if (up != null && n > d.ahead) '$up keeps the old version. Pull to get that back, or find "Force push" with Ctrl+K to replace it.',
          'You can undo this right after.',
        ].join(' '),
        fields: const [],
        check: c.mine ? 'Keep ${one ? 'its' : 'their'} changes, as uncommitted files' : null,
        button: 'Move it',
        onDone: (_, keep) async {
          unawaited(d.moveTo(c, head: head, keep: c.mine && keep));
          return null;
        },
      ),
    );
  }

  /// Says how looking for the commit that broke something goes, and begins after a yes.
  Future<void> askHunt({required Version works, required Version broken}) async {
    final d = desk!;
    final Meeting m;
    try {
      m = await _wait('Counting commits', d.compare(works.id, broken.id));
    } on Problem catch (p) {
      return say(Message(p.message, detail: p.detail, trouble: true));
    }
    if (_gone || desk != d) return;
    final n = m.rightCount;
    if (n == 0) return say(Message('${broken.name} has nothing that ${works.name} lacks, so nothing in between can have broken it.', trouble: true));
    if (n == 1) return say(Message('Only one commit came in between, so that\'s the one.', action: 'Show it', onAction: () => showCommit?.call(m.right.single.id)));
    final tries = (n - 1).bitLength;
    String about(Version v) => v.about == null ? v.name : '"${v.about}"';
    ask?.call(
      Question(
        title: 'Find what broke?',
        note:
            '${about(works)} still worked, and ${about(broken)} is broken. One of the ${grouped(n)} commits in between did it.\n\n'
            'Merganser puts your files at a commit in the middle. You try whether it works and say so, and after about $tries ${tries == 1 ? 'try' : 'tries'} you know which one it was. '
            'Then you go back to where you are now.',
        fields: const [],
        button: 'Start',
        onDone: (_, _) async {
          unawaited(d.startHunt(works.id, broken.id));
          return null;
        },
      ),
    );
  }

  /// Whether git may talk to a server now. Says why not.
  bool _reaches(Desk d) {
    if (d.busy case final busy?) {
      say(Message('Merganser is still busy: $busy'));
    } else if (d.state.remotes.isEmpty) {
      say(Message('This repository has no server yet', action: 'Add a remote', onAction: askAddRemote));
    } else {
      return true;
    }
    return false;
  }

  /// Pushes because of a key, which works whatever the button at the top offers.
  void push() {
    final d = desk!;
    if (!_reaches(d)) return;
    if (d.here == null) return say(const Message('You\'re on no branch, so there is nothing to push'));
    if (d.rewritten) return unawaited(askReplace());
    if (d.ahead == 0 && !d.unpublished) return say(Message('${d.here!.upstream} has all commits of ${d.hereName}'));
    unawaited(d.push());
  }

  void pull() {
    final d = desk!, up = d.here?.upstream;
    if (!_reaches(d)) return;
    if (up == null) return say(Message('${d.hereName} isn\'t on a server, so there is nothing to pull'));
    if (d.rewritten) return say(Message('$up has the old version of your commits, and pulling brings them back', action: 'Pull anyway', onAction: d.pull));
    unawaited(d.pull());
  }

  void fetch() {
    if (_reaches(desk!)) unawaited(desk!.fetch());
  }

  /// Says what the server would lose, and replaces its version of the branch after a yes.
  Future<void> askReplace() async {
    final d = desk!, lost = await _wait('Comparing with the server', d.lost());
    if (lost == null || _gone || desk != d) return;
    // nothing to lose, so an ordinary push will do
    if (lost.count == 0) return unawaited(d.push());
    final up = d.here?.upstream ?? 'the server', rest = lost.count - lost.some.length;
    final names = [for (final c in lost.some) '"${c.summary}" by ${c.you ? 'you' : c.who}', if (rest > 0) '$rest more'];
    ask?.call(
      Question(
        title: 'Replace $up?',
        note:
            'Your ${d.hereName} takes its place. ${plural(lost.count, 'commit')} there ${lost.count == 1 ? 'goes' : 'go'} away: ${names.join(', ')}.\n\n'
            'You can\'t undo this here, and anyone who works on this branch has to catch up by hand.',
        fields: const [],
        button: 'Force push',
        onDone: (_, _) async {
          unawaited(d.pushOver(lost.tip));
          return null;
        },
      ),
    );
  }

  // ---- the repositories on this computer ----

  final peeks = <String, RepoPeek>{};

  /// Repositories that can't be read, and why.
  final lost = <String, String>{};
  bool _peeking = false;

  Future<void> peekAll() async {
    unawaited(_findPlaces());
    if (_peeking) return;
    _peeking = true;
    final queue = [for (final r in settings.repositories) r.path];
    Future<void> worker() async {
      while (queue.isNotEmpty && !_gone) {
        final path = queue.removeAt(0);
        try {
          peeks[path] = await peekRepository(path: path);
          lost.remove(path);
        } on Problem catch (p) {
          peeks.remove(path);
          lost[path] = await Directory(path).exists() ? p.message : 'This folder is gone';
        }
        _tell();
      }
    }

    await [for (var i = 0; i < 4; i++) worker()].wait;
    _peeking = false;
  }

  // ---- git on a server ----

  /// The server the open repository is on, as `user@host`, when git could run there.
  String? host;
  final _offered = <String>{};

  static String hostName(String host) => host.substring(host.lastIndexOf('@') + 1);

  /// Finds out whether git could run on a server for the repository that was just opened, and says so once.
  Future<void> _lookForServer(Desk d, {bool quietly = false}) async {
    final found = await serverOf(path: d.path);
    if (_gone || desk != d) return;
    host = found;
    _tell();
    if (found == null || quietly) return;
    if (d.session.apart() case final p?) {
      return say(Message('${p.message} Until it works, git runs here, which is slower.', detail: p.detail, action: 'Try again', onAction: () => unawaited(_tryServer(found)), trouble: true));
    }
    if (settings.servers.containsKey(found) || !_offered.add(found)) return;
    say(Message('${d.name} is on ${hostName(found)}. Git could run there, which is much faster.', action: 'How?', onAction: () => askServer(found)));
  }

  /// Asks where git should run for a folder on a server before anything there is read, as that takes long from here.
  /// The answer counts for every folder of that server. False when you don't want to open it after all.
  /// With [about], that is said in place of what goes for opening it.
  /// [looking] is shown while it finds out.
  Future<bool> _whereToRun(String folder, {String Function(String server)? about, String? looking}) async {
    final which = serverOf(path: folder), found = await (looking == null ? which : _wait(looking, which));
    if (_gone) return false;
    if (found == null || settings.servers.containsKey(found)) return true;
    // when the app starts, there may be no window to ask in yet
    if (ask == null) await WidgetsBinding.instance.endOfFrame;
    // one question at a time
    if (_gone || _asking) return false;
    if (ask == null) return true;
    _asking = true;
    // nothing is being opened while you think about it
    if (about == null && opening != null) {
      opening = null;
      _tell();
    }
    try {
      await askServer(found, about: (about ?? (on) => '${baseName(folder)} is on $on, and reading it from here can take long.')(hostName(found)));
    } finally {
      _asking = false;
    }
    return !_gone && settings.servers.containsKey(found);
  }

  bool _asking = false;

  /// Says what it means to run git on a server, and does it after a yes. When something waits for the
  /// answer, [about] tells what, and git can also be left to run here.
  Future<void> askServer(String host, {String? about}) async {
    final name = hostName(host), at = host.lastIndexOf('@'), user = at < 0 ? 'you' : host.substring(0, at);
    await ask?.call(
      Question(
        title: 'Run git on $name?',
        note:
            '${about == null ? '' : '$about\n\n'}'
            'Git reads thousands of small files. When it runs where they are, only the results have to travel.\n\n'
            'Merganser puts a small program on $name, in the folder .cache/merganser of $user, and starts it over SSH with your key. It ends when you close Merganser.\n\n'
            'Everything git does for the folders from there, hooks too, then happens on $name as $user. In Settings you can go back, which deletes the program.',
        fields: const [],
        button: 'Run it there',
        other: about == null
            ? null
            : (
                'Run it here',
                () {
                  settings
                    ..servers[host] = false
                    ..save();
                  _tell();
                },
              ),
        onDone: (_, _) => runOn(host, true),
      ),
    );
  }

  /// Runs git on a server from now on, or here again. Returns what is wrong if that didn't work.
  Future<String?> runOn(String host, bool there) async {
    String? trouble;
    try {
      if (there) {
        useServer(host: host, on_: true);
        await reachServer(host: host);
      } else {
        await leaveServer(host: host);
      }
    } on Problem catch (p) {
      if (there) {
        useServer(host: host, on_: false);
        return p.message;
      }
      trouble = 'Git runs here again, but ${hostName(host)} can\'t be reached. The small program is still there, in .cache/merganser.';
    }
    if (_gone) return null;
    settings
      ..servers[host] = there
      ..save();
    _tell();
    await _reopen(host);
    if (trouble != null) say(Message(trouble, trouble: true));
    return null;
  }

  Future<void> _tryServer(String host) async {
    try {
      await reachServer(host: host);
    } on Problem catch (p) {
      return say(Message(p.message, detail: p.detail, action: 'Try again', onAction: () => unawaited(_tryServer(host)), trouble: true));
    }
    if (!_gone) await _reopen(host);
  }

  /// Reads the repositories on a server again, now that git runs somewhere else. Those in other tabs wait until you go there.
  Future<void> _reopen(String host) async {
    for (final t in tabs) {
      final d = t.desk;
      if (d == null || identical(d, desk) || d.busy != null || await serverOf(path: d.path) != host || !identical(t.desk, d)) continue;
      t.desk = null;
      d
        ..removeListener(_follow)
        ..removeListener(_tell)
        ..dispose();
    }
    if (!_gone && this.host == host && desk != null) await open(desk!.path, again: true);
  }

  /// Repositories that were cloned and not opened yet.
  final _cloned = <String>{};

  /// The repository that is being opened.
  String? opening;

  /// Opens a repository. With [again], also when it is open already.
  Future<void> open(String folder, {bool again = false}) async {
    if (opening != null) return;
    opening = folder;
    _tell();
    final path = await _real(folder);
    if (_gone) return;
    if (!again && _tabOf(path)?.desk != null) {
      opening = null;
      return _turnTo(_tabOf(path)!);
    }
    final go = await _whereToRun(path);
    // something else may be on its way by now
    if (_gone || (opening != null && opening != folder)) return;
    opening = go ? path : null;
    if (!go) return _tell();
    _tell();
    try {
      Desk? made;
      final next = made = await Desk.open(path, say: (m) => made == null ? say(m) : _sayFrom(made, m), watch: watch, loose: settings.ignoreSpaces);
      if (_gone) return next.dispose();
      var tab = _tabOf(next.path);
      if (tab?.desk != null && !again) {
        // a folder inside of one that is open
        next.dispose();
        return _turnTo(tab!);
      }
      if (tab == null) tabs.add(tab = RepoTab(next.path));
      final before = tab.desk;
      // for the questions it asks, the repository they are about has to be on screen
      void here() {
        final t = tabs.where((t) => identical(t.desk, next)).firstOrNull;
        if (t != null) _turnTo(t);
      }

      tab.desk = next
        ..fresh = _cloned.remove(next.path)
        ..addListener(_tell)
        ..addListener(_follow)
        ..onNoIdentity = ((again) {
          here();
          askWho(again);
        })
        ..onSignIn = ((p, then) {
          if (p.ask != null) here();
          return _signIn(p, then, on: next.server);
        })
        ..onReplace = (() {
          here();
          askReplace();
        })
        ..onOpen = ((folder) => unawaited(open(folder)));
      next.message
        ..text = settings.drafts[next.path] ?? ''
        ..addListener(() {
          final text = next.draft;
          if (text == (settings.drafts[next.path] ?? '')) return;
          text.trim().isEmpty ? settings.drafts.remove(next.path) : settings.drafts[next.path] = text;
          settings.save();
        });
      settings.remember(next.path);
      _keepTabs();
      final library = _library;
      _turnTo(tab, quietly: false);
      if (again) _library = library;
      before
        ?..removeListener(_follow)
        ..removeListener(_tell)
        ..dispose();
    } on Problem catch (p) {
      final there = await Directory(path).exists();
      say(switch (p.kind) {
        ProblemKind.untrusted => Message(
          '${baseName(path)} belongs to someone else on this computer. Opening it can run programs they put there.',
          action: 'Trust this folder',
          onAction: () => _then(() => trustFolder(path: path), path),
          trouble: true,
        ),
        ProblemKind.notARepository when there => Message(
          'There is no repository in ${baseName(path)}',
          action: 'Start one there',
          onAction: () => _then(() => startRepository(path: path), path),
          trouble: true,
        ),
        _ => Message(p.message, detail: p.detail, trouble: true),
      });
    } finally {
      opening = null;
      _tell();
    }
  }

  void _follow() {
    forges.follow(desk);
    names.follow(desk);
    if (_handed.isNotEmpty) _clearHanded();
  }

  // ---- tabs ----

  /// The repositories that are open, from left to right.
  final tabs = <RepoTab>[];

  RepoTab? _tabOf(String path) => tabs.where((t) => t.path == path).firstOrNull;

  /// The tab on screen, unless that is the list of all repositories.
  RepoTab? get tab => _library ? null : tabs.where((t) => t.desk != null && identical(t.desk, desk)).firstOrNull;

  void _keepTabs() {
    settings
      ..tabs = [for (final t in tabs) t.path]
      ..save();
  }

  /// Shows a tab whose repository was read already. The one before it rests until you come back.
  void _turnTo(RepoTab t, {bool quietly = true}) {
    final next = t.desk!, other = !identical(next, desk);
    _library = false;
    if (other) {
      desk?.focused = false;
      desk = next..focused = _front;
      _large = false;
      hush();
      host = null;
      settings
        ..last = next.path
        ..save();
      unawaited(_lookForServer(next, quietly: quietly));
      if (quietly) unawaited(next.refresh());
      _follow();
    }
    _tell();
  }

  /// Goes to a tab, and reads its repository if that hasn't happened yet.
  Future<void> showTab(RepoTab t) async => t.desk == null ? await open(t.path) : _turnTo(t);

  /// Goes to the next tab, or the one before.
  void walkTabs(int by) {
    if (tabs.isEmpty) return;
    final at = tabs.indexWhere((t) => t.desk != null && identical(t.desk, desk));
    unawaited(showTab(tabs[at < 0 ? 0 : (at + by) % tabs.length]));
  }

  /// The tabs that were closed since the app started, the last one at the end, and where they were.
  final _closedTabs = <(String, int)>[];

  /// The repository that [reopenTab] brings back.
  String? get closedTab => _closedTabs.where((c) => _tabOf(c.$1) == null).lastOrNull?.$1;

  /// Brings back the tab that was closed last, in its old place. Again, and the one before it comes.
  Future<void> reopenTab() async {
    if (opening != null) return;
    _closedTabs.removeWhere((c) => _tabOf(c.$1) != null);
    if (_closedTabs.isEmpty) return;
    final (path, at) = _closedTabs.removeLast();
    final t = RepoTab(path);
    tabs.insert(min(at, tabs.length), t);
    await open(path);
    // it couldn't be opened, and the app has said why
    if (_gone || t.desk != null || !tabs.remove(t)) return;
    _keepTabs();
    _tell();
  }

  void closeTab(RepoTab t, {bool sure = false}) {
    final d = t.desk, at = tabs.indexOf(t);
    if (at < 0 || opening == t.path) return;
    // git goes on, but nobody would hear how it went
    if (d?.busy case final busy?) return say(Message('${t.name} is still busy: $busy'));
    if (!sure && (d?.wrote ?? false)) return _askLines(t, 'Close', () => closeTab(t, sure: true));
    tabs.removeAt(at);
    _closedTabs.add((t.path, at));
    _keepTabs();
    if (d != null) {
      if (identical(d, desk)) {
        final library = _library, next = tabs.isEmpty ? null : tabs[min(at, tabs.length - 1)];
        desk = null;
        host = null;
        _library = true;
        _large = false;
        if (next == null) {
          settings
            ..last = null
            ..save();
        } else if (next.desk != null) {
          _turnTo(next);
          _library = library;
        } else if (!library) {
          unawaited(open(next.path));
        }
        _follow();
      }
      d
        ..removeListener(_follow)
        ..removeListener(_tell)
        ..dispose();
    }
    _tell();
  }

  /// Asks before the lines go that you wrote in the merge of a repository.
  void _askLines(RepoTab t, String word, VoidCallback then) => unawaited(
    ask?.call(
      Question(
        title: '$word ${t.name}?',
        note: 'You wrote lines in its merge. They are lost if you leave before you finish it.',
        fields: const [],
        button: '$word anyway',
        onDone: (_, _) async {
          then();
          return null;
        },
      ),
    ),
  );

  Future<void> closeOthers(RepoTab t) async {
    // closing the one on screen would open the next, only to close it too
    await showTab(t);
    if (_gone || !tabs.contains(t)) return;
    final stay = <String>[];
    for (final o in [...tabs]) {
      if (identical(o, t)) continue;
      (o.desk?.wrote ?? false) ? stay.add(o.name) : closeTab(o);
    }
    if (stay.isNotEmpty) say(Message('${listed(stay)} stayed open, as you wrote lines in the merge there'));
  }

  /// Says something about a repository, with its name when another one is on screen.
  void _sayFrom(Desk d, Message m) {
    final t = _tabOf(d.path);
    if (identical(d, desk) || t == null) return say(m);
    say(
      Message(
        '${d.name}: ${m.text}',
        detail: m.detail,
        trouble: m.trouble,
        action: m.action,
        onAction: m.onAction == null
            ? null
            : () {
                if (identical(t.desk, d)) _turnTo(t);
                m.onAction!();
              },
      ),
    );
  }

  // ---- merge tools ----

  /// Folders with the versions of files that merge tools work with.
  final _handed = <(Desk, Directory)>[];

  /// Deletes them once their conflicts are over.
  void _clearHanded({bool all = false}) => _handed.removeWhere((h) {
    final (d, folder) = h;
    final over = all || !tabs.any((t) => identical(t.desk, d)) || (!d.merging && !_outside.keys.any((k) => identical(k.$1, d)));
    if (over && folder.existsSync()) folder.deleteSync(recursive: true);
    return over;
  });

  /// The files that are open in a merge tool, and what it is called.
  final _outside = <(Desk, String), String>{};

  /// The merge tool that has this file open now.
  String? outside(Desk d, String path) => _outside[(d, path)];

  /// Asks before what another program saved in a file is thrown away.
  void askRestart(String path) => ask?.call(
    Question(
      title: 'Start over with ${baseName(path)}?',
      note: 'The file goes back to how git left it, with every conflict open again. What is in it now will be gone.',
      fields: const [],
      button: 'Start over',
      onDone: (_, _) async {
        unawaited(desk!.restartFile(path));
        return null;
      },
    ),
  );

  /// Opens a file with conflicts in another program. What that one saves is the new content of the file, and is only
  /// taken when you finish the merge.
  Future<void> openMerger(String path) async {
    final d = desk!, p = await opener.merger();
    if (_gone || _outside.containsKey((d, path))) return;
    if (p == null) {
      return askProgram('merge tool', null, (text) {
        settings
          ..merger = text
          ..save();
        unawaited(openMerger(path));
      });
    }
    _outside[(d, path)] = p.name;
    _tell();
    final clock = Stopwatch()..start();
    try {
      final folder = await Directory.systemTemp.createTemp('merganser-merge-');
      _handed.add((d, folder));
      final [base, local, remote] = await d.session.putSides(path: path, folder: folder.path);
      final code = await opener.merge(p, (base: base, local: local, remote: remote, merged: '${d.path}/$path'), d.path);
      if (code != 0 && clock.elapsed < const Duration(seconds: 5)) {
        say(Message('${p.name} ended at once, with the code $code. Settings lets you choose another merge tool.', trouble: true));
      }
    } on Problem catch (e) {
      say(Message(e.message.endsWith('start') ? '${e.message}. Settings lets you choose another merge tool.' : e.message, detail: e.detail, trouble: true));
    } on FileSystemException catch (e) {
      say(Message('The files for ${p.name} couldn\'t be written', detail: '$e', trouble: true));
    } finally {
      _outside.remove((d, path));
      _tell();
    }
    if (!_gone) await d.refresh();
  }

  Future<void> _then(Future<void> Function() work, String path) async {
    try {
      await work();
    } on Problem catch (p) {
      return say(Message(p.message, detail: p.detail, trouble: true));
    }
    await open(path);
  }

  bool _choosing = false;

  /// Lets you choose a folder: a repository to open, or a folder with some inside.
  Future<void> chooseFolder() async {
    if (_choosing) return;
    _choosing = true;
    try {
      final folder = await getDirectoryPath(initialDirectory: _usualPlace, confirmButtonText: 'Open');
      if (folder != null) await take(folder);
    } finally {
      _choosing = false;
    }
  }

  /// Opens the folders that were dropped on the window, just like chosen ones.
  Future<void> dropped(List<String> paths) async {
    if (_choosing) return;
    _choosing = true;
    try {
      var any = false;
      for (final path in paths) {
        if (!await Directory(path).exists()) continue;
        any = true;
        if (_gone) return;
        await take(path);
      }
      if (!any && !_gone) say(const Message('Drop a folder here to open the repository in it'));
    } on Problem catch (p) {
      say(Message(p.message, detail: p.detail, trouble: true));
    } finally {
      _choosing = false;
    }
  }

  Future<void> take(String folder) async {
    final looking = 'Looking for repositories in ${baseName(folder)}';
    if (!await _whereToRun(await _wait(looking, _real(folder)), looking: looking)) return;
    final found = await _wait(looking, findRepositories(folder: folder, deep: 5));
    // the folder itself, or something for `open` to explain
    if (found.isEmpty || found.first == folder) return open(folder);
    final added = found.where(settings.add).length;
    say(Message(added == 0 ? 'Everything in ${baseName(folder)} is already on the list' : 'Added ${plural(added, 'repository')}'));
    _tell();
    await peekAll();
  }

  void forget(String path, {bool sure = false}) {
    if (_tabOf(path) case final t?) {
      if (!sure && (t.desk?.wrote ?? false)) return _askLines(t, 'Forget', () => forget(path, sure: true));
      closeTab(t, sure: sure);
    }
    _closedTabs.removeWhere((c) => c.$1 == path);
    settings.forget(path);
    peeks.remove(path);
    lost.remove(path);
    _tell();
  }

  bool making = false;

  Future<void> openSample() async {
    if (making) return;
    making = true;
    _tell();
    try {
      final path = await makeSample(folder: '${settings.folder}${Platform.pathSeparator}sample');
      await open(path);
    } on Problem catch (p) {
      say(Message(p.message, detail: p.detail, trouble: true));
    } finally {
      making = false;
      _tell();
    }
  }

  // ---- cloning ----

  final url = TextEditingController();
  Cloning? cloning;
  double cloned = 0;
  Timer? _clock;

  /// Where most repositories are, for folder pickers to start at, and where clones go.
  String _usualPlace = Settings.home(), cloneInto = Settings.home();

  /// Looks which of those folders exist. That can take a while when a disk sleeps, so nothing on screen waits for it.
  Future<void> _findPlaces() async {
    var usual = Settings.home();
    for (final r in [...settings.repositories]) {
      final folder = folderName(r.path);
      if (folder.startsWith(settings.folder) || !await Directory(folder).exists()) continue;
      usual = folder;
      break;
    }
    final chosen = settings.cloneInto, into = chosen != null && await Directory(chosen).exists() ? chosen : usual;
    if (_gone || (usual == _usualPlace && into == cloneInto)) return;
    _usualPlace = usual;
    cloneInto = into;
    _tell();
  }

  /// Asks where a file should be saved.
  Future<String?> Function(String name) askPlace = (name) async => (await getSaveLocation(suggestedName: name))?.path;

  /// Asks for a file to open.
  Future<String?> Function() askFile = () async => (await openFile())?.path;

  /// Saves a file as it was at a commit, wherever you say. [tell] hears what became of it.
  Future<void> saveOld(Desk d, String id, String path, void Function(String text, {bool trouble}) tell) => _saveAs(baseName(path), tell, (to) => d.session.saveFile(id: id, path: path, to: to));

  /// Saves commits as a patch file, or with none of them the uncommitted changes that are ticked. The commits come
  /// oldest first.
  Future<void> savePatch(Desk d, {List<String> ids = const [], List<TickedFile>? files, required String name}) {
    if (d.changes == null && ids.isEmpty) return Future.value();
    final picked = ids.isEmpty ? (files ?? d.tickedFiles) : const <TickedFile>[];
    if (ids.isEmpty && picked.isEmpty) {
      say(const Message('Tick what the patch should hold first'));
      return Future.value();
    }
    // something every system takes as a name
    final plain = name.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    final short = plain.length > 60 ? plain.substring(0, 60) : plain;
    void tell(String text, {bool trouble = false}) => say(Message(text, trouble: trouble));
    return _saveAs('${short.isEmpty ? 'changes' : short}.patch', tell, (to) => d.session.savePatch(ids: ids, files: picked, to: to));
  }

  Future<void> _saveAs(String name, void Function(String text, {bool trouble}) tell, Future<void> Function(String to) write) async {
    final to = await askPlace(name);
    if (to == null) return;
    Future<String?> save() async {
      tell('Saving ${baseName(to)}');
      try {
        await write(to);
        tell('Saved as $to');
        return null;
      } on Problem catch (p) {
        final text = [p.message, if (p.detail.isNotEmpty) p.detail].join(' ');
        tell(text, trouble: true);
        return text;
      }
    }

    // the dialog on Linux doesn't ask, the others do
    if (Platform.isLinux && await FileSystemEntity.type(to) != FileSystemEntityType.notFound) {
      return ask?.call(
        Question(
          title: 'Replace ${baseName(to)}?',
          note: 'There is a file with this name in ${folderName(to)} already. What is in it now will be gone.',
          fields: const [],
          button: 'Replace it',
          onDone: (_, _) => save(),
        ),
      );
    }
    await save();
  }

  Future<void> chooseCloneInto() async {
    final folder = await getDirectoryPath(initialDirectory: cloneInto, confirmButtonText: 'Clone into this folder');
    if (folder == null) return;
    settings
      ..cloneInto = folder
      ..save();
    cloneInto = folder;
    _tell();
  }

  /// Whether clones leave the older history on the server, from now on.
  void cloneOnlyRecent(bool v) {
    settings
      ..cloneRecent = v
      ..save();
    _tell();
  }

  Future<void> clone() async {
    final from = url.text.trim();
    if (cloning != null) return cloning!.stop();
    if (from.isEmpty) return say(const Message('Paste the address of a repository first'));
    final name = cloneName(url: from);
    if (name == null) return say(const Message('That doesn\'t look like the address of a repository', trouble: true));
    await _findPlaces();
    // over there, git has other keys
    final keys = !isWebLink(from) && !from.startsWith('file:');
    String about(String on) => '$name will be on $on, and cloning it there from here can take long.${keys ? ' When git runs there, it uses the SSH keys of $on for this address, not yours.' : ''}';
    if (!await _whereToRun(await _real(cloneInto), about: about)) return;
    if (_gone || cloning != null) return;
    final work = cloning = Cloning();
    cloned = 0;
    _clock = Timer.periodic(const Duration(milliseconds: 100), (_) {
      final now = work.progress();
      if (now == cloned) return;
      cloned = now;
      _tell();
    });
    _tell();
    try {
      final path = await work.run(url: from, parent: cloneInto, recent: settings.cloneRecent);
      if (_gone) return;
      url.clear();
      settings.add(path);
      _cloned.add(await _real(path));
      unawaited(peekAll());
      say(Message('Cloned $name', action: 'Open it', onAction: () => open(path)));
    } on Problem catch (p) {
      if (_gone || p.kind == ProblemKind.stopped || _signIn(p, clone, on: work.server())) return;
      say(Message(p.message, detail: p.detail, trouble: true));
    } finally {
      _clock?.cancel();
      cloning = null;
      _tell();
    }
  }
}

/// Where a path really leads: no links, no dots, no slash at the end.
Future<String> _real(String path) async {
  try {
    return await Directory(path).resolveSymbolicLinks();
  } on FileSystemException {
    return path;
  }
}
