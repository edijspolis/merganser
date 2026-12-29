import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/look/tap.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/model/settings.dart';
import 'package:merganser/screens/change_sheet.dart';
import 'package:merganser/screens/commit_sheet.dart';

import 'lab.dart';

/// Details that take the whole window.
void main() {
  setUpAll(wake);

  Finder button(String label) => find.byWidgetPredicate((w) => w is Tap && w.label == label);

  Future<void> ctrl(Lab lab, LogicalKeyboardKey key) async {
    await lab.t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await lab.t.sendKeyEvent(key);
    await lab.t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
  }

  testWidgets('a commit, and back', (t) async {
    final lab = await Lab.open(t);
    double wide() => t.getSize(find.byType(CommitSheet)).width;
    final small = wide();
    await lab.shot('large-off');
    await lab.tap(button('Open it large'));
    await lab.shot('large-commit');
    expect(wide(), 1440);
    expect(t.getTopLeft(find.byType(CommitSheet)).dx, 0);

    await lab.tap(button('Back'));
    expect(wide(), small);
    await ctrl(lab, LogicalKeyboardKey.keyE);
    expect(wide(), 1440);
    // the filter is covered, so Ctrl+F finds instead of typing into it
    await ctrl(lab, LogicalKeyboardKey.keyF);
    expect(find.text('Make the details small again'), findsNothing);
    await t.enterText(find.byType(EditableText).last, 'details');
    await lab.rest();
    await lab.tap('Make the details small again');
    expect(wide(), small);
    await ctrl(lab, LogicalKeyboardKey.keyE);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    expect(wide(), small);
  });

  testWidgets('has room for the details on a big screen, and more when you want it', (t) async {
    final lab = await Lab.open(t, size: const Size(3000, 1200));
    double wide() => t.getSize(find.byType(CommitSheet)).width;
    final edge = find.bySemanticsLabel('Width of the details');
    Future<void> drag(double by) async {
      await t.dragFrom(t.getCenter(edge), Offset(by, 0), kind: PointerDeviceKind.mouse);
      await lab.rest();
    }

    expect(wide(), 1000);
    await lab.shot('edge-usual');
    await drag(-200);
    expect(wide(), moreOrLessEquals(1200, epsilon: .1));
    await drag(-900);
    expect(wide(), 1500, reason: 'half of the window is the most');
    await lab.shot('edge-half');
    // the share stays when the window changes
    t.view.physicalSize = const Size(2400, 1200);
    await lab.rest();
    expect(wide(), 1200);
    await drag(1500);
    expect(wide(), 800, reason: 'a third is the least');
    await drag(-100);
    expect(wide(), moreOrLessEquals(900, epsilon: .1));
    // other screens keep their width, and it is still there when you come back
    lab.shell.goTo(Place.changes);
    await lab.rest();
    expect(edge, findsNothing);
    lab.shell.goTo(Place.history);
    await lab.rest();
    expect(wide(), moreOrLessEquals(900, epsilon: .1));
    lab.shell.settings.saveNow();
    expect((Settings(lab.shell.settings.folder)..load()).details, moreOrLessEquals(.375, epsilon: .001));
    // the usual width again
    await t.tap(edge);
    await t.pump(const Duration(milliseconds: 80));
    await t.tap(edge);
    await lab.rest();
    expect(wide(), 800);
    expect(lab.shell.settings.details, isNull);
    await lab.close();
  });

  testWidgets('leaves a small window as it is', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560));
    expect(t.getSize(find.byType(CommitSheet)).width, 400);
    expect(find.bySemanticsLabel('Width of the details'), findsNothing);
    await lab.close();
  });

  testWidgets('a branch, from its menu', (t) async {
    final lab = await Lab.open(t);
    final b = lab.desk.state.branches.firstWhere((b) => b.name == 'offline-tables');
    await t.tap(lab.branch('offline-tables'), buttons: kSecondaryButton);
    await lab.rest();
    await lab.shot('large-menu');
    await lab.tap('Open it large');
    await lab.until(() => lab.desk.info?.id == b.id, 'the newest commit of the branch');
    await lab.rest();
    await lab.shot('large-branch');
    expect(t.getSize(find.byType(CommitSheet)).width, 1440);
    expect(lab.shell.large, true);

    // from the list of branches, back to the river
    await ctrl(lab, LogicalKeyboardKey.keyB);
    await lab.tap(button('What to do with offline-tables'));
    await lab.tap('Show it in the river');
    expect(lab.shell.large, false);
  });

  testWidgets('a changed file', (t) async {
    final lab = await Lab.open(t, size: const Size(900, 640));
    await lab.shot('large-tiny');
    lab.shell.goTo(Place.changes);
    await lab.rest();
    await lab.tap(button('Open it large'));
    await lab.shot('large-changes');
    expect(t.getSize(find.byType(ChangeSheet)).width, 900);
    final head = lab.desk.state.head;
    // committing needs the message, which is covered
    await ctrl(lab, LogicalKeyboardKey.enter);
    expect((lab.shell.large, lab.desk.state.head), (false, head));

    await ctrl(lab, LogicalKeyboardKey.keyE);
    expect(lab.shell.large, true);
    lab.shell.showLibrary();
    await lab.rest();
    lab.shell.goTo(Place.history);
    await lab.rest();
    expect(lab.shell.large, false);
  });
}
