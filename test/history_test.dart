import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/settings.dart';
import 'package:merganser/model/shell.dart';
import 'package:merganser/screens/commit_sheet.dart';
import 'package:merganser/screens/header.dart';
import 'package:merganser/screens/history.dart';

import 'lab.dart';

/// What you can do on the History screen, clicked through on a sample repository.
void main() {
  setUpAll(wake);

  testWidgets('switches branches and back', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '--include-untracked']);
    await lab.tap(lab.branch('main'));
    await lab.tap('Switch to main');
    expect(await lab.git(['branch', '--show-current']), 'main');
    expect(find.text('Now on main'), findsOneWidget);
    await lab.tap('Undo');
    expect(await lab.git(['branch', '--show-current']), 'storm-alerts');
    expect(lab.shell.message, null);
    await lab.close();
  });

  testWidgets('offers to stash what is in the way of a switch', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['commit', '--quiet', '-am', 'wip']);
    await lab.write('src/units.ts', 'mine\n');
    await lab.refresh();
    await lab.tap(lab.branch('main'));
    await lab.tap('Switch to main');
    expect(await lab.git(['branch', '--show-current']), 'storm-alerts');
    await lab.shot('say-in-the-way');
    await lab.tap('Stash and switch');
    expect(await lab.git(['branch', '--show-current']), 'main');
    expect(await lab.git(['stash', 'list']), contains('stash@{0}'));
    await lab.tap('Undo');
    expect(await lab.git(['branch', '--show-current']), 'storm-alerts');
    expect(lab.read('src/units.ts'), 'mine\n');
    await lab.close();
  });

  testWidgets('merges a branch that fits, and takes it back', (t) async {
    final lab = await Lab.open(t);
    final before = await lab.git(['rev-parse', 'HEAD']);
    await lab.tap(lab.branch('offline-tables'));
    await lab.tap('Merge into storm-alerts');
    expect(find.text('Merged offline-tables into storm-alerts'), findsOneWidget);
    expect((await lab.git(['rev-list', '--parents', '-1', 'HEAD'])).split(' ').length, 3);
    expect(lab.desk.selectedRow, 0);
    await lab.shot('merged');
    await lab.tap('Undo');
    expect(await lab.git(['rev-parse', 'HEAD']), before);
    await lab.tap(lab.branch('moon-phase-fix'));
    await lab.shot('menu');
    await lab.close();
  });

  testWidgets('cherry-picks and reverts the selected commit', (t) async {
    final lab = await Lab.open(t);
    await lab.tap(find.textContaining('Fix the moon phase').first);
    await lab.tap('Cherry-pick onto storm-alerts');
    expect(await lab.git(['log', '-1', '--format=%s']), 'Fix the moon phase being a day late');
    expect(find.text('Cherry-picked onto storm-alerts'), findsOneWidget);
    await lab.tap('Revert');
    expect(await lab.git(['log', '-1', '--format=%s']), startsWith('Revert "Fix the moon phase'));
    await lab.close();
  });

  testWidgets('copies the hash', (t) async {
    final lab = await Lab.open(t);
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    await lab.more('Copy hash');
    expect(copied, await lab.git(['rev-parse', 'HEAD']));
    await lab.close();
  });

  testWidgets('filters commits and goes from one to the next', (t) async {
    final lab = await Lab.open(t);
    await t.enterText(find.descendant(of: find.byType(FilterField), matching: find.byType(EditableText)), 'moon');
    await lab.rest();
    expect(find.text('3 found'), findsOneWidget);
    await lab.shot('filter');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await lab.rest();
    expect(lab.desk.info!.title, 'Merge moon-phase-fix');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await lab.rest();
    expect(lab.desk.info!.title, 'Fix the moon phase being a day late');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    expect(lab.desk.hits, null);
    expect(find.text('3 found'), findsNothing);
    await lab.close();
  });

  testWidgets('goes to a match that is out of sight, and leaves the list alone after that', (t) async {
    final lab = await Lab.open(t);
    final last = find.text('Start with the tides of one harbour'), field = find.descendant(of: find.byType(FilterField), matching: find.byType(EditableText));
    expect(last.hitTestable(), findsNothing);
    await t.enterText(field, 'tides of one');
    await lab.rest();
    expect(last.hitTestable(), findsOneWidget);
    await t.drag(find.byType(RiverList), const Offset(0, 900), kind: PointerDeviceKind.trackpad);
    await lab.refresh();
    await t.enterText(field, 'moon');
    await lab.rest();
    expect(find.text('Merge moon-phase-fix').hitTestable(), findsOneWidget);
    await lab.close();
  });

  testWidgets('pulls first when a push comes too late', (t) async {
    final lab = await Lab.open(t);
    final other = '${lab.folder.path}/other';
    await lab.git(['clone', '--quiet', '-b', 'storm-alerts', '${lab.folder.path}/work/tidewatch-server.git', other], at: lab.folder.path);
    await lab.write('new.txt', 'hello\n', at: other);
    await lab.git(['add', '.'], at: other);
    await lab.git(['-c', 'user.name=Mara', '-c', 'user.email=m@example.com', 'commit', '--quiet', '-m', 'Say hello'], at: other);
    await lab.git(['push', '--quiet'], at: other);
    await lab.tap('Push 1');
    await lab.until(() => lab.shell.message?.trouble ?? false, 'the refusal');
    await lab.rest();
    await lab.shot('too-late');
    await lab.tap('Pull');
    await lab.until(() => lab.shell.message?.text.startsWith('Pulled') ?? false, 'the pull');
    await lab.rest();
    expect(lab.read('new.txt'), 'hello\n');
    await lab.tap('Push 2');
    await lab.until(() => lab.shell.message?.text.startsWith('Pushed') ?? false, 'the push');
    expect(await lab.git(['rev-parse', 'origin/storm-alerts']), await lab.git(['rev-parse', 'HEAD']));
    await lab.close();
  });

  testWidgets('publishes a new branch', (t) async {
    final lab = await Lab.open(t);
    await lab.tap('Branch from here');
    await t.enterText(find.byType(EditableText).last, 'gusts');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await lab.rest();
    await lab.tap('Publish');
    await lab.until(() => lab.shell.message?.text == 'Pushed to origin/gusts', 'the push');
    expect(await lab.git(['rev-parse', '--abbrev-ref', '@{upstream}']), 'origin/gusts');
    await lab.close();
  });

  testWidgets('shows long messages and many files a part at a time', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '--include-untracked']);
    for (var i = 0; i < 25; i++) {
      await lab.write('src/many/file-$i.ts', 'export const n = $i;\n');
    }
    await lab.write('src/many/file-0.ts', 'export const long = "${'wide ' * 80}";\n');
    await lab.git(['add', '.']);
    await lab.git([
      'commit',
      '--quiet',
      '-m',
      'Many files',
      '-m',
      [for (var i = 0; i < 20; i++) 'Reason $i for doing this, which takes a few words to explain.'].join('\n'),
    ]);
    await lab.refresh();
    await lab.tap(find.text('Many files').first);
    await lab.shot('many-files');
    await lab.tap('Show all of it');
    expect(find.text('Show less'), findsOneWidget);
    await lab.tap('Show less');
    // sideways, with the wheel and with the bar
    final line = find.textContaining('export const long', findRichText: true).first, at = t.getTopLeft(line).dx;
    final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(t.getCenter(find.byType(CommitSheet)));
    await t.sendEventToBinding(mouse.scroll(const Offset(120, 0)));
    await lab.rest();
    expect(t.getTopLeft(line).dx, at - 120);
    await lab.tap('All 25 files');
    await lab.shot('all-files');
    // in their folders, and back
    await lab.tap('Folders');
    expect(lab.shell.settings.rows, FileRows.folders);
    expect(find.text('25 files'), findsOneWidget);
    await lab.shot('all-files-folders');
    await lab.tap('25 files');
    expect(find.byType(FileLine), findsNothing);
    await lab.tap('Back to the lines');
    await lab.tap('All 25 files');
    expect(find.byType(FileLine), findsNothing, reason: 'it is still folded');
    await t.tapAt(t.getCenter(find.text('25 files')), buttons: kSecondaryButton);
    await lab.rest();
    await lab.tap('Unfold all folders');
    expect(find.byType(FileLine), findsWidgets);
    await lab.tap('One list');
    expect(lab.shell.settings.rows, FileRows.roomy);
    await lab.tap(find.textContaining('file-5.ts', findRichText: true).last);
    expect(lab.desk.diff!.path, 'src/many/file-5.ts');
    expect(t.getTopLeft(find.textContaining('export const n', findRichText: true).first).dx, at, reason: 'a new file starts at the left');
    await lab.close();
  });

  testWidgets('explains itself under the mouse', (t) async {
    final lab = await Lab.open(t);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(t.getCenter(find.text('Push 1')));
    await t.pump(const Duration(milliseconds: 100));
    await t.pump(const Duration(milliseconds: 700));
    await t.pump();
    expect(find.text('origin/storm-alerts'), findsNWidgets(2), reason: 'one is on a commit');
    await lab.shot('tip');
    await mouse.moveTo(t.getCenter(find.textContaining('Show harbour depth').first));
    await lab.rest();
    expect(find.text('origin/storm-alerts'), findsOneWidget);
    await lab.shot('hover');
    await mouse.removePointer();
    await lab.close();
  });

  testWidgets('looks again when the window comes back', (t) async {
    final lab = await Lab.open(t);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await lab.git(['commit', '--quiet', '-am', 'From the terminal']);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await lab.until(() => lab.desk.row(0).summary == 'From the terminal', 'the commit');
    await lab.close();
  });

  testWidgets('moves while things change', (t) async {
    final lab = await Lab.open(t, still: false);
    await lab.git(['stash', '--include-untracked']);
    await lab.git(['commit', '--quiet', '--allow-empty', '-m', 'One more']);
    lab.desk.refresh();
    await lab.until(() => lab.desk.row(0).summary == 'One more', 'the commit');
    await t.pump(const Duration(milliseconds: 200));
    await lab.shot('growing');
    await lab.rest();
    await lab.tap(lab.branch('offline-tables'));
    await t.tap(find.text('Switch to offline-tables'));
    await lab.until(() => lab.desk.state.branch == 'offline-tables', 'the switch');
    await t.pump(const Duration(milliseconds: 350));
    await lab.shot('swimming');
    await lab.rest();
    // far away, and back
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    await t.enterText(find.byType(EditableText).last, 'tides of one');
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    expect(find.text('Start with the tides of one harbour').hitTestable(), findsWidgets);
    await lab.tap(find.bySemanticsLabel('tidewatch, all repositories'));
    await lab.tap('Back to tidewatch');
    expect(lab.shell.screen, Screen.history);
    await lab.close();
  });

  testWidgets('walks through the commits with the arrow keys', (t) async {
    final lab = await Lab.open(t);
    await lab.tap(find.textContaining('Show harbour depth').first);
    for (var i = 0; i < 3; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    }
    await lab.rest();
    expect(lab.desk.selectedRow, 4);
    expect(lab.desk.info!.title, 'Merge moon-phase-fix');
    await t.sendKeyEvent(LogicalKeyboardKey.end);
    await lab.rest();
    expect(lab.desk.selectedRow, lab.desk.count - 1);
    expect(find.text('The first commit'), findsOneWidget);
    await lab.shot('bottom');
    await lab.close();
  });

  testWidgets('starts and deletes branches', (t) async {
    final lab = await Lab.open(t);
    await lab.tap('Branch from here');
    await lab.shot('new-branch');
    await lab.tap('Start the branch');
    expect(find.text('Write a name first.'), findsOneWidget);
    await t.enterText(find.byType(EditableText).last, 'gust colours');
    await lab.tap('Start the branch');
    expect(await lab.git(['branch', '--show-current']), 'gust-colours');
    await lab.tap(lab.branch('storm-alerts'));
    await lab.tap('Switch to storm-alerts');
    await lab.tap(lab.branch('gust-colours'));
    await lab.tap('Delete gust-colours');
    expect(await lab.git(['branch', '--list', 'gust-colours']), '');
    await lab.tap('Undo');
    expect(await lab.git(['branch', '--list', 'gust-colours']), contains('gust-colours'));
    await lab.close();
  });

  testWidgets('pushes, fetches and pulls', (t) async {
    final lab = await Lab.open(t);
    await lab.tap('Push 1');
    await lab.until(() => lab.shell.message != null, 'the push');
    expect(find.text('Pushed to origin/storm-alerts'), findsOneWidget);
    expect(await lab.git(['rev-parse', 'origin/storm-alerts']), await lab.git(['rev-parse', 'HEAD']));
    await lab.tap('Fetch');
    await lab.until(() => lab.shell.message?.text.startsWith('Nothing') ?? false, 'the fetch');
    // someone else pushes
    final other = '${lab.folder.path}/other';
    await lab.git(['clone', '--quiet', '-b', 'storm-alerts', '${lab.folder.path}/work/tidewatch-server.git', other], at: lab.folder.path);
    await lab.write('new.txt', 'hello\n', at: other);
    await lab.git(['add', '.'], at: other);
    await lab.git(['-c', 'user.name=Mara', '-c', 'user.email=m@example.com', 'commit', '--quiet', '-m', 'Say hello'], at: other);
    await lab.git(['push', '--quiet'], at: other);
    await lab.tap('Fetch');
    await lab.until(() => lab.desk.behind == 1, 'the news');
    await lab.shot('behind');
    await lab.tap('Pull 1');
    await lab.until(() => lab.desk.behind == 0, 'the pull');
    expect(lab.read('new.txt'), 'hello\n');
    await lab.close();
  });

  testWidgets('replaces an amended commit on the server, after asking', (t) async {
    final lab = await Lab.open(t);
    Future<String> there() => lab.git(['ls-remote', 'origin', 'refs/heads/storm-alerts']);
    await lab.tap('Push 1');
    await lab.until(() => lab.shell.message?.text.startsWith('Pushed') ?? false, 'the push');
    final before = await there();
    await lab.tap('Amend');
    expect(find.textContaining('origin/storm-alerts has this commit already'), findsOneWidget);
    await lab.shot('amend-pushed');
    await lab.tap('Untick all');
    await t.enterText(find.byType(EditableText).last, 'Warn crews in time');
    await lab.rest();
    await lab.tap('Amend the message');
    expect(find.text('Amended. origin/storm-alerts still has the old version'), findsOneWidget);
    await lab.shot('amended');
    // the app compares with the server before it asks
    Future<void> asked() => lab.until(() => find.text('Replace origin/storm-alerts?').evaluate().isNotEmpty, 'the question');
    await lab.tap('Force push');
    await asked();
    await lab.rest();
    expect(find.textContaining('"Warn crews 40 minutes before the tide turns"'), findsWidgets);
    await lab.shot('force-push');
    await lab.tap('Cancel');
    expect(await there(), before);
    await lab.tap('Force push');
    await asked();
    await lab.rest();
    await lab.tap(find.text('Force push').last);
    await lab.until(() => lab.shell.message?.text == 'Replaced origin/storm-alerts with yours', 'the push');
    expect(await there(), startsWith(await lab.git(['rev-parse', 'HEAD'])));
    expect(find.text('Fetch'), findsOneWidget);
    await lab.close();
  });

  testWidgets('reads far away commits once they are on screen', (t) async {
    final lab = await Lab.open(t);
    await t.runAsync(() => Process.run('sh', ['-c', 'for i in \$(seq 400); do git commit --quiet --allow-empty -m "Far \$i"; done'], workingDirectory: lab.repo));
    await lab.refresh();
    await lab.until(() => lab.desk.count > 400, 'the commits');
    final far = lab.desk.rowOf(await lab.git(['rev-parse', 'HEAD~300']))!;
    expect(lab.desk.row(far).known, false);
    expect(lab.desk.row(far).parents, 1);
    await lab.until(() => lab.desk.row(far).known, 'the text');
    expect(lab.desk.row(far).summary, 'Far 100');
    await lab.close();
  });

  testWidgets('finds things to do and commits', (t) async {
    final lab = await Lab.open(t);
    await lab.tap('Find');
    expect(find.text('Commit 4 changed files'), findsOneWidget);
    await lab.shot('find');
    await lab.git(['stash', '--include-untracked']);
    await t.enterText(find.byType(EditableText).last, 'sqlite');
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    expect(lab.desk.info!.title, 'Keep tide tables in SQLite');
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    await t.enterText(find.byType(EditableText).last, 'switch offline');
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    expect(await lab.git(['branch', '--show-current']), 'offline-tables');
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    await t.enterText(find.byType(EditableText).last, 'zzz');
    await lab.rest();
    expect(find.text('Nothing matches that.'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    expect(find.text('Nothing matches that.'), findsNothing);
    expect(lab.shell.screen, Screen.history);
    await lab.close();
  });

  testWidgets('shows the few things you do most, and the rest under More', (t) async {
    final lab = await Lab.open(t);
    List<String> buttons() => [for (final b in t.widgetList<PaperButton>(find.byType(PaperButton))) b.text];
    const usual = ['Branch from here', 'More'];
    expect(buttons(), containsAllInOrder(['Revert', 'Amend', ...usual]));
    expect(find.text('Split'), findsNothing);
    expect(t.getTopLeft(find.text('More')).dy, t.getTopLeft(find.text('Revert')).dy, reason: 'one line is enough');
    await lab.tap('More');
    for (final what in ['Browse files', 'Split', 'Clean up', 'Compare', 'Tag it', 'Copy hash', 'Save as a patch']) {
      expect(find.text(what), findsOneWidget);
    }
    await lab.shot('commit-more');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    // a commit of another branch
    await lab.tap('Fit 30 days of tables on the phone');
    expect(buttons(), containsAllInOrder(['Cherry-pick onto storm-alerts', ...usual]));
    expect(buttons(), isNot(contains('Amend')));
    await lab.close();
  });
}
