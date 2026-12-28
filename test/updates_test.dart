import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/opener.dart';
import 'package:merganser/model/settings.dart';
import 'package:merganser/model/updates.dart';

import 'lab.dart';

/// Pretends to be the page with the releases.
class Releases {
  Releases(this._server) {
    _server.listen(_answer);
  }
  final HttpServer _server;
  final asked = <String>[], agents = <String?>{};
  List<int> package = List.generate(300000, (i) => i * 7 % 251), sent = const [];
  String version = '1.6.0', notes = '- It tells about new versions.\n- And more.';
  String? text;
  int status = 200;

  static Future<Releases> open() async => Releases(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
  String get place => 'http://127.0.0.1:${_server.port}';
  Future<void> close() => _server.close(force: true);

  String latest(Map<String, Object?> more) => jsonEncode({
    'version': version,
    'notes': notes,
    'packages': {'amd64': more, 'macos': more, 'windows_x64': more},
  });

  Future<void> _answer(HttpRequest ask) async {
    asked.add(ask.uri.path);
    agents.add(ask.headers.value('user-agent'));
    final to = ask.response..statusCode = status;
    if (status == 200) {
      if (ask.uri.path == '/latest/download/latest.json') {
        // as on GitHub, which sends on to the files
        to.statusCode = 302;
        to.headers.set('location', '/file.json');
      } else if (ask.uri.path == '/file.json') {
        final p = await Process.start('sha256sum', []);
        p.stdin.add(package);
        await p.stdin.close();
        final sum = (await p.stdout.transform(utf8.decoder).join()).split(' ').first;
        to.add(utf8.encode(text ?? latest({'size': package.length, 'sha256': sum})));
      } else {
        to.add(sent.isEmpty ? package : sent);
      }
    }
    await to.close();
  }
}

void main() {
  setUpAll(wake);

  test('knows which version is later', () {
    for (final (a, b, is_) in [
      ('1.6.0', '1.5.9', true),
      ('1.10.0', '1.9.0', true),
      ('2.0.0', '1.99.99', true),
      ('1.6.0', '1.6.0', false),
      ('1.5.0', '1.6.0', false),
      ('1.6', '1.5.0', false),
      ('1.7.0-beta', '1.6.0', false),
      ('', '1.0.0', false),
    ]) {
      expect(Update.later(a, b), is_, reason: '$a, $b');
    }
  });

  test('takes only what makes sense', () {
    final sum = 'a' * 64;
    String say(Object? version, Object? size, Object? hash) => jsonEncode({
      'version': version,
      'packages': {
        'amd64': {'size': size, 'sha256': hash},
      },
    });
    expect(Update.read(say('1.6.0', 5, sum), 'amd64')!.file, 'merganser_1.6.0_amd64.deb');
    expect(Update.read(say('1.6.0', 5, sum), 'arm64'), null);
    String? file(String arch) => Update.read(say('1.6.0', 5, sum).replaceFirst('amd64', arch), arch)?.file;
    expect(file('macos'), 'merganser_1.6.0_universal.dmg');
    expect(file('windows_x64'), 'merganser_1.6.0_windows_x64.zip');
    for (final bad in ['', 'x', '[]', '{}', '{"version": 3}', say('../../x', 5, sum), say('1.6.0', -1, sum), say('1.6.0', 5, 'zz'), say('1.6.0', '5', sum), say('1.6.0', 1 << 40, sum)]) {
      expect(Update.read(bad, 'amd64'), null, reason: bad);
    }
  });

  test('reads a sum the way every system prints it', () {
    final sum = '0123456789abcdef' * 4;
    for (final said in [
      '$sum  /home/me/a.deb',
      '\\$sum  /home/me/a\\nb.deb',
      'SHA256 hash of C:\\a.zip:\r\n$sum\r\nCertUtil: -hashfile command completed successfully.',
      'SHA256-Hash von C:\\a.zip:\r\n${sum.replaceAllMapped(RegExp('..'), (m) => '${m[0]} ')}\r\nCertUtil: fertig.',
    ]) {
      expect(Updates.sumIn(said), sum, reason: said);
    }
    for (final said in ['', 'CertUtil: -hashfile command FAILED: 0x80070002', '${sum}0  a.deb']) {
      expect(Updates.sumIn(said), '', reason: said);
    }
  });

  group('asking', () {
    late Releases page;
    late Directory folder;
    late Settings settings;
    late List<List<String>> started;

    Updates fresh([String version = '1.5.0']) {
      final opener = Opener(settings)..start = (command, _) async => started.add(command);
      final u = Updates(settings, opener, tell: () {})
        ..version = version
        ..arch = 'amd64'
        ..place = page.place
        ..folder = (() async => folder.path)
        ..installer = (() async => true);
      addTearDown(u.dispose);
      return u;
    }

    setUp(() async {
      HttpOverrides.global = null;
      page = await Releases.open();
      folder = Directory.systemTemp.createTempSync('merganser');
      settings = Settings('${folder.path}/settings');
      started = [];
    });
    tearDown(() async {
      settings.saveNow();
      await page.close();
      folder.deleteSync(recursive: true);
    });

    test('finds a newer one, and nothing else', () async {
      var u = fresh();
      await u.look();
      expect((u.found!.version, u.news!.version, u.trouble), ('1.6.0', '1.6.0', null));
      expect(page.agents, {'Merganser'});
      for (final version in ['1.6.0', '1.7.0']) {
        u = fresh(version);
        await u.look();
        expect((u.found, u.trouble), (null, null));
      }
    });

    test('one that was skipped keeps quiet, the next one does not', () async {
      final u = fresh();
      await u.look();
      u.skip();
      expect((u.news, u.found!.version), (null, '1.6.0'));
      final again = fresh();
      await again.look();
      expect(again.news, null);
      page.version = '1.6.1';
      await again.look();
      expect(again.news!.version, '1.6.1');
      again.later();
      expect(again.news, null);
      expect(settings.skipVersion, '1.6.0');
    });

    test('looks at the start and then once a day, unless told not to', () async {
      final u = fresh();
      await u.lookIfDue();
      await u.lookIfDue();
      expect(page.asked.length, 2, reason: 'one question, sent on once');
      settings.checkUpdates = false;
      await fresh().lookIfDue();
      await fresh('').look();
      expect(page.asked.length, 2);
    });

    test('says nothing by itself when nobody answers, and why when asked', () async {
      final u = fresh();
      page.status = 404;
      await u.lookIfDue();
      expect((u.trouble, u.state), (null, UpdateState.idle));
      await u.look();
      expect(u.trouble, 'There is no release to be found.');
      page
        ..status = 200
        ..text = '{"version": "9.9.9"';
      await u.look();
      expect((u.trouble, u.found), ('The answer about new versions made no sense.', null));
      await page.close();
      await u.look();
      expect(u.trouble, 'GitHub can\'t be reached.');
    });

    test('downloads it and opens it', () async {
      final u = fresh();
      await u.look();
      await u.get();
      final file = File('${folder.path}/merganser_1.6.0_amd64.deb');
      expect((u.state, u.trouble, u.file), (UpdateState.got, null, file.path));
      expect(file.readAsBytesSync(), page.package);
      expect(started, [
        ['xdg-open', file.path],
      ]);
      expect(u.command, "sudo apt install '${file.path}'");
      expect(page.asked.last, '/download/v1.6.0/merganser_1.6.0_amd64.deb');
      // it is there already
      final asked = page.asked.length, again = fresh();
      await again.look();
      await again.get();
      expect(again.state, UpdateState.got);
      expect(page.asked.length, asked + 2);
    });

    test('opens the disk image on macOS and the zip on Windows', () async {
      for (final (arch, name, program) in [('macos', 'merganser_1.6.0_universal.dmg', 'open'), ('windows_x64', 'merganser_1.6.0_windows_x64.zip', 'explorer')]) {
        final u = fresh()..arch = arch;
        await u.look();
        await u.get();
        expect((u.state, u.trouble), (UpdateState.got, null));
        expect(page.asked.last, '/download/v1.6.0/$name');
        expect(started.last, [program, '${folder.path}${Platform.pathSeparator}$name']);
        expect(u.steps, isNotNull);
      }
      expect(fresh().steps, null, reason: 'there it is a package');
    });

    test('notices that another one was installed', () async {
      final here = File('${folder.path}/version'), u = fresh()..program = '${folder.path}/merganser';
      await u.lookAround();
      expect(u.installed, null, reason: 'only packages know what they are');
      u.build = '100';
      await u.lookAround();
      expect(u.installed, null, reason: 'there is no such file');
      here.writeAsStringSync('1.5.0 100\n');
      await u.lookAround();
      expect((u.installed, u.due), (null, false));
      here.writeAsStringSync('1.5.0 200\n');
      await u.lookAround();
      expect((u.installed, u.due), ('1.5.0', true), reason: 'the same version can be built again');
      u.notYet();
      expect((u.installed, u.due), ('1.5.0', false));
      here.writeAsStringSync('1.6.0 300\n');
      await u.lookAround();
      expect((u.installed, u.due), ('1.6.0', true));
      var left = 0;
      u.leave = () => left++;
      await u.restart();
      expect(started.last, [u.program]);
      expect(left, 1);
    });

    test('throws away what is damaged, too long or cut short', () async {
      for (final sent in [
        [...page.package]..[5] ^= 1,
        [...page.package, 1],
        page.package.sublist(9),
      ]) {
        page.sent = sent;
        final u = fresh();
        await u.look();
        await u.get();
        expect((u.state, u.trouble), (UpdateState.idle, 'What came isn\'t what was published, so it was thrown away.'));
        expect(folder.listSync().whereType<File>(), isEmpty);
      }
      expect(started, isEmpty);
      final u = fresh()..folder = () async => '${folder.path}/nowhere';
      await u.look();
      await u.get();
      expect(u.trouble, startsWith('It couldn\'t be saved.'));
    });
  });

  testWidgets('says how to replace this one where nothing installs it', (t) async {
    HttpOverrides.global = null;
    final page = (await t.runAsync(Releases.open))!, lab = await Lab.open(t);
    final u = lab.shell.updates
      ..arch = 'macos'
      ..place = page.place
      ..folder = (() async => lab.folder.path)
      ..installer = (() async => true)
      ..version = '1.5.0';
    unawaited(u.look());
    await lab.until(() => u.news != null, 'the news');
    await lab.rest();
    await lab.tap('What\'s new');
    await lab.tap('Get it');
    await lab.until(() => u.state == UpdateState.got, 'the disk image');
    await lab.rest();
    expect(find.textContaining('Quit Merganser'), findsOneWidget);
    expect(find.textContaining('sudo'), findsNothing);
    await lab.shot('update-got-macos');
    await lab.tap('Open it again');
    expect(
      [for (final s in lab.started) s.$1],
      [
        for (var i = 0; i < 2; i++) ['open', u.file],
      ],
    );
    await t.runAsync(page.close);
    await lab.close();
  });

  testWidgets('tells about it at the edge of the window', (t) async {
    HttpOverrides.global = null;
    final page = (await t.runAsync(Releases.open))!, lab = await Lab.open(t);
    final u = lab.shell.updates
      ..arch = 'amd64'
      ..place = page.place
      ..folder = (() async => lab.folder.path)
      ..installer = (() async => false);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.comma);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    expect(find.text('New versions'), findsNothing, reason: 'this one was not packaged');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    u.version = '1.5.0';
    unawaited(u.lookIfDue());
    await lab.until(() => u.news != null, 'the news');
    await lab.rest();
    await lab.shot('update-news');
    await lab.tap('What\'s new');
    expect(find.textContaining('And more.'), findsOneWidget);
    await lab.shot('update');
    await lab.tap('Get it');
    await lab.until(() => u.state == UpdateState.got, 'the package');
    await lab.rest();
    expect(find.text(u.command), findsOneWidget);
    expect(lab.started, isEmpty);
    await lab.shot('update-got');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.comma);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    await t.ensureVisible(find.text('New versions'));
    await lab.rest();
    await lab.shot('update-settings');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await lab.tap(find.bySemanticsLabel('Not now'));
    expect(find.text('Merganser 1.6.0 is out'), findsNothing);
    // once it is installed, a restart is all that is missing
    var left = 0;
    u
      ..build = '100'
      ..program = '${lab.folder.path}/merganser'
      ..leave = () => left++;
    File('${lab.folder.path}/version').writeAsStringSync('1.6.0 200');
    lab.shell.focus(true);
    await lab.until(() => u.due, 'the new version');
    await lab.rest();
    await lab.shot('update-restart');
    lab.desk.message.text = 'Half a mess';
    await lab.tap('Restart to use it');
    await lab.until(() => left == 1, 'the end of this one');
    expect(File('${lab.folder.path}/settings/settings.json').readAsStringSync(), contains('Half a mess'));
    expect(lab.started.single.$1, [u.program]);
    await t.runAsync(page.close);
    await lab.close();
  });
}
