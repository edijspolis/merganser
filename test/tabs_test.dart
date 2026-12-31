import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/model/settings.dart';
import 'package:merganser/model/shell.dart';
import 'package:merganser/screens/history.dart';
import 'package:merganser/screens/settings.dart';
import 'package:merganser/screens/tabs.dart';
import 'package:merganser/screens/told.dart';

import 'lab.dart';

/// Several repositories at once, the list of git commands, and merge tools.
void main() {
  setUpAll(wake);

  /// Makes a small repository next to the sample.
  Future<String> another(Lab lab, String name, {int commits = 3}) async {
    final at = '${lab.folder.path}/$name';
    Directory(at).createSync(recursive: true);
    await lab.git(['init', '--quiet', '-b', 'main'], at: at);
    for (var i = 1; i <= commits; i++) {
      await lab.git(['-c', 'user.name=A', '-c', 'user.email=a@example.com', 'commit', '--quiet', '--allow-empty', '-m', 'step $i of $name'], at: at);
    }
    return at;
  }

  Future<void> open(Lab lab, String path) async {
    unawaited(lab.shell.open(path));
    await lab.until(() => lab.shell.desk?.path == path, 'the other one to open');
    await lab.until(() => lab.desk.state.complete, 'its commits');
    await lab.rest();
  }

  Future<void> held(WidgetTester t, LogicalKeyboardKey key, {bool shift = false}) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(key);
    if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  }

  Finder tab(String name) => find.descendant(of: find.byType(TabStrip), matching: find.text(name));

  testWidgets('keeps several repositories open', (t) async {
    final lab = await Lab.open(t), shell = lab.shell, first = lab.desk;
    expect(find.byType(TabStrip), findsNothing);
    final lantern = await another(lab, 'lantern-ui', commits: 60), notes = await another(lab, 'inner/tidewatch');
    first.select(first.row(5).id);
    await open(lab, lantern);
    await open(lab, notes);
    // two have the same name, so they say where they are
    expect(tab('tidewatch, work'), findsOneWidget);
    expect(tab('tidewatch, inner'), findsOneWidget);
    expect(find.text('step 3 of inner/tidewatch'), findsWidgets);
    expect([for (final x in shell.tabs) x.desk!.focused], [false, false, true]);
    await lab.shot('tabs');

    // each is as you left it
    await lab.tap(tab('lantern-ui'));
    final river = t.state<ScrollableState>(find.descendant(of: find.byType(RiverList), matching: find.byType(Scrollable)).first).position;
    river.jumpTo(700);
    await lab.rest();
    shell.goTo(Place.changes);
    await lab.rest();
    shell.goTo(Place.history);
    await lab.rest();
    await lab.tap(tab('tidewatch, work'));
    expect(lab.desk, same(first));
    expect(first.selected, first.row(5).id);
    await lab.tap(tab('lantern-ui'));
    expect(t.state<ScrollableState>(find.descendant(of: find.byType(RiverList), matching: find.byType(Scrollable)).first).position.pixels, 700);

    // opening one that is open goes there
    unawaited(shell.open(lab.repo));
    await lab.rest();
    expect(lab.desk, same(first));
    expect(shell.tabs.length, 3);

    // with the keyboard
    await held(t, LogicalKeyboardKey.tab);
    await lab.rest();
    expect(lab.desk.path, lantern);
    await held(t, LogicalKeyboardKey.tab, shift: true);
    await held(t, LogicalKeyboardKey.tab, shift: true);
    await lab.rest();
    expect(lab.desk.path, notes);
    await held(t, LogicalKeyboardKey.keyW);
    await lab.rest();
    expect(lab.desk.path, lantern);
    expect(shell.tabs.length, 2);
    // a middle click closes one that isn't on screen
    await t.tap(tab('tidewatch'), buttons: kMiddleMouseButton);
    await lab.rest();
    expect(lab.desk.path, lantern);
    expect(find.byType(TabStrip), findsNothing);
    await held(t, LogicalKeyboardKey.keyW);
    await lab.rest();
    expect(shell.desk, null);
    expect(shell.screen, Screen.repositories);
    await lab.close();
    final again = Settings('${lab.folder.path}/settings')..load();
    expect(again.tabs, isEmpty);
    expect(again.last, null);
  });

  testWidgets('brings the tabs back, and reads them once you go there', (t) async {
    final lab = await Lab.open(t);
    final lantern = await another(lab, 'lantern-ui');
    await open(lab, lantern);
    lab.shell.settings.saveNow();
    final shell = Shell(Settings('${lab.folder.path}/settings')..load(), watch: false);
    expect([for (final x in shell.tabs) x.path], [lab.repo, lantern]);
    expect(shell.settings.last, lantern);
    await t.runAsync(() => shell.open(lantern));
    expect([for (final x in shell.tabs) x.desk != null], [false, true]);
    await t.runAsync(() => shell.showTab(shell.tabs.first));
    expect(shell.desk!.path, lab.repo);
    expect(shell.tabs.length, 2);
    // one that is gone says so, and can be closed
    shell.tabs.add(RepoTab('${lab.folder.path}/gone'));
    await t.runAsync(() => shell.showTab(shell.tabs.last));
    expect(shell.message!.trouble, true);
    expect(shell.desk!.path, lab.repo);
    shell.closeTab(shell.tabs.last);
    expect(shell.tabs.length, 2);
    await t.runAsync(() => shell.closeOthers(shell.tabs.last));
    expect((shell.desk!.path, shell.tabs.length), (lantern, 1));
    shell.dispose();
    await lab.close();
  });

  testWidgets('says which repository it is about', (t) async {
    final lab = await Lab.open(t), first = lab.desk, shell = lab.shell;
    await open(lab, await another(lab, 'lantern-ui'));
    first.say(Message('Pushed', action: 'Undo', onAction: () {}));
    await t.pump();
    expect(shell.message!.text, 'tidewatch: Pushed');
    // the button is about that repository, so it goes there
    shell.message!.onAction!();
    await lab.rest();
    expect(lab.desk, same(first));
    // while one is busy, it can't be closed
    shell.walkTabs(1);
    await lab.rest();
    first.busy = 'Pushing';
    shell.closeTab(shell.tabs.first);
    await t.pump();
    expect(shell.message!.text, 'tidewatch is still busy: Pushing');
    expect(shell.tabs.length, 2);
    await lab.shot('tabs-busy');
    first.busy = null;
    await lab.close();
  });

  testWidgets('has room for many tabs in a small window', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560));
    for (var i = 0; i < 8; i++) {
      await open(lab, await another(lab, 'a-rather-long-name-$i', commits: 1));
    }
    expect(tab('a-rather-long-name-7').hitTestable(), findsOneWidget);
    await lab.shot('tabs-many');
    lab.shell.walkTabs(1);
    await lab.rest();
    expect(tab('tidewatch').hitTestable(), findsOneWidget);
    for (final p in Place.values.take(2)) {
      lab.shell.goTo(p);
      await lab.rest();
    }
    await lab.shot('tabs-small');
    await lab.close();
  });

  testWidgets('lists the git commands', (t) async {
    final lab = await Lab.open(t);
    lab.shell.goTo(Place.changes);
    await lab.rest();
    lab.desk.message.text = 'It\'s done';
    await t.pump();
    unawaited(lab.desk.commit());
    await lab.until(() => lab.shell.message?.action == 'Undo', 'the commit');
    await lab.rest();
    // something that fails
    await lab.git(['remote', 'set-url', 'origin', '${lab.folder.path}/nowhere']);
    unawaited(lab.desk.fetch());
    await lab.until(() => lab.shell.message?.trouble ?? false, 'the bad news');
    await held(t, LogicalKeyboardKey.keyL);
    await lab.rest();
    await lab.until(() => find.textContaining('git commit').evaluate().isNotEmpty, 'the list');
    expect(find.textContaining('git fetch'), findsWidgets);
    expect(find.textContaining('failed after'), findsWidgets);
    await lab.tap(find.textContaining('git fetch').first);
    expect(find.textContaining('nowhere'), findsWidgets);
    await lab.shot('told');
    await lab.tap('Everything');
    await lab.until(() => find.textContaining('git ').evaluate().isNotEmpty, 'the longer list');
    await lab.shot('told-all');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    expect((lasting(240), lasting(3140), lasting(125000)), ('240 ms', '3.1 s', '2 min 5 s'));
    await lab.close();
  });

  testWidgets('settles a conflict in a merge tool', (t) async {
    final lab = await Lab.open(t), shell = lab.shell;
    shell.settings.merger = r'"/opt/my tool/merge" --out=$MERGED $LOCAL $BASE $REMOTE';
    await lab.tap(lab.branch('main'));
    await lab.tap('Merge into storm-alerts');
    await lab.until(() => shell.screen == Screen.merge, 'the merge screen');
    await lab.rest();
    final closed = Completer<int>(), ran = <List<String>>[];
    shell.opener.run = (command, folder) {
      ran.add(command);
      return closed.future;
    };
    await lab.until(() => find.textContaining('Open in ').evaluate().isNotEmpty, 'the button');
    await lab.shot('merger');
    await t.tap(find.textContaining('Open in '));
    await lab.until(() => ran.isNotEmpty, 'the tool');
    await lab.rest();
    final path = lab.desk.decision!.file.path;
    expect(ran.single.first, '/opt/my tool/merge');
    expect(ran.single[1], '--out=${lab.desk.path}/$path');
    final [local, base, remote] = ran.single.sublist(2);
    expect(File(local).readAsStringSync(), contains('LEAD_MINUTES = 40'));
    expect(File(remote).readAsStringSync(), contains('settings.lead ?? 30'));
    expect(File(base).readAsStringSync(), isNot(contains('<<<<')));
    expect(find.text('Open in merge now'), findsOneWidget);
    expect(shell.outside(lab.desk, path), isNotNull);

    // it saves, and closes
    await lab.write(path, 'by hand\n');
    closed.complete(0);
    await lab.until(() => shell.outside(lab.desk, path) == null, 'the end of it');
    await lab.refresh();
    expect(find.text('$path was settled outside of Merganser'), findsOneWidget);
    expect(find.text('Everything is settled'), findsWidgets);
    await lab.shot('merger-settled');
    // changing your mind asks first
    await lab.tap('Start it over');
    expect(find.text('Start over with schedule.ts?'), findsOneWidget);
    await lab.tap('Start over');
    await lab.until(() => lab.desk.undecided == 2, 'the decisions');
    expect(lab.read(path), contains('<<<<<<<'));
    await lab.write(path, 'by hand\n');
    await lab.refresh();
    await lab.tap('Finish the merge');
    await lab.until(() => !lab.desk.merging, 'the end of the merge');
    expect(await lab.git(['show', 'HEAD:$path']), 'by hand');
    expect(File(local).existsSync(), false);
    await lab.close();
  });

  testWidgets('merges in two tabs at once', (t) async {
    final lab = await Lab.open(t), shell = lab.shell;
    await lab.tap(lab.branch('main'));
    await lab.tap('Merge into storm-alerts');
    await lab.until(() => shell.screen == Screen.merge, 'the merge screen');
    await lab.rest();
    final copy = '${lab.folder.path}/copy';
    await t.runAsync(() => Process.run('cp', ['-r', lab.repo, copy]));
    await open(lab, copy);
    await lab.refresh();
    // opened in the middle of a merge, so that comes first
    expect((lab.desk.merging, shell.screen), (true, Screen.merge));
    await lab.rest();
    await lab.tap('Keep both');
    expect(lab.desk.undecided, 1);
    shell.walkTabs(-1);
    await lab.rest();
    expect((shell.screen, lab.desk.path, lab.desk.undecided), (Screen.merge, lab.repo, 2));
    shell.walkTabs(1);
    await lab.rest();
    expect((shell.screen, lab.desk.path, lab.desk.undecided), (Screen.merge, copy, 1));
    await lab.close();
  });

  testWidgets('brings closed tabs back', (t) async {
    final lab = await Lab.open(t), shell = lab.shell;
    final lantern = await another(lab, 'lantern-ui'), notes = await another(lab, 'notes');
    await open(lab, lantern);
    await open(lab, notes);
    List<String> names() => [for (final x in shell.tabs) x.name];
    shell.closeTab(shell.tabs[0]);
    await lab.rest();
    shell.closeTab(shell.tabs[0]);
    await lab.rest();
    expect(names(), ['notes']);
    await held(t, LogicalKeyboardKey.keyT, shift: true);
    await lab.rest();
    expect((names().join(' '), lab.desk.path), ('lantern-ui notes', lantern));
    await t.tap(tab('notes'), buttons: kSecondaryButton);
    await lab.rest();
    await lab.tap('Reopen tidewatch');
    expect((names().join(' '), lab.desk.path), ('tidewatch lantern-ui notes', lab.repo));
    expect(shell.settings.tabs, [lab.repo, lantern, notes]);
    // nothing is left to bring back
    expect(shell.closedTab, null);
    await held(t, LogicalKeyboardKey.keyT, shift: true);
    await lab.rest();
    expect(names().length, 3);

    // one that is gone, and one you don't want on the list any more
    shell.closeTab(shell.tabs[2]);
    Directory(notes).deleteSync(recursive: true);
    await held(t, LogicalKeyboardKey.keyT, shift: true);
    await lab.rest();
    expect((names().join(' '), shell.settings.tabs.length, shell.message?.trouble), ('tidewatch lantern-ui', 2, true));
    shell.closeTab(shell.tabs[1]);
    shell.forget(lantern);
    expect(shell.closedTab, null);
    await lab.close();
  });

  testWidgets('opens folders that are dropped on the window', (t) async {
    final lab = await Lab.open(t), shell = lab.shell;
    final lantern = await another(lab, 'lantern-ui'), notes = await another(lab, 'notes');
    Directory('$lantern/inside').createSync();
    Future<void> say(String what, Object about) async {
      unawaited(t.binding.defaultBinaryMessenger.handlePlatformMessage('merganser/drops', const StandardMethodCodec().encodeMethodCall(MethodCall(what, about)), (_) {}));
      await lab.rest();
    }

    await say('over', true);
    expect(find.text('Drop a folder to open it'), findsOneWidget);
    await lab.shot('drop');
    await say('over', false);
    expect(find.text('Drop a folder to open it'), findsNothing);
    await say('drop', [File('${lab.repo}/README.md').path]);
    expect(find.text('Drop a folder here to open the repository in it'), findsOneWidget);
    expect(shell.tabs.length, 1);
    await say('drop', ['$lantern/inside', notes]);
    await lab.until(() => shell.tabs.length == 3 && shell.opening == null, 'both to open');
    await lab.rest();
    expect([for (final x in shell.tabs) x.path], [lab.repo, lantern, notes]);

    // not behind a question
    await held(t, LogicalKeyboardKey.comma);
    await lab.rest();
    await say('over', true);
    expect(find.text('Drop a folder to open it'), findsNothing);
    shell.closeTab(shell.tabs[1]);
    await say('drop', [lantern]);
    expect(shell.tabs.length, 2);
    await lab.close();
  });

  testWidgets('git works while another program is open', (t) async {
    final lab = await Lab.open(t);
    int? code;
    await t.runAsync(() async {
      final going = lab.reallyRun(['sh', '-c', 'sleep 2; exit 4'], lab.repo).then((c) => code = c);
      // if Dart waited for that program, some of these would fail with "No child processes"
      for (var i = 0; i < 60; i++) {
        await lab.desk.session.fetchRemote(name: 'origin');
      }
      await going;
    });
    expect(code, 4);
    await lab.close();
  });

  testWidgets('says when a merge tool does not work', (t) async {
    final lab = await Lab.open(t), shell = lab.shell;
    shell.settings.merger = r'nothing-like-it $MERGED';
    // there is no such program, so nothing opens
    shell.opener.run = lab.reallyRun;
    await lab.tap(lab.branch('main'));
    await lab.tap('Merge into storm-alerts');
    await lab.until(() => shell.screen == Screen.merge, 'the merge screen');
    await lab.rest();
    final path = lab.desk.decision!.file.path;
    unawaited(shell.openMerger(path));
    await lab.until(() => shell.message?.text.contains('didn\'t start') ?? false, 'the bad news');
    await lab.rest();
    shell.opener.run = (_, _) async => 3;
    unawaited(shell.openMerger(path));
    await lab.until(() => shell.message?.text.contains('ended at once, with the code 3') ?? false, 'the bad news');
    await lab.rest();
    expect(lab.desk.undecided, 2);

    // a command has to say where the result goes
    shell.hush();
    unawaited(showSettings(t.element(find.byType(TabStrip).evaluate().isEmpty ? find.text('Pick a side') : find.byType(TabStrip)), shell));
    await lab.rest();
    await t.ensureVisible(find.text('Merge tool'));
    await lab.until(() => find.text('nothing-like-it').evaluate().isNotEmpty, 'the programs');
    await lab.shot('merger-choice');
    String? got;
    shell.askProgram('merge tool', null, (text) => got = text);
    await lab.rest();
    await t.enterText(find.byType(EditableText).last, 'meld');
    await lab.tap('Use it');
    expect(find.textContaining(r'Write $MERGED too'), findsOneWidget);
    await lab.shot('merger-own');
    await t.enterText(find.byType(EditableText).last, r'meld $LOCAL $MERGED $REMOTE');
    await lab.tap('Use it');
    expect(got, r'meld $LOCAL $MERGED $REMOTE');
    await lab.close();
  });
}
