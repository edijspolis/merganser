import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/engine/api/types.dart';
import 'package:merganser/model/shell.dart';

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
}
