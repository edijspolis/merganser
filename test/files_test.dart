import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/engine/api/types.dart';
import 'package:merganser/model/settings.dart';

import 'lab.dart';

/// Walking through the changed files, finding some of them, and doing something with several at once.
void main() {
  setUpAll(wake);

  Future<Lab> open(WidgetTester t, {int more = 0}) async {
    final lab = await Lab.open(t);
    for (var i = 0; i < more; i++) {
      await lab.write('gulls/gull-${'$i'.padLeft(2, '0')}.txt', 'gull $i\n');
    }
    if (more > 0) await lab.refresh();
    await lab.tap(find.textContaining('Changes'));
    expect(find.text('${4 + more} files changed'), findsOneWidget);
    return lab;
  }

  List<String> paths(Lab lab) => [for (final c in lab.desk.changes!) c.file.path];
  List<String> picked(Lab lab) => [for (final c in lab.desk.pickedFiles) c.file.path];
  ChangeInfo change(Lab lab, String path) => lab.desk.changes!.firstWhere((c) => c.file.path == path);
  Finder filter(Lab lab) => find.byWidgetPredicate((w) => w is EditableText && w.controller == lab.desk.fileFilter);

  Future<void> key(Lab lab, LogicalKeyboardKey k, {bool shift = false}) async {
    if (shift) await lab.t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await lab.t.sendKeyEvent(k);
    if (shift) await lab.t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await lab.rest();
  }

  Future<void> tapWith(Lab lab, LogicalKeyboardKey held, String name) async {
    await lab.t.sendKeyDownEvent(held);
    await lab.tap(find.text(name).first);
    await lab.t.sendKeyUpEvent(held);
  }

  testWidgets('walks through the files with the keyboard', (t) async {
    final lab = await open(t, more: 20);
    final all = paths(lab);
    // the new files came in above the open one
    expect(lab.desk.openChange, 'notes.txt');
    await key(lab, LogicalKeyboardKey.home);
    expect(lab.desk.openChange, all.first);
    await key(lab, LogicalKeyboardKey.arrowUp);
    expect(lab.desk.openChange, all.first);
    await key(lab, LogicalKeyboardKey.arrowDown);
    expect(lab.desk.openChange, all[1]);
    expect(lab.desk.changeDiff!.path, all[1]);
    await lab.shot('files-keys');
    // Space ticks what is open
    final before = lab.desk.ticksOf(lab.desk.opened!).on;
    await key(lab, LogicalKeyboardKey.space);
    expect(lab.desk.ticksOf(lab.desk.opened!).on, !before);
    await key(lab, LogicalKeyboardKey.space);
    expect(lab.desk.ticksOf(lab.desk.opened!).on, before);
    // as fast as a held key, and still the right one is shown
    for (var i = 0; i < 12; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    }
    await lab.until(() => lab.desk.changeDiff?.path == all[13], 'the last one to be read');
    await key(lab, LogicalKeyboardKey.end);
    expect(lab.desk.openChange, all.last);
    expect(find.text(all.last.split('/').last).hitTestable(), findsWidgets);
    await key(lab, LogicalKeyboardKey.home);
    expect(lab.desk.openChange, all.first);
    await lab.close();
  });

  testWidgets('types a space into the message without ticking anything', (t) async {
    final lab = await open(t);
    final before = lab.desk.ticked;
    await t.tap(find.byType(EditableText).last);
    await key(lab, LogicalKeyboardKey.space);
    await key(lab, LogicalKeyboardKey.arrowDown);
    expect(lab.desk.ticked, before);
    expect(lab.desk.openChange, paths(lab).first);
    await lab.close();
  });

  testWidgets('filters the files, and says what is hidden but ticked', (t) async {
    final lab = await open(t);
    // a few files need no filter until you ask for one
    expect(filter(lab), findsNothing);
    await lab.ctrl(LogicalKeyboardKey.keyF);
    expect(filter(lab), findsOneWidget);
    await t.enterText(filter(lab), 'NOTES');
    await lab.rest();
    expect(find.text('1 of 4 files'), findsOneWidget);
    expect(lab.desk.openChange, 'notes.txt');
    expect(lab.desk.changeDiff!.path, 'notes.txt');
    await lab.tap(find.textContaining(RegExp('^(Unt|T)ick 1\$')));
    expect(lab.desk.ticksOf(change(lab, 'notes.txt')).on, isFalse);
    expect(lab.desk.ticked, 3, reason: 'the hidden ones stay as they are');
    expect(find.textContaining('3 ticked files aren\'t on the list'), findsOneWidget);
    await lab.shot('files-filter');
    await t.enterText(filter(lab), 'zzz');
    await lab.rest();
    expect(find.text('No changed file has that in its name.'), findsOneWidget);
    await key(lab, LogicalKeyboardKey.escape);
    expect(filter(lab), findsNothing);
    expect(find.text('4 files changed'), findsOneWidget);
    await lab.close();
  });

  testWidgets('goes from the filter to the files it found', (t) async {
    final lab = await open(t, more: 10);
    expect(filter(lab), findsOneWidget, reason: 'there are many files');
    await t.tap(filter(lab));
    await t.enterText(filter(lab), 'gull 0');
    await lab.rest();
    expect(find.text('10 of 14 files'), findsOneWidget);
    await key(lab, LogicalKeyboardKey.arrowDown);
    await key(lab, LogicalKeyboardKey.arrowDown);
    expect(lab.desk.openChange, 'gulls/gull-01.txt');
    // all that can be seen, and nothing else
    await lab.ctrl(LogicalKeyboardKey.keyA);
    expect(picked(lab), hasLength(10));
    await key(lab, LogicalKeyboardKey.escape);
    expect(lab.desk.severalFiles, isFalse);
    expect(lab.desk.fileFilter.text, 'gull 0');
    await lab.close();
  });

  testWidgets('picks several files, and ticks them together', (t) async {
    final lab = await open(t, more: 5);
    final all = paths(lab);
    await key(lab, LogicalKeyboardKey.home);
    await key(lab, LogicalKeyboardKey.arrowDown, shift: true);
    await key(lab, LogicalKeyboardKey.arrowDown, shift: true);
    expect(picked(lab), all.sublist(0, 3));
    expect(find.text('3 files picked'), findsOneWidget);
    await key(lab, LogicalKeyboardKey.arrowUp, shift: true);
    expect(picked(lab), all.sublist(0, 2));
    lab.desk.tickAll(true);
    lab.desk.tick(lab.desk.changes!.first, false);
    // the missing ones first, then all of them
    await key(lab, LogicalKeyboardKey.space);
    expect(lab.desk.ticked, all.length);
    await key(lab, LogicalKeyboardKey.space);
    expect(lab.desk.ticked, all.length - 2);
    await key(lab, LogicalKeyboardKey.arrowDown);
    expect(lab.desk.severalFiles, isFalse);
    await tapWith(lab, LogicalKeyboardKey.controlLeft, 'gull-02.txt');
    await tapWith(lab, LogicalKeyboardKey.controlLeft, 'gull-04.txt');
    expect(picked(lab), hasLength(3));
    await lab.shot('files-picked');
    await tapWith(lab, LogicalKeyboardKey.controlLeft, 'gull-04.txt');
    expect(picked(lab), hasLength(2));
    // what a filter hides isn't picked any more
    await t.enterText(filter(lab), 'gull-02');
    await lab.rest();
    expect(lab.desk.severalFiles, isFalse);
    await lab.close();
  });

  testWidgets('stashes and throws away several files, and takes it back', (t) async {
    final lab = await open(t, more: 6);
    Future<void> menu(String entry) async {
      await t.tapAt(t.getCenter(find.text('gull-02.txt').first), buttons: kSecondaryButton);
      await lab.rest();
      await lab.shot('files-menu');
      await lab.tap(entry);
    }

    Future<void> pick() async {
      await lab.tap(find.text('gull-01.txt').first);
      await tapWith(lab, LogicalKeyboardKey.shiftLeft, 'gull-03.txt');
      expect(picked(lab), ['gulls/gull-01.txt', 'gulls/gull-02.txt', 'gulls/gull-03.txt']);
    }

    List<bool> there() => [for (var i = 0; i < 6; i++) lab.exists('gulls/gull-0$i.txt')];
    const gone = [true, false, false, false, true, true];

    await pick();
    lab.desk.tick(change(lab, 'gulls/gull-02.txt'), false);
    await menu('Throw away the changes to 3 files');
    expect(there(), gone);
    expect(lab.desk.severalFiles, isFalse);
    expect(lab.desk.openChange, 'gulls/gull-04.txt', reason: 'it took their place');
    await lab.tap('Undo');
    expect(there(), everyElement(isTrue));

    await pick();
    // ticked or not, all of them go
    lab.desk.tick(change(lab, 'gulls/gull-02.txt'), false);
    await menu('Stash these 3 files');
    expect(there(), gone);
    expect(await lab.git(['stash', 'list']), isNotEmpty);
    await lab.tap('Undo');
    expect(there(), everyElement(isTrue));
    expect(await lab.git(['stash', 'list']), isEmpty);

    // the menu of a file that isn't picked is about that file only
    await pick();
    await t.tapAt(t.getCenter(find.text('gull-05.txt').first), buttons: kSecondaryButton);
    await lab.rest();
    expect(find.text('Copy the path'), findsOneWidget);
    expect(lab.desk.severalFiles, isFalse);
    await lab.close();
  });

  testWidgets('compact rows show more files, and everything still works', (t) async {
    final lab = await open(t, more: 40);
    final all = paths(lab);
    // the names are in one text with the folders
    Finder row(String path) => find.textContaining(path.split('/').last).hitTestable();
    int seen() => all.where((p) => p.startsWith('gulls/') && row(p).evaluate().isNotEmpty).length;
    await key(lab, LogicalKeyboardKey.home);
    await lab.shot('files-roomy');
    final before = seen();
    await lab.tap(find.bySemanticsLabel('More').first);
    await lab.tap('Compact rows');
    await lab.shot('files-compact');
    expect(seen(), greaterThan(before * 3 ~/ 2));
    expect(lab.shell.settings.rows, FileRows.compact);
    // clicking, picking, ticking and walking go by the new height
    await lab.tap(row(all[2]));
    expect(lab.desk.openChange, all[2]);
    await key(lab, LogicalKeyboardKey.arrowDown, shift: true);
    expect(picked(lab), all.sublist(2, 4));
    await lab.shot('files-compact-picked');
    await key(lab, LogicalKeyboardKey.escape);
    final on = lab.desk.ticksOf(change(lab, all[5])).on;
    await lab.tap(find.bySemanticsLabel('Include ${all[5]} in the commit'));
    expect(lab.desk.ticksOf(change(lab, all[5])).on, !on);
    await key(lab, LogicalKeyboardKey.end);
    expect(row(all.last), findsWidgets);
    await lab.shot('files-compact-end');
    // the same file stays on top with either height
    final list = Scrollable.of(t.element(find.bySemanticsLabel('Include ${all.last} in the commit')));
    list.position.jumpTo(38 * 10);
    await lab.rest();
    lab.shell.showRows(FileRows.roomy);
    await lab.rest();
    expect(list.position.pixels, 68 * 10);
    lab.shell.showRows(FileRows.compact);
    await lab.rest();
    expect(list.position.pixels, 38 * 10);
    await lab.close();
  });
}
