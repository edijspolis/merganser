import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/engine/api/types.dart';
import 'package:merganser/look/code.dart';
import 'package:merganser/look/ink.dart';
import 'package:merganser/look/split.dart';
import 'package:merganser/model/desk.dart';

import 'lab.dart';

/// How changed lines are shown.
void main() {
  setUpAll(wake);

  DiffLine line(LineState s, int old, int now, {int mate = 0, String text = 'x', List<int> marks = const []}) =>
      DiffLine(state: s, oldNo: old, newNo: now, text: text, spans: Uint32List(0), marks: Uint32List.fromList(marks), mate: mate);

  test('versions of the same line share a row', () {
    const gone = LineState.removed, came = LineState.added, same = LineState.same;
    final lines = [line(same, 1, 1), line(gone, 2, 0, mate: 4), line(gone, 3, 0), line(came, 0, 2), line(came, 0, 3), line(came, 0, 4, mate: 2), line(same, 4, 5), line(gone, 5, 0, mate: 99)];
    expect(pairUp(lines).join(' '), '(0, 0) (null, 3) (null, 4) (1, 5) (2, null) (6, 6) (7, null)');
  });

  test('marks go across colours', () {
    final l = DiffLine(
      state: LineState.added,
      oldNo: 0,
      newNo: 1,
      text: 'let a = 15;',
      spans: Uint32List.fromList([3 << 3 | 1, 5 << 3, 3 << 3 | 4]),
      marks: Uint32List.fromList([2, 5, 8, 10]),
      mate: 0,
    );
    String show(bool marks) => [for (final s in codeSpan(l, const TextStyle(), marks: marks).children!.cast<TextSpan>()) s.style!.backgroundColor == Ink.addedWord ? '[${s.text}]' : s.text!].join('|');
    expect(show(true), 'le|[t]|[ a]| = |[15]|;');
    expect(show(false), 'let| a = |15;');
  });

  /// A commit where one line gets another word, and a block only moves to the right.
  Future<Lab> start(WidgetTester t, {Size size = const Size(1440, 900), bool save = true}) async {
    final lab = await Lab.open(t, size: size);
    await lab.git(['stash', '-u', '-q']);
    await lab.write('src/fog.ts', 'export function fog(horn) {\n  horn.sound("low");\n  horn.wait(15);\n  horn.sound("low");\n}\n');
    await lab.git(['add', '.']);
    await lab.git(['commit', '-q', '-m', 'Add a horn']);
    await lab.write('src/fog.ts', 'export function fog(horn) {\n  if (horn.ready) {\n    horn.sound("low");\n    horn.wait(40);\n    horn.sound("low");\n  }\n}\n');
    if (save) {
      await lab.git(['add', '.']);
      await lab.git(['commit', '-q', '-m', 'Only when it is ready']);
    }
    await lab.refresh();
    lab.desk.select(lab.desk.state.head!);
    await lab.until(() => lab.desk.diff?.path == 'src/fog.ts', 'the diff');
    await lab.rest();
    return lab;
  }

  Finder numbered(String text) => find.textContaining(text, findRichText: true);

  testWidgets('a commit side by side, and without spaces', (t) async {
    final lab = await start(t);
    await lab.shot('words');
    expect(lab.desk.diff!.lines.where((l) => l.state == LineState.removed).length, 3);
    await lab.tap('View');
    await lab.shot('words-menu');
    await lab.tap('Side by side');
    expect(find.byType(SplitRow), findsWidgets);
    await lab.shot('words-split');
    await lab.tap('View');
    await lab.tap('Ignore spaces');
    await lab.until(() => lab.desk.diff!.lines.where((l) => l.state == LineState.removed).length == 1, 'the diff without spaces');
    await lab.rest();
    await lab.shot('words-split-loose');
    await lab.tap('Spaces ignored');
    await lab.tap('Unified');
    expect(find.byType(SplitRow), findsNothing);
    await lab.shot('words-loose');
    // it stays that way for the next commit, too
    lab.desk.select(await lab.git(['rev-parse', 'HEAD~1']));
    await lab.rest();
    expect(find.text('Spaces ignored'), findsOneWidget);
    await lab.close();
  });

  testWidgets('copies one side only', (t) async {
    final lab = await start(t);
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    lab.shell.showDiffs(sideBySide: true);
    await lab.rest();
    Future<void> drag(String from, String to) async {
      final a = t.getTopLeft(numbered(from).first) + const Offset(1, 10), b = t.getBottomRight(numbered(to).last) - const Offset(1, 6);
      final hand = await t.startGesture(a, kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 40));
      await hand.moveTo(a + const Offset(30, 0));
      await t.pump(const Duration(milliseconds: 40));
      await hand.moveTo(b);
      await t.pump(const Duration(milliseconds: 40));
      await hand.up();
      await t.pump();
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyC);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await lab.rest();
    }

    await drag('horn.wait(40)', 'horn.wait(40)');
    expect(copied, contains('horn.wait(40)'));
    expect(copied, isNot(contains('15')));
    await drag('horn.wait(15)', 'horn.wait(15)');
    expect(copied, contains('horn.wait(15)'));
    expect(copied, isNot(contains('40')));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
    await lab.close();
  });

  testWidgets('in changes, stashes and the history of a file', (t) async {
    final lab = await start(t, save: false);
    lab.shell.goTo(Place.changes);
    await lab.until(() => lab.desk.changeDiff != null, 'the changes');
    await lab.rest();
    expect(find.textContaining('8 of 8 changed lines included'), findsOneWidget);
    await lab.tap(find.bySemanticsLabel(RegExp('wait\\(15\\)')));
    await lab.shot('changes-words');
    await lab.tap('Ignore spaces');
    await lab.until(() => lab.desk.changeLoose != null, 'the diff without spaces');
    await lab.rest();
    await lab.shot('changes-loose');
    expect(find.textContaining('7 of 8 changed lines included. To pick single lines'), findsOneWidget);
    await lab.tap('Side by side');
    await lab.shot('changes-loose-split');
    await lab.tap('Ignore spaces');
    await lab.until(() => lab.desk.changeLoose == null, 'all of it');
    await lab.rest();
    expect(find.textContaining('7 of 8 changed lines included. Click'), findsOneWidget, reason: 'the ticks are still there');
    // only spaces changed
    await lab.write('src/fog.ts', (await lab.git(['show', 'HEAD:src/fog.ts'])).replaceAll('  ', '    '));
    await lab.refresh();
    await lab.tap('Ignore spaces');
    await lab.until(() => lab.desk.changeLoose?.note != null, 'the note');
    await lab.rest();
    expect(find.text('Only spaces changed.'), findsOneWidget);
    await lab.shot('changes-only-spaces');

    await lab.git(['stash', '-q', '-m', 'Wide']);
    await lab.refresh();
    await lab.tap('Look at all 2 stashes');
    await lab.tap('Wide');
    await lab.until(() => find.text('Only spaces changed.').evaluate().isNotEmpty, 'the stash');
    await lab.rest();
    await lab.tap(find.text('Spaces ignored').last);
    await lab.tap('Show changed spaces');
    await lab.until(() => find.byType(SplitRow).evaluate().isNotEmpty, 'its lines');
    await lab.rest();
    await lab.shot('stash-split');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    lab.shell.goTo(Place.history);
    await lab.rest();
    await lab.tap(find.text('History').last);
    await lab.until(() => find.text('Blame this version').evaluate().isNotEmpty, 'the history');
    await lab.rest();
    expect(find.text('View'), findsNWidgets(2));
    await lab.shot('file-split');
    await lab.close();
  });

  testWidgets('fits a small window', (t) async {
    final lab = await start(t, size: const Size(760, 560));
    lab.shell.showDiffs(sideBySide: true);
    await lab.rest();
    await lab.shot('words-small');
    await lab.close();
  });
}
