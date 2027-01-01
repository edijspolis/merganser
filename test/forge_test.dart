import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/model/forge.dart';
import 'package:merganser/screens/inside.dart';
import 'package:merganser/screens/request.dart' show readable;

import 'lab.dart';
import 'sign_in_test.dart' show answerGit;

/// A small GitHub and GitLab in one. The project is `harbour/tidewatch`, and `me` has a fork of it.
class Hub {
  Hub(this.folder, this._server) {
    _server.listen(_answer);
  }

  final String folder;
  final HttpServer _server;
  static const token = 'tok-good';

  /// What was asked, and what was sent along.
  final asked = <String>[], sent = <String, Object?>{};
  bool private = false;

  /// The token is one of those that can't see checks.
  bool narrow = false;

  /// What the tests of each commit are up to.
  var status = 'completed', conclusion = 'failure';
  String head = '', base = '';

  /// Comments on lines, reviews and whether it is merged. New ones join them.
  final lines = <Map<String, Object?>>[], reviews = <Map<String, Object?>>[];
  bool merged = false, draft = false;

  /// Answers that are different this time.
  final odd = <String, int>{};

  String get address => 'http://127.0.0.1:${_server.port}';

  static Future<Hub> open(String folder) async => Hub(folder, await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  Future<void> _answer(HttpRequest ask) async {
    final body = await ask.fold(<int>[], (all, some) => all..addAll(some));
    final path = ask.uri.path, to = ask.response, who = ask.headers.value('authorization');
    if (!path.startsWith('/api/')) {
      if (who != 'Basic ${base64.encode(utf8.encode('me:$token'))}') {
        to.statusCode = 401;
        to.headers.set('WWW-Authenticate', 'Basic realm="x"');
        return to.close();
      }
      return answerGit(ask, body, folder);
    }
    final what = '${ask.method} ${Uri.decodeComponent(path.substring(7))}';
    asked.add(what);
    if (body.isNotEmpty) sent[what] = jsonDecode(utf8.decode(body));
    final known = who == 'Bearer $token';
    final Object? say = who != null && !known || (what == 'GET /user' && !known)
        ? 401
        : (private && !known ? 404 : odd.remove(what) ?? _write(what, sent[what]) ?? _say(what, ask.uri.queryParameters));
    if (say is int) to.statusCode = say;
    to.headers.contentType = ContentType.json;
    to.write(jsonEncode(say is int ? {'message': 'No.'} : say));
    await to.close();
  }

  static const _when = '2026-12-20T10:00:00Z';

  static const _me = {'login': 'me', 'username': 'me'};

  /// Does what someone asks for, and forgets nothing of it.
  Object? _write(String what, Object? said) {
    final it = said is Map ? said : const {};
    Map<String, Object?> note(String text) => {'author': _me, 'body': text, 'created_at': _when, 'system': false, 'resolvable': true, 'resolved': false};
    void merge() {
      merged = true;
      Process.runSync('git', ['update-ref', 'refs/heads/main', head], workingDirectory: '$folder/harbour/tidewatch.git');
    }

    const hub = '/repos/harbour/tidewatch', lab = '/projects/harbour/tidewatch/merge_requests/7';
    switch (what) {
      case 'POST $hub/pulls/7/comments':
        lines.add({'id': 50 + lines.length, 'user': _me, 'created_at': '2026-12-22T09:00:00Z', ...it.cast()});
      case 'POST $hub/pulls/7/comments/40/replies':
        lines.add({'id': 50 + lines.length, 'user': _me, 'created_at': '2026-12-22T09:00:00Z', 'in_reply_to_id': 40, 'body': it['body']});
      case 'POST $hub/pulls/7/reviews':
        reviews.add({'user': _me, 'state': it['event'] == 'APPROVE' ? 'APPROVED' : 'CHANGES_REQUESTED', 'body': it['body'], 'submitted_at': '2026-12-22T10:00:00Z'});
      case 'PUT $hub/pulls/7/merge' || 'PUT $lab/merge':
        if (it['sha'] != head) return 409;
        merge();
      case 'DELETE /repos/mara/tidewatch/git/refs/heads/moon':
        return 403;
      case 'POST $lab/discussions':
        lines.add({
          'id': 'd${lines.length}',
          'notes': [
            {...note('${it['body']}'), 'position': it['position']},
          ],
        });
      case 'POST $lab/discussions/d0/notes':
        (lines.first['notes']! as List).add(note('${it['body']}'));
      case 'PUT $lab/discussions/d0':
        ((lines.first['notes']! as List).first as Map)['resolved'] = it['resolved'];
      case 'POST $lab/approve':
        reviews.add({'user': _me});
      case 'POST $hub/issues/7/comments' || 'POST $lab/notes':
        break;
      default:
        return null;
    }
    return {'id': 1};
  }

  Object? _say(String what, Map<String, String> how) {
    final closed = how['state'] != 'open' && how['state'] != 'opened';
    Map<String, Object?> pull(int n, String title, String from, {bool draft = false}) => {
      'number': n,
      'title': title,
      'body': '<!-- Say what you did -->\r\nShows the **moon** above the tide.',
      'user': {'login': 'mara'},
      'state': 'open',
      'draft': draft,
      'created_at': _when,
      'updated_at': _when,
      'html_url': '$address/harbour/tidewatch/pull/$n',
      'labels': [
        {'name': 'idea'},
      ],
      'head': {
        'ref': from,
        'sha': head,
        'repo': {'full_name': 'mara/tidewatch'},
      },
      'base': {'ref': 'main', 'sha': base},
    };
    Map<String, Object?> listed(String path) => {
      'id': 5,
      'full_name': path,
      'path_with_namespace': path,
      'description': 'When the water comes',
      'clone_url': '$address/$path.git',
      'ssh_url': 'git@127.0.0.1:$path.git',
      'http_url_to_repo': '$address/$path.git',
      'ssh_url_to_repo': 'git@127.0.0.1:$path.git',
      'private': path.startsWith('me/'),
      'visibility': 'private',
      'pushed_at': _when,
      'last_activity_at': _when,
      'default_branch': 'main',
      'permissions': {'push': true},
      'allow_rebase_merge': false,
      'squash_option': 'default_off',
    };
    final mr = {
      'iid': 7,
      'title': 'Show the moon',
      'description': 'The moon.',
      'author': {'username': 'mara'},
      'state': merged ? 'merged' : 'opened',
      'created_at': _when,
      'updated_at': _when,
      'web_url': '$address/x',
      'labels': ['idea'],
      'user_notes_count': 1,
      'source_branch': 'moon',
      'target_branch': 'main',
      'source_project_id': 9,
      'target_project_id': 5,
      'sha': head,
    };
    final commit = RegExp(r'commits/([0-9a-f]{40})').firstMatch(what)?[1];
    return switch (what) {
      'GET /user' => {'login': 'me', 'username': 'me'},
      'GET /user/repos' || 'GET /projects' => [listed('me/tidewatch'), listed('harbour/lights')],
      'GET /repos/me/tidewatch' => {...listed('me/tidewatch'), 'parent': listed('harbour/tidewatch')},
      'GET /repos/harbour/tidewatch' || 'GET /projects/harbour/tidewatch' => listed('harbour/tidewatch'),
      'GET /repos/harbour/tidewatch/pulls' => closed ? [] : [pull(7, 'Show the moon', 'moon'), pull(8, 'Count the gulls', 'main', draft: true)],
      'GET /repos/harbour/tidewatch/issues' => [
        if (!closed) {...pull(7, 'Show the moon', 'moon'), 'pull_request': {}},
        {...pull(3, closed ? 'Too wet' : 'The tide is late', ''), 'comments': 2, 'state': closed ? 'closed' : 'open'},
      ],
      'GET /repos/harbour/tidewatch/issues/7/comments' => [
        {
          'user': {'login': 'owen'},
          'body': 'Lovely.',
          'created_at': _when,
        },
      ],
      'GET /repos/harbour/tidewatch/pulls/7' => {
        ...pull(7, 'Show the moon', 'moon', draft: draft),
        'mergeable': true,
        'mergeable_state': 'blocked',
        if (merged) ...{'state': 'closed', 'merged_at': _when},
      },
      'GET /repos/harbour/tidewatch/pulls/7/comments' => [
        {
          'id': 40,
          'user': {'login': 'priya'},
          'path': 'src/moon_light.ts',
          'line': 2,
          'side': 'RIGHT',
          'body': 'Is it that bright?',
          'created_at': '2026-12-21T09:00:00Z',
        },
        {
          'id': 41,
          'user': {'login': 'owen'},
          'path': 'src/moon_light.ts',
          'line': null,
          'original_line': 9,
          'side': 'RIGHT',
          'body': 'Too long.',
          'created_at': '2026-12-21T09:30:00Z',
        },
        ...lines,
      ],
      'GET /projects/harbour/tidewatch/merge_requests/7' => {
        ...mr,
        'detailed_merge_status': 'mergeable',
        'user': {'can_merge': true},
        'force_remove_source_branch': true,
        'diff_refs': {'base_sha': base, 'start_sha': base, 'head_sha': head},
      },
      'GET /projects/harbour/tidewatch/merge_requests/7/approvals' => {'approved_by': reviews, 'user_can_approve': true, 'user_has_approved': reviews.isNotEmpty},
      'GET /repos/harbour/tidewatch/pulls/7/reviews' => [
        ...reviews,
        {
          'user': {'login': 'priya'},
          'state': 'CHANGES_REQUESTED',
          'body': 'What about clouds?',
          'submitted_at': '2026-12-21T10:00:00Z',
        },
      ],
      'POST /repos/harbour/tidewatch/pulls' || 'POST /repos/harbour/tidewatch/issues' => {'html_url': '$address/new'},
      'GET /projects/harbour/tidewatch/merge_requests' =>
        how['state'] == 'closed'
            ? []
            : [
                {...mr, 'title': closed ? 'Older moon' : 'Show the moon', 'state': how['state']},
              ],
      'GET /projects/harbour/tidewatch/merge_requests/7/discussions' => [
        {
          'id': 'a',
          'individual_note': true,
          'notes': [
            {
              'author': {'username': 'owen'},
              'body': 'Lovely.',
              'created_at': _when,
            },
          ],
        },
        {
          'id': 'b',
          'individual_note': true,
          'notes': [
            {'system': true, 'body': 'changed the title', 'created_at': _when},
          ],
        },
        ...lines,
      ],
      'GET /projects/harbour/tidewatch/pipelines/4/jobs' => [
        {'name': 'lint', 'status': 'failed', 'allow_failure': true, 'stage': 'test'},
        {'name': 'unit', 'status': 'success', 'stage': 'test'},
      ],
      'POST /projects/harbour/tidewatch/merge_requests' || 'POST /projects/harbour/tidewatch/issues' => {'web_url': '$address/new'},
      _ when commit != null && what.startsWith('GET /projects/') => {
        'last_pipeline': {'id': 4, 'status': 'success'},
      },
      _ when narrow && what.endsWith('/check-runs') => 403,
      'GET /repos/me/tidewatch/actions/runs' || 'GET /repos/harbour/tidewatch/actions/runs' => {
        'total_count': 1,
        'workflow_runs': [
          {'name': 'Tests', 'status': 'completed', 'conclusion': 'success', 'run_started_at': _when},
        ],
      },
      _ when commit != null && what.endsWith('/check-runs') => {
        'total_count': 3,
        'check_runs': [
          for (final (name, end) in [('build', 'success'), ('tests', conclusion), ('tests', 'success')])
            {
              'name': name,
              'status': name == 'tests' ? status : 'completed',
              'conclusion': end,
              'started_at': _when,
              'html_url': '$address/run',
              'output': {'title': '2 of 90 broke'},
            },
        ],
      },
      _ when commit != null && what.endsWith('/status') => {
        'statuses': [
          {'context': 'coverage', 'state': 'success', 'description': '91%', 'target_url': 'file:///etc/passwd'},
        ],
      },
      _ => 404,
    };
  }

  Future<void> close() => _server.close(force: true);
}

void main() {
  setUpAll(wake);

  test('reads addresses of every kind', () {
    String? read(String url) {
      final it = readAddress(url);
      return it == null ? null : '${it.web ?? 'ssh ${it.host}'} ${it.path}';
    }

    expect(read('https://GitHub.com/mara/tidewatch.git'), 'https://github.com mara/tidewatch');
    expect(read('https://mara@github.com/mara/tidewatch/'), 'https://github.com mara/tidewatch');
    expect(read('git@github.com:mara/tidewatch.git'), 'ssh github.com mara/tidewatch');
    expect(read('ssh://git@ssh.github.com:443/mara/tidewatch.git'), 'ssh github.com mara/tidewatch');
    expect(read('http://git.example.com:8080/a/b/c.git'), 'http://git.example.com:8080 a/b/c');
    expect([read('/srv/git/a.git'), read(r'C:\code\a'), read('../up'), read('file:///srv/a/b.git'), read('https://github.com/')], everyElement(null));
    expect([isWebLink('https://a.example/x'), isWebLink('file:///etc/passwd'), isWebLink('javascript:x'), isWebLink('--help')], [true, false, false, false]);
    expect(readable('<!-- one\ntwo -->\nHello\n\n\n\nyou'), 'Hello\n\nyou');
  });

  test('keeps the token to its own server', () async {
    final seen = <String?>[], other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0), first = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    other.listen((ask) {
      seen.add(ask.headers.value('authorization'));
      ask.response.close();
    });
    first.listen((ask) {
      ask.response.statusCode = 302;
      ask.response.headers.set('location', 'http://127.0.0.1:${other.port}/user');
      ask.response.close();
    });
    await expectLater(whoAmI(Access(ForgeKind.gitHub, 'http://127.0.0.1:${first.port}', token: 'secret')), throwsA(isA<ForgeTrouble>()));
    expect(seen, isEmpty);
    final gone = 'http://127.0.0.1:${first.port}';
    await first.close(force: true);
    await expectLater(whoAmI(Access(ForgeKind.gitHub, gone)), throwsA(isA<ForgeTrouble>().having((t) => t.kind, 'kind', ForgeProblem.offline)));
    await other.close(force: true);
  });

  // git here and git on a server don't share passwords, as this expects
  if (far) return;

  /// The sample, with its server in the pretended hub. [remote] is where origin points.
  Future<(Lab, Hub)> open(WidgetTester t, {ForgeKind kind = ForgeKind.gitHub, String remote = 'me/tidewatch', bool private = false, Size size = const Size(1440, 900)}) async {
    final lab = await Lab.open(t, size: size), at = '${lab.folder.path}/hub';
    final hub = (await t.runAsync(() => Hub.open(at)))!..private = private;
    addTearDown(hub.close);
    final server = '${lab.folder.path}/work/tidewatch-server.git', project = '$at/harbour/tidewatch.git';
    await lab.git(['clone', '-q', '--bare', server, '$at/me/tidewatch.git']);
    await lab.git(['clone', '-q', '--bare', server, project]);
    final mara = '${lab.folder.path}/mara';
    await lab.git(['clone', '-q', project, mara]);
    hub.base = await lab.git(['rev-parse', 'HEAD'], at: mara);
    File('$mara/src/moon_light.ts').writeAsStringSync('// how bright the moon is\nexport const light = 40;\n\nexport const dark = 2;\n');
    File('$mara/package.json').writeAsStringSync(File('$mara/package.json').readAsStringSync().replaceFirst('{', '{\n  "moon": true,'));
    await lab.git(['add', '-A'], at: mara);
    await lab.git(['-c', 'user.name=Mara', '-c', 'user.email=mara@example.com', 'commit', '-q', '-m', 'The moon'], at: mara);
    await lab.git(['push', '-q', 'origin', 'HEAD:refs/pull/7/head', 'HEAD:refs/merge-requests/7/head'], at: mara);
    hub.head = await lab.git(['rev-parse', 'HEAD'], at: mara);
    lab.shell.settings
      ..forges[hub.address] = kind.name
      ..cloneInto = '${lab.folder.path}/clones';
    Directory('${lab.folder.path}/clones').createSync();
    await lab.git(['remote', 'set-url', 'origin', '${hub.address}/$remote.git']);
    // the same as opening it, without the wait
    lab.desk.remoteEdits++;
    await lab.refresh();
    await lab.until(() => lab.shell.forges.home != null, 'the place to be known');
    await lab.rest();
    return (lab, hub);
  }

  Future<void> see(Lab lab, Pattern text) async {
    await lab.until(() => find.textContaining(text).evaluate().isNotEmpty, '"$text"');
    await lab.rest();
  }

  Future<void> signIn(Lab lab, [String token = Hub.token]) async {
    await lab.t.enterText(find.byType(EditableText).last, token);
    await lab.tap(find.text('Sign in').last);
  }

  Future<void> requests(Lab lab) async {
    await lab.t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await lab.t.sendKeyEvent(LogicalKeyboardKey.keyR);
    await lab.t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
  }

  Future<void> escape(Lab lab) async {
    await lab.t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
  }

  testWidgets('shows the pull requests of the project a fork came from, and switches to one', (t) async {
    final (lab, hub) = await open(t, private: true);
    // nobody hears about what was asked by itself
    expect(lab.shell.message, null);
    await requests(lab);
    await see(lab, 'people who are signed in');
    await lab.shot('forge-signed-out');
    await lab.tap(find.text('Sign in').first);
    await lab.shot('forge-token');
    await signIn(lab, 'tok-bad');
    await see(lab, 'doesn\'t accept this token');
    await signIn(lab);
    await see(lab, 'Show the moon');
    expect(find.text('harbour/tidewatch'), findsOneWidget);
    expect(find.textContaining('#7, by mara'), findsOneWidget);
    await lab.until(() => lab.shell.forges.checks(hub.head) != null, 'the checks');
    await lab.rest();
    await lab.shot('forge-requests');
    await t.enterText(find.byType(EditableText).last, 'gulls');
    await lab.rest();
    expect(find.text('Show the moon'), findsNothing);
    await t.enterText(find.byType(EditableText).last, '');
    await lab.rest();
    await lab.tap('Show the moon');
    await see(lab, 'What about clouds?');
    expect(find.text('Shows the **moon** above the tide.'), findsOneWidget);
    expect(find.textContaining('wants changes'), findsOneWidget);
    await lab.tap('1 of 3 checks failed');
    expect(find.textContaining('2 of 90 broke'), findsWidgets);
    await lab.shot('forge-request');
    await escape(lab);
    expect(find.text('Count the gulls'), findsOneWidget);
    await lab.tap('Show the moon');
    await lab.git(['stash', '-u', '-q']);
    await lab.tap('Switch to it');
    await lab.until(() => lab.desk.state.branch == 'moon-7', 'the switch');
    await lab.rest();
    expect((await lab.git(['log', '-1', '--format=%s']), find.text('Now on moon-7').evaluate().length), ('The moon', 1));
    await lab.shot('forge-on-it');
    await lab.tap('Undo');
    expect((lab.desk.state.branch, await lab.git(['branch', '--list', 'moon-7'])), ('storm-alerts', ''));
    await lab.close();
  });

  /// Types into the question on screen, and answers it.
  Future<void> reply(Lab lab, String text, String button) async {
    await lab.t.enterText(find.byType(EditableText).last, text);
    await lab.tap(find.text(button).last);
    await lab.shot('review-reply');
    await lab.until(() => find.text('Cancel').evaluate().isEmpty, 'the question to be answered');
    await lab.rest();
  }

  testWidgets('shows what a pull request changes, reviews and merges it', (t) async {
    final (lab, hub) = await open(t);
    final branches = await lab.git(['for-each-ref', '--format=%(refname) %(objectname)']);
    await requests(lab);
    await see(lab, 'Show the moon');
    await lab.tap('Show the moon');
    await see(lab, 'What about clouds?');
    // whoever isn't signed in can look, but not decide
    expect((find.text('Merge').evaluate().length, find.text('Review').evaluate().length), (0, 0));
    await lab.tap('Sign in to review it');
    await signIn(lab);
    await see(lab, 'aren\'t met yet');
    expect(find.text('Changes wanted by priya'), findsOneWidget);
    expect(find.text('src/moon_light.ts, line 9 of an earlier version'), findsOneWidget);
    await lab.shot('review-whole');

    await lab.tap('src/moon_light.ts, line 2');
    await see(lab, 'Is it that bright?');
    expect((find.text('moon_light.ts').evaluate().length, find.text('package.json').evaluate().length), (1, 1));
    expect(find.textContaining('On an earlier version, line 9'), findsOneWidget);
    // under its line, and above the next one
    double top(String text) => lab.t.getTopLeft(find.textContaining(text, findRichText: true).last).dy;
    expect([top('light = 40'), top('Is it that bright?'), top('dark = 2')], isA<List<double>>().having((l) => l[0] < l[1] && l[1] < l[2], 'in order', true));
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(t.getCenter(find.bySemanticsLabel('Write about line 4').last));
    await lab.rest();
    await lab.shot('review-changes');
    await mouse.removePointer();
    await lab.tap(find.bySemanticsLabel('Write about line 4').last);
    await lab.shot('review-comment');
    await lab.tap('Send');
    expect(find.text('Write something first.'), findsOneWidget);
    await reply(lab, 'Not dark at all.', 'Send');
    await see(lab, 'Not dark at all.');
    expect(hub.sent['POST /repos/harbour/tidewatch/pulls/7/comments'], {'body': 'Not dark at all.', 'commit_id': hub.head, 'path': 'src/moon_light.ts', 'line': 4, 'side': 'RIGHT'});
    lab.shell.showDiffs(sideBySide: true);
    await lab.rest();
    expect(find.text('Not dark at all.'), findsOneWidget);
    await lab.shot('review-split');
    lab.shell.showDiffs(sideBySide: false);
    await lab.rest();
    await escape(lab);
    await lab.tap(find.text('Answer').first);
    await reply(lab, 'Yes.', 'Send');
    await see(lab, 'Yes.');
    await lab.tap('Comment');
    await reply(lab, 'Nice.', 'Send');
    expect(hub.sent['POST /repos/harbour/tidewatch/issues/7/comments'], {'body': 'Nice.'});

    await lab.tap('Review');
    await lab.tap('Ask for changes');
    await lab.tap(find.text('Ask for changes').last);
    expect(find.text('Write what should change first.'), findsOneWidget);
    await lab.tap('Cancel');
    await lab.tap('Review');
    await lab.tap('Approve');
    await lab.tap(find.text('Approve').last);
    await see(lab, 'Approved by me');
    expect(hub.sent['POST /repos/harbour/tidewatch/pulls/7/reviews'], {'event': 'APPROVE', 'commit_id': hub.head});

    await lab.tap('Merge');
    await lab.shot('review-ways');
    expect(find.text('Without a merge commit'), findsNothing);
    await lab.tap('Squashed into one commit');
    await lab.shot('review-merge');
    // someone was faster
    hub.odd['PUT /repos/harbour/tidewatch/pulls/7/merge'] = 409;
    await lab.tap(find.text('Merge').last);
    await see(lab, 'It has changed since you looked at it');
    expect(hub.merged, false);
    await lab.tap(find.text('Merge').last);
    await lab.until(() => hub.merged, 'the merge');
    await see(lab, 'Merged, #7');
    expect(hub.sent['PUT /repos/harbour/tidewatch/pulls/7/merge'], {'merge_method': 'squash', 'sha': hub.head});
    expect(hub.asked.where((a) => a.startsWith('DELETE')), isEmpty, reason: 'someone else\'s branch');
    expect(find.text('Merge'), findsNothing);
    // it still shows what it changed
    await lab.tap('See the changes');
    await see(lab, 'moon": true');
    // a branch that has to go but can't is worth a word
    final here = lab.shell.forges.home!, to = lab.shell.forges.to(here);
    final it = (await t.runAsync(() => topics(to, here, issues: false, open: true, page: 1)))!.all.first;
    expect(await t.runAsync(() => mergeRequest(to, it, MergeWay.merge, dropBranch: true)), contains('isn\'t allowed'));
    expect(hub.asked.last, 'DELETE /repos/mara/tidewatch/git/refs/heads/moon');
    expect(await lab.git(['for-each-ref', '--format=%(refname) %(objectname)']), branches);
    await lab.close();
  });

  testWidgets('proposes a branch, and writes an issue', (t) async {
    final (lab, hub) = await open(t);
    expect(lab.desk.ahead, 1);
    lab.shell.askPropose();
    await lab.rest();
    await signIn(lab);
    await see(lab, 'New pull request');
    expect(find.textContaining('Pushes storm-alerts, then asks harbour/tidewatch'), findsOneWidget);
    await lab.shot('forge-propose');
    final fields = find.byType(EditableText);
    await t.enterText(fields.at(t.widgetList(fields).length - 3), '');
    await lab.tap('Push and create');
    expect(find.text('Write a title first.'), findsOneWidget);
    await t.enterText(fields.at(t.widgetList(fields).length - 3), 'Warn crews');
    await t.enterText(fields.last, 'One\nTwo');
    await lab.tap('It\'s a draft');
    await t.tap(find.text('Push and create'));
    await see(lab, 'Created the pull request');
    expect(hub.sent['POST /repos/harbour/tidewatch/pulls'], {'title': 'Warn crews', 'body': 'One\nTwo', 'head': 'me:storm-alerts', 'base': 'main', 'draft': true});
    expect(await lab.git(['rev-parse', 'storm-alerts'], at: '${lab.folder.path}/hub/me/tidewatch.git'), lab.desk.state.head);
    await requests(lab);
    await lab.tap('Issues');
    await see(lab, 'The tide is late');
    expect(find.text('Show the moon'), findsNothing);
    await lab.shot('forge-issues');
    await lab.tap('New issue');
    await t.enterText(fields.at(t.widgetList(fields).length - 2), 'Fog');
    await lab.tap('Create');
    await see(lab, 'Created the issue');
    expect(hub.sent['POST /repos/harbour/tidewatch/issues'], {'title': 'Fog', 'body': ''});
    await lab.tap('Closed');
    await see(lab, 'Too wet');
    await lab.close();
  });

  testWidgets('shows how the checks went, and says when they fail', (t) async {
    final (lab, hub) = await open(t);
    // without an account, only the branch you are on counts, and it has a commit the server lacks
    expect(hub.asked, isEmpty);
    hub.status = 'in_progress';
    await t.runAsync(() => lab.shell.forges.signIn(ForgeKind.gitHub, hub.address, Hub.token, git: true));
    await lab.git(['push', '-q', '${lab.folder.path}/hub/me/tidewatch.git', 'storm-alerts']);
    await lab.git(['update-ref', 'refs/remotes/origin/storm-alerts', 'storm-alerts']);
    await lab.refresh();
    final head = lab.desk.state.head;
    await lab.until(() => lab.shell.forges.checks(head)?.state == CheckState.running, 'the checks');
    await lab.rest();
    expect(find.text('Checks are running'), findsOneWidget);
    await lab.shot('forge-running');
    // they end badly
    hub.status = 'completed';
    await t.runAsync(() => lab.shell.forges.read(head!));
    await lab.rest();
    expect(lab.branch('storm-alerts'), findsOneWidget);
    await lab.tap('1 of 3 checks failed');
    await see(lab, 'coverage');
    await lab.shot('forge-checks');
    expect(lab.shell.forges.checks(head)!.all.last.url, null, reason: 'a file is no page');
    hub.narrow = true;
    await t.runAsync(() => lab.shell.forges.read(head!));
    expect(lab.shell.forges.checks(head)!.all.map((c) => c.name), ['coverage', 'Tests']);
    // and out again, for git as well
    lab.shell.forges.signOut(hub.address);
    expect((lab.shell.forges.accounts.length, lab.shell.forges.checks(head)), (0, null));
    await lab.close();
  });

  testWidgets('clones one of yours with the token you gave', (t) async {
    final (lab, hub) = await open(t);
    lab.shell.settings.forges[hub.address] = 'gitHub';
    lab.shell.showLibrary();
    await lab.rest();
    await lab.tap('Yours on GitHub and GitLab');
    await lab.shot('forge-welcome');
    await lab.tap(hub.address.split('://').last);
    await signIn(lab);
    await see(lab, 'harbour/lights');
    await lab.shot('forge-online');
    await t.tap(find.text('me/tidewatch'));
    await lab.until(() => lab.shell.message?.action == 'Open it', 'the clone');
    await lab.rest();
    expect(File('${lab.folder.path}/clones/tidewatch/.git/config').readAsStringSync(), isNot(contains(Hub.token)));
    lab.shell.settings.saveNow();
    expect(File('${lab.folder.path}/settings/settings.json').readAsStringSync(), isNot(contains(Hub.token)));
    await lab.close();
  });

  testWidgets('speaks GitLab, too', (t) async {
    final (lab, hub) = await open(t, kind: ForgeKind.gitLab, remote: 'harbour/tidewatch', size: const Size(760, 560));
    await requests(lab);
    await see(lab, 'Show the moon');
    expect((find.text('Merge requests').evaluate().length, find.textContaining('!7, by mara').evaluate().length), (1, 1));
    await lab.shot('forge-gitlab-small');
    await lab.tap('Closed');
    await see(lab, 'Older moon');
    await lab.tap('Open');
    await see(lab, 'Show the moon');
    await lab.tap('Show the moon');
    await see(lab, 'Lovely.');
    expect(find.textContaining('changed the title'), findsNothing);
    final checks = (await t.runAsync(() => lab.shell.forges.read(hub.head)))!;
    expect((checks.state, checks.all.map((c) => c.name).join(' ')), (CheckState.passed, 'unit lint'));
    await lab.rest();
    await lab.shot('forge-gitlab-one');
    await t.runAsync(() => lab.shell.forges.signIn(ForgeKind.gitLab, hub.address, Hub.token, git: false));
    await escape(lab);
    await lab.tap('Show the moon');
    await see(lab, 'Lovely.');
    await lab.until(() => find.text('Approve').evaluate().isNotEmpty, 'what can be done');
    await lab.tap('See the changes');
    // the token was only for looking, so git has to ask for itself
    await lab.until(() => find.text('Try again').evaluate().isNotEmpty, 'git to be turned away');
    await lab.rest();
    await lab.shot('review-sign-in');
    await lab.tap('Sign in');
    final fields = find.byType(EditableText);
    await t.enterText(fields.at(t.widgetList(fields).length - 2), 'me');
    await reply(lab, Hub.token, 'Sign in');
    await see(lab, 'What moon changes in main');
    await lab.shot('review-gitlab-small');
    await t.drag(find.byType(Inside), const Offset(0, -260));
    await see(lab, 'moon": true');
    await lab.shot('review-gitlab-lines');
    await lab.tap(find.bySemanticsLabel('Write about line 3').last);
    await reply(lab, 'Why?', 'Send');
    await see(lab, 'Why?');
    final said = hub.sent['POST /projects/harbour/tidewatch/merge_requests/7/discussions']! as Map;
    expect(said['position'], {
      'position_type': 'text',
      'base_sha': hub.base,
      'start_sha': hub.base,
      'head_sha': hub.head,
      'old_path': 'package.json',
      'new_path': 'package.json',
      'old_line': 2,
      'new_line': 3,
    });
    await t.ensureVisible(find.text('Resolve'));
    await lab.rest();
    await lab.tap('Resolve');
    await see(lab, 'resolved');
    await lab.tap('Answer');
    await reply(lab, 'Because.', 'Send');
    await see(lab, 'Because.');
    await escape(lab);
    await lab.tap('Approve');
    await lab.tap(find.text('Approve').last);
    await see(lab, 'Approved by me');
    expect(hub.sent['POST /projects/harbour/tidewatch/merge_requests/7/approve'], {'sha': hub.head});
    await lab.shot('review-gitlab-one');
    await lab.tap('Merge');
    await lab.tap('With a merge commit');
    await lab.shot('review-gitlab-merge');
    await lab.tap(find.text('Merge').last);
    await see(lab, 'Merged, !7');
    expect(hub.sent['PUT /projects/harbour/tidewatch/merge_requests/7/merge'], {'squash': false, 'should_remove_source_branch': true, 'sha': hub.head});
    await lab.until(() => lab.shell.message?.text == 'Merged !7 into main', 'the news');
    expect(await lab.git(['rev-parse', 'origin/main']), hub.head);
    hub.sent.clear();
    final here = lab.shell.forges.home!, to = lab.shell.forges.to(here);
    await t.runAsync(() => propose(to, from: here, branch: 'a', into: here, base: 'main', title: 'A', body: 'b', draft: true));
    expect(hub.sent.values.single, {'source_branch': 'a', 'target_branch': 'main', 'target_project_id': 5, 'title': 'Draft: A', 'description': 'b'});
    await lab.close();
  });

  testWidgets('asks what runs on a server it doesn\'t know', (t) async {
    final (lab, hub) = await open(t, remote: 'harbour/tidewatch');
    lab.shell.settings.forges.clear();
    lab.desk.remoteEdits++;
    await lab.refresh();
    await lab.until(() => lab.shell.forges.home == null, 'the place to be forgotten');
    hub.asked.clear();
    await requests(lab);
    expect(hub.asked, isEmpty);
    await lab.shot('forge-unknown');
    await lab.tap('GitHub Enterprise');
    await see(lab, 'Show the moon');
    expect(lab.shell.settings.forges[hub.address], 'gitHub');
    lab.desk.goTo(Place.changes);
    await lab.close();
  });
}
