import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';

import 'lab.dart';

/// Everything that was put aside for later.
void main() {
  setUpAll(wake);

  /// Three stashes, the oldest with everything the sample had changed, and one changed file.
  Future<Lab> open(WidgetTester t, {Size size = const Size(1440, 900)}) async {
    final lab = await Lab.open(t, size: size);
    Future<void> stash(String name, int minutes) async {
      final when = '${DateTime.now().millisecondsSinceEpoch ~/ 1000 - minutes * 60} +0200';
      await lab.git(['stash', 'push', '--quiet', '-u', '-m', name], env: {'GIT_COMMITTER_DATE': when, 'GIT_AUTHOR_DATE': when});
    }

    await stash('Gust warnings', 3000);
    await lab.write('README.md', 'Short\n');
    await stash('Shorter readme', 90);
    await lab.write('src/units.ts', 'export {};\n');
    await lab.write('ideas/žagars.md', 'New\n');
    await stash('No units', 5);
    await lab.write('todo.txt', 'x\n');
    await lab.refresh();
    lab.shell.goTo(Place.changes);
    await lab.rest();
    return lab;
  }

  List<String> names(Lab lab) => [for (final s in lab.desk.state.stashes) s.name];
  Future<void> menu(Lab lab, String name) => lab.tap(find.bySemanticsLabel('What to do with $name'));

  testWidgets('looks into any of them and brings it back', (t) async {
    final lab = await open(t);
    expect(names(lab), ['No units', 'Shorter readme', 'Gust warnings']);
    await lab.shot('stashes-button');
    await lab.tap('3 stashes');
    expect(find.text('4 files'), findsOneWidget);
    await lab.shot('stashes');
    await menu(lab, 'Shorter readme');
    await lab.shot('stashes-menu');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await lab.tap('Gust warnings');
    await lab.until(() => find.text('notes.txt').evaluate().isNotEmpty, 'the files of the stash');
    await lab.rest();
    await lab.shot('stash-inside');
    await lab.tap(find.text('notes.txt').first);
    expect(find.textContaining('ask Mara', findRichText: true), findsWidgets);
    // Escape goes one step back at a time
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    expect(find.text('Stashes'), findsOneWidget);
    await lab.tap('No units');
    await lab.until(() => find.text('žagars.md').evaluate().isNotEmpty, 'the files of the stash');
    await lab.rest();
    await lab.tap('žagars.md');
    await lab.tap('Bring it back');
    expect(find.text('Stashes'), findsNothing);
    expect((lab.exists('ideas/žagars.md'), lab.exists('todo.txt'), names(lab).join(', ')), (true, true, 'Shorter readme, Gust warnings'));
    await lab.close();
  });

  testWidgets('keeps a copy, deletes, and puts back', (t) async {
    final lab = await open(t);
    await lab.tap('3 stashes');
    await menu(lab, 'Shorter readme');
    await lab.tap('Bring back a copy');
    expect((lab.read('README.md'), names(lab).length), ('Short\n', 3));
    await lab.tap('3 stashes');
    await t.tap(find.text('Shorter readme'), buttons: kSecondaryButton);
    await lab.rest();
    await lab.tap('Delete');
    expect(names(lab), ['No units', 'Gust warnings']);
    await lab.tap('Undo');
    expect(names(lab), ['No units', 'Shorter readme', 'Gust warnings'], reason: 'it is back in its place');
    await lab.tap('3 stashes');
    await lab.tap('Delete all');
    await lab.shot('stashes-delete');
    await lab.tap('Delete all');
    expect((names(lab).length, await lab.git(['stash', 'list'])), (0, ''));
    await lab.tap('Undo');
    expect(names(lab), hasLength(3));
    await lab.close();
  });

  testWidgets('says what is in the way, and opens on a branch', (t) async {
    final lab = await open(t);
    await lab.write('README.md', 'Mine\n');
    await lab.refresh();
    await lab.tap('3 stashes');
    await menu(lab, 'Shorter readme');
    await lab.tap('Bring it back');
    expect(find.textContaining('Your changes to README.md are in the way'), findsOneWidget);
    expect((lab.read('README.md'), names(lab).length), ('Mine\n', 3));
    await lab.tap('3 stashes');
    await lab.tap('Stash what\'s changed');
    await t.enterText(find.byType(EditableText).last, 'My own readme');
    await lab.tap('Stash');
    expect(names(lab).first, 'My own readme');
    await lab.shot('stashes-nothing');
    await lab.tap('Look at all 4 stashes');
    await menu(lab, 'Shorter readme');
    await lab.tap('Open on a new branch');
    await t.enterText(find.byType(EditableText).last, 'short readme');
    await lab.tap('Open');
    expect((await lab.git(['branch', '--show-current']), lab.read('README.md'), names(lab).length), ('short-readme', 'Short\n', 3));
    await lab.close();
  });

  testWidgets('is there from the keyboard, and in a small window', (t) async {
    final lab = await open(t, size: const Size(760, 560));
    Future<void> finder(String text) async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyK);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await lab.rest();
      await t.enterText(find.byType(EditableText).last, text);
      await lab.rest();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await lab.rest();
    }

    await finder('all branches');
    expect(find.text('Which branch?'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await finder('look at 3 stashes');
    expect(find.text('Stashes'), findsOneWidget);
    await lab.shot('stashes-small');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    expect(find.text('All stashes'), findsOneWidget);
    await lab.shot('stash-inside-small');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    expect(find.text('All stashes'), findsNothing);
    await lab.close();
  });
}
