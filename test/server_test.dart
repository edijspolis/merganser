import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart' hide Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/engine/api/library.dart';
import 'package:merganser/model/desk.dart';

import 'lab.dart';

typedef _SetEnv = int Function(Pointer<Uint8>, Pointer<Uint8>, int);

/// Sets a variable where the engine sees it. Dart only knows those the test was started with.
void setEnv(String name, String value) {
  final c = DynamicLibrary.process();
  final malloc = c.lookupFunction<Pointer<Uint8> Function(Size), Pointer<Uint8> Function(int)>('malloc');
  final set = c.lookupFunction<Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Int32), _SetEnv>('setenv');
  Pointer<Uint8> text(String s) {
    final units = [...s.codeUnits, 0], at = malloc(units.length);
    at.asTypedList(units.length).setAll(0, units);
    return at;
  }

  set(text(name), text(value), 1);
}

/// Git on a server: the real program answers, and only ssh is pretended.
void main() {
  setUpAll(wake);
  // these have a server of their own
  if (far) return;

  /// Starts with the sample in a folder of a server, and the question about it on screen.
  Future<Lab> asked(WidgetTester t, {void Function(Lab lab)? open}) async {
    final lab = await Lab.open(t, watch: true), at = lab.folder.path, here = Directory.current.path;
    Directory('$at/server/home').createSync(recursive: true);
    File('$at/mounts').writeAsStringSync('1 0 0:1 / $at/work rw - fuse.sshfs root@far.test:$at/work rw\n');
    setEnv('PRETEND_SERVER', '$at/server');
    setEnv('MERGANSER_MOUNTS', '$at/mounts');
    setEnv('MERGANSER_SSH', '$here/tool/pretend/ssh');
    setEnv('MERGANSER_SERVER', '$here/engine/target/release/merganser-server');
    // the engine still knows what the test before chose
    useServer(host: 'root@far.test', on_: false);
    open == null ? unawaited(lab.shell.open(lab.repo, again: true)) : open(lab);
    await lab.until(() => find.text('Run git on far.test?').evaluate().isNotEmpty, 'the question');
    await lab.rest();
    return lab;
  }

  Future<Lab> onServer(WidgetTester t) async {
    final lab = await asked(t);
    await lab.tap('Run it here');
    await lab.until(() => lab.shell.host != null, 'the folder to open');
    await lab.rest();
    return lab;
  }

  File down(Lab lab) => File('${lab.folder.path}/server/down');
  Directory cache(Lab lab) => Directory('${lab.folder.path}/server/home/.cache/merganser');

  Future<void> say(Lab lab, String text) => lab.until(() => find.text(text).evaluate().isNotEmpty, '"$text"');

  testWidgets('offers to run git on the server, and goes back', (t) async {
    final lab = await asked(t);
    expect((lab.desk.server, cache(lab).existsSync()), (null, false));
    await lab.shot('server-question');
    expect(cache(lab).existsSync(), false, reason: 'nothing goes there before a yes');

    // it can't be reached at first
    down(lab).writeAsStringSync('');
    await t.tap(find.text('Run it there'));
    await say(lab, 'far.test can\'t be reached.');
    expect(lab.shell.settings.servers, isEmpty);
    down(lab).deleteSync();
    await t.tap(find.text('Run it there'));
    await say(lab, 'on far.test');
    await lab.rest();
    expect(lab.shell.settings.servers, {'root@far.test': true});
    expect(find.text('Run git on far.test?'), findsNothing);
    await lab.shot('server-on');
    unawaited(lab.desk.newBranch('from-afar'));
    await lab.rest();
    expect(await lab.git(['branch', '--show-current']), 'from-afar');

    await t.sendKeyDownEvent(LogicalKeyboardKey.control);
    await t.sendKeyEvent(LogicalKeyboardKey.comma);
    await t.sendKeyUpEvent(LogicalKeyboardKey.control);
    await lab.rest();
    expect(find.text('Git for folders on far.test'), findsOneWidget);
    await lab.shot('server-settings');
    await t.tap(find.text('Here'));
    await lab.until(() => lab.desk.server == null, 'git to run here again');
    await lab.rest();
    expect((cache(lab).existsSync(), lab.desk.state.branch), (false, 'from-afar'));
    expect(lab.shell.settings.servers, {'root@far.test': false});
    await lab.close();
  });

  testWidgets('asks before it reads anything of a new repository', (t) async {
    late Desk before;
    final lab = await asked(
      t,
      open: (lab) {
        // nothing is open yet, as when a folder is added
        before = lab.desk;
        lab.shell.forget(lab.repo);
        unawaited(lab.shell.take('${lab.folder.path}/work'));
      },
    );
    expect((lab.shell.desk, lab.shell.opening, lab.shell.settings.repositories.length, lab.shell.message), (null, null, 0, null));
    expect(before.path, lab.repo);

    // no answer is no, and it asks again the next time
    await lab.tap('Cancel');
    expect((lab.shell.desk, lab.shell.settings.servers.length, lab.shell.settings.repositories.length), (null, 0, 0));
    unawaited(lab.shell.open(lab.repo));
    await say(lab, 'Run git on far.test?');
    await lab.rest();
    await lab.shot('server-new');
    await t.tap(find.text('Run it there'));
    await lab.until(() => lab.shell.desk != null, 'the repository');
    await lab.rest();
    expect(lab.desk.server, 'far.test');
    expect(lab.shell.settings.servers, {'root@far.test': true});
    expect(find.text('Run git on far.test?'), findsNothing);
    await lab.close();
  });

  testWidgets('asks before it clones to a server, and clones there', (t) async {
    // only the server knows what this address stands for
    const address = 'https://hub.test/tidewatch-server.git';
    final lab = await asked(
      t,
      open: (lab) {
        final at = lab.folder.path;
        File('$at/server/home/gitconfig')
            .writeAsStringSync('[user]\n\tname = Root\n\temail = root@far.test\n[url "file://$at/work/"]\n\tinsteadOf = https://hub.test/\n[protocol "file"]\n\tallow = always\n');
        Directory('$at/work/clones').createSync();
        lab.shell.showLibrary();
        lab.shell.cloneInto = lab.shell.settings.cloneInto = '$at/work/clones';
        lab.shell.url.text = address;
        unawaited(lab.shell.clone());
      },
    );
    final to = Directory('${lab.folder.path}/work/clones/tidewatch-server');
    expect(find.textContaining('tidewatch-server will be on far.test'), findsOneWidget);
    expect((lab.shell.cloning, to.existsSync()), (null, false));
    await lab.shot('server-clone');
    expect(find.textContaining('SSH keys of far.test'), findsNothing);
    await lab.tap('Cancel');
    expect((lab.shell.cloning, to.existsSync(), lab.shell.url.text), (null, false, address));
    // another address needs a key, and that has to be one of the server
    lab.shell.url.text = 'git@hub.test:tidewatch-server.git';
    unawaited(lab.shell.clone());
    await say(lab, 'Run it there');
    await lab.rest();
    expect(find.textContaining('SSH keys of far.test'), findsOneWidget);
    await lab.tap('Cancel');
    lab.shell.url.text = address;

    unawaited(lab.shell.clone());
    await say(lab, 'Run it there');
    await lab.rest();
    await t.tap(find.text('Run it there'));
    await lab.until(() => lab.shell.message?.action == 'Open it', 'the clone');
    expect((to.existsSync(), lab.shell.url.text), (true, ''));
    expect(lab.shell.settings.repositories.map((r) => r.path), contains(to.path));
    await lab.tap('Open it');
    await lab.until(() => lab.shell.desk?.path == to.path, 'the clone to open');
    await lab.rest();
    expect((lab.desk.server, lab.desk.count > 5), ('far.test', true));
    await lab.close();
  });

  testWidgets('leaves git here when you say so, and doesn\'t ask again', (t) async {
    final lab = await asked(t);
    await lab.tap('Run it here');
    await lab.until(() => lab.shell.host != null, 'the folder to open');
    expect((lab.desk.server, cache(lab).existsSync()), (null, false));
    expect(lab.shell.settings.servers, {'root@far.test': false});
    unawaited(lab.shell.open(lab.repo, again: true));
    await lab.rest();
    expect(find.text('Run git on far.test?'), findsNothing);
    expect(lab.shell.message, null);
    await lab.close();
  });

  testWidgets('says that the connection is gone, and gets it back', (t) async {
    final lab = await onServer(t);
    expect(await t.runAsync(() => lab.shell.runOn('root@far.test', true)), null);
    await lab.until(() => lab.desk.server != null, 'the server');
    await lab.rest();
    down(lab).writeAsStringSync('');
    await t.runAsync(() => Process.run('pkill', ['-9', '-f', '^${cache(lab).path}/server-']));
    await say(lab, 'Connecting to far.test again');
    await lab.shot('server-gone');
    expect(lab.desk.row(0).summary, isNotEmpty);
    await lab.git(['commit', '--quiet', '--allow-empty', '-m', 'Made meanwhile']);
    down(lab).deleteSync();
    await lab.until(() => lab.desk.row(0).summary == 'Made meanwhile', 'the connection to come back');
    expect((lab.desk.cutOff, find.text('on far.test').evaluate().length), (false, 1));
    await lab.close();
  });

  testWidgets('works through the folder while the server is away', (t) async {
    final lab = await onServer(t);
    expect(await t.runAsync(() => lab.shell.runOn('root@far.test', true)), null);
    down(lab).writeAsStringSync('');
    await t.runAsync(() => Process.run('pkill', ['-9', '-f', '^${cache(lab).path}/server-']));
    await lab.until(() => lab.desk.session.cutOff(), 'the connection to break');
    unawaited(lab.shell.open(lab.repo, again: true));
    await lab.until(() => lab.desk.server == null, 'the folder to open');
    await lab.until(() => lab.shell.message?.text.startsWith('far.test can\'t be reached. Until it works') ?? false, 'a word about it');
    await lab.rest();
    await lab.shot('server-away');
    down(lab).deleteSync();
    await lab.tap('Try again');
    await lab.until(() => lab.desk.server == 'far.test', 'the server');
    await lab.close();
  });
}
