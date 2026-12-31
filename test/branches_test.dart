import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/engine/api/types.dart';
import 'package:merganser/look/river.dart';
import 'package:merganser/model/shell.dart';
import 'package:merganser/model/words.dart';

import 'lab.dart';

/// Everything that can be done to branches.
void main() {
  setUpAll(wake);

  Future<String> server(Lab lab, List<String> args) => lab.git(args, at: '${lab.folder.path}/work/tidewatch-server.git');
  BranchInfo? branch(Lab lab, String name) => lab.desk.state.branches.where((b) => b.name == name).firstOrNull;

  Future<void> hold(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(key);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  }

  testWidgets('lists every branch, finds one and switches to it', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '-u']);
    await lab.git(['push', '--quiet', 'origin', 'main:elsewhere']);
    await lab.refresh();
    await hold(t, LogicalKeyboardKey.keyB);
    await lab.rest();
    expect(find.textContaining('Yours, '), findsOneWidget);
    expect(find.textContaining('Only on the server, 1'), findsOneWidget);
    expect(find.text('origin/elsewhere'), findsWidgets);
    await lab.shot('branches');
    await t.tap(find.bySemanticsLabel('What to do with offline-tables'));
    await lab.rest();
    await lab.shot('branches-menu');
    expect(find.text('Rebase storm-alerts onto offline-tables'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    for (var i = 0; i < 9; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    }
    await t.enterText(find.byType(EditableText).last, 'offline');
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    expect(await lab.git(['branch', '--show-current']), 'offline-tables');
    expect(find.text('Which branch?'), findsNothing);
    await lab.close();
  });

  testWidgets('renames, and takes it back', (t) async {
    final lab = await Lab.open(t);
    await t.tap(lab.branch('storm-alerts'), buttons: kSecondaryButton);
    await lab.rest();
    await lab.tap('Rename storm-alerts');
    await lab.shot('rename');
    await t.enterText(find.byType(EditableText).last, 'main');
    await lab.tap('Rename');
    expect(find.text('There already is a branch called main.'), findsOneWidget);
    await t.enterText(find.byType(EditableText).last, 'storm warnings');
    await lab.tap('Rename');
    expect(await lab.git(['branch', '--show-current']), 'storm-warnings');
    expect(lab.desk.here!.upstream, 'origin/storm-alerts');
    await lab.tap('Undo');
    expect(await lab.git(['branch', '--show-current']), 'storm-alerts');
    await lab.close();
  });

  testWidgets('deletes on the server only when asked to, and brings it back', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['push', '--quiet', '-u', 'origin', 'offline-tables']);
    await lab.refresh();
    Future<bool> there() async => (await server(lab, ['branch', '--list', 'offline-tables'])).isNotEmpty;
    Future<void> ask() async {
      await lab.tap(lab.branch('offline-tables'));
      await lab.tap('Delete offline-tables');
    }

    await ask();
    await lab.shot('delete');
    await lab.tap('Delete');
    expect((branch(lab, 'offline-tables'), await there()), (null, true));
    await lab.tap('Undo');
    expect(branch(lab, 'offline-tables')!.upstream, 'origin/offline-tables');
    await ask();
    await lab.tap('Delete origin/offline-tables on the server, too, for everyone');
    await lab.tap('Delete');
    await lab.until(() => lab.shell.message?.text == 'Deleted origin/offline-tables and offline-tables', 'both to go');
    await lab.rest();
    expect((branch(lab, 'offline-tables'), await there()), (null, false));
    await lab.tap('Undo');
    await lab.until(() => branch(lab, 'offline-tables')?.upstream != null, 'both to come back');
    expect(await there(), true);
    await lab.close();
  });

  testWidgets('cleans up what is merged', (t) async {
    final lab = await Lab.open(t);
    for (final name in ['done-1', 'done-2']) {
      await lab.git(['branch', name, 'main~1']);
    }
    await lab.git(['push', '--quiet', '-u', 'origin', 'done-1']);
    await lab.refresh();
    final all = [for (final b in lab.desk.finished) b.name];
    expect(all, containsAll(['done-1', 'done-2']));
    expect(all, isNot(anyOf(contains('main'), contains('storm-alerts'), contains('offline-tables'))));
    await hold(t, LogicalKeyboardKey.keyB);
    await lab.rest();
    await lab.tap('Clean up ${all.length} merged');
    await lab.shot('clean-up');
    await lab.tap(find.text('Clean up').last);
    expect(lab.desk.finished, isEmpty);
    expect(await server(lab, ['branch', '--list', 'done-1']), isNotEmpty, reason: 'nobody ticked the box');
    await lab.tap('Undo');
    expect([for (final b in lab.desk.finished) b.name], unorderedEquals(all));
    await lab.close();
  });

  testWidgets('cleans up what was squashed or rebased, too', (t) async {
    final lab = await Lab.open(t);
    final other = '${lab.desk.path}-main';
    await lab.git(['worktree', 'add', '-q', other, 'main']);
    Future<void> there(List<String> args) => lab.git(['-C', other, ...args]);
    await there(['switch', '-q', '-c', 'as-one']);
    for (final n in ['1', '2']) {
      await t.runAsync(() => File('$other/part$n.txt').writeAsString('$n\n'));
      await there(['add', '.']);
      await there(['commit', '-q', '-m', 'Part $n']);
    }
    await there(['switch', '-q', 'main']);
    await there(['merge', '-q', '--squash', 'as-one']);
    await there(['commit', '-q', '-m', 'Both parts (#7)']);
    await lab.git(['worktree', 'remove', '--force', other]);
    final old = [for (final b in lab.desk.finished) b.name];
    await lab.refresh();
    await lab.until(() => lab.desk.finished.length > old.length, 'it to be recognised');
    final all = [for (final b in lab.desk.finished) b.name];
    expect(all, unorderedEquals([...old, 'as-one']));
    await hold(t, LogicalKeyboardKey.keyB);
    await lab.rest();
    await lab.tap('Clean up ${all.length} merged');
    expect(find.textContaining('as-one came in as other commits, squashed into one or rebased.'), findsOneWidget);
    await lab.shot('clean-up-squashed');
    await lab.tap(find.text('Clean up').last);
    expect(branch(lab, 'as-one'), null);
    await lab.tap('Undo');
    await lab.until(() => branch(lab, 'as-one') != null, 'it to come back');
    await lab.close();
  });

  testWidgets('pulls and pushes a branch you are not on', (t) async {
    final lab = await Lab.open(t);
    // main is one behind, and offline-tables one ahead
    await lab.git(['push', '--quiet', '-u', 'origin', 'main', 'offline-tables']);
    await lab.git(['branch', '-f', 'main', 'main~1']);
    await lab.git(['branch', '-f', 'keep', 'offline-tables']);
    await lab.git(['push', '--quiet', '--force', 'origin', 'offline-tables~1:offline-tables']);
    await lab.refresh();
    expect(find.text('1 to pull'), findsOneWidget);
    await lab.shot('others');
    await lab.tap(lab.branch('main'));
    await lab.shot('others-menu');
    await lab.tap('Pull main');
    await lab.until(() => lab.shell.message?.text == 'Pulled main from origin/main', 'the pull');
    await lab.rest();
    expect((branch(lab, 'main')!.behind, await lab.git(['branch', '--show-current'])), (0, 'storm-alerts'));
    expect(lab.desk.changes, hasLength(4), reason: 'your files stay as they are');
    await lab.tap('Undo');
    expect(branch(lab, 'main')!.behind, 1);
    await lab.tap(lab.branch('offline-tables'));
    await lab.tap('Push offline-tables');
    await lab.until(() => lab.shell.message?.text == 'Pushed offline-tables to origin/offline-tables', 'the push');
    await lab.rest();
    expect(await server(lab, ['rev-parse', 'offline-tables']), await lab.git(['rev-parse', 'offline-tables']));
    await lab.close();
  });

  testWidgets('rebases, stashing first, and takes it back', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['checkout', '--quiet', '--', '.']);
    await lab.refresh();
    final old = await lab.git(['rev-parse', 'HEAD']);
    await lab.write('README.md', 'Something else\n');
    await lab.refresh();
    await lab.tap(lab.branch('offline-tables'));
    await lab.tap('Rebase storm-alerts onto offline-tables');
    await lab.tap('Stash and rebase');
    expect(await lab.git(['merge-base', 'HEAD', 'offline-tables']), await lab.git(['rev-parse', 'offline-tables']));
    expect(await lab.git(['branch', '--show-current']), 'storm-alerts');
    expect(lab.desk.rewritten, true);
    expect(find.text('Force push'), findsOneWidget);
    await lab.shot('rebased');
    await lab.tap('Undo');
    expect(await lab.git(['rev-parse', 'HEAD']), old);
    expect(find.text('Push 1'), findsOneWidget);
    await lab.close();
  });

  testWidgets('decides about a rebase on the merge screen, and takes it back', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '-u']);
    await lab.git(['checkout', '--quiet', 'offline-tables']);
    await lab.write('README.md', 'Theirs\n');
    await lab.git(['commit', '--quiet', '-am', 'Their readme']);
    await lab.git(['checkout', '--quiet', 'storm-alerts']);
    await lab.write('README.md', 'Mine\n');
    await lab.git(['commit', '--quiet', '-am', 'My readme']);
    await lab.refresh();
    final old = await lab.git(['rev-parse', 'HEAD']);
    await lab.tap(lab.branch('offline-tables'));
    await lab.tap('Rebase storm-alerts onto offline-tables');
    expect(lab.shell.screen, Screen.merge);
    await lab.shot('rebase-clash');
    var rounds = 0;
    while (lab.desk.merging && rounds++ < 5) {
      for (final d in lab.desk.decisions) {
        d.side = Side.theirs;
      }
      await t.runAsync(lab.desk.finish);
      await lab.rest();
    }
    expect((lab.desk.merging, await lab.git(['branch', '--show-current'])), (false, 'storm-alerts'));
    expect(await lab.git(['show', 'HEAD:README.md']), 'Mine');
    expect(lab.desk.rewritten, true);
    await lab.shot('rebase-decided');
    await lab.tap('Undo');
    expect(await lab.git(['rev-parse', 'HEAD']), old);
    await lab.close();
  });

  testWidgets('hides branches, and shows them again', (t) async {
    final lab = await Lab.open(t);
    final all = lab.desk.count, tip = branch(lab, 'offline-tables')!.id;
    await lab.tap(lab.branch('offline-tables'));
    await lab.tap('Hide offline-tables');
    expect(lab.shell.message?.text, 'Hid offline-tables');
    expect(lab.branch('offline-tables'), findsNothing);
    expect((lab.desk.rowOf(tip), lab.desk.count < all), (null, true));
    expect(await lab.git(['rev-parse', 'offline-tables']), tip, reason: 'the branch itself stays as it is');
    await lab.shot('hidden');
    await lab.tap('Undo');
    expect(lab.branch('offline-tables'), findsOneWidget);
    expect(lab.desk.count, all);

    // in the list, where the window stays open
    await hold(t, LogicalKeyboardKey.keyB);
    await lab.rest();
    expect(find.bySemanticsLabel(RegExp('^Hide (main|storm-alerts) from')), findsNothing);
    await lab.tap(find.bySemanticsLabel('Hide offline-tables from the river'));
    expect(branch(lab, 'offline-tables')!.away, true);
    expect(find.text('Which branch?'), findsOneWidget);
    await lab.shot('hidden-list');
    await t.tap(find.bySemanticsLabel('What to do with offline-tables'));
    await lab.rest();
    expect(find.text('Stop hiding offline-tables'), findsOneWidget);
    await lab.shot('hidden-menu');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await lab.tap('Show 1 hidden');
    expect((branch(lab, 'offline-tables')!.away, lab.desk.count), (false, all));
    await lab.close();
  });

  testWidgets('hides all others, and going to a hidden branch shows it for good', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '-u']);
    for (final name in ['one', 'two']) {
      await lab.git(['branch', name, 'offline-tables']);
    }
    await lab.refresh();
    await lab.tap(lab.branch('main'));
    expect(find.text('Leaves only main and storm-alerts'), findsOneWidget);
    await lab.tap('Hide all others');
    expect([
      for (final b in lab.desk.state.branches)
        if (!b.away) b.name,
    ], unorderedEquals(['main', 'storm-alerts']));
    final n = lab.desk.away.length;
    expect(find.text('$n hidden'), findsOneWidget);
    await lab.shot('hidden-others');
    // a filter of the list finds them all the same
    await lab.tap('$n hidden');
    await t.enterText(find.byType(EditableText).last, 'two');
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    expect(await lab.git(['branch', '--show-current']), 'two');
    unawaited(lab.desk.switchTo(branch(lab, 'main')!));
    await lab.rest();
    expect((branch(lab, 'two')!.away, branch(lab, 'one')!.away), (false, true));
    await hold(t, LogicalKeyboardKey.keyK);
    await lab.rest();
    await t.enterText(find.byType(EditableText).last, 'hidden');
    await lab.rest();
    await lab.tap('Show ${plural(n - 1, 'hidden branch')}');
    expect(lab.desk.away, isEmpty);
    await lab.close();
  });

  testWidgets('what you are looking at stays where it is when rows above it go', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '-u']);
    await lab.git(['switch', '--quiet', '-c', 'busy', 'main']);
    for (var i = 0; i < 30; i++) {
      await lab.git(['commit', '--quiet', '--allow-empty', '-m', 'Busy $i']);
    }
    await lab.git(['switch', '--quiet', 'storm-alerts']);
    await lab.refresh();
    final list = find.byType(Scrollable).evaluate().map((e) => (e as StatefulElement).state as ScrollableState).firstWhere((s) => s.position.maxScrollExtent > 1000);
    // the last of the busy ones is the topmost row on screen
    list.position.jumpTo(20 + 29 * rowHeight);
    await lab.rest();
    final id = lab.desk.row(33).id, before = 33 * rowHeight - list.position.pixels;
    unawaited(lab.desk.hideBranches([branch(lab, 'busy')!]));
    await lab.rest();
    final now = lab.desk.rowOf(id)!;
    expect(now, lessThan(5));
    expect(list.position.pixels, closeTo(max(0, now * rowHeight - before), 1));
    await lab.close();
  });
}
