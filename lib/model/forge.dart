/// Talks to GitHub and GitLab, in their own words. Everything here runs beside the window, so that neither a slow network
/// nor a long answer can hold it up.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

enum ForgeKind {
  gitHub('GitHub', 'pull request', '#'),
  gitLab('GitLab', 'merge request', '!');

  const ForgeKind(this.title, this.request, this.sign);
  final String title;

  /// What it calls a proposal to merge something, and what stands before the number of one.
  final String request, sign;
}

/// A server, and who you are there.
class Access {
  const Access(this.kind, this.server, {this.token});
  final ForgeKind kind;

  /// Such as `https://github.com`.
  final String server;
  final String? token;

  String get host => server.substring(server.indexOf('://') + 3);

  /// Where programs talk to it.
  String get api => switch (kind) {
    ForgeKind.gitHub when server == 'https://github.com' => 'https://api.github.com',
    ForgeKind.gitHub => '$server/api/v3',
    ForgeKind.gitLab => '$server/api/v4',
  };
}

/// A repository on such a server.
class Project {
  const Project(this.kind, this.server, this.path, {this.remote});
  final ForgeKind kind;
  final String server;

  /// Such as `mara/tidewatch`.
  final String path;

  /// What this repository here calls it, if it does.
  final String? remote;

  String get web => '$server/$path';

  bool same(Project o) => server == o.server && path.toLowerCase() == o.path.toLowerCase();
}

/// The server and the path in an address, whichever way it is written.
({String host, String? web, String path})? readAddress(String url) {
  String? host, web, path;
  if (url.indexOf('://') case final at when at > 0) {
    final it = Uri.tryParse(url);
    if (it == null || it.host.isEmpty) return null;
    host = it.host.toLowerCase();
    path = Uri.decodeFull(it.path);
    if (it.scheme == 'http' || it.scheme == 'https') {
      web = '${it.scheme}://$host${it.hasPort ? ':${it.port}' : ''}';
    } else if (it.scheme != 'ssh' && it.scheme != 'git' && it.scheme != 'git+ssh') {
      return null;
    }
  } else {
    // git@host:path, but not C:\path
    final m = RegExp(r'^(?:[^@/\\:]+@)?([A-Za-z0-9._-]{2,}):(?!\\)(.+)$').firstMatch(url);
    if (m == null) return null;
    host = m[1]!.toLowerCase();
    path = m[2]!;
  }
  path = path.replaceAll(RegExp(r'^/+|/+$'), '');
  if (path.endsWith('.git')) path = path.substring(0, path.length - 4);
  if (!path.contains('/')) return null;
  // the same servers under the names they have for strict firewalls
  if (host == 'ssh.github.com' || host == 'www.github.com') host = 'github.com';
  if (host == 'altssh.gitlab.com') host = 'gitlab.com';
  return (host: host, web: web, path: path);
}

enum ForgeProblem { signIn, denied, missing, limited, offline, other }

/// Why a server didn't do what we asked.
class ForgeTrouble implements Exception {
  const ForgeTrouble(this.kind, this.message, {this.until});
  final ForgeProblem kind;
  final String message;

  /// When asking makes sense again.
  final DateTime? until;

  @override
  String toString() => message;
}

enum CheckState { failed, running, passed, skipped }

/// One thing a server tried with a commit, such as its tests.
class Check {
  const Check(this.name, this.state, {this.url, this.about = ''});
  final String name, about;
  final CheckState state;
  final String? url;
}

/// All that was tried with a commit.
class Checks {
  Checks(List<Check> all, {this.more = 0}) : all = [...all]..sort((a, b) => a.state != b.state ? a.state.index - b.state.index : a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  final List<Check> all;

  /// Older ones that weren't read.
  final int more;

  /// How it went altogether. Nothing, when nothing was tried.
  CheckState? get state => all.isEmpty ? null : all.first.state;
  int count(CheckState s) => all.where((c) => c.state == s).length;

  String get words => switch (state) {
    null => 'No checks',
    CheckState.failed => '${count(CheckState.failed)} of ${all.length} checks failed',
    CheckState.running => 'Checks are running',
    CheckState.passed => 'Checks passed',
    CheckState.skipped => 'Checks were skipped',
  };
}

enum TopicState { open, draft, merged, closed }

/// A pull request or an issue.
class Topic {
  const Topic({
    required this.place,
    required this.number,
    required this.title,
    required this.body,
    required this.who,
    required this.state,
    required this.made,
    required this.changed,
    required this.url,
    required this.labels,
    required this.comments,
    this.request,
  });
  final Project place;
  final int number;
  final String title, body, who, url;
  final TopicState state;

  /// In seconds, as git keeps them.
  final int made, changed;
  final List<String> labels;

  /// How many, if the list says so.
  final int? comments;

  /// What it wants to merge, unless it is an issue.
  final Proposal? request;

  String get name => '${request == null ? '#' : place.kind.sign}$number';
}

class Proposal {
  const Proposal({required this.from, required this.into, required this.head, required this.home});
  final String from, into, head;

  /// The repository its branch is in, such as `mara/tidewatch`. Nothing, when that is gone or isn't said, as for forks on GitLab.
  final String? home;
}

/// What someone wrote under a pull request or an issue.
class Remark {
  const Remark(this.who, this.text, this.time, {this.verdict = ''});
  final String who, text, verdict;
  final int time;
}

/// A repository you can clone.
class Listed {
  const Listed({required this.path, required this.about, required this.https, required this.ssh, required this.private, required this.fork, required this.changed});
  final String path, about, https, ssh;
  final bool private, fork;
  final int changed;
}

/// What a repository is like over there.
class About {
  const About({required this.path, required this.id, required this.main, required this.issues, required this.parent});
  final String path, id, main;
  final bool issues;

  /// The project it was forked from.
  final String? parent;
}

typedef Page<T> = ({List<T> all, bool more});

// ---- what can be asked ----

/// The name of whoever this token belongs to.
Future<String> whoAmI(Access a) => _talk(a, (line) async {
  final me = _map(await line.get('/user'));
  return _text(me[a.kind == ForgeKind.gitHub ? 'login' : 'username']);
});

Future<Page<Listed>> yourRepositories(Access a, int page) => _talk(a, (line) async {
  final hub = a.kind == ForgeKind.gitHub;
  final all = _list(
    await line.get(
      hub ? '/user/repos' : '/projects',
      hub ? {'sort': 'pushed', 'per_page': '100', 'page': '$page'} : {'membership': 'true', 'order_by': 'last_activity_at', 'per_page': '100', 'page': '$page'},
    ),
  );
  return (
    more: all.length == 100,
    all: [
      for (final r in all)
        Listed(
          path: _text(r[hub ? 'full_name' : 'path_with_namespace']),
          about: _text(r['description']),
          https: _text(r[hub ? 'clone_url' : 'http_url_to_repo']),
          ssh: _text(r[hub ? 'ssh_url' : 'ssh_url_to_repo']),
          private: hub ? r['private'] == true : _text(r['visibility']) == 'private',
          fork: hub ? r['fork'] == true : r['forked_from_project'] != null,
          changed: _time(r[hub ? 'pushed_at' : 'last_activity_at']),
        ),
    ],
  );
});

Future<About> aboutPlace(Access a, String path) => _talk(a, (line) => _about(line, path));

Future<About> _about(_Line line, String path) async {
  final hub = line.a.kind == ForgeKind.gitHub, r = _map(await line.get(line.at(path))), parent = _map(r[hub ? 'parent' : 'forked_from_project']);
  return About(
    path: _text(r[hub ? 'full_name' : 'path_with_namespace']),
    id: _text(r['id']),
    main: _text(r['default_branch']),
    issues: hub ? r['has_issues'] != false : r['issues_enabled'] != false && r['issues_access_level'] != 'disabled',
    parent: parent.isEmpty ? null : _text(parent[hub ? 'full_name' : 'path_with_namespace']),
  );
}

/// Pull requests or issues, those that changed last first.
Future<Page<Topic>> topics(Access a, Project place, {required bool issues, required bool open, required int page}) => _talk(a, (line) async {
  final at = line.at(place.path);
  if (a.kind == ForgeKind.gitHub) {
    final all = _list(await line.get('$at/${issues ? 'issues' : 'pulls'}', {'state': open ? 'open' : 'closed', 'sort': 'updated', 'direction': 'desc', 'per_page': '100', 'page': '$page'}));
    return (
      more: all.length == 100,
      // to GitHub, a pull request is an issue, too
      all: [
        for (final t in all)
          if (!issues || t['pull_request'] == null) _gitHubTopic(place, t, issues: issues),
      ],
    );
  }
  final lists = <List<Map<String, dynamic>>>[
    for (final state in open ? ['opened'] : (issues ? ['closed'] : ['merged', 'closed']))
      _list(await line.get('$at/${issues ? 'issues' : 'merge_requests'}', {'state': state, 'order_by': 'updated_at', 'per_page': '50', 'page': '$page'})),
  ];
  final all = [for (final l in lists) ...l.map((t) => _gitLabTopic(place, t, issues: issues))]..sort((x, y) => y.changed - x.changed);
  return (more: lists.any((l) => l.length == 50), all: all);
});

Topic _gitHubTopic(Project place, Map<String, dynamic> t, {required bool issues}) {
  final head = _map(t['head']), base = _map(t['base']);
  return Topic(
    place: place,
    number: _number(t['number']),
    title: _text(t['title']),
    body: _text(t['body']),
    who: _text(_map(t['user'])['login'], 'someone'),
    state: t['state'] == 'closed' ? (t['merged_at'] != null ? TopicState.merged : TopicState.closed) : (t['draft'] == true ? TopicState.draft : TopicState.open),
    made: _time(t['created_at']),
    changed: _time(t['updated_at']),
    url: _text(t['html_url']),
    labels: [for (final l in t['labels'] is List ? t['labels'] as List : const []) l is Map ? _text(l['name']) : '$l'],
    comments: t['comments'] is int ? t['comments'] as int : null,
    request: issues ? null : Proposal(from: _text(head['ref']), into: _text(base['ref']), head: _text(head['sha']), home: head['repo'] == null ? null : _text(_map(head['repo'])['full_name'])),
  );
}

Topic _gitLabTopic(Project place, Map<String, dynamic> t, {required bool issues}) => Topic(
  place: place,
  number: _number(t['iid']),
  title: _text(t['title']),
  body: _text(t['description']),
  who: _text(_map(t['author'])['username'], 'someone'),
  state: switch (_text(t['state'])) {
    'merged' => TopicState.merged,
    'closed' || 'locked' => TopicState.closed,
    _ => t['draft'] == true ? TopicState.draft : TopicState.open,
  },
  made: _time(t['created_at']),
  changed: _time(t['updated_at']),
  url: _text(t['web_url']),
  labels: [for (final l in t['labels'] is List ? t['labels'] as List : const []) l is Map ? _text(l['name']) : '$l'],
  comments: t['user_notes_count'] is int ? t['user_notes_count'] as int : null,
  request: issues
      ? null
      : Proposal(from: _text(t['source_branch']), into: _text(t['target_branch']), head: _text(t['sha']), home: t['source_project_id'] == t['target_project_id'] ? place.path : null),
);

/// What people wrote about it, oldest first.
Future<List<Remark>> remarks(Access a, Topic t) => _talk(a, (line) async {
  final at = line.at(t.place.path), all = <Remark>[];
  if (a.kind == ForgeKind.gitHub) {
    for (final c in _list(await line.get('$at/issues/${t.number}/comments', {'per_page': '100'}))) {
      all.add(Remark(_text(_map(c['user'])['login'], 'someone'), _text(c['body']), _time(c['created_at'])));
    }
    if (t.request != null) {
      for (final r in _list(await line.get('$at/pulls/${t.number}/reviews', {'per_page': '100'}))) {
        final verdict = switch (_text(r['state'])) {
          'APPROVED' => 'approved it',
          'CHANGES_REQUESTED' => 'wants changes',
          _ => '',
        };
        if (verdict.isEmpty && _text(r['body']).isEmpty) continue;
        all.add(Remark(_text(_map(r['user'])['login'], 'someone'), _text(r['body']), _time(r['submitted_at']), verdict: verdict));
      }
    }
  } else {
    for (final n in _list(await line.get('$at/${t.request == null ? 'issues' : 'merge_requests'}/${t.number}/notes', {'sort': 'asc', 'per_page': '100'}))) {
      if (n['system'] != true) all.add(Remark(_text(_map(n['author'])['username'], 'someone'), _text(n['body']), _time(n['created_at'])));
    }
  }
  return all..sort((x, y) => x.time - y.time);
});

/// What was tried with a commit.
Future<Checks> checksOf(Access a, String path, String commit) => _talk(a, (line) async {
  final at = '${line.at(path)}${a.kind == ForgeKind.gitHub ? '' : '/repository'}/commits/${Uri.encodeComponent(commit)}';
  try {
    if (a.kind == ForgeKind.gitHub) {
      // tokens for single repositories can't be allowed to see checks, only what GitHub Actions does
      Object? runs;
      ForgeTrouble? denied;
      Future<Object?> may(String what, Map<String, String> ask) async {
        try {
          return await line.get(what, ask);
        } on ForgeTrouble catch (t) {
          if (t.kind != ForgeProblem.denied) rethrow;
          denied = t;
          return null;
        }
      }

      runs = await may('$at/check-runs', {'per_page': '100'}) ?? await may('${line.at(path)}/actions/runs', {'head_sha': commit, 'per_page': '100'});
      final states = await may('$at/status', {'per_page': '100'});
      if (runs == null && states == null) throw denied!;
      final all = _list(_map(runs)['check_runs'] ?? _map(runs)['workflow_runs']), old = _list(_map(states)['statuses']);
      final newest = <String, ({Check check, int time})>{};
      for (final r in all) {
        final name = _text(r['name']), state = _gitHubState(_text(r['status']), _text(r['conclusion'])), begun = _time(r['started_at'] ?? r['run_started_at']);
        // one that waits for its turn is the newest there is
        final time = begun > 0 ? begun : DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final known = newest[name];
        // some run every hour on the same commit, and only the last time counts; of those that ran together, the worst does
        if (known != null && (known.time - time > 600 || known.check.state.index <= state.index)) continue;
        newest[name] = (check: Check(name, state, url: _link(r['html_url'] ?? r['details_url']), about: _text(_map(r['output'])['title'])), time: known?.time ?? time);
      }
      return Checks([
        for (final n in newest.values) n.check,
        for (final s in old)
          Check(
            _text(s['context']),
            switch (_text(s['state'])) {
              'success' => CheckState.passed,
              'pending' => CheckState.running,
              _ => CheckState.failed,
            },
            url: _link(s['target_url']),
            about: _text(s['description']),
          ),
      ], more: max(0, _number(_map(runs)['total_count']) - all.length));
    }
    final last = _map(_map(await line.get(at))['last_pipeline']);
    if (last.isEmpty) return Checks(const []);
    final whole = Check('Pipeline', _gitLabState(_text(last['status']), false), url: _link(last['web_url']));
    try {
      final jobs = _list(await line.get('${line.at(path)}/pipelines/${last['id']}/jobs', {'per_page': '100'}));
      final all = [for (final j in jobs) Check(_text(j['name']), _gitLabState(_text(j['status']), j['allow_failure'] == true), url: _link(j['web_url']), about: _text(j['stage']))];
      // the pipeline knows more than its jobs, for example when one it started elsewhere failed
      return Checks([if (all.isEmpty || !all.any((c) => c.state == whole.state)) whole, ...all]);
    } on ForgeTrouble catch (t) {
      if (t.kind == ForgeProblem.limited || t.kind == ForgeProblem.offline) rethrow;
      return Checks([whole]);
    }
  } on ForgeTrouble catch (t) {
    // GitHub says this about a commit it doesn't have
    if (t.message.startsWith('No commit found')) return Checks(const []);
    rethrow;
  }
});

CheckState _gitHubState(String status, String conclusion) => status != 'completed'
    ? CheckState.running
    : switch (conclusion) {
        'success' => CheckState.passed,
        'neutral' || 'skipped' || 'stale' => CheckState.skipped,
        _ => CheckState.failed,
      };

CheckState _gitLabState(String status, bool mayFail) => switch (status) {
  'success' => CheckState.passed,
  'failed' => mayFail ? CheckState.skipped : CheckState.failed,
  'canceled' || 'canceling' => CheckState.failed,
  'skipped' || 'manual' || 'scheduled' => CheckState.skipped,
  _ => CheckState.running,
};

/// Proposes to merge a branch, and returns the address of the page about it. [from] is where the branch is.
Future<String> propose(Access a, {required Project from, required String branch, required Project into, required String base, required String title, required String body, required bool draft}) =>
    _talk(a, (line) async {
      if (a.kind == ForgeKind.gitHub) {
        final head = from.same(into) ? branch : '${from.path.split('/').first}:$branch';
        return _text(_map(await line.post('${line.at(into.path)}/pulls', {'title': title, 'body': body, 'head': head, 'base': base, 'draft': draft}))['html_url']);
      }
      final target = (await _about(line, into.path)).id;
      return _text(
        _map(
          await line.post('${line.at(from.path)}/merge_requests', {
            'source_branch': branch,
            'target_branch': base,
            'target_project_id': int.tryParse(target) ?? target,
            'title': draft ? 'Draft: $title' : title,
            'description': body,
          }),
        )['web_url'],
      );
    });

/// Writes a new issue, and returns the address of the page about it.
Future<String> report(Access a, Project place, {required String title, required String body}) => _talk(a, (line) async {
  final hub = a.kind == ForgeKind.gitHub;
  return _text(_map(await line.post('${line.at(place.path)}/issues', {'title': title, hub ? 'body' : 'description': body}))[hub ? 'html_url' : 'web_url']);
});

// ---- how it is asked ----

Future<T> _talk<T>(Access a, Future<T> Function(_Line line) work) => Isolate.run(() async {
  final line = _Line(a);
  try {
    return await work(line).timeout(const Duration(seconds: 60), onTimeout: () => throw _silent(a));
  } finally {
    line.close();
  }
});

ForgeTrouble _silent(Access a) => ForgeTrouble(ForgeProblem.offline, '${a.host} doesn\'t answer.');

class _Line {
  _Line(this.a);
  final Access a;
  final _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..userAgent = 'Merganser';

  void close() => _client.close(force: true);

  /// The part of the address that names a repository.
  String at(String path) => a.kind == ForgeKind.gitHub ? '/repos/${path.split('/').map(Uri.encodeComponent).join('/')}' : '/projects/${Uri.encodeComponent(path)}';

  Future<Object?> get(String path, [Map<String, String> ask = const {}]) =>
      _send('GET', Uri.parse('${a.api}$path${ask.isEmpty ? '' : '?${ask.entries.map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}').join('&')}'}'), null, 0);

  Future<Object?> post(String path, Map<String, Object?> what) => _send('POST', Uri.parse('${a.api}$path'), what, 0);

  Future<Object?> _send(String how, Uri to, Map<String, Object?>? what, int hops) async {
    final int status;
    final HttpHeaders heads;
    final String text;
    try {
      final ask = await _client.openUrl(how, to);
      // a redirect must never take the token to another server
      ask.followRedirects = false;
      ask.headers.set('Accept', a.kind == ForgeKind.gitHub ? 'application/vnd.github+json' : 'application/json');
      if (a.kind == ForgeKind.gitHub) ask.headers.set('X-GitHub-Api-Version', '2022-11-28');
      if (a.token case final token?) ask.headers.set('Authorization', 'Bearer $token');
      if (what != null) {
        ask.headers.contentType = ContentType.json;
        ask.add(utf8.encode(jsonEncode(what)));
      }
      final got = await ask.close().timeout(const Duration(seconds: 30));
      status = got.statusCode;
      heads = got.headers;
      final bytes = BytesBuilder(copy: false);
      await for (final some in got.timeout(const Duration(seconds: 30))) {
        bytes.add(some);
        if (bytes.length > 32 << 20) throw ForgeTrouble(ForgeProblem.other, '${a.host} sent more than Merganser can take.');
      }
      text = utf8.decode(bytes.takeBytes(), allowMalformed: true);
    } on TimeoutException {
      throw _silent(a);
    } on HandshakeException {
      throw ForgeTrouble(ForgeProblem.offline, 'There is no safe connection to ${a.host}. Its certificate isn\'t one this computer trusts.');
    } on IOException {
      throw ForgeTrouble(ForgeProblem.offline, '${a.host} can\'t be reached.');
    }
    if (status >= 300 && status < 400 && how == 'GET' && hops < 3) {
      final next = heads.value('location');
      final where = next == null ? null : to.resolve(next);
      // a repository with a new name moves within the same server
      if (where != null && where.origin == to.origin) return _send(how, where, what, hops + 1);
    }
    if (status >= 200 && status < 300) {
      try {
        return text.isEmpty ? null : jsonDecode(text);
      } on FormatException {
        throw ForgeTrouble(ForgeProblem.other, '${a.host} answered with something other than expected. Is it really ${a.kind.title}?');
      }
    }
    throw _refused(status, heads, text);
  }

  ForgeTrouble _refused(int status, HttpHeaders heads, String text) {
    final says = _says(text), name = a.host;
    final left = heads.value('x-ratelimit-remaining') ?? heads.value('ratelimit-remaining'), wait = int.tryParse(heads.value('retry-after') ?? '');
    if (status == 429 || (status == 403 && (left == '0' || wait != null))) {
      final reset = int.tryParse(heads.value('x-ratelimit-reset') ?? heads.value('ratelimit-reset') ?? ''), now = DateTime.now();
      var until = wait != null ? now.add(Duration(seconds: wait)) : (reset != null ? DateTime.fromMillisecondsSinceEpoch(reset * 1000) : now.add(const Duration(minutes: 5)));
      if (until.isBefore(now)) until = now.add(const Duration(minutes: 1));
      final minutes = (until.difference(now).inSeconds / 60).ceil();
      return ForgeTrouble(ForgeProblem.limited, '$name wants a break from us for $minutes min.${a.token == null ? ' It allows a lot more when you are signed in.' : ''}', until: until);
    }
    return switch (status) {
      401 => ForgeTrouble(ForgeProblem.signIn, a.token == null ? '$name wants to know who you are.' : '$name doesn\'t accept this token. It may be wrong or have run out.'),
      403 => ForgeTrouble(
        ForgeProblem.denied,
        a.token == null ? '$name only shows this to people who are signed in.' : 'Your token isn\'t allowed to do that on $name.${says.isEmpty ? '' : ' It says: $says'}',
      ),
      404 when says.contains('Commit Not Found') => const ForgeTrouble(ForgeProblem.missing, 'No commit found.'),
      404 => ForgeTrouble(
        ForgeProblem.missing,
        a.token == null ? '$name has nothing there, or only shows it to people who are signed in.' : '$name has nothing there, or your token isn\'t allowed to see it.',
      ),
      _ => ForgeTrouble(ForgeProblem.other, says.isEmpty ? '$name couldn\'t do that (error $status).' : says),
    };
  }

  /// What is wrong, from the several ways they have of saying so.
  static String _says(String text) {
    Object? all;
    try {
      all = jsonDecode(text);
    } on FormatException {
      return '';
    }
    if (all is! Map) return '';
    String flat(Object? o) => switch (o) {
      null => '',
      final List l => l.map(flat).where((s) => s.isNotEmpty).join(' '),
      {'message': final Object m} => flat(m),
      {'field': final Object f, 'code': final Object c} => '$f: $c.',
      final Map m => m.entries.map((e) => '${e.key} ${flat(e.value)}').join(' '),
      _ => '$o',
    };
    final more = flat(all['errors']), said = more.isNotEmpty ? more : flat(all['message'] ?? all['error_description'] ?? all['error']);
    return said.length > 300 ? '${said.substring(0, 300)}…' : said;
  }
}

// ---- reading answers, which may leave out anything ----

Map<String, dynamic> _map(Object? o) => o is Map<String, dynamic> ? o : const {};
List<Map<String, dynamic>> _list(Object? o) => o is List ? o.whereType<Map<String, dynamic>>().toList() : const [];
String _text(Object? o, [String none = '']) => o == null || o == '' ? none : '$o'.replaceAll('\r\n', '\n');
int _number(Object? o) => o is int ? o : int.tryParse('$o') ?? 0;
int _time(Object? o) => (DateTime.tryParse('$o')?.millisecondsSinceEpoch ?? 0) ~/ 1000;
String? _link(Object? o) => isWebLink('$o') ? '$o' : null;

/// Only pages may be opened from what a server says, and no programs or files.
bool isWebLink(String url) {
  final it = Uri.tryParse(url);
  return it != null && (it.scheme == 'https' || it.scheme == 'http') && it.host.isNotEmpty;
}

/// Opens a page in the browser. False when there is none.
Future<bool> openPage(String url) async {
  if (!isWebLink(url)) return false;
  try {
    final (program, first) = Platform.isMacOS ? ('open', <String>[]) : (Platform.isWindows ? ('rundll32', ['url.dll,FileProtocolHandler']) : ('xdg-open', <String>[]));
    await Process.start(program, [...first, Uri.parse(url).toString()], mode: ProcessStartMode.detached);
    return true;
  } on ProcessException {
    return false;
  }
}
