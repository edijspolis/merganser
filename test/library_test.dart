import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/engine/api/library.dart';
import 'package:merganser/model/settings.dart';
import 'package:merganser/model/shell.dart';
import 'package:merganser/model/words.dart';
import 'package:merganser/screens/history.dart';

import 'lab.dart';

/// The list of repositories, and what happens before there is one.
void main() {
  setUpAll(wake);

  testWidgets('starts empty and opens the sample', (t) async {
    final lab = await Lab.open(t, sample: false);
    expect(lab.shell.screen, Screen.repositories);
    await lab.shot('first-start');
    await lab.tap('Try a sample repository');
    await lab.until(() => lab.shell.desk != null, 'the sample');
    await lab.rest();
    expect(lab.shell.screen, Screen.history);
    expect(find.text('Warn crews 40 minutes before the tide turns'), findsWidgets);
    await lab.close();
    // it is there next time
    final again = Settings('${lab.folder.path}/settings')..load();
    expect(again.last, endsWith('tidewatch'));
  });

  testWidgets('clones, then opens what it cloned', (t) async {
    final lab = await Lab.open(t);
    lab.shell.settings.cloneInto = '${lab.folder.path}/clones';
    Directory('${lab.folder.path}/clones').createSync();
    lab.shell.showLibrary();
    await lab.rest();
    await lab.tap('Clone');
    expect(find.text('Paste the address of a repository first'), findsOneWidget);
    await t.enterText(find.byType(EditableText).last, 'file://${lab.folder.path}/work/tidewatch-server.git');
    await t.pump();
    await t.tap(find.text('Clone'));
    await lab.until(() => lab.shell.cloning == null && lab.shell.message?.action == 'Open it', 'the clone');
    await lab.rest();
    await lab.shot('cloned');
    await lab.tap('Open it');
    await lab.until(() => lab.shell.desk?.path == '${lab.folder.path}/clones/tidewatch-server', 'the clone to open');
    await lab.rest();
    expect(await lab.git(['remote'], at: lab.desk.path), 'origin');
    await lab.close();
  });

  testWidgets('clones only recent history, and gets the rest later', (t) async {
    final lab = await Lab.open(t);
    final long = '${lab.folder.path}/long';
    await lab.git(['init', '--quiet', '-b', 'main', long]);
    for (var i = 1; i <= 60; i++) {
      await lab.write('f${i % 7}.txt', 'line $i\n', at: long);
      await lab.git(['add', '.'], at: long);
      await lab.git(['-c', 'user.name=Ann', '-c', 'user.email=ann@example.com', 'commit', '--quiet', '-m', 'Commit $i'], at: long);
    }
    lab.shell.settings.cloneInto = '${lab.folder.path}/clones';
    Directory('${lab.folder.path}/clones').createSync();
    lab.shell.showLibrary();
    await lab.rest();
    await lab.tap('Only recent history');
    expect(lab.shell.settings.cloneRecent, isTrue);
    await t.enterText(find.byType(EditableText).last, 'file://$long');
    await t.pump();
    await lab.shot('clone-recent');
    await t.tap(find.text('Clone'));
    await lab.until(() => lab.shell.cloning == null && lab.shell.message?.action == 'Open it', 'the clone');
    await lab.rest();
    await lab.tap('Open it');
    await lab.until(() => lab.shell.desk?.path == '${lab.folder.path}/clones/long', 'the clone to open');
    await lab.rest();
    expect((lab.desk.count, lab.desk.state.shallow), (50, true));

    // nobody claims that the last one here was the first one ever
    final last = lab.desk.row(49).id;
    lab.desk.select(last);
    t.state<RiverListState>(find.byType(RiverList)).reveal(last);
    await lab.rest();
    expect(find.text('Older ones are on origin'), findsOneWidget);
    expect(find.textContaining('The first commit'), findsNothing);
    expect(find.textContaining('nobody can tell what it changed'), findsOneWidget);
    expect(find.text('Revert'), findsNothing);
    await lab.shot('recent-end');
    await lab.tap('Get all');
    expect(lab.shell.message?.text, 'The whole history is here now');
    expect((lab.desk.count, lab.desk.state.shallow, lab.desk.selected), (60, false, last));
    expect(lab.desk.info!.files, hasLength(1), reason: 'now there is something to compare it with');
    expect(find.text('Revert'), findsOneWidget);
    await t.drag(find.byType(RiverList), const Offset(0, -2000));
    await lab.rest();
    await lab.shot('whole-end');
    expect(find.text('The first commit'), findsOneWidget);
    await lab.close();
  });

  testWidgets('gets a few older commits, and says when the server is gone', (t) async {
    final lab = await Lab.open(t);
    final short = '${lab.folder.path}/short', server = '${lab.folder.path}/work/tidewatch-server.git';
    await lab.git(['clone', '--quiet', '--depth=2', '--no-single-branch', 'file://$server', short]);
    unawaited(lab.shell.open(short));
    await lab.until(() => lab.shell.desk?.path == short, 'it to open');
    await lab.rest();
    final before = lab.desk.count;
    expect(lab.desk.state.shallow, isTrue);
    unawaited(lab.desk.getOlder(1));
    await lab.rest();
    expect(lab.desk.count, greaterThan(before));
    expect(lab.shell.message?.text, 'Got ${plural(lab.desk.count - before, 'older commit')}');
    Directory(server).renameSync('$server.away');
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    await t.enterText(find.byType(EditableText).last, 'whole history');
    await lab.rest();
    await lab.tap('Get the whole history');
    await lab.rest();
    expect((lab.shell.message?.trouble, lab.desk.state.shallow), (true, true));
    await lab.close();
  });

  testWidgets('says when a clone fails', (t) async {
    final lab = await Lab.open(t, sample: false);
    lab.shell.settings.cloneInto = lab.folder.path;
    await t.enterText(find.byType(EditableText).last, 'file://${lab.folder.path}/nothing-here.git');
    await t.pump();
    await t.tap(find.text('Clone'));
    await lab.until(() => lab.shell.message?.trouble ?? false, 'the bad news');
    await lab.rest();
    await lab.tap('Details');
    await lab.shot('clone-failed');
    expect(Directory('${lab.folder.path}/nothing-here').existsSync(), false);
    await lab.close();
  });

  testWidgets('takes a folder full of repositories', (t) async {
    final lab = await Lab.open(t, sample: false);
    final many = '${lab.folder.path}/many';
    for (final name in ['lantern-ui', 'postbox-api', 'inner/field-notes']) {
      Directory('$many/$name').createSync(recursive: true);
      await lab.git(['init', '--quiet', '-b', 'main'], at: '$many/$name');
      for (var i = 0; i < 3; i++) {
        await lab.git(['-c', 'user.name=A', '-c', 'user.email=a@example.com', 'commit', '--quiet', '--allow-empty', '-m', 'step $i'], at: '$many/$name');
      }
    }
    await t.runAsync(() => lab.shell.take(many));
    await lab.rest();
    expect(find.text('Added 3 repositories'), findsOneWidget);
    expect(find.text('field-notes'), findsOneWidget);
    await lab.shot('many');
    // one of them goes away
    await t.runAsync(() => Directory('$many/lantern-ui').delete(recursive: true));
    await t.runAsync(lab.shell.peekAll);
    await lab.rest();
    expect(find.text('This folder is gone'), findsOneWidget);
    await lab.tap('Take it off this list');
    expect(find.text('lantern-ui'), findsNothing);
    await t.tap(find.text('postbox-api'), buttons: kSecondaryButton);
    await lab.rest();
    await lab.tap('Take it off this list');
    expect(find.text('postbox-api'), findsNothing);
    expect(Directory('$many/postbox-api').existsSync(), true);
    await lab.close();
  });

  testWidgets('offers to start a repository in a plain folder', (t) async {
    final lab = await Lab.open(t, sample: false);
    final plain = '${lab.folder.path}/plain';
    Directory(plain).createSync();
    File('$plain/hello.txt').writeAsStringSync('hello\n');
    lab.shell.take('$plain/.'); // the way a terminal says "here"
    await lab.until(() => lab.shell.message != null, 'the offer');
    await lab.rest();
    expect(find.text('There is no repository in plain'), findsOneWidget);
    await lab.tap('Start one there');
    await lab.until(() => lab.shell.desk != null, 'the new repository');
    await lab.rest();
    expect(find.text('No commits yet'), findsOneWidget);
    await lab.shot('no-commits');
    await lab.tap('Look at your changes');
    await lab.git(['config', 'user.name', 'Ann'], at: plain);
    await lab.git(['config', 'user.email', 'ann@example.com'], at: plain);
    await lab.until(() => find.byType(EditableText).evaluate().isNotEmpty, 'the changes');
    await t.enterText(find.byType(EditableText).last, 'Begin');
    await t.pump();
    await lab.tap(find.textContaining('Commit 1 file to'));
    expect(await lab.git(['log', '--format=%s'], at: plain), 'Begin');
    expect(find.text('Begin'), findsWidgets);
    await lab.shot('first-commit');
    await lab.close();
  });

  testWidgets('tells what is half finished', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '--include-untracked']);
    Future<void> commit(String text) async {
      await lab.write('a.txt', '$text\n');
      await lab.git(['add', '.']);
      await lab.git(['commit', '--quiet', '-m', text]);
    }

    await commit('One');
    await lab.git(['checkout', '--quiet', '-b', 'other']);
    await commit('Two');
    await lab.git(['checkout', '--quiet', 'storm-alerts']);
    await commit('Three');
    await lab.tap(find.bySemanticsLabel('tidewatch, all repositories'));
    for (final (what, on, says) in const [('merge', 'other', 'A merge'), ('rebase', 'other', 'A rebase'), ('cherry-pick', 'other', 'A cherry-pick'), ('revert', 'HEAD~1', 'A revert')]) {
      // each of these stops at a conflict
      final r = await t.runAsync(() => Process.run('git', [what, on], workingDirectory: lab.repo));
      expect(r!.exitCode, isNot(0));
      await t.runAsync(lab.shell.peekAll);
      await lab.rest();
      expect(find.textContaining('$says is half finished'), findsOneWidget);
      await lab.git([what, '--abort']);
    }
    await lab.close();
  });

  testWidgets('takes folders from the dialog', (t) async {
    final lab = await Lab.open(t, sample: false);
    await t.runAsync(() => makeSample(folder: '${lab.folder.path}/work'));
    void choose(String folder) => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/file_selector'), (_) async => folder);
    choose('${lab.folder.path}/work');
    await lab.tap(find.textContaining('Into '));
    expect(lab.shell.settings.cloneInto, '${lab.folder.path}/work');
    expect(find.textContaining(RegExp(r'^Into .*/work$')), findsOneWidget);
    choose(lab.repo);
    await lab.tap('Open a folder');
    await lab.until(() => lab.shell.desk != null, 'the repository');
    await lab.rest();
    expect(lab.shell.screen, Screen.history);
    await lab.close();
  });

  testWidgets('says so when an open repository disappears', (t) async {
    final lab = await Lab.open(t);
    Directory(lab.repo).renameSync('${lab.folder.path}/work/gone');
    await lab.refresh();
    expect(t.takeException(), null);
    expect(find.text('The folder tidewatch is gone'), findsOneWidget);
    await lab.shot('disappeared');
    // whatever you do now, it stays polite
    await lab.tap('Push 1');
    await lab.tap(lab.branch('main'));
    await lab.tap('Switch to main');
    expect(lab.shell.message?.trouble, true);
    await lab.tap(find.bySemanticsLabel('tidewatch, all repositories'));
    await lab.shot('disappeared-list');
    // and works again when it is back
    Directory('${lab.folder.path}/work/gone').renameSync(lab.repo);
    await lab.tap('Back to tidewatch');
    await lab.refresh();
    lab.shell.hush();
    await lab.tap(lab.branch('main'));
    await lab.tap('Switch to main');
    expect(await lab.git(['branch', '--show-current']), 'main');
    await lab.close();
  });
}
