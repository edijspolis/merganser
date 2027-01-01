import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/screens/keys.dart';

import 'lab.dart';

/// The menu of a commit in the list, and the keys that need no button.
void main() {
  setUpAll(wake);

  Finder row(String title) => find.bySemanticsLabel(RegExp('^${RegExp.escape(title)}, '));

  Future<void> menu(Lab lab, String title) async {
    await lab.t.tap(row(title).first, buttons: kSecondaryButton);
    await lab.rest();
  }

  Future<void> press(Lab lab, LogicalKeyboardKey key, {bool ctrl = true, bool shift = true}) async {
    if (ctrl) await lab.t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await lab.t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await lab.t.sendKeyEvent(key);
    if (shift) await lab.t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    if (ctrl) await lab.t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
  }

  Future<void> escape(Lab lab) async {
    await lab.t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
  }

  const other = 'Fix the moon phase being a day late';

  testWidgets('a right click cherry-picks and reverts without opening the commit', (t) async {
    final lab = await Lab.open(t);
    final open = lab.desk.selected;
    await menu(lab, other);
    await lab.shot('commit-menu-other');
    expect(find.text('Revert'), findsOneWidget, reason: 'only the button of the open commit');
    expect(lab.desk.selected, open);
    await lab.tap('Cherry-pick onto storm-alerts');
    expect(await lab.git(['log', '-1', '--format=%s']), other);

    // not the open one, but the one below it
    final below = lab.desk.state.loose[1], title = lab.desk.row(lab.desk.rowOf(below)!).summary;
    await menu(lab, title);
    await lab.shot('commit-menu-own');
    for (final what in ['Split', 'Clean up', 'Tag it', 'Move storm-alerts here', 'Browse files', 'Compare with storm-alerts', 'Compare with the selected one', 'Copy hash']) {
      expect(find.text(what), findsOneWidget, reason: what);
    }
    await lab.tap(find.text('Revert').last);
    expect(await lab.git(['log', '-1', '--format=%s']), 'Revert "$title"');
    await lab.close();
  });

  testWidgets('the menu splits, moves and branches from the commit it is about', (t) async {
    final lab = await Lab.open(t);
    final open = lab.desk.selected;
    await menu(lab, other);
    await lab.tap('Move storm-alerts here');
    expect(find.text('Move storm-alerts here?'), findsOneWidget);
    expect(find.textContaining('"$other" becomes its newest commit.'), findsOneWidget);
    await escape(lab);
    await menu(lab, other);
    await lab.tap(find.text('Branch from here').last);
    expect(find.textContaining('It starts at "$other"'), findsOneWidget);
    await escape(lab);
    expect(lab.desk.selected, open);
    // something else is open while an own commit is split
    await lab.tap(row(other).first);
    final own = lab.desk.row(lab.desk.rowOf(lab.desk.state.loose.first)!).summary;
    await menu(lab, own);
    await lab.tap('Split');
    expect(find.text('Split a commit').evaluate().isNotEmpty || find.bySemanticsLabel('Split a commit').evaluate().isNotEmpty, isTrue);
    await escape(lab);
    await lab.close();
  });

  testWidgets('the menu is about all picked commits when it is opened on one of them', (t) async {
    final lab = await Lab.open(t);
    await lab.tap(row(lab.desk.row(0).summary).first);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await lab.rest();
    expect(lab.desk.pickedRows.length, 2);
    await menu(lab, lab.desk.row(1).summary);
    await lab.shot('commit-menu-several');
    expect(find.text('Compare them'), findsNWidgets(2));
    expect(find.text('Amend'), findsNothing);
    await lab.tap('Leave this one out');
    expect(lab.desk.several, isFalse);
    await lab.close();
  });

  testWidgets('offers nothing that changes the branch during a merge', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '-u', '-q']);
    await lab.git(['switch', '-q', '-c', 'one']);
    await lab.write('same.txt', 'one\n');
    await lab.git(['add', '.']);
    await lab.git(['commit', '-q', '-m', 'One']);
    await lab.git(['switch', '-q', '-c', 'two', 'HEAD~1']);
    await lab.write('same.txt', 'two\n');
    await lab.git(['add', '.']);
    await lab.git(['commit', '-q', '-m', 'Two']);
    await t.runAsync(() => Process.run('git', ['merge', '-q', 'one'], workingDirectory: lab.repo));
    await lab.refresh();
    expect(lab.desk.merging, isTrue);
    lab.shell.goTo(Place.history);
    await lab.rest();
    await menu(lab, 'One');
    for (final what in ['Cherry-pick onto two', 'Move two here', 'Clean up']) {
      expect(
        find.descendant(of: find.byType(CustomSingleChildLayout), matching: find.text(what)),
        findsNothing,
        reason: what,
      );
    }
    expect(find.text('Browse files'), findsOneWidget);
    await lab.close();
  });

  testWidgets('opens the menu with the keyboard, and fits a small window', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560));
    await lab.tap(row(lab.desk.row(0).summary).first);
    await escape(lab);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await lab.rest();
    await press(lab, LogicalKeyboardKey.f10, ctrl: false);
    await lab.shot('commit-menu-small');
    expect(find.text('Browse files'), findsOneWidget);
    await escape(lab);
    expect(find.text('Browse files'), findsNothing);
    await lab.close();
  });

  testWidgets('pushes, pulls and fetches with keys', (t) async {
    final lab = await Lab.open(t);
    expect(lab.desk.ahead, greaterThan(0));
    final head = lab.desk.state.head;
    await press(lab, LogicalKeyboardKey.keyP);
    expect(find.textContaining('Pushed to'), findsOneWidget);
    expect(await lab.git(['rev-parse', '@{upstream}']), head);
    await press(lab, LogicalKeyboardKey.keyP);
    expect(lab.shell.message!.text, 'origin/storm-alerts has all commits of storm-alerts');
    await press(lab, LogicalKeyboardKey.keyL);
    expect(lab.shell.message!.text, startsWith('Nothing new on'));
    await press(lab, LogicalKeyboardKey.f5, ctrl: false);
    expect(lab.shell.message!.text, startsWith('Nothing new on'));

    // it asks before anything on the server is replaced
    await lab.git(['stash', '-u', '-q']);
    await lab.git(['commit', '-q', '--amend', '-m', 'Said better']);
    await lab.refresh();
    expect(lab.desk.rewritten, isTrue);
    await press(lab, LogicalKeyboardKey.keyL);
    expect(lab.shell.message!.action, 'Pull anyway');
    expect(await lab.git(['log', '-1', '--format=%s']), 'Said better');
    await press(lab, LogicalKeyboardKey.keyP);
    await lab.until(() => find.text('Replace origin/storm-alerts?').evaluate().isNotEmpty, 'the question');
    await lab.rest();
    expect(await lab.git(['rev-parse', '@{upstream}']), head);
    // nothing happens behind a dialog
    await press(lab, LogicalKeyboardKey.keyL);
    await escape(lab);
    expect(await lab.git(['log', '-1', '--format=%s']), 'Said better');

    await press(lab, LogicalKeyboardKey.keyB);
    expect(find.text('Name the new branch'), findsOneWidget);
    await escape(lab);

    // not where you can't see which repository it is
    lab.shell.showLibrary();
    await lab.rest();
    lab.shell.hush();
    await press(lab, LogicalKeyboardKey.keyP);
    await press(lab, LogicalKeyboardKey.keyB);
    expect((lab.shell.message, find.text('Name the new branch').evaluate().length), (null, 0));
    await lab.close();
  });

  testWidgets('says why there is nothing to push or pull', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '-u', '-q']);
    await lab.git(['switch', '-q', '--detach']);
    await lab.refresh();
    await press(lab, LogicalKeyboardKey.keyP);
    expect(lab.shell.message!.text, 'You\'re on no branch, so there is nothing to push');
    await press(lab, LogicalKeyboardKey.keyL);
    expect(lab.shell.message!.text, endsWith('so there is nothing to pull'));
    await lab.git(['remote', 'remove', 'origin']);
    await lab.refresh();
    await press(lab, LogicalKeyboardKey.f5, ctrl: false);
    expect(lab.shell.message!.action, 'Add a remote');
    await lab.close();
  });

  testWidgets('lists all keys', (t) async {
    final lab = await Lab.open(t);
    await press(lab, LogicalKeyboardKey.f1, ctrl: false, shift: false);
    expect(find.text('Ctrl+Shift+P'), findsOneWidget);
    await lab.shot('keys');
    await escape(lab);
    expect(find.text('Ctrl+Shift+P'), findsNothing);
    await press(lab, LogicalKeyboardKey.comma, shift: false);
    await lab.shot('settings-keys');
    await lab.tap('All keys');
    expect(find.text('Ctrl+Shift+P'), findsOneWidget);
    await lab.close();
  });

  test('the README has the same keys', () {
    final readme = File('README.md').readAsStringSync(), table = readme.substring(readme.indexOf('## Keys'), readme.indexOf('## Build it yourself'));
    for (final (key, _) in allKeys.values.expand((k) => k)) {
      expect(table, contains(key), reason: key);
    }
  });
}
