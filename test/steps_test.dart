import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/model/shell.dart';

import 'lab.dart';

/// Taking things back with Ctrl+Z, right away and much later.
void main() {
  setUpAll(wake);

  const before = 'Warn crews 40 minutes before the tide turns';
  Future<String> last(Lab lab) => lab.git(['log', '-1', '--format=%s']);

  Future<void> commit(Lab lab, String text) async {
    await lab.tap(find.textContaining('Changes'));
    await lab.t.enterText(find.byType(EditableText).last, text);
    await lab.rest();
    await lab.ctrl(LogicalKeyboardKey.enter);
    expect(await last(lab), text);
  }

  /// Until the message is gone.
  Future<void> later(Lab lab) async {
    await lab.t.pump(const Duration(seconds: 10));
    await lab.rest();
    expect(lab.shell.message, null);
  }

  testWidgets('takes back what the message is about at once', (t) async {
    final lab = await Lab.open(t);
    await commit(lab, 'Too early');
    expect(lab.desk.changes, isEmpty);
    await lab.ctrl(LogicalKeyboardKey.keyZ);
    expect(await last(lab), before);
    expect(find.text('Undone: Committed "Too early"'), findsOneWidget);
    expect(lab.desk.message.text, 'Too early');
    expect(lab.desk.steps, isEmpty);
    await lab.close();
  });

  testWidgets('shows what it would be once the message is gone', (t) async {
    final lab = await Lab.open(t);
    await lab.ctrl(LogicalKeyboardKey.keyZ);
    expect(find.text('There is nothing to undo yet.'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await commit(lab, 'One');
    await lab.write('notes.txt', 'more\n');
    await lab.refresh();
    await commit(lab, 'Two');
    await later(lab);
    await lab.ctrl(LogicalKeyboardKey.keyZ);
    expect(await last(lab), 'Two');
    expect(find.text('Committed "Two"'), findsOneWidget);
    expect(find.textContaining('There are other commits since'), findsOneWidget);
    await lab.shot('steps');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    expect(await last(lab), 'One');
    // now the one before can be undone, too
    await later(lab);
    await lab.ctrl(LogicalKeyboardKey.keyZ);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    expect(await last(lab), before);
    await lab.close();
  });

  testWidgets('leaves the text you type to the field', (t) async {
    final lab = await Lab.open(t);
    await commit(lab, 'Stays');
    await lab.tap(find.textContaining('Changes'));
    await lab.write('notes.txt', 'more\n');
    await lab.refresh();
    await t.showKeyboard(find.byType(EditableText).last);
    await lab.ctrl(LogicalKeyboardKey.keyZ);
    expect(await last(lab), 'Stays');
    expect(find.text('There is nothing to undo yet.'), findsNothing);
    await lab.close();
  });

  testWidgets('leaves alone what a server has by now', (t) async {
    final lab = await Lab.open(t);
    await commit(lab, 'Out in the world');
    await lab.tap(find.textContaining('Push '));
    await later(lab);
    expect(lab.desk.held(lab.desk.steps.single), 'It is on origin/storm-alerts by now');
    await lab.ctrl(LogicalKeyboardKey.keyZ);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    expect(await last(lab), 'Out in the world');
    await lab.close();
  });

  testWidgets('never deletes a branch that got commits', (t) async {
    final lab = await Lab.open(t);
    var done = false;
    lab.desk.newBranch('fresh').whenComplete(() => done = true);
    await lab.until(() => done, 'the branch');
    await commit(lab, 'On the new branch');
    final started = lab.desk.steps.last;
    expect(started.needs, Needs.place);
    lab.desk.takeBack(started);
    await lab.rest();
    expect(lab.shell.message!.trouble, true);
    expect(await lab.git(['branch', '--show-current']), 'fresh');
    expect(await last(lab), 'On the new branch');
    await lab.close();
  });

  testWidgets('brings thrown away changes back after other commits', (t) async {
    final lab = await Lab.open(t);
    final text = lab.read('notes.txt');
    lab.desk.discard([lab.desk.changes!.firstWhere((c) => c.file.path == 'notes.txt')]);
    await lab.rest();
    expect(lab.exists('notes.txt'), false);
    await commit(lab, 'Something else');
    await later(lab);
    lab.desk.takeBack(lab.desk.steps.last);
    await lab.rest();
    expect(lab.read('notes.txt'), text);
    expect(lab.shell.screen, Screen.history);
    await lab.close();
  });
}
