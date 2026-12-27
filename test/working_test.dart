import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/engine/api/library.dart';
import 'package:merganser/engine/api/types.dart';
import 'package:merganser/look/working.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/screens/branches.dart';

import 'lab.dart';

/// Signs that something is being worked on. Answers of the engine only arrive while the test lets them, so a plain pump
/// shows what a slow disk would.
void main() {
  setUpAll(wake);

  Future<void> wait(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 250));
    await t.pump(const Duration(milliseconds: 250));
  }

  /// Whether any line along an edge is flowing.
  bool flows(WidgetTester t) => t.widgetList<FlowLine>(find.byType(FlowLine)).any((l) => l.on);

  testWidgets('quick work shows nothing, slow work does, and it goes away', (t) async {
    final lab = await Lab.open(t);
    expect((flows(t), find.byType(Dots).evaluate().length), (false, 0));
    final b = lab.desk.state.branches.firstWhere((b) => b.name == 'main');
    unawaited(lab.desk.switchTo(b, stashFirst: true));
    await t.pump();
    expect(find.text('Switching to main'), findsNothing);
    await wait(t);
    expect(find.text('Switching to main'), findsOneWidget);
    await lab.shot('working-switch');
    await lab.until(() => lab.desk.busy == null, 'the switch');
    await lab.rest();
    expect(find.text('Switching to main'), findsNothing);
    expect((lab.desk.state.branch, flows(t), find.byType(Dots).evaluate().length), ('main', false, 0));
    await lab.close();
  });

  testWidgets('shows the branch before the rest is read', (t) async {
    final lab = await Lab.open(t);
    final seen = <String?>[];
    lab.desk.addListener(() {
      if (seen.lastOrNull != lab.desk.state.branch) seen.add(lab.desk.state.branch);
    });
    BranchInfo named(String name) => lab.desk.state.branches.firstWhere((b) => b.name == name);

    // one look is on its way already, and still tells about the old branch
    unawaited(lab.desk.refresh());
    unawaited(lab.desk.switchTo(named('main'), stashFirst: true));
    await lab.until(() => lab.desk.busy == null, 'the switch');
    final d = lab.desk;
    expect((d.settling, d.state.branch, d.state.head, d.selected), (true, 'main', named('main').id, named('main').id));
    expect((d.state.branches.first.name, d.changes, d.state.headRow), ('main', null, d.rowOf(named('main').id)));
    expect(lab.shell.message!.text, 'Now on main, your changes are stashed');
    // nothing old is said about the others
    expect(branchNote(named('offline-tables'), d), '');
    await wait(t);
    expect(flows(t), true);
    await lab.shot('working-arrived');

    // something else waits until it knows where it is
    unawaited(d.newBranch('next'));
    await t.pump();
    expect((d.busy, d.settling), ('Starting next', true));
    await lab.rest();
    expect((d.state.branch, d.changes!.length, flows(t)), ('next', 0, false));
    expect(branchNote(named('offline-tables'), d), endsWith('new'));
    expect(seen.skipWhile((b) => b == 'storm-alerts'), ['main', 'next']);

    // the guess is what the look then finds, also for a copy of a server's branch and on the way back
    String told() => [for (final b in d.state.branches) (b.name, b.remoteOnly, b.here, b.upstream, b.color, b.id)].join('\n');
    await lab.git(['push', '-q', 'origin', 'main:refs/heads/theirs']);
    await lab.git(['fetch', '-q']);
    await lab.refresh();
    for (final go in [() => d.switchTo(named('origin/theirs')), () async => lab.shell.message!.onAction!(), () => d.switchTo(named('storm-alerts'))]) {
      unawaited(go());
      await t.pump();
      await lab.until(() => d.busy == null, 'the switch');
      expect(d.settling, true);
      final guess = told(), at = (d.state.branch, d.state.head, d.state.headRow);
      await lab.rest();
      expect(guess, told());
      expect(at, (d.state.branch, d.state.head, d.state.headRow));
    }
    await lab.close();
  });

  testWidgets('filtering, and picking a commit and a file', (t) async {
    final lab = await Lab.open(t);
    await t.enterText(find.byType(EditableText).first, 'moon');
    await wait(t);
    expect((lab.desk.searching, find.byType(Dots).evaluate().length), (true, 1));
    await lab.shot('working-filter');
    // only the last one counts
    unawaited(lab.desk.search('moo'));
    unawaited(lab.desk.search('tables'));
    await lab.until(() => lab.desk.hitsFor == 'tables', 'the hits');
    await lab.rest();
    expect((lab.desk.searching, find.byType(Dots).evaluate().length, lab.shell.message), (false, 0, null));

    // holding a key down passes many commits
    for (var i = 0; i < lab.desk.count; i++) {
      lab.desk.select(lab.desk.row(i).id);
    }
    await wait(t);
    expect((lab.desk.readingCommit, flows(t)), (true, true));
    await lab.shot('working-commit');
    final last = lab.desk.row(lab.desk.count - 1).id;
    await lab.until(() => lab.desk.info?.id == last && !lab.desk.readingCommit, 'the last commit');
    await lab.rest();
    expect(flows(t), false);

    lab.desk.select(lab.desk.state.head!);
    await lab.until(() => lab.desk.diff?.path == 'src/alerts/schedule.ts' && !lab.desk.readingCommit, 'the newest commit');
    await t.pump();
    // the tab follows at once, the lines a little later
    await t.tap(find.text('schedule.test.ts'));
    await t.pump();
    expect((lab.desk.openingFile, lab.desk.diff!.path), ('test/schedule.test.ts', 'src/alerts/schedule.ts'));
    await lab.until(() => lab.desk.openingFile == null, 'the other file');
    expect(lab.desk.diff!.path, 'test/schedule.test.ts');
  });

  testWidgets('changes, the finder and another look', (t) async {
    final lab = await Lab.open(t);
    lab.shell.goTo(Place.changes);
    await lab.rest();
    unawaited(lab.desk.showChange(lab.desk.changes!.last.file.path));
    await wait(t);
    expect((lab.desk.readingChange, flows(t)), (true, true));
    await lab.until(() => !lab.desk.readingChange, 'the change');
    await lab.rest();
    expect(flows(t), false);

    await t.sendKeyEvent(LogicalKeyboardKey.f5);
    await wait(t);
    expect(flows(t), true);
    await lab.until(() => !lab.desk.looking, 'another look');
    await lab.rest();
    expect(flows(t), false);

    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    await t.enterText(find.byType(EditableText).last, 'zebra crossing');
    await wait(t);
    expect((find.text('Searching').evaluate().length, find.text('Nothing matches that.').evaluate().length), (1, 0));
    await lab.shot('working-find');
    await lab.until(() => find.text('Nothing matches that.').evaluate().isNotEmpty, 'the search to end');
  });

  testWidgets('adding and opening repositories, with moving water', (t) async {
    final lab = await Lab.open(t, still: false);
    final more = '${lab.folder.path}/more';
    for (final name in ['one', 'two']) {
      Directory('$more/$name').createSync(recursive: true);
      await t.runAsync(() => startRepository(path: '$more/$name'));
    }
    lab.shell.showLibrary();
    await lab.rest();
    unawaited(lab.shell.take(more));
    await wait(t);
    expect(find.text('Looking for repositories in more'), findsOneWidget);
    expect(flows(t), true);
    await lab.shot('working-add');
    await lab.until(() => lab.shell.doing == null, 'the search');
    await lab.rest();
    expect(find.text('Added 2 repositories'), findsOneWidget);
    unawaited(lab.shell.open('$more/one'));
    await wait(t);
    await lab.until(() => lab.shell.desk?.name == 'one' && lab.shell.opening == null, 'the other repository');
    unawaited(lab.shell.open(lab.repo));
    await lab.until(() => lab.shell.desk?.name == 'tidewatch', 'the first repository');
    // the newest commits are there, the rest and the changes are not
    await wait(t);
    await lab.shot('working-open');
    await lab.rest();
    await lab.close();
  });
}
