import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/screens/commit_sheet.dart';

import 'lab.dart';

/// Two branches, tags or commits next to each other.
void main() {
  setUpAll(wake);

  /// Waits until the lines of a file are there.
  Future<void> read(Lab lab) async {
    await lab.until(() => find.byType(DiffLines).evaluate().length > 1 || find.textContaining('same in both').evaluate().isNotEmpty, 'the comparison');
    await lab.rest();
  }

  Future<void> choose(Lab lab, String words) async {
    await lab.t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await lab.t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await lab.t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    await lab.t.enterText(find.byType(EditableText).last, words);
    await lab.rest();
    await lab.t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
  }

  testWidgets('compares two branches both ways', (t) async {
    final lab = await Lab.open(t);
    await lab.tap(lab.branch('offline-tables'));
    await lab.tap('Compare with storm-alerts');
    await read(lab);
    expect(find.text('What offline-tables has that storm-alerts lacks'), findsOneWidget);
    final theirs = await lab.git(['rev-list', '--count', 'storm-alerts..offline-tables']), ours = await lab.git(['rev-list', '--count', 'offline-tables..storm-alerts']);
    expect(find.textContaining('$theirs commits. $ours commits that only storm-alerts has aren\'t counted here.'), findsOneWidget);
    expect(find.text('Only in offline-tables, $theirs commits'), findsOneWidget);
    expect(find.textContaining('Only in storm-alerts'), findsNothing);
    await lab.shot('compare');

    await lab.tap('Every difference');
    await read(lab);
    expect(find.text('Everything that differs between storm-alerts and offline-tables'), findsOneWidget);
    expect(find.text('Only in storm-alerts, $ours commits'), findsOneWidget);
    await lab.shot('compare-every');
    await lab.tap('What\'s new');
    await read(lab);

    await lab.tap('Swap');
    await read(lab);
    expect(find.text('What storm-alerts has that offline-tables lacks'), findsOneWidget);

    // a commit in the list leads to the river
    final title = await lab.git(['log', '-1', '--skip=1', '--format=%s', 'storm-alerts']);
    await lab.tap(find.text(title).last);
    expect(find.text('Swap'), findsNothing);
    expect(lab.desk.selected, await lab.git(['rev-parse', 'storm-alerts~1']));
    await lab.close();
  });

  testWidgets('asks what to compare with, and changes either side', (t) async {
    final lab = await Lab.open(t);
    await choose(lab, 'compare storm something');
    expect(find.text('Compare storm-alerts with which branch, tag or commit?'), findsOneWidget);
    await lab.shot('compare-pick');
    await t.enterText(find.byType(EditableText).last, 'v2.4');
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await read(lab);
    // the tag is older, so what is new since then is shown
    expect(find.text('What storm-alerts has that v2.4 lacks'), findsOneWidget);
    expect(find.text('Every difference'), findsNothing, reason: 'it would be the same');

    // another side, and Escape goes back without a change
    await lab.tap(find.text('v2.4').last);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await read(lab);
    expect(find.text('What storm-alerts has that v2.4 lacks'), findsOneWidget);
    await lab.tap(find.text('v2.4').last);
    await t.enterText(find.byType(EditableText).last, 'moon phase being');
    await lab.until(() => find.text('Fix the moon phase being a day late').evaluate().length > 1, 'the commit');
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await read(lab);
    final moon = (await lab.git(['rev-parse', 'moon-phase-fix'])).substring(0, 7);
    expect(find.text('What storm-alerts has that $moon lacks'), findsOneWidget);

    // the same commit twice
    await lab.tap(find.text(moon).last);
    await t.enterText(find.byType(EditableText).last, await lab.git(['rev-parse', 'HEAD']));
    await lab.until(() => find.textContaining('min ago').evaluate().length > 2, 'the commit');
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await read(lab);
    expect(find.text('These are the same commit.'), findsOneWidget);
    expect(find.text('All files are the same in both.'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    expect(find.text('These are the same commit.'), findsNothing);
    await lab.close();
  });

  testWidgets('compares two commits that were clicked, and a commit with where you are', (t) async {
    final lab = await Lab.open(t);
    lab.desk.select(lab.desk.row(1).id);
    await lab.rest();
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await lab.tap('Fix the moon phase being a day late');
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await read(lab);
    String short(String id) => id.substring(0, 7);
    final moon = await lab.git(['rev-parse', 'moon-phase-fix']);
    expect(find.text('What ${short(lab.desk.row(1).id)} has that ${short(moon)} lacks'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();

    await lab.tap('Read gusts from the pier sensor');
    await lab.tap(find.widgetWithText(PaperButton, 'Compare'));
    await read(lab);
    expect(find.text('What storm-alerts has that ${short(lab.desk.selected!)} lacks'), findsOneWidget);
    expect(find.textContaining('1 commit.'), findsOneWidget);
    await lab.close();
  });

  testWidgets('fits a small window, also side by side and without a common past', (t) async {
    final lab = await Lab.open(t, size: const Size(900, 600));
    await lab.git(['stash', '-u', '-q']);
    await lab.git(['checkout', '-q', '--orphan', 'a-branch-with-quite-a-long-name-that-goes-on-and-on-for-a-while']);
    await lab.write('src/alerts/schedule.ts', 'export const nothing = 1;\n');
    await lab.git(['add', '-A']);
    await lab.git(['commit', '-q', '-m', 'Start over']);
    await lab.git(['switch', '-q', 'storm-alerts']);
    await lab.refresh();
    lab.shell.showDiffs(sideBySide: true);
    final other = lab.desk.state.branches.firstWhere((b) => b.name.startsWith('a-branch'));
    lab.shell.compare!(lab.desk.hereVersion, Version.branch(other));
    await lab.rest();
    await lab.until(() => find.textContaining('no commits in common').evaluate().isNotEmpty, 'the comparison');
    await lab.rest();
    expect(find.text('Swap'), findsOneWidget);
    await lab.shot('compare-small');
    // what differs is further down
    await t.drag(find.byType(CustomScrollView).last, const Offset(0, -500));
    await lab.rest();
    await lab.shot('compare-small-down');
    await lab.close();
  });
}
