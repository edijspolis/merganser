import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/look/field.dart';
import 'package:merganser/look/zoom.dart';
import 'package:merganser/model/filter.dart';
import 'package:merganser/model/settings.dart';

import 'lab.dart';

Finder _field(String label) => find.descendant(of: find.byWidgetPredicate((w) => w is Field && w.label == label), matching: find.byType(EditableText));

void main() {
  setUpAll(wake);

  test('reads what you type', () {
    CommitFilter f(String s) => CommitFilter.parse(s);
    expect(f('fix "storm alert" author:Mara file:src/').words, ['fix', 'storm alert']);
    expect((f('author:"Mara Lindqvist" x').author, f('By AUTHOR:mara').author, f('author:mara author:lind').author), ('Mara Lindqvist', 'mara', 'mara lind'));
    expect((f('after:2026 before:today').since, f('after:2026 before:today').until), ('2026', 'today'));
    // still typing
    expect((f('author:').isEmpty, f('author:"Mara L').author, f('"storm al').words.single), (true, 'Mara L', 'storm al'));
    // words that only look like parts
    expect(f('fix: http://x coauthor:me').words, ['fix:', 'http://x', 'coauthor:me']);
    expect((f('"file:x"').words.single, f('"file:x"').file), ('file:x', ''));
    for (final s in ['fix "storm alert" author:"Mara Lindqvist" since:7d until:2026-12-31 file:src/a', '"file:x" y', 'a b']) {
      expect(f(s).text, s);
    }
  });

  test('knows days', () {
    final now = DateTime(2026, 3, 1, 15);
    (DateTime, DateTime)? d(String s) => CommitFilter.daysOf(s, now: now);
    expect(d('2026-12-31'), (DateTime(2026, 12, 31), DateTime(2027)));
    expect((d('2026-02'), d('2025')), ((DateTime(2026, 2), DateTime(2026, 3)), (DateTime(2025), DateTime(2026))));
    expect((d('today'), d('Yesterday')), ((DateTime(2026, 3), DateTime(2026, 3, 2)), (DateTime(2026, 2, 28), DateTime(2026, 3))));
    expect((d('7d')!.$1, d('2w')!.$1, d('1y')!.$1), (DateTime(2026, 2, 22), DateTime(2026, 2, 15), DateTime(2025, 3)));
    for (final s in ['', '2026-1x', '2026-13', '2026-06-31', '2026-00-01', 'soon', '20', '31.12.2026']) {
      expect(d(s), null, reason: s);
    }
    expect((CommitFilter.parse('since:2026-1x').unclear, CommitFilter.parse('since:2026-12').unclear), (true, false));
  });

  test('grows as far as there is room', () {
    double z(double w, double width, double height) => ZoomBinding.fitting(w, Size(width, height));
    expect((z(1.5, 1920, 1080), z(1.5, 1125, 900), z(1.5, 800, 500), z(.9, 800, 500)), (1.5, 1.25, 1.0, .9));
  });

  testWidgets('filters by author, date and file', (t) async {
    final lab = await Lab.open(t);
    List<String> shown() => [for (final r in lab.desk.hits!) lab.desk.row(r).author];
    unawaited(lab.desk.search('author:mara'));
    await lab.rest();
    final mara = lab.desk.hits!.length;
    expect(shown().toSet(), {'Mara Lindqvist'});
    unawaited(lab.desk.search('author:mara file:src/'));
    await lab.rest();
    expect(lab.desk.hits!.length, inInclusiveRange(1, mara));
    unawaited(lab.desk.search('since:2'));
    await lab.rest();
    expect((lab.desk.hits, find.text('Which day?').evaluate().length), (null, 1));
    unawaited(lab.desk.search('until:2001'));
    await lab.rest();
    expect(lab.desk.hits, isEmpty);
    expect(find.text('None found'), findsOneWidget);
    await lab.close();
  });

  for (final (name, size) in [('', const Size(1440, 900)), ('-narrow', const Size(900, 600))]) {
    testWidgets('writes the filter for you$name', (t) async {
      final lab = await Lab.open(t, size: size);
      await lab.tap(find.bySemanticsLabel('Filter by author, date or file').first);
      await lab.until(() => find.text('Mara Lindqvist').evaluate().isNotEmpty, 'the people');
      await lab.shot('sieve$name');
      await lab.tap('Mara Lindqvist');
      expect(lab.desk.filter, 'author:"Mara Lindqvist"');
      final all = lab.desk.hits!.length;
      expect(find.text('$all commits found'), findsOneWidget);
      await lab.tap('Today');
      expect(lab.desk.filter, 'author:"Mara Lindqvist" since:today');
      await lab.tap('Any time');
      await t.enterText(_field('File or folder'), 'src/');
      await lab.rest();
      expect(lab.desk.filter, 'author:"Mara Lindqvist" file:src/');
      await t.enterText(_field('Until'), '2026-1x');
      await lab.rest();
      expect(find.textContaining('Write a day like'), findsOneWidget);
      await t.enterText(_field('Until'), '');
      await lab.rest();
      await lab.shot('sieve-filled$name');
      await lab.tap('Done');
      await lab.shot('sieve-after$name');
      // it is there again when you come back
      lab.shell.filterForm!();
      await lab.rest();
      expect(find.text('Mara Lindqvist'), findsWidgets);
      await lab.tap('Clear');
      expect((lab.desk.filter, lab.desk.hits), ('', null));
      expect(find.text('All commits are shown.'), findsOneWidget);
      await lab.close();
    });
  }

  testWidgets('remembers the text size', (t) async {
    final lab = await Lab.open(t);
    Future<void> press(LogicalKeyboardKey key) async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(key);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await lab.rest();
    }

    await press(LogicalKeyboardKey.equal);
    expect(lab.shell.settings.textSize, 110);
    for (var i = 0; i < 6; i++) {
      await press(LogicalKeyboardKey.minus);
    }
    expect(lab.shell.settings.textSize, 90);
    await press(LogicalKeyboardKey.comma);
    await lab.tap('125%');
    await lab.shot('settings-size');
    expect(lab.shell.settings.textSize, 125);
    lab.shell.settings.saveNow();
    expect((Settings(lab.shell.settings.folder)..load()).textSize, 125);
    await lab.close();
  });
}
