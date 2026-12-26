import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/model/shell.dart';

import 'lab.dart';

/// The story of a single file.
void main() {
  setUpAll(wake);

  const path = 'src/alerts/schedule.ts';

  /// The summaries git has for a file, newest first.
  Future<List<String>> told(Lab lab, String path, [String from = 'HEAD']) async => (await lab.git(['log', '--follow', '--format=%s', from, '--', path])).split('\n');

  Future<void> sees(Lab lab, Finder what) async {
    await lab.until(() => what.evaluate().isNotEmpty, '$what');
    await lab.rest();
  }

  Finder row(String summary) => find.descendant(of: find.byType(ListView).last, matching: find.text(summary));

  testWidgets('shows the commits that changed a file', (t) async {
    final lab = await Lab.open(t);
    await lab.tap(find.text('History').last);
    final all = await told(lab, path);
    await sees(lab, row(all.last));
    await lab.shot('file-history');
    for (final s in all) {
      expect(row(s), findsOneWidget);
    }
    // up and down with the keyboard, and stopping at the end
    for (var i = 0; i < all.length + 2; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    }
    await sees(lab, find.text(all.last).last);
    expect(find.text(all.last).hitTestable(), findsNWidgets(2), reason: 'in the list and above its lines');
    await lab.tap('Show the whole commit');
    expect(find.text('Blame this version'), findsNothing);
    expect(lab.desk.info!.title, all.last);
    // from an old commit the story ends there
    await lab.tap(find.text('History').last);
    await sees(lab, find.text('Up to now'));
    expect(find.textContaining('as of "${all.last}"'), findsOneWidget);
    await lab.tap('Up to now');
    await sees(lab, row((await told(lab, lab.desk.diff!.path)).first));
    await lab.close();
  });

  testWidgets('tells who changed each line, and who did before', (t) async {
    final lab = await Lab.open(t);
    await lab.tap('Blame');
    final last = await lab.git(['log', '-1', '--format=%s', '--', path]);
    await sees(lab, find.text(last).hitTestable());
    await lab.shot('blame');
    await t.tap(find.text(last).hitTestable().first);
    await lab.rest();
    await lab.shot('blame-menu');
    await lab.tap('Look before this change');
    await sees(lab, find.text('Up to now'));
    expect(find.text(last).hitTestable(), findsNothing);
    await lab.shot('blame-before');
    await lab.tap('Up to now');
    await sees(lab, find.text(last).hitTestable());
    await t.tap(find.text(last).hitTestable().first);
    await lab.rest();
    await lab.tap('Show this change');
    await sees(lab, find.text('Blame this version'));
    await sees(lab, row(last));
    expect(find.text(last).hitTestable(), findsAtLeastNWidgets(2));
    await lab.tap('Blame this version');
    await sees(lab, find.textContaining('as of "$last"'));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    expect(find.text('Up to now'), findsNothing);
    await lab.close();
  });

  testWidgets('starts from a file you changed', (t) async {
    final lab = await Lab.open(t);
    lab.shell.goTo(Place.changes);
    await lab.rest();
    await lab.tap('curve.ts');
    await lab.shot('change-story');
    await lab.tap('Blame');
    await sees(lab, find.text('Not committed yet'));
    await lab.shot('blame-uncommitted');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await t.tap(find.text('curve.ts').first, buttons: kSecondaryButton);
    await lab.rest();
    await lab.tap(find.text('The commits that changed this file'));
    await sees(lab, row((await told(lab, 'src/chart/curve.ts')).first));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    // a new file has no story yet
    await lab.tap('notes.txt');
    expect(find.text('Blame'), findsNothing);
    // a deleted one still has
    await lab.git(['rm', '--quiet', 'src/units.ts']);
    await lab.refresh();
    await lab.tap('units.ts');
    await lab.tap('Blame');
    await sees(lab, find.textContaining('as of "'));
    expect(find.textContaining('isn\'t there'), findsNothing);
    await lab.close();
  });

  testWidgets('finds any file, also in a small window', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560));
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    await t.enterText(find.byType(EditableText).last, 'alerts sched');
    await lab.rest();
    await lab.shot('find-file');
    await lab.tap(find.text('schedule.ts').last);
    await sees(lab, row((await told(lab, path)).first));
    expect(lab.shell.screen, Screen.history);
    await lab.shot('file-history-small');
    await lab.tap(find.text('Blame').last);
    await sees(lab, find.bySemanticsLabel(RegExp('min ago|hour|day')));
    await lab.shot('blame-small');
    await lab.close();
  });
}
