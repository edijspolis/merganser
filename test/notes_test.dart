import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/engine/api/types.dart';
import 'package:merganser/model/notes.dart';
import 'package:merganser/model/settings.dart';
import 'package:merganser/screens/change_sheet.dart';
import 'package:merganser/screens/notes.dart';

import 'lab.dart';

/// Notes on lines, to copy for Claude.
void main() {
  setUpAll(wake);

  DiffLine line(LineState s, int old, int now, String text) => DiffLine(state: s, oldNo: old, newNo: now, text: text, spans: Uint32List(0), marks: Uint32List(0), mate: 0);
  DiffInfo diff(List<DiffLine> lines) => DiffInfo(path: 'a.ts', state: FileState.edited, lines: lines, hidden: 0, widest: 10, picture: false, stamp: 0);

  test('a note follows its line', () {
    const on = Note(path: 'a.ts', line: 9, code: '}', text: 'x'), off = Note(path: 'a.ts', line: 2, old: true, code: '}', text: 'x');
    final d = diff([line(LineState.same, 1, 1, '}'), line(LineState.removed, 2, 0, '}'), line(LineState.added, 0, 11, '}'), line(LineState.added, 0, 30, '}')]);
    expect((on.find(d), off.find(d)), (2, 1));
    expect(const Note(path: 'a.ts', line: 1, code: 'gone', text: 'x').find(d), isNull);
    expect(const Note(path: 'b.ts', line: 1, code: '}', text: 'x').find(d), isNull);
  });

  test('the text says where each belongs', () {
    expect(
      notesText(const [
        Note(path: 'b.ts', line: 3, code: '  old();', old: true, text: 'Why?', where: 'commit 1234567 ("Tidy")'),
        Note(path: 'b.ts', line: 20, code: '', text: 'Two\nlines '),
        Note(path: 'b.ts', line: 4, code: '\tgo();', text: 'Rename this'),
      ]),
      'Here are 3 notes on the code. Line numbers may have moved since, so go by the quoted lines.\n'
      '\nb.ts:4\n> go();\nRename this\n'
      '\nb.ts:20\nTwo\nlines\n'
      '\nIn commit 1234567 ("Tidy"):\n'
      '\nb.ts:3 (a removed line, by its old number)\n> old();\nWhy?\n',
    );
    expect(notesText(const [Note(path: 'b.ts', line: 1, code: 'x', text: 'y')]), startsWith('Here is a note on'));
  });

  test('a note on several lines follows all of them', () {
    final removed = line(LineState.removed, 5, 0, '  old();'), a = line(LineState.added, 0, 5, '  one();'), b = line(LineState.added, 0, 6, '    two();');
    final mixed = Note.on('a.ts', [removed, a, b]), gone = Note.on('a.ts', [removed]);
    expect((mixed.spot, gone.spot), ('a.ts, lines 5 to 6', 'a.ts, removed line 5'));
    expect(mixed.find(diff([a, line(LineState.same, 1, 6, 'x'), line(LineState.same, 2, 20, '  one();'), removed, line(LineState.same, 3, 21, '    two();'), b])), 4);
    expect(mixed.find(diff([a, removed])), isNull, reason: 'only one is left');
    expect(mixed.find(diff([])), isNull);
    expect(notesText([mixed.copy(text: 'Why?')]), contains('\na.ts:5-6\n> - old();\n> + one();\n> +   two();\nWhy?\n'));
    final long = Note.on('a.ts', [for (var i = 1; i < 41; i++) line(LineState.same, i, i, i == 2 ? '' : '\tline $i')]);
    expect(long.quoted(), hasLength(13));
    expect((long.quoted()[0], long.quoted()[1], long.quoted().last), ('line 1', '', '(and 28 more lines)'));
    expect(Note.read(mixed.json)!.json, mixed.json);
  });

  test('notes outlive the app, and nonsense is left out', () {
    const n = Note(path: 'b.ts', line: 3, code: 'old', old: true, text: 'Why?', where: 'here', copied: true);
    expect(Note.read(n.json)!.json, n.json);
    expect((Note.read('x'), Note.read({'path': 3})), (null, null));
  });

  Future<void> write(Lab lab, String text) async {
    await lab.until(() => find.text('Keep').evaluate().isNotEmpty, 'the question');
    await lab.t.enterText(find.byType(EditableText).last, text);
    await lab.tap('Keep');
    await lab.rest();
  }

  testWidgets('writes notes in Changes and on a commit, and copies all at once', (t) async {
    String? got;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') got = (call.arguments as Map)['text'] as String;
      return null;
    });
    final lab = await Lab.open(t);
    // on a commit
    await lab.until(() => lab.desk.diff != null, 'the commit');
    await lab.rest();
    await lab.tap(find.bySemanticsLabel('Write about line 6').first);
    await write(lab, 'Make this a setting');
    expect(find.text('Make this a setting'), findsOneWidget);
    await lab.shot('notes-commit');

    // on your files: the plus for lines, and the menu, which leaves the tick alone
    await lab.tap(find.textContaining('Changes'));
    expect(find.text('1 note for Claude'), findsOneWidget);
    await lab.until(() => find.byType(TickLine).evaluate().length > 2, 'the lines');
    final path = lab.desk.changeDiff!.path;
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(t.getTopLeft(find.byType(TickLine).at(1)) + const Offset(120, 10));
    await lab.rest();
    await lab.shot('notes-plus');
    await mouse.removePointer();
    await lab.tap(find.bySemanticsLabel('Write about line 2').first);
    await write(lab, 'Ask Owen first');
    await t.tap(find.byType(TickLine).first, buttons: kSecondaryButton);
    await lab.rest();
    await lab.tap('Write a note for Claude');
    await write(lab, 'And where is that?\nI looked everywhere.');
    expect(lab.desk.ticksOf(lab.desk.opened!).partly, isFalse);
    await lab.shot('notes-changes');
    await lab.tap('Side by side');
    await lab.rest();
    expect(find.text('Ask Owen first'), findsOneWidget);
    await lab.shot('notes-split');
    await lab.tap('Unified');

    // the line moves, and the note with it
    final code = lab.read(path);
    await lab.write(path, 'something new\n$code');
    await lab.refresh();
    await lab.until(() => lab.desk.changeDiff!.lines.any((l) => l.text == 'something new'), 'the new line');
    await lab.rest();
    expect(find.text('Ask Owen first'), findsOneWidget);

    await lab.tap('3 notes for Claude');
    await lab.shot('notes-list');
    await lab.tap('Copy 3 notes');
    expect(got, allOf(contains('Here are 3 notes'), contains('\n$path:2\n> '), contains('Ask Owen first'), contains('\nIn commit '), contains('Make this a setting')));
    expect(find.textContaining('You copied these'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    expect(find.byType(NotesBar), findsNothing);
    expect(find.text('Your note, copied'), findsNWidgets(2));

    // they make room for the next one, which can be changed, and removed with a way back
    await lab.tap(find.bySemanticsLabel('Write about line 3').first);
    await write(lab, 'One more');
    expect(lab.shell.notes.map((n) => n.text), ['One more']);
    await lab.tap('Change');
    expect(t.widget<EditableText>(find.byType(EditableText).last).controller.text, 'One more');
    await write(lab, 'One last');
    await lab.tap('Remove');
    expect(lab.shell.notes, isEmpty);
    await lab.tap('Undo');
    expect(lab.shell.notes.single.text, 'One last');
    await lab.tap(find.bySemanticsLabel('Copy the notes'));
    expect(got, allOf(startsWith('Here is a note'), contains('One last')));

    // kept for the next start
    lab.shell.settings.saveNow();
    final again = Settings(lab.shell.settings.folder)..load();
    expect(again.notes[lab.desk.path]!.single.text, 'One last');
    await lab.close();
  });

  testWidgets('takes several lines at once', (t) async {
    final lab = await Lab.open(t);
    Finder at(int n) => find.bySemanticsLabel('Write about line $n').first;

    Future<void> drag(Offset from, Offset to, {String? shot}) async {
      final mouse = await t.startGesture(from, kind: PointerDeviceKind.mouse);
      for (var i = 1; i < 6; i++) {
        await mouse.moveTo(Offset.lerp(from, to, i / 5)!);
        await t.pump();
      }
      if (shot != null) await lab.shot(shot);
      await mouse.up();
      await lab.rest();
    }

    // on a commit, upwards, over a removed line
    await lab.until(() => lab.desk.diff != null, 'the commit');
    await lab.rest();
    await drag(t.getCenter(at(7)), t.getCenter(at(5)), shot: 'notes-drag');
    expect(find.textContaining('lines 5 to 7'), findsOneWidget);
    await lab.shot('notes-ask');
    await write(lab, 'All of this');
    expect(find.text('Your note on lines 5 to 7'), findsOneWidget);
    expect(lab.shell.notes.single.quote.split('\n').map((l) => l[0]).join(), ' -+ ');

    // with Shift, past that note
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await lab.tap(at(4));
    await lab.tap(at(9));
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await write(lab, 'And more');
    expect(find.text('Your note on lines 4 to 9'), findsOneWidget);
    await lab.shot('notes-several');

    // side by side, each side by itself
    lab.shell.showDiffs(sideBySide: true);
    await lab.rest();
    await drag(t.getCenter(find.bySemanticsLabel('Write about line 6').last), t.getCenter(find.bySemanticsLabel('Write about line 8').last));
    await write(lab, 'On the right');
    expect((lab.shell.notes.last.line, lab.shell.notes.last.end, lab.shell.notes.last.quote), (6, 8, ''));

    // in Changes side by side, where a click still ticks
    await lab.tap(find.textContaining('Changes'));
    await lab.tap('sounds.ts');
    await lab.until(() => lab.desk.changeDiff?.path.endsWith('sounds.ts') ?? false, 'the lines');
    await lab.rest();
    final added = find.bySemanticsLabel(RegExp('^Added, included'));
    final first = t.getTopLeft(added.first) + const Offset(20, 12), last = t.getTopLeft(added.last) + const Offset(20, 12);
    await t.tapAt(first, kind: PointerDeviceKind.mouse);
    await lab.rest();
    expect(lab.desk.ticksOf(lab.desk.opened!).partly, isTrue);
    await t.tapAt(t.getTopLeft(find.bySemanticsLabel(RegExp('^Added, left out'))) + const Offset(20, 12), kind: PointerDeviceKind.mouse);
    await lab.rest();
    expect(lab.desk.ticksOf(lab.desk.opened!).partly, isFalse);
    await drag(first, last, shot: 'notes-drag-split');
    await write(lab, 'Both of these');
    expect((lab.shell.notes.last.line, lab.shell.notes.last.end, lab.shell.notes.last.quote), (5, 7, ''), reason: 'only what is on that side');
    expect(lab.desk.ticksOf(lab.desk.opened!).partly, isFalse, reason: 'dragging ticks nothing');
    lab.shell.showDiffs(sideBySide: false);
    await lab.rest();

    // and the menu takes the whole change
    final before = lab.shell.notes.length;
    await t.tap(find.byWidgetPredicate((w) => w is TickLine && w.onTap != null).first, buttons: kSecondaryButton);
    await lab.rest();
    await lab.tap('Write a note on this change');
    await write(lab, 'The whole change');
    expect(lab.shell.notes, hasLength(before + 1));
    await drag(t.getTopLeft(find.byType(TickLine).first) + const Offset(10, 10), t.getTopLeft(find.byType(TickLine).at(2)) + const Offset(10, 10));
    await write(lab, 'Three lines');
    await lab.shot('notes-several-changes');
    await lab.tap('${before + 2} notes for Claude');
    await lab.rest();
    await lab.shot('notes-several-list');
    await lab.close();
  });

  testWidgets('has room in a small window, and when nothing changed', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560));
    await lab.tap(find.textContaining('Changes'));
    await lab.until(() => find.byType(TickLine).evaluate().isNotEmpty, 'the lines');
    await lab.tap(find.bySemanticsLabel('Write about line 1').first);
    await write(lab, 'A long note that says a lot about this line, and goes on and on until it needs more than one line of its own to fit in here');
    await lab.shot('notes-small');
    await lab.git(['stash', '-u']);
    await lab.refresh();
    await lab.until(() => lab.desk.changes!.isEmpty, 'the clean folder');
    await lab.rest();
    expect(find.text('1 note for Claude'), findsOneWidget);
    await lab.shot('notes-nothing');
    await lab.tap('1 note for Claude');
    await lab.rest();
    await lab.shot('notes-small-list');
    await lab.close();
  });
}
