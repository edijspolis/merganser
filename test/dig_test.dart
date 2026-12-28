import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/look/code.dart';
import 'package:merganser/look/menu.dart';
import 'package:merganser/screens/dig.dart';

import 'lab.dart';

/// Searching the code of all commits, and looking through the files of an old one.
void main() {
  setUpAll(wake);

  Future<void> sees(Lab lab, Finder what) async {
    await lab.until(() => what.evaluate().isNotEmpty, '$what');
    await lab.rest();
  }

  Future<void> press(Lab lab, LogicalKeyboardKey key, {bool ctrl = false, bool shift = false}) async {
    if (ctrl) await lab.t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await lab.t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await lab.t.sendKeyEvent(key);
    if (shift) await lab.t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    if (ctrl) await lab.t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
  }

  Finder field(String label) => find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label);
  Future<void> type(Lab lab, String text) async {
    await lab.t.enterText(find.byType(EditableText).last, text);
    await lab.t.pump(const Duration(milliseconds: 500));
    await lab.rest();
  }

  /// What git finds, newest first.
  Future<List<String>> told(Lab lab, String text, [List<String> more = const []]) async => (await lab.git(['log', '--format=%s', '-S', text, ...more])).split('\n').where((l) => l.isNotEmpty).toList();

  testWidgets('finds the commits that added or removed a piece of code', (t) async {
    final lab = await Lab.open(t);
    for (final (text, message) in [('LEAD_MINUTES = 1;\n', 'Lead the way'), ('', 'Lead no more')]) {
      await lab.write('lead.ts', '${'// a line\n' * 60}$text');
      await lab.git(['add', 'lead.ts']);
      await lab.git(['commit', '-qm', message, '--', 'lead.ts']);
    }
    await lab.refresh();
    await press(lab, LogicalKeyboardKey.keyF, ctrl: true, shift: true);
    expect(find.textContaining('Type a name, a value'), findsOneWidget);
    await type(lab, 'LEAD_MINUTES = ');
    final all = await told(lab, 'LEAD_MINUTES =', ['--all']);
    expect(all.length, greaterThan(1));
    await sees(lab, find.text('${all.length} commits found'));
    for (final s in all) {
      expect(find.text(s), findsWidgets);
    }
    // the change shows where it is
    final line = find.byWidgetPredicate((w) => w is PlainDiffLine && w.line.marks.isNotEmpty && w.line.text.contains('LEAD_MINUTES ='));
    await sees(lab, line.hitTestable());
    await lab.shot('dig');
    await press(lab, LogicalKeyboardKey.arrowDown);
    await lab.shot('dig-second');
    await lab.tap('Side by side');
    await lab.shot('dig-split');
    await lab.tap('Unified');

    await lab.tap(find.text('Only ${lab.desk.hereName}'));
    final mine = await told(lab, 'LEAD_MINUTES =');
    await sees(lab, find.text(mine.length == 1 ? '1 commit found' : '${mine.length} commits found'));

    await type(lab, 'lead_minutes =');
    await sees(lab, find.text(mine.length == 1 ? '1 commit found' : '${mine.length} commits found'));
    await lab.tap('Match case');
    await sees(lab, find.text('No commit on ${lab.desk.hereName} added or removed this.'));
    await lab.shot('dig-none');
    await lab.tap('Any case');
    await sees(lab, find.text('Show the whole commit'));
    await lab.tap('Show the whole commit');
    expect(field('Code that was added or removed'), findsNothing);
    expect(lab.desk.info!.title, mine.first);
    await lab.close();
  });

  testWidgets('waits while a window over it reads a file', (t) async {
    final lab = await Lab.open(t);
    await t.runAsync(() async {
      for (var i = 0; i < 700; i++) {
        final r = await Process.run('git', ['commit', '-q', '--allow-empty', '--no-verify', '-m', 'Nothing $i'], workingDirectory: lab.repo);
        if (r.exitCode != 0) fail('${r.stderr}');
      }
    });
    await lab.refresh();
    await lab.until(() => lab.desk.count > 700, 'the commits');
    await press(lab, LogicalKeyboardKey.keyF, ctrl: true, shift: true);
    await t.enterText(find.byType(EditableText).last, 'LEAD_MINUTES');
    await t.pump(const Duration(milliseconds: 500));
    // something comes over it at once
    final over = showPaper(t.element(find.byType(EditableText).last), label: 'Over', width: 300, builder: (_) => const Text('Over it'));
    for (var i = 0; i < 20; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining(' found', skipOffstage: false), findsNothing);
    Navigator.of(t.element(find.text('Over it'))).pop();
    await over;
    await sees(lab, find.text('1 commit found'));
    await lab.close();
  });

  testWidgets('offers it when the filter finds nothing', (t) async {
    final lab = await Lab.open(t);
    await press(lab, LogicalKeyboardKey.keyF, ctrl: true);
    await t.enterText(find.byType(EditableText).first, 'SOUNDS.storm');
    await sees(lab, find.text('Search code'));
    await lab.shot('dig-offer');
    await lab.tap('Search code');
    await sees(lab, find.text('Show the whole commit'));
    expect(find.textContaining('added'), findsWidgets);
    await lab.close();
  });

  testWidgets('looks through the files of an old commit', (t) async {
    final lab = await Lab.open(t, size: const Size(1200, 760));
    final first = (await lab.git(['rev-list', '--max-parents=0', 'HEAD'])).split('\n').first;
    lab.desk.select(first);
    await lab.rest();
    await lab.more('Browse files');
    await sees(lab, find.text('All files at ${first.substring(0, 7)}'));
    await lab.shot('shelf');
    // every folder of the way is a way back
    await lab.tap(find.text(lab.desk.name).last);
    for (final name in (await lab.git(['ls-tree', '--name-only', first])).split('\n')) {
      expect(find.text(name), findsWidgets);
    }
    await lab.tap(find.text('src').last);
    final names = (await lab.git(['ls-tree', '--name-only', '$first:src'])).split('\n');
    for (final name in names) {
      expect(find.text(name), findsWidgets);
    }
    await press(lab, LogicalKeyboardKey.backspace);
    expect(find.text(names.first), findsNothing);
    // back on the folder it came from, so Enter goes in again
    await press(lab, LogicalKeyboardKey.enter);
    expect(find.text(names.first), findsWidgets);

    await type(lab, '.ts');
    final paths = (await lab.git(['ls-tree', '-r', '--name-only', first])).split('\n').where((p) => p.contains('.ts')).toList();
    await sees(lab, find.text(baseNameOf(paths.first)));
    await press(lab, LogicalKeyboardKey.arrowDown);
    await sees(lab, find.text('Save a copy'));
    await lab.shot('shelf-find');
    await type(lab, 'nothing like it');
    expect(find.text('No file here has that in its path.'), findsOneWidget);
    await lab.close();
  });

  testWidgets('saves a file from there', (t) async {
    final lab = await Lab.open(t);
    const path = 'src/alerts/schedule.ts';
    final old = (await lab.git(['log', '--format=%H', '--', path])).split('\n').last;
    lab.desk.select(old);
    await lab.rest();
    unawaited(lab.desk.openFile(path));
    await lab.rest();
    await lab.more('Browse files');
    await sees(lab, find.text('Save a copy'));
    final to = File('${lab.folder.path}/copy.ts'), text = await t.runAsync(() async => (await Process.run('git', ['show', '$old:$path'], workingDirectory: lab.repo)).stdout as String);
    String? asked;
    lab.shell.askPlace = (name) async {
      asked = name;
      return to.path;
    };
    await lab.tap('Save a copy');
    await sees(lab, find.text('Saved as ${to.path}'));
    expect(asked, 'schedule.ts');
    expect(to.readAsStringSync(), text);
    await lab.shot('shelf-saved');
    // it asks before it replaces something
    to.writeAsStringSync('mine');
    await lab.tap('Save a copy');
    await sees(lab, find.text('Replace copy.ts?'));
    await lab.shot('shelf-replace');
    await press(lab, LogicalKeyboardKey.escape);
    expect(to.readAsStringSync(), 'mine');
    await lab.tap('Save a copy');
    await sees(lab, find.text('Replace it'));
    await lab.tap('Replace it');
    await lab.until(() => to.readAsStringSync() == text, 'the file');
    await lab.rest();
    // and says when it can't
    lab.shell.askPlace = (_) async => '${lab.folder.path}/nowhere/copy.ts';
    await lab.tap('Save a copy');
    await sees(lab, find.textContaining("copy.ts couldn't be saved."));
    // the story of the file, as of this commit
    await lab.tap(find.text('Blame').last);
    await sees(lab, find.text('Up to now'));
    await lab.close();
  });

  testWidgets('fits into a narrow window', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560));
    await press(lab, LogicalKeyboardKey.keyF, ctrl: true, shift: true);
    await type(lab, 'LEAD_MINUTES');
    await sees(lab, find.text('Browse files').hitTestable());
    await lab.shot('dig-narrow');
    await lab.tap(find.text('Browse files').hitTestable());
    await sees(lab, find.text('Save a copy'));
    await lab.shot('shelf-narrow');
    await lab.close();
  });

  test('marks every place of the text in a line', () {
    expect(placesOf(RegExp(RegExp.escape('a.b'), caseSensitive: false, unicode: true), 'a.b axb A.B'), [0, 3, 8, 11]);
  });
}

String baseNameOf(String path) => path.split('/').last;
