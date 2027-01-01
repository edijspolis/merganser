import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/look/tap.dart';
import 'package:merganser/model/folders.dart';
import 'package:merganser/model/settings.dart';

import 'lab.dart';

/// Changed files in their folders.
void main() {
  List<String> tree(List<String> paths, [Set<String> folded = const {}]) => [
    for (final l in folderLines(paths, folded))
      '${'  ' * l.depth}${switch (l) {
        ListedFile(:final at) => paths[at].split('/').last,
        FolderHead(:final name, :final length, :final folded) => '$name/ $length${folded ? ' folded' : ''}',
      }}',
  ];

  test('puts files into their folders', () {
    const paths = ['a.txt', 'lib/deep/er/x', 'lib/deep/er/y', 'lib/z', 'lib-x/a', 'only/one/in/here', 'z'];
    expect(tree(paths), ['a.txt', 'lib/ 3', '  deep/er/ 2', '    x', '    y', '  z', 'lib-x/ 1', '  a', 'only/one/in/ 1', '  here', 'z']);
    expect(tree(paths, {'lib/deep/er', 'only/one/in', 'gone'}), ['a.txt', 'lib/ 3', '  deep/er/ 2 folded', '  z', 'lib-x/ 1', '  a', 'only/one/in/ 1 folded', 'z']);
    expect(tree(paths, {'lib', 'lib/deep/er'}).take(3), ['a.txt', 'lib/ 3 folded', 'lib-x/ 1']);
    expect(tree(const []), isEmpty);
    // the same name in other letters is another folder, and every file is there once
    expect(tree(['Src/a', 'src/b', 'Src/c']), ['Src/ 1', '  a', 'src/ 1', '  b', 'Src/ 1', '  c']);
  });

  group('on the screen', () {
    setUpAll(wake);

    Future<Lab> open(WidgetTester t, {int more = 0, Size size = const Size(1440, 900)}) async {
      final lab = await Lab.open(t, size: size);
      for (var i = 0; i < more; i++) {
        await lab.write('gulls/gull-${'$i'.padLeft(2, '0')}.txt', 'gull $i\n');
      }
      if (more > 0) await lab.refresh();
      await lab.tap(find.textContaining('Changes'));
      await lab.tap(find.bySemanticsLabel('More').first);
      await lab.tap('Folders');
      expect(lab.shell.settings.rows, FileRows.folders);
      return lab;
    }

    List<String> ticked(Lab lab) => [
      for (final c in lab.desk.changes!)
        if (lab.desk.ticksOf(c).on) c.file.path,
    ];
    Finder box(String folder) => find.bySemanticsLabel('Include everything in $folder in the commit');
    TickBox state(Lab lab, String folder) => lab.t.widget<TickBox>(find.descendant(of: box(folder), matching: find.byType(TickBox)).first);
    Future<void> key(Lab lab, LogicalKeyboardKey k, {bool shift = false}) async {
      if (shift) await lab.t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await lab.t.sendKeyEvent(k);
      if (shift) await lab.t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await lab.rest();
    }

    testWidgets('ticks a whole folder, and says when only some of it is ticked', (t) async {
      final lab = await open(t);
      await lab.shot('folders');
      expect((state(lab, 'src').on, state(lab, 'src').partly), (true, false));
      await lab.tap(box('src/chart'));
      expect(ticked(lab), ['notes.txt', 'src/alerts/sounds.ts']);
      expect((state(lab, 'src').on, state(lab, 'src').partly), (true, true));
      expect(state(lab, 'src/chart').on, false);
      await lab.shot('folders-partly');
      // the missing ones first, then all of them
      await lab.tap(box('src'));
      expect(ticked(lab), hasLength(4));
      await lab.tap(box('src'));
      expect(ticked(lab), ['notes.txt']);
      // a folded folder is ticked all the same
      await lab.tap('chart');
      expect(find.textContaining('curve.ts'), findsNothing);
      expect(find.textContaining('sounds.ts'), findsOneWidget);
      await lab.tap(box('src/chart'));
      expect(ticked(lab), ['notes.txt', 'src/chart/curve.ts', 'src/chart/gusts.ts']);
      await t.enterText(find.byType(EditableText).last, 'Charts');
      await lab.rest();
      await lab.tap('Commit 3 files to storm-alerts');
      expect((await lab.git(['show', '--name-only', '--format=', 'HEAD'])).split('\n'), ['notes.txt', 'src/chart/curve.ts', 'src/chart/gusts.ts']);
      await lab.close();
    });

    testWidgets('walks, folds and ticks with the keyboard', (t) async {
      final lab = await open(t);
      await key(lab, LogicalKeyboardKey.home);
      expect(lab.desk.openChange, 'notes.txt');
      // onto src, where the open file stays
      await key(lab, LogicalKeyboardKey.arrowDown);
      expect(lab.desk.openChange, 'notes.txt');
      await key(lab, LogicalKeyboardKey.space);
      expect(ticked(lab), ['notes.txt']);
      await lab.shot('folders-keys');
      await key(lab, LogicalKeyboardKey.arrowDown);
      await key(lab, LogicalKeyboardKey.arrowDown);
      expect(lab.desk.openChange, 'src/alerts/sounds.ts');
      // out to its folder, fold it, and go on below it
      await key(lab, LogicalKeyboardKey.arrowLeft);
      await key(lab, LogicalKeyboardKey.arrowLeft);
      expect(lab.desk.folds, {'src/alerts'});
      await key(lab, LogicalKeyboardKey.arrowDown);
      await key(lab, LogicalKeyboardKey.arrowDown);
      expect(lab.desk.openChange, 'src/chart/curve.ts');
      // up again, past nothing that is hidden
      await key(lab, LogicalKeyboardKey.arrowUp);
      await key(lab, LogicalKeyboardKey.arrowUp);
      await key(lab, LogicalKeyboardKey.space);
      expect(ticked(lab), ['notes.txt', 'src/alerts/sounds.ts']);
      await key(lab, LogicalKeyboardKey.arrowRight);
      expect(lab.desk.folds, isEmpty);
      // picking goes over the folders
      await key(lab, LogicalKeyboardKey.home);
      await key(lab, LogicalKeyboardKey.arrowDown, shift: true);
      await key(lab, LogicalKeyboardKey.arrowDown, shift: true);
      expect([for (final c in lab.desk.pickedFiles) c.file.path], ['notes.txt', 'src/alerts/sounds.ts', 'src/chart/curve.ts']);
      await key(lab, LogicalKeyboardKey.end);
      expect(lab.desk.openChange, 'src/chart/gusts.ts');
      // what is opened from elsewhere can be seen
      lab.desk.fold(['src'], true);
      await lab.rest();
      expect(find.textContaining('gusts.ts   '), findsNothing);
      unawaited(lab.desk.showChange('src/chart/curve.ts'));
      await lab.rest();
      expect(lab.desk.folds, isEmpty);
      await lab.close();
    });

    testWidgets('does things with a folder, and filters', (t) async {
      final lab = await open(t, more: 12);
      Future<void> menu(String folder) async {
        await t.tapAt(t.getCenter(find.text(folder).first), buttons: kSecondaryButton);
        await lab.rest();
      }

      await key(lab, LogicalKeyboardKey.home);
      await key(lab, LogicalKeyboardKey.end);
      await menu('alerts');
      expect(find.text('Stash this file'), findsOneWidget);
      await key(lab, LogicalKeyboardKey.escape);
      await key(lab, LogicalKeyboardKey.home);
      await menu('gulls');
      await lab.shot('folders-menu');
      await lab.tap('Throw away the changes to 12 files');
      expect(lab.exists('gulls/gull-03.txt'), false);
      await lab.tap('Undo');
      expect(lab.exists('gulls/gull-03.txt'), true);
      await menu('gulls');
      await lab.tap('Fold all folders');
      expect(find.textContaining('curve.ts'), findsNothing);
      await lab.shot('folders-folded');
      // what is found isn't hidden in a folded folder
      final filter = find.byWidgetPredicate((w) => w is EditableText && w.controller == lab.desk.fileFilter);
      await t.enterText(filter, 'curve');
      await lab.rest();
      expect(find.textContaining('curve.ts   '), findsOneWidget);
      expect(find.text('src/chart'), findsOneWidget);
      await t.enterText(filter, '');
      await lab.rest();
      expect(lab.desk.folds, {'src', 'src/alerts', 'src/chart', 'gulls'}, reason: 'what you folded stays so');
      await menu('gulls');
      await lab.tap('Unfold all folders');
      expect(lab.desk.folds, isEmpty);
      // another way of listing them keeps the open file in sight
      lab.shell.showRows(FileRows.roomy);
      await lab.rest();
      expect(find.text('gulls'), findsNothing);
      await lab.close();
    });

    testWidgets('sorts by number, and the same before and after a commit', (t) async {
      final lab = await open(t);
      const names = ['mods/f2.js', 'mods/f800.js', 'mods/F801.js', 'mods/f10400.js', 'Modt/b.js', 'mods/a.js'];
      for (final n in names) {
        await lab.write(n, 'x\n');
      }
      await lab.refresh();
      // no two that only differ in capital letters, as macOS and Windows take those for one
      const right = ['mods/a.js', 'mods/f2.js', 'mods/f800.js', 'mods/F801.js', 'mods/f10400.js', 'Modt/b.js'];
      List<String> mods(Iterable<String> all) => [
        for (final p in all)
          if (p.toLowerCase().startsWith('mod')) p,
      ];
      expect(mods(lab.desk.changes!.map((c) => c.file.path)), right);
      await lab.shot('folders-numbers');
      await lab.git(['add', 'mods', 'Modt']);
      await lab.git(['commit', '-qm', 'Numbers']);
      await lab.refresh();
      await lab.tap('History');
      await lab.tap(find.text('Numbers').first);
      await lab.until(() => lab.desk.info?.title == 'Numbers', 'the commit');
      expect(mods(lab.desk.info!.files.map((f) => f.path)), right);
      await lab.close();
    });

    testWidgets('fits into a small window', (t) async {
      final lab = await open(t, more: 12, size: const Size(900, 600));
      await lab.shot('folders-small');
      await lab.close();
    });
  });
}
