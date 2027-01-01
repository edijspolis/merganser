import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/screens/history.dart';
import 'package:merganser/screens/review.dart';

import 'lab.dart';

/// What others, such as programs that write code, do in other folders of the repository.
void main() {
  setUpAll(wake);

  const nested = '.claude/worktrees/fix-login';

  /// Makes a folder where Claude makes them, with a commit and files that aren't committed.
  Future<String> work(Lab lab, {String name = 'fix-login', bool commit = true}) async {
    final at = '${lab.repo}/.claude/worktrees/$name';
    await lab.git(['worktree', 'add', '-q', '-b', 'claude/$name', at]);
    if (commit) {
      await lab.write('src/login.ts', 'export const tries = 3;\n', at: at);
      await lab.git(['add', '.'], at: at);
      await lab.git(['-c', 'user.name=Claude', '-c', 'user.email=c@example.invalid', 'commit', '-qm', 'Limit the tries'], at: at);
    }
    await lab.write('src/login.ts', 'export const tries = 5;\n', at: at);
    await lab.write('src/session.ts', 'export {};\n', at: at);
    return at;
  }

  Future<void> look(Lab lab, int folders) async {
    await lab.refresh();
    await lab.until(() => lab.desk.trees.length == folders, 'the other folders');
    await lab.rest();
  }

  Future<void> open(Lab lab) async {
    await lab.tap('Review');
    await lab.until(() => find.textContaining('tries = 5').evaluate().isNotEmpty, 'the review');
    await lab.rest();
  }

  testWidgets('shows work in another folder by itself, and all of it in one', (t) async {
    final lab = await Lab.open(t), before = lab.desk.changes!.length;
    expect(find.byType(TreesBar), findsNothing);
    final at = await work(lab);
    await look(lab, 1);
    expect(find.textContaining('2 files changed, 1 commit, just now, in another folder'), findsOneWidget);
    expect(lab.desk.changes!.length, before, reason: 'the folder itself is no change here');
    await lab.shot('review-bar');
    await open(lab);
    expect(find.text('What claude/fix-login has that storm-alerts lacks'), findsOneWidget);
    expect(find.textContaining('Shows 1 commit and 2 files not committed yet, together.'), findsOneWidget);
    expect(find.text('Only in claude/fix-login, 1 commit'), findsOneWidget);
    expect(find.textContaining('tries = 3'), findsNothing, reason: 'only how it is now counts');
    await lab.shot('review');
    // it goes on over there
    await lab.write('src/login.ts', 'export const tries = 50;\n// more\n', at: at);
    await lab.write('src/third.ts', 'x\n', at: at);
    unawaited(lab.desk.readTrees());
    await lab.until(() => find.textContaining('Something changed there').evaluate().isNotEmpty, 'the hint');
    await lab.tap('Look again');
    await lab.until(() => find.textContaining('tries = 50').evaluate().isNotEmpty, 'the new lines');
    await lab.rest();
    expect(find.textContaining('Something changed there'), findsNothing);
    expect(find.textContaining('3 files not committed yet'), findsOneWidget);
    // in folders, which needs no reading
    expect(find.text('All 3 files'), findsNothing);
    lab.shell.showFolders(true);
    await lab.rest();
    await lab.tap('All 3 files');
    await lab.shot('review-folders');
    await lab.tap(find.text('3 files'));
    expect(find.textContaining('third.ts', findRichText: true), findsNothing);
    await lab.tap(find.text('3 files'));
    await lab.tap(find.textContaining('third.ts', findRichText: true).last);
    await lab.until(() => find.text('src/third.ts').evaluate().isNotEmpty, 'the lines of the third file');
    await lab.tap('All 3 files');
    await lab.tap('One list');
    expect(find.text('All 3 files'), findsNothing);
    // nothing was touched by looking
    expect(await lab.git(['status', '--porcelain'], at: at), ' M src/login.ts\n?? src/session.ts\n?? src/third.ts');
    await lab.tap('Close');
    await lab.tap(find.bySemanticsLabel('Not now, claude/fix-login'));
    expect(find.byType(TreesBar), findsNothing);
    await look(lab, 1);
    expect(find.byType(TreesBar), findsNothing, reason: 'until the repository is opened again');
    await lab.close();
  });

  testWidgets('opens the folder, and sees the first one from there', (t) async {
    final lab = await Lab.open(t);
    final at = await work(lab, commit: false);
    await look(lab, 1);
    expect(find.textContaining('2 files changed, just now, in another folder'), findsOneWidget);
    await open(lab);
    await lab.tap('Open the folder');
    await lab.until(() => lab.shell.desk?.state.branch == 'claude/fix-login' && lab.desk.state.complete, 'the folder');
    await lab.rest();
    expect(lab.desk.path, endsWith(nested));
    // from there, the first folder has changes of its own
    await look(lab, 1);
    expect((lab.desk.trees.single.tree.main, lab.desk.trees.single.commits), (true, 0));
    expect(Directory(at).existsSync(), true);
    await lab.close();
  });

  testWidgets('is reached from the branch, and tells when the folder is gone', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560));
    final at = await work(lab);
    await look(lab, 1);
    await lab.shot('review-bar-small');
    unawaited(lab.shell.reviewAt(lab.desk.trees.single.tree.path));
    await lab.until(() => find.textContaining('tries = 5').evaluate().isNotEmpty, 'the review');
    await lab.rest();
    await lab.shot('review-small');
    Directory(at).deleteSync(recursive: true);
    await lab.tap('Look again');
    await lab.until(() => find.textContaining('isn\'t there any more').evaluate().isNotEmpty, 'the bad news');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await look(lab, 0);
    expect(find.byType(TreesBar), findsNothing);
    await lab.close();
  });

  testWidgets('keeps many folders short', (t) async {
    final lab = await Lab.open(t);
    for (final name in ['a', 'b', 'c', 'd']) {
      await work(lab, name: name, commit: false);
    }
    await look(lab, 4);
    expect(find.text('Review'), findsNWidgets(2));
    await lab.shot('review-many');
    await lab.tap('2 more folders');
    await lab.until(() => find.textContaining('Git calls them worktrees').evaluate().isNotEmpty, 'the list');
    await lab.rest();
    await lab.tap(find.text('claude/d').last);
    await lab.tap('Review d');
    await lab.until(() => find.textContaining('tries = 5').evaluate().isNotEmpty, 'the review');
    await lab.close();
  });

  testWidgets('is in the menu of a branch', (t) async {
    final lab = await Lab.open(t);
    await work(lab);
    lab.shell.goTo(Place.history);
    await look(lab, 1);
    await t.tap(find.descendant(of: find.byType(BranchPills), matching: find.text('claude/fix-login')), buttons: 2);
    await lab.rest();
    await lab.tap('Review its folder');
    await lab.until(() => find.textContaining('tries = 5').evaluate().isNotEmpty, 'the review');
    await lab.close();
  });

  Future<void> bring(Lab lab, String way) async {
    await lab.tap('Bring it here');
    await lab.shot('review-bring');
    await lab.tap(find.textContaining(way));
  }

  testWidgets('copies everything here, takes it back, and removes the folder', (t) async {
    final lab = await Lab.open(t);
    final at = await work(lab), head = await lab.git(['rev-parse', 'HEAD']), before = await lab.git(['status', '--porcelain']);
    await look(lab, 1);
    await open(lab);
    await bring(lab, 'Copy 2 files here');
    expect(lab.shell.message!.text, 'Copied 2 files from claude/fix-login. Nothing is committed yet');
    expect((lab.desk.place, await lab.git(['rev-parse', 'HEAD'])), (Place.changes, head));
    expect(File('${lab.repo}/src/login.ts').readAsStringSync(), contains('tries = 5'));
    await lab.shot('review-copied');
    await lab.tap('Undo');
    expect(await lab.git(['status', '--porcelain']), before);
    // and once more, to keep it
    lab.shell.goTo(Place.history);
    await look(lab, 1);
    await open(lab);
    await bring(lab, 'Copy 2 files here');
    lab.shell.goTo(Place.history);
    await lab.until(() => find.text('Everything in it is here, too').evaluate().isNotEmpty, 'the end of it');
    lab.shell.hush();
    await lab.rest();
    await lab.shot('review-done');
    await lab.tap('Remove');
    await lab.until(() => find.text('Remove it').evaluate().isNotEmpty, 'the question');
    await lab.rest();
    expect(find.textContaining('What isn\'t committed there is in this folder, too.'), findsOneWidget);
    expect(find.textContaining('make sure that no program is still working in it'), findsOneWidget);
    await lab.shot('review-remove');
    final stashes = lab.desk.state.stashes.length;
    await lab.tap('Remove it');
    expect((Directory(at).existsSync(), lab.desk.state.stashes.length), (false, stashes));
    expect(lab.desk.state.branches.any((b) => b.name == 'claude/fix-login'), true, reason: 'the branch stays');
    expect(File('${lab.repo}/src/session.ts').existsSync(), true);
    await look(lab, 0);
    expect(find.byType(TreesBar), findsNothing);
    await lab.close();
  });

  testWidgets('merges the commits, and says what is left', (t) async {
    final lab = await Lab.open(t);
    final at = await work(lab);
    await look(lab, 1);
    await open(lab);
    await lab.tap('Bring it here');
    expect(find.text('Brings 1 commit. The 2 files not committed yet stay there.'), findsOneWidget);
    await lab.tap('Merge claude/fix-login into storm-alerts');
    expect(lab.shell.message!.text, 'Merged claude/fix-login into storm-alerts');
    await look(lab, 1);
    expect(find.textContaining('2 files changed, just now'), findsOneWidget);
    // when the rest is committed and merged, too, only the folder is left
    await lab.git(['add', '.'], at: at);
    await lab.git(['-c', 'user.name=Claude', '-c', 'user.email=c@example.invalid', 'commit', '-qm', 'More'], at: at);
    await look(lab, 1);
    await open(lab);
    await bring(lab, 'Merge claude/fix-login');
    await look(lab, 1);
    expect(find.text('Everything in it is here, too'), findsOneWidget);
    await lab.tap(find.descendant(of: find.byType(TreesBar), matching: find.text('claude/fix-login')));
    await lab.until(() => find.textContaining('It has nothing that isn\'t here.').evaluate().isNotEmpty, 'the empty review');
    await lab.rest();
    expect(find.text('Bring it here'), findsNothing);
    await lab.close();
  });

  testWidgets('leaves everything alone when it does not fit', (t) async {
    final lab = await Lab.open(t);
    await work(lab, commit: false);
    await lab.write('src/session.ts', 'mine\n');
    final before = await lab.git(['status', '--porcelain']);
    await look(lab, 1);
    await open(lab);
    await bring(lab, 'Copy 2 files here');
    expect(lab.shell.message!.text, 'Nothing was copied, as it doesn\'t fit here. There is a file called src/session.ts here already.');
    expect((File('${lab.repo}/src/session.ts').readAsStringSync(), File('${lab.repo}/src/login.ts').existsSync()), ('mine\n', false));
    expect(await lab.git(['status', '--porcelain']), before);
    await lab.close();
  });
}
