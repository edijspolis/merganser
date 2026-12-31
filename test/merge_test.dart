import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/screens/branches.dart';
import 'package:merganser/engine/api/types.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/model/shell.dart';
import 'package:merganser/model/writing.dart';

import 'lab.dart';

/// Conflicts, settled by clicking.
void main() {
  setUpAll(wake);

  Future<Lab> clash(WidgetTester t, {Size size = const Size(1440, 900)}) async {
    final lab = await Lab.open(t, size: size);
    await lab.tap(lab.branch('main'));
    await lab.tap('Merge into storm-alerts');
    await lab.until(() => lab.shell.screen == Screen.merge, 'the merge screen');
    await lab.rest();
    return lab;
  }

  testWidgets('settles both decisions and finishes', (t) async {
    final lab = await clash(t);
    expect(find.text('Merging main into storm-alerts'), findsOneWidget);
    expect(find.text('2 decisions left'), findsOneWidget);
    expect(find.text('Pick a side'), findsOneWidget);
    await lab.tap('const LEAD_MINUTES = settings.lead ?? 30;');
    expect(find.text('1 decision left'), findsOneWidget);
    await lab.shot('merge-theirs');
    await lab.tap('Next decision');
    await lab.tap('Keep both');
    expect(find.text('Everything is settled'), findsOneWidget);
    await lab.shot('merge-both');
    await lab.tap('Finish the merge');
    final text = lab.read('src/alerts/schedule.ts');
    expect(text, allOf(contains('settings.lead ?? 30'), contains('sound: SOUNDS.storm'), contains('unit: settings.depthUnit'), isNot(contains('<<<<')), isNot(contains('= 40'))));
    expect((await lab.git(['rev-list', '--parents', '-1', 'HEAD'])).split(' ').length, 3);
    expect(lab.shell.screen, Screen.history);
    // your own unfinished work is still there
    expect(await lab.git(['status', '--porcelain']), contains('notes.txt'));
    await lab.tap('Undo');
    expect(await lab.git(['log', '-1', '--format=%s']), 'Warn crews 40 minutes before the tide turns');
    expect(await lab.git(['status', '--porcelain']), contains('notes.txt'));
    await lab.close();
  });

  testWidgets('merges a branch as one commit', (t) async {
    final lab = await Lab.open(t);
    final before = await lab.git(['rev-parse', 'HEAD']), all = await lab.git(['rev-list', '--count', '--no-merges', 'HEAD..offline-tables']);
    await lab.tap(lab.branch('offline-tables'));
    await lab.shot('merge-menu');
    await lab.tap('Merge another way');
    await lab.shot('merge-ways');
    await lab.tap('Merge as one commit');
    await lab.until(() => find.text('Merge offline-tables as one commit').evaluate().isNotEmpty, 'the question');
    await lab.rest();
    expect(find.textContaining('what $all commits of offline-tables changed'), findsOneWidget);
    await lab.shot('merge-squash');
    final fields = find.byType(EditableText), title = fields.at(fields.evaluate().length - 2);
    expect(t.widget<EditableText>(title).controller.text, 'Offline tables');
    expect(t.widget<EditableText>(fields.last).controller.text.split('\n').length, int.parse(all));
    await t.enterText(title, '');
    await lab.tap('Merge');
    expect(find.text('Write a title first.'), findsOneWidget);
    await t.enterText(title, 'Tables without a network');
    await lab.tap('Merge');
    await lab.until(() => lab.shell.message != null, 'the merge');
    await lab.rest();
    expect(find.text('Merged offline-tables into storm-alerts as one commit'), findsOneWidget);
    expect(await lab.git(['log', '-1', '--format=%P %s']), '$before Tables without a network');
    // git doesn't know that it is merged, but the app does
    BranchInfo offline() => lab.desk.state.branches.firstWhere((b) => b.name == 'offline-tables');
    await lab.until(() => lab.desk.isTaken(offline()), 'it to be recognised');
    expect((offline().fresh, branchNote(offline(), lab.desk), lab.desk.isInMain(offline())), (int.parse(all), 'merged', false));
    await lab.tap(lab.branch('offline-tables'));
    expect(find.text('What it changed is in storm-alerts already'), findsOneWidget);
    expect(find.text('Merge another way'), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await lab.tap('Undo');
    expect(await lab.git(['rev-parse', 'HEAD']), before);

    // with a decision to make
    await lab.tap(lab.branch('main'));
    await lab.tap('Merge another way');
    await lab.tap('Merge as one commit');
    await lab.until(() => find.text('Merge main as one commit').evaluate().isNotEmpty, 'the question');
    await lab.rest();
    await lab.tap('Merge');
    await lab.until(() => lab.shell.screen == Screen.merge, 'the merge screen');
    await lab.rest();
    expect(find.text('Merging main into storm-alerts as one commit'), findsOneWidget);
    await lab.tap('Keep both');
    await lab.tap('Next decision');
    await lab.tap('Keep both');
    await lab.tap('Finish the merge');
    expect(find.text('Merged main into storm-alerts as one commit'), findsOneWidget);
    expect(await lab.git(['log', '-1', '--format=%P']), before);
    await lab.close();
  });

  testWidgets('merges with a merge commit when none is needed', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '--include-untracked']);
    await lab.git(['switch', '--quiet', '-c', 'behind', 'storm-alerts~1']);
    await lab.refresh();
    final before = await lab.git(['rev-parse', 'HEAD']), tip = await lab.git(['rev-parse', 'storm-alerts']);
    // the window with all branches has the same menu, and closes first
    await lab.ctrl(LogicalKeyboardKey.keyB);
    await t.tap(find.text('storm-alerts').last, buttons: kSecondaryButton);
    await lab.rest();
    await lab.tap('Merge another way');
    await lab.tap('Merge with a merge commit');
    expect(find.text('Merged storm-alerts into behind'), findsOneWidget);
    expect(await lab.git(['log', '-1', '--format=%P']), '$before $tip');
    await lab.close();
  });

  testWidgets('cancels', (t) async {
    final lab = await clash(t);
    final files = await lab.git(['stash', 'list']);
    await lab.tap('Cancel merge');
    expect(lab.shell.screen, Screen.history);
    expect(find.text('Cancelled the merge, everything is as it was'), findsOneWidget);
    expect(await lab.git(['status', '--porcelain']), contains('src/chart/curve.ts'));
    expect(await lab.git(['stash', 'list']), files);
    expect(lab.desk.merging, false);
    await lab.close();
  });

  testWidgets('holds other work until it is done', (t) async {
    final lab = await clash(t);
    lab.shell.goTo(Place.history);
    await lab.rest();
    await lab.tap(lab.branch('offline-tables'));
    await lab.tap('Switch to offline-tables');
    expect(find.text('Finish or cancel the merge first'), findsOneWidget);
    await lab.tap('Show it');
    expect(lab.shell.screen, Screen.merge);
    lab.shell.goTo(Place.changes);
    await lab.rest();
    expect(find.text('Finish the merge first'), findsOneWidget);
    expect(find.text('schedule.ts needs a decision'), findsOneWidget);
    await lab.shot('changes-while-merging');
    await lab.close();
  });

  testWidgets('settles a file one side deleted', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '--include-untracked']);
    await lab.git(['checkout', '--quiet', '-b', 'tidy']);
    await lab.git(['rm', '--quiet', 'src/alerts/schedule.ts']);
    await lab.git(['commit', '--quiet', '-m', 'Drop the schedule']);
    await lab.git(['checkout', '--quiet', 'storm-alerts']);
    await lab.write('src/alerts/schedule.ts', '${lab.read('src/alerts/schedule.ts')}// more\n');
    await lab.git(['commit', '--quiet', '-am', 'More schedule']);
    await lab.refresh();
    lab.desk.merge(lab.desk.state.branches.firstWhere((b) => b.name == 'tidy'));
    await lab.until(() => lab.shell.screen == Screen.merge, 'the conflict');
    await lab.rest();
    expect(find.text('tidy deleted schedule.ts, and storm-alerts changed it. Pick what stays.'), findsOneWidget);
    await lab.shot('merge-deleted');
    await lab.tap('Delete the file');
    await lab.tap('Finish the merge');
    expect(lab.exists('src/alerts/schedule.ts'), false);
    expect(lab.desk.merging, false);
    await lab.close();
  });

  testWidgets('gets through many decisions, with the water moving', (t) async {
    final lab = await Lab.open(t, still: false);
    await lab.git(['stash', '--include-untracked']);
    String text(String who, {bool gone = false}) => [
      for (var i = 0; i < 9; i++) ...['// part $i', if (!(gone && i == 0)) 'const value$i = "$who";', 'same();', 'same();', 'same();', 'same();'],
    ].join('\n');
    Future<void> commit(String who, {bool gone = false}) async {
      await lab.write('src/a.ts', '${text(who, gone: gone)}\n');
      File('${lab.repo}/logo.bin').writeAsBytesSync([0, 1, 2, ...who.codeUnits]);
      await lab.git(['add', '.']);
      await lab.git(['commit', '--quiet', '-m', 'As $who sees it']);
    }

    await commit('nobody');
    await lab.git(['checkout', '--quiet', '-b', 'theirs']);
    await commit('them');
    await lab.git(['checkout', '--quiet', 'storm-alerts']);
    await commit('us', gone: true);
    await lab.refresh();
    lab.desk.merge(lab.desk.state.branches.firstWhere((b) => b.name == 'theirs'));
    await lab.until(() => lab.shell.screen == Screen.merge, 'the conflict');
    await lab.rest();
    expect(lab.desk.decisions.length, 10);
    expect(find.text('Decision 1 of 10, 0 settled'), findsOneWidget);
    // a file that can't be split
    expect(find.text('This file can only be taken whole, from one side or the other.'), findsOneWidget);
    await lab.shot('merge-whole');
    await lab.tap(find.bySemanticsLabel(RegExp('^Theirs, theirs')));
    expect(find.text('All of it comes from theirs'), findsOneWidget);
    await lab.tap(find.bySemanticsLabel('The next decision'));
    expect(find.text('These lines are gone here'), findsOneWidget);
    await lab.tap(find.bySemanticsLabel(RegExp('^Yours, storm-alerts')));
    expect(find.text('Nothing stays here'), findsOneWidget);
    await lab.shot('merge-many');
    await lab.tap(find.bySemanticsLabel('The decision before'));
    expect(find.text('Decision 1 of 10, 2 settled'), findsOneWidget);
    for (var i = 0; i < 8; i++) {
      await lab.tap('Next decision');
      await lab.tap(i.isEven ? find.bySemanticsLabel(RegExp('^Theirs, theirs')) : find.text('Keep both'));
    }
    await lab.shot('merge-many-done');
    await lab.tap('Finish the merge');
    final now = lab.read('src/a.ts');
    expect(now, allOf(isNot(contains('value0')), contains('// part 1\nconst value1 = "them";\nsame();'), contains('const value2 = "us";\nconst value2 = "them";')));
    expect(File('${lab.repo}/logo.bin').readAsBytesSync().length, 3 + 'them'.length);
    await lab.close();
  });

  Finder paper() => find.byWidgetPredicate((w) => w is EditableText && w.controller is CodeText);
  String typed(WidgetTester t) => t.widget<EditableText>(paper()).controller.text;
  Finder line(String text) => find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().contains(text)).last;
  const path = 'src/alerts/schedule.ts';

  testWidgets('takes what you write in the place of both sides', (t) async {
    final lab = await clash(t);
    await lab.tap('Write it yourself');
    // it starts with both, so that you can mix them
    expect(typed(t), '  const LEAD_MINUTES = 40;\n  const LEAD_MINUTES = settings.lead ?? 30;');
    expect(find.text('2 decisions left'), findsOneWidget);
    await lab.shot('merge-writing');
    await t.enterText(paper(), '  const LEAD_MINUTES = settings.lead ?? 40;');
    await lab.rest();
    await lab.tap('Done writing');
    expect(paper(), findsNothing);
    expect(find.text('1 decision left'), findsOneWidget);
    expect(find.text('Decision 1, settled'), findsOneWidget);
    await lab.shot('merge-written');
    // it is still there after another look, and can be opened again
    await lab.refresh();
    await lab.tap('Edit these lines');
    expect(typed(t), '  const LEAD_MINUTES = settings.lead ?? 40;');
    await lab.tap('Never mind');
    // a side takes its place, and gives it back
    await lab.tap(find.bySemanticsLabel(RegExp('^Yours, storm-alerts')));
    expect(lab.desk.writtenIn(lab.desk.clash!.files.first), isEmpty);
    await lab.tap('Undo');
    expect(lab.desk.ownOf(lab.desk.decisions.first)!.lines, ['  const LEAD_MINUTES = settings.lead ?? 40;']);
    await lab.tap('Next decision');
    await lab.tap('Keep both');
    await lab.tap('Finish the merge');
    final text = lab.read(path);
    expect(text, allOf(contains('  const LEAD_MINUTES = settings.lead ?? 40;\n'), contains('sound: SOUNDS.storm'), contains('unit: settings.depthUnit'), isNot(contains('?? 30'))));
    expect(await lab.git(['show', 'HEAD:$path']), text.trimRight());
    await lab.close();
  });

  testWidgets('knows when you wrote what a button does', (t) async {
    final lab = await clash(t);
    await lab.tap('Write it yourself');
    await lab.tap('Done');
    expect(lab.desk.decisions.first.side, Side.both);
    await lab.tap('Edit these lines');
    await t.enterText(paper(), '  const LEAD_MINUTES = settings.lead ?? 30;');
    // Esc keeps what you typed
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    expect(lab.desk.decisions.first.side, Side.theirs);
    expect(lab.desk.writtenIn(lab.desk.clash!.files.first), isEmpty);
    // no line at all is an answer, too
    await lab.tap('Edit these lines');
    await t.enterText(paper(), '');
    await lab.ctrl(LogicalKeyboardKey.enter);
    expect(find.text('Nothing stays here'), findsOneWidget);
    expect(lab.desk.undecided, 1);
    await lab.close();
  });

  testWidgets('leaves a decision open when you typed nothing and go on', (t) async {
    final lab = await clash(t);
    await lab.tap('Write it yourself');
    await lab.tap('Decision 2');
    expect(paper(), findsNothing);
    expect(lab.desk.decisions.first.side, isNull);
    expect(lab.desk.undecided, 2);
    // Esc only closes it, too
    await lab.tap('Write it yourself');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    expect(paper(), findsNothing);
    expect(lab.desk.undecided, 2);
    // but what you typed counts
    await lab.tap('Write it yourself');
    await t.enterText(paper(), '  // mine');
    await lab.tap('Decision 1');
    expect(lab.desk.undecided, 1);
    // and a side that you picked stays picked
    await lab.tap(find.bySemanticsLabel(RegExp('^Yours, storm-alerts')));
    await lab.tap('Edit these lines');
    await lab.tap('Decision 2, settled');
    expect(lab.desk.decisions.first.side, Side.ours);
    await lab.close();
  });

  testWidgets('keeps a side that is one blank line', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '--include-untracked']);
    Future<void> commit(String middle) async {
      await lab.write('b.txt', 'top\n${middle}bottom\n');
      await lab.git(['add', '.']);
      await lab.git(['commit', '--quiet', '-m', 'Change the middle']);
    }

    await commit('nobody\n');
    await lab.git(['checkout', '--quiet', '-b', 'theirs']);
    await commit('them\n');
    await lab.git(['checkout', '--quiet', 'storm-alerts']);
    await commit('\n');
    await lab.refresh();
    lab.desk.merge(lab.desk.state.branches.firstWhere((b) => b.name == 'theirs'));
    await lab.until(() => lab.shell.screen == Screen.merge, 'the conflict');
    await lab.rest();
    lab.desk.decide(Side.ours);
    await lab.rest();
    await lab.tap('Edit these lines');
    await lab.tap('Done writing');
    expect(lab.desk.decisions.first.side, Side.ours);
    await lab.tap('Finish the merge');
    expect(lab.read('b.txt'), 'top\n\nbottom\n');
    await lab.close();
  });

  testWidgets('changes lines around the decisions', (t) async {
    final lab = await clash(t);
    await lab.tap(line('strongestGust } from'));
    final first = typed(t);
    expect(first, startsWith('import { minutesBefore }'));
    await t.enterText(paper(), first.replaceFirst('import { minutesBefore }', '// tides\nimport { minutesBefore }'));
    // going to a decision keeps it
    await lab.tap('Decision 2');
    expect(paper(), findsNothing);
    final file = lab.desk.clash!.files.first;
    expect([for (final s in lab.desk.writtenIn(file)) (s.from, s.to, s.lines.join())], [(0, 0, '// tides')], reason: 'only what is new is replaced');
    expect(line('// tides'), findsOneWidget);
    await lab.shot('merge-around');
    // a second change nearby opens the first one, too
    await lab.tap(line('// tides'));
    expect(typed(t), startsWith('// tides\nimport'));
    await t.enterText(paper(), typed(t).replaceFirst('// tides\n', ''));
    await lab.tap('Done');
    expect(lab.desk.writtenIn(file), isEmpty, reason: 'it is as it was');
    expect(lab.desk.undecided, 2);
    // both kinds together
    await lab.tap(line('strongestGust } from'));
    await t.enterText(paper(), '// all new');
    await lab.tap('Decision 1');
    await lab.tap(find.bySemanticsLabel(RegExp('^Yours, storm-alerts')));
    await lab.tap('Next decision');
    await lab.tap('Keep both');
    await lab.tap('Finish the merge');
    expect(lab.read(path), allOf(startsWith('// all new\n'), contains('= 40;'), isNot(contains('strongestGust } from'))));
    await lab.close();
  });

  testWidgets('keeps tabs, and moves lines in and out', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '--include-untracked']);
    Future<void> commit(String who) async {
      await lab.write('a.go', 'func a() {\r\n\tsame()\r\n\tsay("$who")\r\n}\r\n');
      await lab.git(['add', '.']);
      await lab.git(['commit', '--quiet', '-m', who]);
    }

    await commit('nobody');
    await lab.git(['checkout', '--quiet', '-b', 'theirs']);
    await commit('them');
    await lab.git(['checkout', '--quiet', 'storm-alerts']);
    await commit('us');
    await lab.refresh();
    lab.desk.merge(lab.desk.state.branches.firstWhere((b) => b.name == 'theirs'));
    await lab.until(() => lab.shell.screen == Screen.merge, 'the conflict');
    await lab.rest();
    await lab.tap('Write it yourself');
    expect(typed(t), '\tsay("us")\n\tsay("them")');
    await lab.shot('merge-tabs');
    // as wide as where it isn't being written
    final edit = t.state<EditableTextState>(paper()).renderEditable;
    double x(int at) => edit.getLocalRectForCaret(TextPosition(offset: at)).left;
    expect(x(1) - x(0), moreOrLessEquals(4 * (x(3) - x(2)), epsilon: 2));
    final text = lab.desk.writing!.text;
    text.selection = const TextSelection.collapsed(offset: 1);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    expect(text.text, '\t\tsay("us")\n\tsay("them")');
    text.selection = TextSelection(baseOffset: 0, extentOffset: text.text.length);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pump();
    expect(text.text, '\tsay("us")\nsay("them")');
    await lab.shot('merge-selected');
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    expect(text.text, '\t\tsay("us")\n\tsay("them")');
    // a new line starts as far in as the one before
    text.selection = TextSelection.collapsed(offset: text.text.length);
    await t.pump();
    final all = text.text;
    t.testTextInput.updateEditingValue(
      TextEditingValue(
        text: '$all\n',
        selection: TextSelection.collapsed(offset: all.length + 1),
      ),
    );
    await t.pump();
    expect(text.text, '$all\n\t');
    await lab.tap('Done writing');
    await lab.tap('Finish the merge');
    expect(lab.read('a.go'), 'func a() {\r\n\tsame()\r\n\t\tsay("us")\r\n\tsay("them")\r\n\t\r\n}\r\n');
    await lab.close();
  });

  testWidgets('does not lose what you wrote in silence', (t) async {
    final copied = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final lab = await clash(t);
    await lab.tap('Write it yourself');
    await t.enterText(paper(), '  const MINE = 1;');
    // another program changes the file meanwhile
    await lab.write(path, '// new\n${lab.read(path)}');
    await lab.refresh();
    expect(paper(), findsNothing);
    expect(find.textContaining('changed elsewhere'), findsOneWidget);
    await lab.tap('Copy it');
    expect(copied.last, '  const MINE = 1;');
    // and when the merge is cancelled
    await lab.tap('Write it yourself');
    await t.enterText(paper(), '  const AGAIN = 1;');
    await lab.tap('Cancel merge');
    expect(lab.desk.merging, false);
    await lab.tap('Copy what you wrote');
    expect(copied.last, '  const AGAIN = 1;');
    await lab.close();
  });

  testWidgets('works in a small window', (t) async {
    final lab = await clash(t, size: const Size(900, 600));
    await lab.shot('merge-tiny');
    await lab.tap('Keep both');
    await lab.tap('Next decision');
    await lab.tap('Keep both');
    await lab.tap('Finish the merge');
    expect(lab.desk.merging, false);
    await lab.shot('history-tiny');
    lab.shell.goTo(Place.changes);
    await lab.rest();
    await lab.shot('changes-tiny');
    lab.shell.showLibrary();
    await lab.rest();
    await lab.shot('repositories-tiny');
    await lab.close();
  });

  testWidgets('settles everything with the keys', (t) async {
    final lab = await clash(t), desk = lab.desk;
    Future<void> press(LogicalKeyboardKey key, {bool ctrl = false}) async {
      if (ctrl) await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(key);
      if (ctrl) await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await lab.rest();
    }

    // nothing is picked, so there is nowhere to go on to
    await press(LogicalKeyboardKey.enter);
    expect((desk.spot, desk.undecided), (0, 2));
    await press(LogicalKeyboardKey.arrowUp);
    expect(desk.decision!.side, Side.ours);
    await press(LogicalKeyboardKey.arrowDown);
    expect((desk.decision!.side, desk.undecided), (Side.theirs, 1));
    await lab.shot('merge-keys');
    // around the ends
    await press(LogicalKeyboardKey.arrowRight);
    expect(desk.spot, 1);
    await press(LogicalKeyboardKey.arrowRight);
    expect(desk.spot, 0);
    await press(LogicalKeyboardKey.arrowLeft);
    expect(desk.spot, 1);
    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.enter);
    expect((desk.spot, desk.undecided), (1, 1));

    // while you write, the keys are for the text
    await press(LogicalKeyboardKey.keyE);
    expect(desk.writing, isNotNull);
    for (final k in [LogicalKeyboardKey.arrowUp, LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.keyB, LogicalKeyboardKey.arrowLeft]) {
      await press(k);
      expect((desk.writing != null, desk.spot, desk.decision!.side), (true, 1, null));
    }
    await t.enterText(paper(), '    mine: true,');
    await press(LogicalKeyboardKey.enter, ctrl: true);
    expect((desk.writing, desk.undecided), (null, 0));
    await press(LogicalKeyboardKey.keyB);
    expect(desk.decision!.side, Side.both);
    // behind a window, they do nothing
    await press(LogicalKeyboardKey.f1);
    await press(LogicalKeyboardKey.arrowUp);
    expect(desk.decision!.side, Side.both);
    await press(LogicalKeyboardKey.escape);

    // a button that you went to with Tab is what Enter presses
    await press(LogicalKeyboardKey.tab);
    await press(LogicalKeyboardKey.enter);
    expect((desk.merging, lab.shell.screen), (true, Screen.repositories));
    // the keys are gone with the screen, and come back with it
    await press(LogicalKeyboardKey.arrowUp);
    expect(desk.decision!.side, Side.both);
    lab.shell.goTo(Place.merge);
    await lab.rest();
    await press(LogicalKeyboardKey.enter);
    expect((desk.merging, lab.shell.screen), (false, Screen.history));
    expect(lab.read(path), allOf(contains('settings.lead ?? 30'), contains('sound: SOUNDS.storm'), contains('unit: settings.depthUnit')));
    await lab.tap('Undo');
    expect(await lab.git(['log', '-1', '--format=%s']), 'Warn crews 40 minutes before the tide turns');
    await lab.close();
  });
}
