import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/engine/api/types.dart';
import 'package:merganser/model/desk.dart';

import 'lab.dart';

/// Changing older commits, patch files, stashing a part, and submodules that come and go.
void main() {
  setUpAll(wake);

  /// Three commits that no server has. The middle one changes two files.
  Future<Lab> start(WidgetTester t, {Size size = const Size(1440, 900)}) async {
    final lab = await Lab.open(t, size: size);
    await lab.git(['stash', '-u', '-q']);
    await lab.write('bell.txt', 'one\ntwo\nthree\nfour\nfive\nsix\n');
    await lab.git(['add', '.']);
    await lab.git(['commit', '-q', '-m', 'Add a bell']);
    await lab.write('bell.txt', 'ONE\ntwo\nthree\nfour\nfive\nSIX\n');
    await lab.write('horn.txt', 'toot\n');
    await lab.git(['add', '.']);
    await lab.git(['commit', '-q', '-m', 'Louder, and a horn']);
    await lab.write('last.txt', 'last\n');
    await lab.git(['add', '.']);
    await lab.git(['commit', '-q', '-m', 'Last']);
    await lab.refresh();
    return lab;
  }

  Future<List<String>> log(Lab lab, int n) async => (await lab.git(['log', '-$n', '--format=%s'])).split('\n');
  Finder field(String label) => find.descendant(of: find.bySemanticsLabel(label), matching: find.byType(EditableText));
  Future<void> open(Lab lab, int at) async {
    lab.desk.goTo(Place.history);
    lab.desk.select(lab.desk.state.loose[at]);
    await lab.rest();
  }

  Future<void> undo(Lab lab) => lab.tap(find.text('Undo').last);

  testWidgets('splits a commit in two', (t) async {
    final lab = await start(t), head = lab.desk.state.head;
    await open(lab, 1);
    await lab.more('Split');
    await lab.until(() => find.text('ONE').evaluate().isNotEmpty, 'the lines');
    await lab.rest();
    expect(find.text('Leave something out first'), findsOneWidget);
    await lab.tap(find.bySemanticsLabel(RegExp('^Added, included: SIX')));
    await lab.tap(find.bySemanticsLabel(RegExp('^Removed, included: six')));
    await lab.tap(find.bySemanticsLabel('Keep horn.txt in this commit'));
    expect(find.text('Write both messages first'), findsOneWidget);
    await t.enterText(find.byType(EditableText).at(find.byType(EditableText).evaluate().length - 2), 'Louder');
    await t.enterText(find.byType(EditableText).last, 'Six and a horn');
    await lab.rest();
    await lab.shot('split');
    await lab.tap('Split it in two');
    expect(await log(lab, 4), ['Last', 'Six and a horn', 'Louder', 'Add a bell']);
    expect(await lab.git(['show', 'HEAD~2:bell.txt']), 'ONE\ntwo\nthree\nfour\nfive\nsix');
    expect(lab.desk.info!.title, 'Louder');
    await lab.shot('split-done');
    await undo(lab);
    expect(lab.desk.state.head, head);
    await lab.close();
  });

  testWidgets('takes a file out of a commit, in a small window', (t) async {
    final lab = await start(t, size: const Size(760, 560));
    await open(lab, 1);
    await lab.ctrl(LogicalKeyboardKey.keyK);
    await t.enterText(find.byType(EditableText).last, 'split two');
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    await lab.tap(find.bySemanticsLabel('Keep horn.txt in this commit'));
    await lab.shot('split-small');
    await lab.tap('Is uncommitted again');
    await lab.shot('split-small-out');
    await lab.tap('Take it out');
    expect(await log(lab, 3), ['Last', 'Louder, and a horn', 'Add a bell']);
    expect(lab.desk.changes!.single.file.path, 'horn.txt');
    expect(lab.desk.place, Place.changes);
    await undo(lab);
    expect(lab.desk.changes, isEmpty);
    await lab.close();
  });

  testWidgets('puts changes into an older commit', (t) async {
    final lab = await start(t), head = lab.desk.state.head;
    lab.desk.message.text = 'A draft';
    await lab.write('horn.txt', 'toot\ntoot\n');
    await lab.refresh();
    await open(lab, 1);
    await lab.tap('Amend');
    expect(find.text('What is ticked goes into that older commit.'), findsOneWidget);
    expect(lab.desk.message.text, 'Louder, and a horn');
    await lab.shot('amend-older');
    await lab.tap('Amend, adding 1 file');
    expect(await lab.git(['show', 'HEAD~1:horn.txt']), 'toot\ntoot');
    expect(lab.desk.info!.title, 'Louder, and a horn');
    expect(lab.desk.changes, isEmpty);
    expect(lab.desk.message.text, 'A draft');
    await undo(lab);
    expect(lab.desk.state.head, head);
    expect(lab.desk.amendingOlder, true);
    expect(lab.desk.changes!.length, 1);
    await lab.tap('Stop amending');
    // something later is in the way
    await lab.write('bell.txt', 'uno\ntwo\nthree\nfour\nfive\nSIX\n');
    await lab.refresh();
    await open(lab, 2);
    await lab.tap('Amend');
    await lab.tap(find.textContaining('Amend, adding'));
    expect(lab.shell.message!.trouble, true);
    expect(lab.shell.message!.text, contains('Clean up'));
    await lab.shot('amend-older-clash');
    expect(lab.desk.state.head, head);
    await lab.close();
  });

  testWidgets('saves patches and applies them', (t) async {
    final lab = await start(t), to = '${lab.folder.path}/out.patch', asked = <String>[];
    lab.shell
      ..askPlace = ((name) async {
        asked.add(name);
        return to;
      })
      ..askFile = (() async => to);
    await open(lab, 1);
    await lab.more('Save as a patch');
    await lab.until(() => lab.shell.message?.text == 'Saved as $to', 'the patch');
    expect(asked, ['louder-and-a-horn.patch']);
    // from before that commit it can be made again
    await lab.git(['reset', '-q', '--hard', 'HEAD~2']);
    await lab.refresh();
    lab.desk.goTo(Place.changes);
    await lab.rest();
    await lab.tap(find.bySemanticsLabel('More'));
    await lab.shot('more-nothing');
    await lab.tap('Apply a patch');
    await lab.until(() => find.textContaining('It holds 1 commit').evaluate().isNotEmpty, 'the patch to be read');
    await lab.rest();
    await lab.shot('patch');
    await lab.tap('Add the commit');
    expect((await log(lab, 1)).single, 'Louder, and a horn');
    await undo(lab);
    expect((await log(lab, 1)).single, 'Add a bell');
    await lab.ctrl(LogicalKeyboardKey.keyK);
    await t.enterText(find.byType(EditableText).last, 'apply patch');
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.until(() => find.text('Only change the files').evaluate().isNotEmpty, 'the patch to be read');
    await lab.rest();
    await lab.tap('Only change the files');
    expect(lab.desk.changes!.map((c) => c.file.path), ['bell.txt', 'horn.txt']);
    // it doesn't fit twice
    await lab.tap(find.bySemanticsLabel('More'));
    await lab.shot('more');
    await lab.tap('Apply a patch');
    await lab.until(() => find.textContaining('It doesn\'t fit').evaluate().isNotEmpty, 'the trouble');
    await lab.rest();
    expect(find.text('Only change the files'), findsNothing);
    await lab.shot('patch-trouble');
    await lab.tap('Add the commit');
    expect(find.text('Stash and go on'), findsOneWidget);
    // only what is ticked, over the old file
    lab.desk.tick(lab.desk.changes!.first, false);
    File(to).writeAsStringSync('');
    await lab.rest();
    await lab.tap(find.bySemanticsLabel('More'));
    await lab.tap('Save what is ticked as a patch');
    await lab.tap('Replace it');
    await lab.until(() => File(to).lengthSync() > 0, 'the other patch');
    expect(File(to).readAsStringSync(), allOf(contains('horn.txt'), isNot(contains('bell.txt'))));
    expect(asked.last, 'tidewatch-changes.patch');
    File(to).writeAsStringSync('hello');
    await lab.rest();
    await lab.tap(find.bySemanticsLabel('More'));
    await lab.tap('Apply a patch');
    await lab.until(() => find.textContaining('isn\'t a patch').evaluate().isNotEmpty, 'the other trouble');
    await lab.close();
  });

  testWidgets('stashes only what is ticked', (t) async {
    final lab = await start(t);
    await lab.write('bell.txt', 'uno\ntwo\nthree\nfour\nfive\nseis\n');
    await lab.write('last.txt', 'other\n');
    lab.desk.goTo(Place.changes);
    await lab.refresh();
    await lab.tap(find.bySemanticsLabel('More'));
    expect(find.text('Stash what is ticked'), findsNothing, reason: 'there is a button for everything');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    lab.desk.tick(lab.desk.changes!.last, false);
    unawaited(lab.desk.showChange('bell.txt'));
    await lab.rest();
    await lab.tap(find.bySemanticsLabel(RegExp('^Added, included: seis')));
    await lab.tap(find.bySemanticsLabel(RegExp('^Removed, included: SIX')));
    await lab.tap(find.bySemanticsLabel('More'));
    await lab.shot('stash-ticked');
    await lab.tap('Stash what is ticked');
    expect(lab.read('bell.txt'), 'ONE\ntwo\nthree\nfour\nfive\nseis\n');
    expect(lab.read('last.txt'), 'other\n');
    expect(lab.desk.state.stashes.length, 2, reason: 'the test began with one');
    expect(lab.desk.ticked, 0, reason: 'what stays was left out');
    await undo(lab);
    expect(lab.read('bell.txt'), 'uno\ntwo\nthree\nfour\nfive\nseis\n');
    expect(lab.desk.state.stashes.length, 1);
    expect(lab.desk.ticks['bell.txt']!.out.length, 2);
    await lab.close();
  });

  testWidgets('adds and removes a submodule', (t) async {
    final lab = await start(t), at = '${lab.folder.path}/work/charts';
    if (Platform.environment['GIT_CONFIG_GLOBAL'] == null) fail('Run this with tool/test.sh');
    await lab.git(['config', '--global', 'protocol.file.allow', 'always']);
    await lab.git(['init', '-q', at]);
    await lab.write('chart.txt', 'chart\n', at: at);
    await lab.git(['add', '.'], at: at);
    await lab.git(['-c', 'user.name=Ann', '-c', 'user.email=ann@example.com', 'commit', '-q', '-m', 'Chart'], at: at);
    lab.desk.goTo(Place.changes);
    await lab.rest();
    await lab.tap(find.bySemanticsLabel('More'));
    await lab.tap('Add a submodule');
    await lab.shot('part-add');
    await lab.tap('Add');
    expect(find.text('Paste the address of a repository first.'), findsOneWidget);
    await t.enterText(field('Address'), at);
    await lab.tap('Add');
    await lab.until(() => lab.desk.parts.isNotEmpty, 'the submodule');
    await lab.rest();
    expect(lab.exists('charts/chart.txt'), true);
    expect(lab.shell.message!.text, 'Added charts. Commit it, so that others get it, too');
    await lab.shot('part-added');
    await lab.git(['commit', '-q', '-m', 'With charts']);
    await lab.refresh();
    await lab.ctrl(LogicalKeyboardKey.keyK);
    await t.enterText(find.byType(EditableText).last, 'look submodule');
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    await lab.tap('charts');
    await lab.shot('part-menu');
    await lab.tap('Remove it');
    await lab.shot('part-remove');
    await lab.tap('Remove it');
    await lab.until(() => lab.desk.parts.isEmpty, 'it to go');
    await lab.rest();
    expect(lab.exists('charts'), false);
    expect(lab.desk.changes!.map((c) => (c.file.path, c.file.state)), [('.gitmodules', FileState.deleted), ('charts', FileState.submodule)]);
    await undo(lab);
    await lab.until(() => lab.desk.parts.isNotEmpty, 'it to come back');
    expect((lab.exists('charts/chart.txt'), lab.desk.changes!.length), (true, 0));
    await lab.close();
  });
}
