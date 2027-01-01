import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/look/field.dart';
import 'package:merganser/look/ink.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/model/shell.dart';

import 'lab.dart';

/// What you can do on the Changes screen, clicked through on a sample repository.
void main() {
  setUpAll(wake);

  Future<Lab> open(WidgetTester t, {Size size = const Size(1440, 900)}) async {
    final lab = await Lab.open(t, size: size);
    await lab.tap(find.textContaining('Changes'));
    expect(find.text('4 files changed'), findsOneWidget);
    return lab;
  }

  Finder message() => find.byType(EditableText).last;

  testWidgets('commits the ticked files only, and takes it back', (t) async {
    final lab = await open(t);
    expect(find.text('Write a message first'), findsOneWidget);
    await lab.tap(find.bySemanticsLabel('Include notes.txt in the commit'));
    await t.enterText(message(), 'Draw gust warnings');
    await lab.rest();
    await lab.shot('message');
    expect(t.widget<EditableText>(message()).style.color, Ink.foam);
    await lab.tap('Commit 3 files to storm-alerts');
    expect(lab.shell.screen, Screen.history);
    expect(await lab.git(['log', '-1', '--format=%s']), 'Draw gust warnings');
    expect(await lab.git(['status', '--porcelain']), '?? notes.txt');
    expect(find.text('Committed to storm-alerts'), findsOneWidget);
    await lab.shot('committed');
    await lab.tap('Undo');
    expect(await lab.git(['log', '-1', '--format=%s']), 'Warn crews 40 minutes before the tide turns');
    expect(lab.shell.screen, Screen.changes);
    expect(lab.desk.message.text, 'Draw gust warnings');
    expect(lab.desk.ticked, 3);
    await lab.close();
  });

  testWidgets('keeps files unticked that are drawn before they are read again', (t) async {
    final lab = await open(t);
    await lab.git(['add', 'src']);
    lab.desk.ticks.clear();
    // drawing asks for every tick, and must not decide any
    expect(lab.desk.ticked, 4);
    await lab.refresh();
    expect([
      for (final c in lab.desk.changes!)
        if (lab.desk.ticksOf(c).on) c.file.path,
    ], isNot(contains('notes.txt')));
    expect(lab.desk.ticked, 3);
    await lab.close();
  });

  testWidgets('amends the last commit, and takes it back', (t) async {
    final lab = await open(t);
    const old = 'Warn crews 40 minutes before the tide turns';
    final author = await lab.git(['log', '-1', '--format=%an %ad']);
    await t.enterText(message(), 'Half a thought');
    await lab.tap('Amend last commit');
    expect(lab.desk.message.text, startsWith(old));
    expect(lab.shell.settings.drafts[lab.desk.path], 'Half a thought');
    await lab.tap('Untick all');
    expect(find.text('Change the message or tick a file'), findsOneWidget);
    await t.enterText(message(), 'Warn crews in time');
    await lab.rest();
    await lab.shot('amend');
    await lab.tap('Amend the message');
    expect(lab.shell.screen, Screen.history);
    expect(await lab.git(['log', '-1', '--format=%s']), 'Warn crews in time');
    expect(await lab.git(['log', '-1', '--format=%an %ad']), author);
    expect(lab.desk.changes!.length, 4);
    expect(lab.desk.message.text, 'Half a thought');
    await lab.tap('Undo');
    expect(await lab.git(['log', '-1', '--format=%s']), old);
    expect(lab.shell.screen, Screen.changes);
    expect(lab.desk.message.text, 'Warn crews in time');
    // now with a file
    await lab.tap('Untick all');
    await lab.tap(find.bySemanticsLabel('Include notes.txt in the commit'));
    final count = await lab.git(['rev-list', '--count', 'HEAD']);
    await lab.tap('Amend, adding 1 file');
    expect(await lab.git(['rev-list', '--count', 'HEAD']), count);
    expect(await lab.git(['show', '--format=', '--name-only', 'HEAD']), contains('notes.txt'));
    await lab.close();
  });

  testWidgets('stops amending when the last commit is another one', (t) async {
    final lab = await open(t);
    await t.enterText(message(), 'Mine');
    await lab.tap('Amend last commit');
    await lab.git(['commit', '--quiet', '--allow-empty', '-m', 'From outside']);
    await lab.refresh();
    expect(lab.desk.amending, null);
    expect(lab.desk.message.text, 'Mine');
    await lab.tap('Amend last commit');
    expect(lab.desk.message.text, 'From outside');
    await lab.tap('Stop amending');
    expect(lab.desk.message.text, 'Mine');
    await lab.close();
  });

  testWidgets('leaves single lines out', (t) async {
    final lab = await open(t);
    await lab.tap('Untick all');
    expect(find.text('Tick a file first'), findsOneWidget);
    await lab.tap('sounds.ts');
    expect(find.text('0 of 4 changed lines included. Click a line to leave it out, right-click to throw it away.'), findsOneWidget);
    await lab.tap(find.bySemanticsLabel(RegExp('quietHours: true')));
    await lab.tap(find.bySemanticsLabel(RegExp('quietHours: false')));
    expect(find.text('2 of 4 changed lines included. Click a line to leave it out, right-click to throw it away.'), findsOneWidget);
    await lab.shot('lines');
    await lab.tap('Side by side');
    await lab.shot('side-by-side');
    await t.enterText(message(), 'No more quiet hours');
    await t.pump();
    await lab.tap('Commit 1 file to storm-alerts');
    final diff = await lab.git(['show', '--format=', '--unified=0', 'HEAD']);
    expect(diff, contains('-  quietHours: true,'));
    expect(diff, contains('+  quietHours: false,'));
    expect(diff, isNot(contains('foghorn')));
    expect(lab.read('src/alerts/sounds.ts'), allOf(contains('foghorn'), contains('quietHours: false')));
    // what stayed behind is still there, and not ticked
    lab.shell.goTo(Place.changes);
    await lab.rest();
    expect(find.text('Tick a file first'), findsOneWidget);
    await lab.close();
  });

  testWidgets('a line left out stays out when the file changes', (t) async {
    final lab = await open(t);
    await lab.tap('sounds.ts');
    await lab.tap(find.bySemanticsLabel(RegExp('foghorn')));
    await lab.write('src/alerts/sounds.ts', '// at the top\n${lab.read('src/alerts/sounds.ts')}');
    await lab.refresh();
    expect(find.text('4 of 5 changed lines included. Click a line to leave it out, right-click to throw it away.'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('left out.*foghorn')), findsOneWidget);
    await lab.close();
  });

  testWidgets('starts from what is staged', (t) async {
    final lab = await Lab.open(t, sample: true);
    await lab.git(['add', 'src/chart/gusts.ts']);
    lab.desk.ticks.clear();
    await lab.refresh();
    lab.shell.goTo(Place.changes);
    await lab.rest();
    expect(lab.desk.ticked, 1);
    await lab.close();
  });

  testWidgets('stashes everything and brings it back', (t) async {
    final lab = await open(t);
    await lab.tap('Stash everything for later');
    expect(await lab.git(['status', '--porcelain']), '');
    expect(find.text('Nothing to commit'), findsOneWidget);
    await lab.shot('nothing');
    await lab.tap('Bring back the stash');
    expect(find.text('4 files changed'), findsOneWidget);
    expect(await lab.git(['stash', 'list']), '');
    await lab.tap('Undo');
    expect((await lab.git(['status', '--porcelain']), lab.desk.state.stashes.length), ('', 1));
    await lab.close();
  });

  testWidgets('puts a stash that no longer fits on a branch', (t) async {
    final lab = await open(t);
    await lab.tap('Stash everything for later');
    await lab.write('src/chart/curve.ts', 'all new\n');
    await lab.git(['commit', '--quiet', '-am', 'Start over']);
    await lab.refresh();
    await lab.tap('Bring back the stash');
    expect(find.textContaining('The stash no longer fits here'), findsOneWidget);
    await lab.tap('Open it on a new branch');
    expect(await lab.git(['branch', '--show-current']), 'stash');
    expect(find.text('4 files changed'), findsOneWidget);
    expect(await lab.git(['stash', 'list']), '');
    await lab.close();
  });

  testWidgets('names every kind of change, and copies paths', (t) async {
    final lab = await open(t);
    await lab.git(['stash', '--include-untracked']);
    // a repository inside this one, which then gets a commit of its own
    const who = ['-c', 'user.name=Mara', '-c', 'user.email=mara@example.com'];
    final inner = '${lab.folder.path}/inner', vendor = '${lab.repo}/vendor';
    await lab.git(['init', '--quiet', '-b', 'main', inner], at: lab.folder.path);
    await lab.git([...who, 'commit', '--quiet', '--allow-empty', '-m', 'One'], at: inner);
    await lab.git(['-c', 'protocol.file.allow=always', 'submodule', '--quiet', 'add', inner, 'vendor']);
    await lab.git(['commit', '--quiet', '-m', 'Bring in vendor']);
    await lab.git([...who, 'commit', '--quiet', '--allow-empty', '-m', 'Two'], at: vendor);
    await lab.write('docs/new.md', 'hello\n');
    await lab.git(['mv', 'README.md', 'docs/about.md']);
    await lab.git(['rm', '--quiet', 'src/units.ts']);
    await lab.refresh();
    expect(find.text('4 files changed'), findsOneWidget);
    for (final kind in ['submodule', 'was README.md', 'deleted', 'new']) {
      expect(find.textContaining(kind), findsWidgets, reason: kind);
    }
    expect(find.text('Throw these changes away'), findsOneWidget);
    await lab.tap('vendor');
    // it looks after itself
    expect(find.text('Throw these changes away'), findsNothing);
    await lab.shot('kinds');
    await t.tapAt(t.getCenter(find.text('about.md').first), buttons: kSecondaryButton);
    await lab.rest();
    await lab.tap('Copy the path');
    expect(find.text('Copied docs/about.md'), findsOneWidget);
    // it starts with what git had staged, the moved and the deleted file
    expect(lab.desk.ticked, 2);
    await lab.tap('Tick all');
    await t.enterText(message(), 'All of it');
    await t.pump();
    await lab.tap('Commit 4 files to storm-alerts');
    expect(await lab.git(['status', '--porcelain']), '');
    expect(await lab.git(['rev-parse', 'HEAD:vendor']), await lab.git(['rev-parse', 'HEAD'], at: vendor));
    await lab.close();
  });

  testWidgets('throws changes away and gets them back', (t) async {
    final lab = await open(t);
    final before = lab.read('src/chart/curve.ts');
    await lab.tap('curve.ts');
    await lab.tap('Throw these changes away');
    expect(lab.read('src/chart/curve.ts'), isNot(before));
    expect(find.text('3 files changed'), findsOneWidget);
    await lab.tap('Undo');
    expect(lab.read('src/chart/curve.ts'), before);
    // the same from the menu of a new file
    await t.tap(find.text('notes.txt').first, buttons: kSecondaryButton);
    await lab.rest();
    await lab.tap(find.text('Delete this new file').last);
    expect(lab.exists('notes.txt'), false);
    await lab.tap('Undo');
    expect(lab.exists('notes.txt'), true);
    await lab.close();
  });

  testWidgets('asks who is committing when git does not know', (t) async {
    final lab = await open(t);
    await lab.git(['config', '--unset', 'user.name']);
    await lab.git(['config', '--unset', 'user.email']);
    await lab.git(['config', 'user.useConfigOnly', 'true']);
    await t.enterText(message(), 'Who am I?');
    await t.pump();
    await lab.tap('Commit 4 files to storm-alerts');
    expect(find.text('Who is committing?'), findsOneWidget);
    await lab.shot('identity');
    final fields = find.byType(EditableText);
    await t.enterText(fields.at(fields.evaluate().length - 2), 'Ann');
    await t.enterText(fields.last, 'nonsense');
    await lab.tap('Use this for all my repositories');
    await lab.tap('Save');
    expect(find.text('That doesn\'t look like an email address.'), findsOneWidget);
    await t.enterText(fields.last, 'ann@example.com');
    await lab.tap('Save');
    // and goes on with the commit
    await lab.until(() => lab.shell.message != null, 'the commit');
    await lab.rest();
    expect(await lab.git(['log', '-1', '--format=%an %s']), 'Ann Who am I?');
    expect(find.text('Committed to storm-alerts'), findsOneWidget);
    await lab.close();
  });

  testWidgets('commits with Ctrl and Enter', (t) async {
    final lab = await open(t);
    await t.enterText(message(), 'Quick');
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    expect(await lab.git(['log', '-1', '--format=%s']), 'Quick');
    await lab.close();
  });

  testWidgets('has room for the files in a low window', (t) async {
    final lab = await open(t, size: const Size(900, 600));
    double box() => t.getSize(find.ancestor(of: message(), matching: find.byType(FieldFrame))).height;
    final small = box(), row = find.text('curve.ts');
    expect(small, lessThan(60));
    // three whole files, where there was one
    expect(t.getBottomLeft(row).dy, lessThan(t.getTopLeft(find.text('Message')).dy - 20));
    await lab.shot('changes-low');
    // it grows when you go there, and what is above it can be clicked from there, although it shrinks again
    await lab.tap(message());
    expect(box(), greaterThan(small + 40));
    await lab.shot('changes-low-writing');
    final mouse = await t.startGesture(t.getCenter(find.text('Co-author')), kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 200));
    expect(box(), greaterThan(small + 40));
    await mouse.up();
    await lab.rest();
    expect(find.text('Who wrote this with you?'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await t.enterText(message(), 'One');
    FocusManager.instance.primaryFocus?.unfocus();
    await lab.rest();
    expect(box(), greaterThan(small + 40), reason: 'what you wrote stays in sight');
    await t.enterText(message(), '');
    FocusManager.instance.primaryFocus?.unfocus();
    await lab.rest();
    expect(box(), small);
    // what is below the message in a higher window is in the menu
    expect(find.text('Stash everything for later'), findsNothing);
    await lab.tap(find.bySemanticsLabel('More').first);
    await lab.shot('changes-low-menu');
    await lab.tap('Stash everything for later');
    expect(await lab.git(['status', '--porcelain']), '');
    await lab.close();
  });
}
