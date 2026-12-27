import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lab.dart';

/// Serves the repositories in a folder to ann and bob, whose passwords are their names backwards. Bob can't push.
Future<HttpServer> serve(String folder) async {
  String key(String who) => 'Basic ${base64.encode(utf8.encode(who))}';
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((ask) async {
    final body = await ask.fold(<int>[], (all, some) => all..addAll(some));
    final who = ask.headers.value('authorization'), to = ask.response;
    if (who != key('ann:nna') && who != key('bob:bob')) {
      to.statusCode = 401;
      to.headers.set('WWW-Authenticate', 'Basic realm="x"');
      return to.close();
    }
    if (who == key('bob:bob') && ask.uri.toString().contains('receive-pack')) {
      to.statusCode = 403;
      return to.close();
    }
    await answerGit(ask, body, folder);
  });
  return server;
}

/// Has git itself answer a question about the repositories in a folder.
Future<void> answerGit(HttpRequest ask, List<int> body, String folder) async {
  final to = ask.response;
  final git = await Process.start(
    'git',
    ['http-backend'],
    environment: {
      'GIT_PROJECT_ROOT': folder,
      'GIT_HTTP_EXPORT_ALL': '1',
      'REMOTE_USER': 'someone',
      'REQUEST_METHOD': ask.method,
      'PATH_INFO': ask.uri.path,
      'QUERY_STRING': ask.uri.query,
      'CONTENT_TYPE': ask.headers.value('content-type') ?? '',
      'CONTENT_LENGTH': '${body.length}',
      'HTTP_CONTENT_ENCODING': ask.headers.value('content-encoding') ?? '',
    },
  );
  git.stdin.add(body);
  await git.stdin.close();
  final out = await git.stdout.fold(<int>[], (all, some) => all..addAll(some));
  final end = latin1.decode(out).indexOf('\r\n\r\n');
  for (final line in latin1.decode(out.sublist(0, end)).split('\r\n')) {
    final [name, value] = line.split(': ');
    to.headers.set(name, value);
  }
  to.add(out.sublist(end + 4));
  await to.close();
}

/// Signing in to a server with a username and password.
void main() {
  setUpAll(wake);
  // git here and git on a server don't share passwords, as this expects
  if (far) return;

  testWidgets('asks who you are, and goes on with what you were doing', (t) async {
    final lab = await Lab.open(t);
    final server = (await t.runAsync(() => serve('${lab.folder.path}/work')))!, at = '127.0.0.1:${server.port}';
    lab.shell.settings.cloneInto = '${lab.folder.path}/clones';
    Directory('${lab.folder.path}/clones').createSync();
    lab.shell.showLibrary();
    await lab.rest();
    await t.enterText(find.byType(EditableText).last, 'http://$at/tidewatch-server.git');
    await t.pump();
    await t.tap(find.text('Clone'));

    final title = find.text('Sign in to $at'), wrong = find.textContaining('didn\'t accept that username and password');
    Future<void> answer(String user, String password) async {
      await t.enterText(find.byType(EditableText).at(t.widgetList(find.byType(EditableText)).length - 2), user);
      await t.enterText(find.byType(EditableText).last, password);
      await t.pump();
      expect(t.widget<EditableText>(find.byType(EditableText).last).obscureText, true);
      await lab.shot('sign-in');
      await t.tap(find.text('Sign in'));
      await t.pump();
    }

    await lab.until(() => title.evaluate().isNotEmpty, 'the question');
    await lab.rest();
    expect(wrong, findsNothing);
    await lab.tap('Sign in');
    expect(find.text('Write your username first.'), findsOneWidget);
    await answer('bob', 'oops');
    await lab.until(() => wrong.evaluate().isNotEmpty, 'the second question');
    await lab.rest();
    await answer('bob', 'bob');
    await lab.until(() => lab.shell.message?.action == 'Open it', 'the clone');
    await lab.rest();
    expect(title, findsNothing);
    await lab.tap('Open it');
    await lab.until(() => lab.shell.desk?.path == '${lab.folder.path}/clones/tidewatch-server', 'the clone to open');
    await lab.rest();

    // bob may look, but not push
    final path = lab.desk.path;
    await lab.git(['-c', 'user.name=Bob', '-c', 'user.email=bob@example.com', 'commit', '--quiet', '--allow-empty', '-m', 'Mine'], at: path);
    await lab.refresh();
    await t.tap(find.text('Push 1'));
    await lab.until(() => lab.shell.message?.trouble ?? false, 'the refusal');
    await lab.rest();
    await lab.shot('sign-in-denied');
    await lab.tap('Use another account');
    await answer('ann', 'nna');
    await lab.until(() => lab.shell.message?.text.startsWith('Pushed') ?? false, 'the push');
    await lab.rest();
    expect(
      await lab.git([
        'log',
        '-1',
        '--format=%s',
        await lab.git(['branch', '--show-current'], at: path),
      ], at: '${lab.folder.path}/work/tidewatch-server.git'),
      'Mine',
    );

    // changing your mind leaves everything as it was
    await lab.git(['remote', 'set-url', 'origin', 'http://ann@localhost:${server.port}/tidewatch-server.git'], at: path);
    await lab.refresh();
    await t.tap(find.text('Fetch'));
    await lab.until(() => find.text('Sign in to localhost:${server.port}').evaluate().isNotEmpty, 'the question');
    await lab.rest();
    expect(t.widget<EditableText>(find.byType(EditableText).last).focusNode.hasFocus, true);
    await lab.tap('Cancel');
    expect(find.text('Fetch'), findsOneWidget);
    await t.runAsync(() => server.close(force: true));
    await lab.close();
  });
}
