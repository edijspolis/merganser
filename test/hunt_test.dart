import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/engine/api/types.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/screens/hunt.dart';

import 'lab.dart';

/// Looking for the commit that broke something, and at where you have been.
void main() {
  setUpAll(wake);

  Future<void> command(Lab lab, String text) async {
    await lab.t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await lab.t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await lab.t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    await lab.t.enterText(find.byType(EditableText).last, text);
    await lab.rest();
    await lab.t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
  }

  /// Ten commits on a branch of their own, each with its number in a file. Returns their ids.
  Future<List<String>> count(Lab lab) async {
    await lab.git(['stash', '-u', '-q']);
    await lab.git(['stash', 'drop', '-q']);
    await lab.git(['switch', '-q', '-c', 'counting']);
    for (var i = 1; i <= 10; i++) {
      await lab.write('number.txt', '$i\n');
      await lab.git(['add', 'number.txt']);
      await lab.git(['commit', '-q', '-m', 'Count to $i']);
    }
    await lab.refresh();
    return (await lab.git(['log', '-10', '--reverse', '--format=%H'])).split('\n');
  }

  /// Tries and answers until it is found, when everything from [broken] on is broken.
  Future<void> answer(Lab lab, int broken) async {
    for (var i = 0; i < 9 && lab.desk.hunt!.found == null; i++) {
      await lab.tap(int.parse(lab.read('number.txt').trim()) >= broken ? 'It\'s broken' : 'It works');
    }
  }

  testWidgets('finds what broke since a commit', (t) async {
    final lab = await Lab.open(t), all = await count(lab);
    lab.desk.select(all.first);
    await lab.rest();
    await lab.more('Find what broke since');
    await lab.until(() => find.text('Find what broke?').evaluate().isNotEmpty, 'the question');
    await lab.rest();
    expect(find.textContaining('One of the 9 commits'), findsOneWidget);
    await lab.shot('hunt-ask');
    await lab.tap('Start');
    expect((lab.desk.hunt!.left, lab.desk.hunt!.home, lab.desk.state.branch), (9, 'counting', null));
    expect(find.descendant(of: find.byType(HuntBar), matching: find.textContaining('9 commits may still be the one')), findsOneWidget);
    await lab.shot('hunt');
    // a slip, taken back
    final at = lab.desk.hunt!.at;
    await lab.tap('It works');
    expect(lab.desk.hunt!.at, isNot(at));
    await lab.shot('hunt-further');
    await lab.tap('Take back');
    expect((lab.desk.hunt!.at, find.text('Take back').evaluate().length), (at, 0));
    // nothing else goes on meanwhile
    expect(lab.desk.blocked, contains('Stop looking'));
    await lab.desk.switchTo(lab.desk.state.branches.firstWhere((b) => b.name == 'main'));
    await lab.rest();
    expect(find.textContaining('still looking for what broke'), findsOneWidget);
    await answer(lab, 7);
    expect((lab.desk.hunt!.found, lab.desk.selected), (all[6], all[6]));
    expect(find.text('"Count to 7" broke it'), findsOneWidget);
    await lab.shot('hunt-found');
    await lab.tap(find.descendant(of: find.byType(HuntBar), matching: find.text('Go back to counting')));
    expect((lab.desk.hunt, lab.desk.state.branch, lab.desk.selected, find.byType(HuntBar).evaluate().length), (null, 'counting', all[6], 0));
    await lab.close();
  });

  testWidgets('says something about other commits, and gives your changes back', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560)), all = await count(lab);
    await lab.write('number.txt', 'mine\n');
    await lab.refresh();
    lab.shell.compare!(Version.commit(all[0], 'Count to 1'), lab.desk.hereVersion!);
    await lab.until(() => find.text('Find what broke in between').evaluate().isNotEmpty, 'the comparison');
    await lab.rest();
    await lab.tap('Find what broke in between');
    await lab.until(() => find.text('Start').evaluate().isNotEmpty, 'the question');
    await lab.rest();
    await lab.tap('Start');
    expect(lab.desk.hunt, null);
    await lab.tap('Stash and go on');
    expect((lab.desk.hunt!.left, lab.desk.state.stashes.length), (9, 1));
    lab.shell.hush();
    await lab.rest();
    await lab.shot('hunt-small');
    lab.desk.select(all[7]);
    await lab.rest();
    await lab.tap('This one is broken');
    expect((lab.desk.hunt!.broken, lab.desk.hunt!.left), (all[7], 7));
    lab.desk.markHunt(lab.desk.hunt!.at!, HuntMark.skip);
    await lab.rest();
    expect(lab.desk.hunt!.skipped.length, 1);
    // the program may leave changed files behind
    await lab.write('number.txt', 'built\n');
    await command(lab, 'bisect');
    await lab.tap('Stash and go back');
    expect((lab.desk.state.branch, lab.read('number.txt')), ('counting', '10\n'));
    await lab.tap('Bring them back');
    expect(lab.read('number.txt'), 'mine\n');
    await lab.close();
  });

  testWidgets('goes on with one from the terminal', (t) async {
    final lab = await Lab.open(t), all = await count(lab);
    await lab.git(['bisect', 'start']);
    await lab.refresh();
    expect(find.text('Pick a commit that is broken'), findsOneWidget);
    await lab.shot('hunt-start');
    await lab.git(['bisect', 'bad', all[9]]);
    await lab.git(['bisect', 'good', all[0]]);
    await lab.refresh();
    await answer(lab, 3);
    expect(lab.desk.hunt!.found, all[2]);
    await lab.git(['bisect', 'reset']);
    await lab.refresh();
    expect((lab.desk.hunt, lab.desk.ruledOut(0)), (null, false));
    await lab.close();
  });

  testWidgets('shows where you have been, and goes back there', (t) async {
    final lab = await Lab.open(t), all = await count(lab);
    await lab.git(['reset', '-q', '--hard', 'HEAD~3']);
    await lab.git(['switch', '-q', 'main']);
    await lab.refresh();
    await command(lab, 'reflog');
    await lab.until(() => find.text('Switched to main').evaluate().isNotEmpty, 'the steps');
    await lab.rest();
    expect(find.text('Moved to "Count to 7"'), findsOneWidget);
    expect(find.text('on no branch'), findsNWidgets(3));
    await lab.shot('been');
    await lab.tap('Of one branch');
    await lab.tap(find.text('counting').last);
    await lab.until(() => find.text('Where counting has been').evaluate().isNotEmpty && find.text('Committed "Count to 10"').evaluate().isNotEmpty, 'the steps');
    await lab.rest();
    expect(find.text('Switched to main'), findsNothing);
    await lab.shot('been-branch');
    await lab.tap('Committed "Count to 10"');
    await lab.until(() => find.textContaining('number.txt').evaluate().isNotEmpty, 'its files');
    await lab.rest();
    await lab.shot('been-inside');
    await lab.tap(find.text('Branch from here').last);
    await t.enterText(find.byType(EditableText).last, 'again');
    await lab.tap('Start the branch');
    expect((lab.desk.state.branch, lab.desk.state.head), ('again', all.last));
    await lab.close();
  });
}
