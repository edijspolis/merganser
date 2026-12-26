import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/engine/api/types.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/model/settings.dart';
import 'package:merganser/model/shell.dart';
import 'package:merganser/screens/history.dart';

import 'lab.dart';

/// Repositories that aren't as tidy as the sample.
void main() {
  setUpAll(wake);

  testWidgets('copes with many branches and long names', (t) async {
    final lab = await Lab.open(t);
    final base = await lab.git(['rev-parse', 'main~3']), tree = await lab.git(['rev-parse', 'main^{tree}']), now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    for (var b = 0; b < 26; b++) {
      var tip = base;
      for (var c = 0; c < 2; c++) {
        final when = '${now - 1500 - b * 60 - c * 3600} +0200';
        tip = await lab.git(
          ['commit-tree', '-p', tip, '-m', 'Step ${c + 1} of something with a rather long title that no window can show in full, number $b', tree],
          env: {'GIT_AUTHOR_DATE': when, 'GIT_COMMITTER_DATE': when, 'GIT_AUTHOR_NAME': 'Maximiliane von Hohenstaufen-Oberallgäu', 'GIT_AUTHOR_EMAIL': 'm$b@example.com'},
        );
      }
      await lab.git(['branch', b == 3 ? 'feature/a-name-that-goes-on-and-on-because-someone-pasted-the-whole-ticket-into-it' : 'feature/ticket-${100 + b}', tip]);
    }
    await lab.refresh();
    await lab.shot('many-branches');
    final more = find.descendant(of: find.byType(BranchPills), matching: find.textContaining(RegExp(r'^\d+ more$')));
    await lab.tap(more);
    await t.enterText(find.byType(EditableText).last, 'ticket-117');
    await lab.rest();
    await lab.shot('many-branches-find');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    expect(await lab.git(['branch', '--show-current']), 'feature/ticket-117');
    await lab.shot('many-branches-switched');
    await lab.close();
  });

  testWidgets('shows a commit without a branch', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '--include-untracked']);
    await lab.git(['checkout', '--quiet', '--detach', 'main~2']);
    await lab.refresh();
    await lab.shot('no-branch');
    await lab.write('new.txt', 'x\n');
    lab.shell.goTo(Place.changes);
    await lab.rest();
    await t.enterText(find.byType(EditableText).last, 'Off the map');
    await t.pump();
    await lab.shot('no-branch-changes');
    await lab.tap(find.textContaining('Commit 1 file'));
    expect(await lab.git(['log', '-1', '--format=%s']), 'Off the map');
    await lab.tap(lab.branch('main'));
    await lab.tap('Switch to main');
    expect(await lab.git(['branch', '--show-current']), 'main');
    // the commit nobody points to can be had back
    await lab.tap('Undo');
    expect(await lab.git(['log', '-1', '--format=%s']), 'Off the map');
    await lab.close();
  });

  testWidgets('shows long diffs in part, and what is not text not at all', (t) async {
    final lab = await Lab.open(t);
    await lab.write(
      'data/long.csv',
      [for (var i = 0; i < 9000; i++) '$i;${i * 7 % 13};some text to make it wide enough to be interesting, and then some more of it so that it has to be moved sideways'].join('\n'),
    );
    File('${lab.repo}/logo.png').writeAsBytesSync(File('assets/icon/merganser.png').readAsBytesSync());
    await lab.refresh();
    lab.shell.goTo(Place.changes);
    await lab.rest();
    await lab.tap('logo.png');
    expect(find.textContaining('Not a text file'), findsOneWidget);
    await lab.shot('picture');
    await lab.tap('long.csv');
    expect(lab.desk.changeDiff!.hidden, greaterThan(0));
    await lab.shot('long');
    // leaving out a line of a long file needs all of it
    await lab.tap(find.bySemanticsLabel(RegExp('^.*0;0;some text')).first);
    expect(lab.desk.changeDiff!.hidden, 0);
    expect(find.textContaining('8,999 of 9,000 changed lines included'), findsOneWidget);
    await t.enterText(find.byType(EditableText).last, 'Data');
    await t.pump();
    await lab.tap(find.textContaining('Commit 6 files'));
    expect((await lab.git(['show', '--stat', '--format=', 'HEAD', '--', 'data/long.csv'])), contains('8999'));
    await lab.close();
  });

  testWidgets('goes on with a rebase that was started elsewhere', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '--include-untracked']);
    await t.runAsync(() => Process.run('git', ['rebase', 'main'], workingDirectory: lab.repo));
    await lab.refresh();
    expect(lab.desk.state.underway, Underway.rebase);
    lab.shell.goTo(Place.merge);
    await lab.rest();
    await lab.shot('rebase');
    while (lab.desk.merging) {
      while (lab.desk.undecided > 0) {
        lab.desk.decide(Side.both);
        lab.desk.nextDecision();
      }
      await lab.rest();
      await lab.tap(find.textContaining('Finish the rebase').evaluate().isNotEmpty ? find.textContaining('Finish the rebase') : find.textContaining('Go on'));
    }
    expect(await lab.git(['log', '-1', '--format=%s']), 'Warn crews 40 minutes before the tide turns');
    expect(await lab.git(['merge-base', 'HEAD', 'main']), await lab.git(['rev-parse', 'main']));
    expect(lab.shell.screen, Screen.history);
    await lab.close();
  });

  testWidgets('copies code with its line breaks', (t) async {
    final lab = await Lab.open(t);
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    final from = find.textContaining('import { strongestGust', findRichText: true).first, to = find.textContaining('const peak', findRichText: true).first;
    final drag = await t.startGesture(t.getTopLeft(from) + const Offset(1, 8), kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 50));
    await drag.moveTo(t.getTopLeft(to) + const Offset(1, 8));
    await t.pump(const Duration(milliseconds: 50));
    await drag.up();
    await t.pump(const Duration(milliseconds: 50));
    await lab.shot('selection');
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyC);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    expect(copied, startsWith('import { strongestGust } from "../wind";\nimport { SOUNDS } from "./sounds";\n\nexport function'));
    await lab.close();
  });

  testWidgets('keeps the water moving, and still when told to', (t) async {
    final lab = await Lab.open(t, still: false);
    for (var i = 0; i < 20; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 40));
    }
    expect(lab.motion.seconds, greaterThan(.2));
    await lab.shot('moving');
    await lab.tap('Find');
    await t.enterText(find.byType(EditableText).last, 'still');
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    final at = lab.motion.seconds;
    await lab.rest();
    expect((lab.motion.still, lab.motion.seconds), (true, at));
    await lab.until(() => (Settings('${lab.folder.path}/settings')..load()).stillWater, 'the settings to be written');
    await lab.close();
  });

  testWidgets('notices what happens outside, and keeps a message for later', (t) async {
    final lab = await Lab.open(t, watch: true);
    await lab.tap(find.textContaining('Show harbour depth').first);
    await lab.git(['commit', '--quiet', '-am', 'From the terminal']);
    await lab.until(() => lab.desk.row(0).summary == 'From the terminal', 'the app to notice the commit');
    expect(lab.desk.info!.title, 'Show harbour depth in metres or feet', reason: 'what was open stays open');
    lab.shell.goTo(Place.changes);
    await lab.rest();
    await t.enterText(find.byType(EditableText).last, 'Half a thought');
    await lab.rest();
    final path = lab.desk.path;
    await lab.close();
    final again = Shell(Settings('${lab.folder.path}/settings')..load(), watch: false);
    await t.runAsync(() => again.open(path));
    expect(again.desk!.message.text, 'Half a thought');
    again.dispose();
  });
}
