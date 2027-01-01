import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lab.dart';

/// Moving a branch to another commit.
void main() {
  setUpAll(wake);

  Future<void> pick(Lab lab, String id) async {
    lab.desk.select(id);
    await lab.until(() => lab.desk.info?.id == id, 'the commit');
    await lab.rest();
  }

  testWidgets('moves it back and keeps the changes, or not', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '-u', '-q']);
    await lab.refresh();
    final head = lab.desk.state.head!, back = await lab.git(['rev-parse', 'HEAD~2']);
    await lab.tap('More');
    expect(find.text('Copy hash'), findsOneWidget);
    expect(find.text('Move storm-alerts here'), findsNothing, reason: 'it is here already');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await pick(lab, back);
    await lab.shot('move-button');
    await lab.more('Move storm-alerts here');
    expect(find.textContaining('2 commits leave the branch. 1 of them is on no other branch, tag or server.'), findsOneWidget);
    expect(find.textContaining('origin/storm-alerts keeps the old version.'), findsOneWidget);
    await lab.shot('move-ask');
    await lab.tap('Move it');
    expect((lab.desk.state.head, lab.desk.state.branch, lab.desk.changes!.isNotEmpty), (back, 'storm-alerts', true));
    expect(find.textContaining('The changes are uncommitted now. The old version is still on origin/storm-alerts'), findsOneWidget);
    await lab.shot('move-done');
    await lab.tap('Undo');
    expect((lab.desk.state.head, lab.desk.changes!.length), (head, 0));

    await pick(lab, back);
    await lab.more('Move storm-alerts here');
    await lab.tap('Keep their changes, as uncommitted files');
    await lab.tap('Move it');
    expect((lab.desk.state.head, lab.desk.changes!.length, lab.desk.behind), (back, 0, 1));
    // the server can follow
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    await t.enterText(find.byType(EditableText).last, 'force push');
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    await lab.until(() => find.text('Replace origin/storm-alerts?').evaluate().isNotEmpty, 'the question');
    await lab.rest();
    await lab.tap('Force push');
    expect((await lab.git(['ls-remote', 'origin', 'refs/heads/storm-alerts'])).split('\t').first, back);
    await lab.close();
  });

  testWidgets('goes to another branch, and stashes what is in the way', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560));
    final head = lab.desk.state.head!, main = await lab.git(['rev-parse', 'main']), mine = await lab.git(['status', '--porcelain']);
    // a file that is different there
    final file = (await lab.git(['diff', '--name-only', '--diff-filter=M', 'HEAD', main])).split('\n').first;
    await lab.write(file, 'mine\n');
    final work = await lab.git(['status', '--porcelain']);
    expect(mine, isNotEmpty);
    await lab.refresh();
    await pick(lab, main);
    await lab.more('Move storm-alerts here');
    expect(find.textContaining('Keep their changes'), findsNothing);
    await lab.shot('move-other');
    await lab.tap('Move it');
    expect(lab.desk.state.head, head);
    await lab.tap('Stash and move');
    expect((lab.desk.state.head, lab.desk.changes!.length), (main, 0));
    await lab.shot('move-stashed');
    await lab.tap('Undo');
    expect((lab.desk.state.head, lab.read(file)), (head, 'mine\n'));
    expect((await lab.git(['status', '--porcelain'])).split('\n').length, work.split('\n').length);
    await lab.close();
  });
}
