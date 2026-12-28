import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/engine/api/types.dart';

import 'lab.dart';

/// Cleaning up commits before they are pushed.
void main() {
  setUpAll(wake);

  /// A few commits on top of the one that isn't pushed in the sample, with nothing else changed.
  Future<Lab> start(WidgetTester t, {Size size = const Size(1440, 900), bool clash = false}) async {
    final lab = await Lab.open(t, size: size);
    await lab.git(['stash', '-u', '-q']);
    for (final (i, says) in ['Add a harbour bell', 'Fix typo', 'Ring it twice in fog'].indexed) {
      await lab.write(clash ? 'bell.txt' : 'bell$i.txt', '$says\n');
      await lab.git(['add', '.']);
      await lab.git(['commit', '-q', '-m', says]);
    }
    await lab.refresh();
    return lab;
  }

  Future<List<String>> log(Lab lab, int n) async => (await lab.git(['log', '-$n', '--format=%s'])).split('\n');
  Future<void> menu(Lab lab, String title, String entry) async {
    await lab.tap(find.bySemanticsLabel('What to do with $title'));
    await lab.tap(entry);
  }

  Future<void> open(Lab lab) async {
    lab.desk.select(lab.desk.state.head!);
    await lab.rest();
    await lab.more('Clean up');
    await lab.until(() => find.textContaining('No server has these yet').evaluate().isNotEmpty, 'the commits');
    await lab.rest();
  }

  /// The button in the dialog, not the one on the commit behind it.
  Future<void> go(Lab lab) => lab.tap(find.text('Clean up').last);

  testWidgets('squashes, rewords, drops and takes it back', (t) async {
    final lab = await start(t);
    final head = lab.desk.state.head!;
    expect(lab.desk.state.loose.length, 4);
    await open(lab);
    await lab.shot('tidy');
    expect(find.text('Clean up'), findsNothing, reason: 'there is nothing to do yet');
    await lab.tap(find.bySemanticsLabel('What to do with Fix typo'));
    await lab.shot('tidy-menu');
    await lab.tap('Squash and forget its message');
    expect(find.text('Goes into "Add a harbour bell"'), findsOneWidget);
    await menu(lab, 'Ring it twice in fog', 'Squash into the one below');
    expect(find.text('4 commits will be 2'), findsOneWidget);
    await menu(lab, 'Add a harbour bell', 'Reword');
    final field = find.descendant(of: find.bySemanticsLabel('Clean up commits'), matching: find.byType(EditableText));
    expect(t.widget<EditableText>(field).controller.text, 'Add a harbour bell\n\nRing it twice in fog');
    await lab.shot('tidy-reword');
    await t.enterText(field, ' ');
    await lab.tap('Use this message');
    expect(find.text('Write a message first.'), findsOneWidget);
    await t.enterText(field, 'Add a bell\n\n#4 It rings twice in fog');
    await lab.tap('Use this message');
    await lab.shot('tidy-plan');
    await go(lab);
    expect(find.text('Made 4 commits into 2'), findsOneWidget);
    expect(await log(lab, 2), ['Add a bell', 'Warn crews 40 minutes before the tide turns']);
    expect(await lab.git(['log', '-1', '--format=%b']), '#4 It rings twice in fog');
    expect(lab.exists('bell2.txt'), true);
    await lab.shot('tidy-done');
    await lab.tap('Undo');
    expect(lab.desk.state.head, head);
    // dropped, and brought back
    await open(lab);
    await menu(lab, 'Ring it twice in fog', 'Drop');
    await menu(lab, 'Fix typo', 'Drop');
    await menu(lab, 'Fix typo', 'Bring it back');
    await lab.shot('tidy-drop');
    await go(lab);
    expect((await log(lab, 2)).join('|'), 'Fix typo|Add a harbour bell');
    expect((lab.exists('bell2.txt'), lab.exists('bell1.txt')), (false, true));
    await lab.close();
  });

  testWidgets('moves commits with the buttons and the mouse', (t) async {
    final lab = await start(t, size: const Size(760, 560));
    await open(lab);
    await lab.shot('tidy-small');
    await lab.tap(find.bySemanticsLabel('Move down Ring it twice in fog'));
    await menu(lab, 'Fix typo', 'Squash into the one below');
    expect(find.text('Goes into "Ring it twice in fog"'), findsOneWidget);
    await lab.tap('Start over');
    expect(find.textContaining('Goes into'), findsNothing);
    final from = t.getCenter(find.text('Ring it twice in fog').last), hand = await t.startGesture(from, kind: PointerDeviceKind.mouse);
    for (var i = 1; i <= 8; i++) {
      await hand.moveTo(from + Offset(0, i * 10));
      await t.pump(const Duration(milliseconds: 40));
    }
    await lab.shot('tidy-drag');
    await hand.up();
    await lab.rest();
    await go(lab);
    expect((await log(lab, 3)).join('|'), 'Fix typo|Ring it twice in fog|Add a harbour bell');
    // what someone else has done since then stops it
    await open(lab);
    await lab.tap(find.bySemanticsLabel('Move up Add a harbour bell'));
    await lab.git(['commit', '-q', '--allow-empty', '-m', 'Meanwhile']);
    await go(lab);
    expect(find.textContaining('moved on in the meantime'), findsOneWidget);
    expect((await log(lab, 1)).single, 'Meanwhile');
    await lab.close();
  });

  testWidgets('asks about conflicts, and stashes what is in the way', (t) async {
    final lab = await start(t, clash: true);
    final head = lab.desk.state.head!;
    await lab.write('bell.txt', 'Not committed yet\n');
    await lab.refresh();
    await open(lab);
    await lab.tap(find.bySemanticsLabel('Move down Ring it twice in fog'));
    await go(lab);
    await lab.tap('Stash and clean up');
    expect(lab.desk.state.underway, Underway.cleanUp);
    await lab.shot('tidy-clash');
    expect(find.text('Cleaning up your commits'), findsOneWidget);
    for (var i = 0; i < 6 && lab.desk.merging; i++) {
      await lab.tap(find.bySemanticsLabel(RegExp('^This commit[.,]')).first);
      await lab.tap(find.textContaining('Finish the clean-up').evaluate().isNotEmpty ? find.textContaining('Finish the clean-up') : find.textContaining('Next'));
    }
    expect(find.text('Cleaned up your commits'), findsOneWidget);
    expect((await log(lab, 3)).join('|'), 'Fix typo|Ring it twice in fog|Add a harbour bell');
    await lab.tap('Undo');
    expect((lab.desk.state.head, lab.read('bell.txt')), (head, 'Ring it twice in fog\n'));
    await lab.close();
  });

  testWidgets('isn\'t there for commits that are pushed', (t) async {
    final lab = await start(t);
    await lab.git(['push', '-q']);
    await lab.refresh();
    expect(lab.desk.state.loose, isEmpty);
    await lab.tap('More');
    expect(find.text('Copy hash'), findsOneWidget);
    expect(find.text('Clean up'), findsNothing);
    expect(find.text('Split'), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    await t.enterText(find.byType(EditableText).last, 'squash');
    await lab.rest();
    expect(find.text('Clean up commits before you push'), findsNothing);
    await lab.close();
  });
}
