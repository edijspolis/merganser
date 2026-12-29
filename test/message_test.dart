import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/model/words.dart';

import 'lab.dart';

/// The commit box: how messages begin, earlier ones, checks, and pushing right away.
void main() {
  setUpAll(wake);

  Finder message() => find.byType(EditableText).last;

  Future<Lab> open(WidgetTester t, {Size size = const Size(1440, 900)}) async {
    final lab = await Lab.open(t, size: size);
    lab.shell.goTo(Place.changes);
    await lab.rest();
    return lab;
  }

  Future<void> write(Lab lab, String text) async {
    await lab.t.enterText(message(), text);
    await lab.rest();
  }

  Future<void> earlier(Lab lab) async {
    await lab.tap('Earlier');
    await lab.until(() => find.text('Your earlier messages').evaluate().isNotEmpty, 'the earlier messages');
    await lab.rest();
  }

  /// A program that git runs before each commit.
  Future<void> check(Lab lab, String text) async {
    final at = File('${lab.repo}/.git/hooks/pre-commit')..parent.createSync(recursive: true);
    at.writeAsStringSync('#!/bin/sh\n$text\n');
    await lab.t.runAsync(() => Process.run('chmod', ['+x', at.path]));
    await lab.refresh();
  }

  testWidgets('brings back an earlier message, and what it took the place of', (t) async {
    final lab = await open(t);
    await earlier(lab);
    await lab.shot('message-earlier');
    const old = 'Warn crews 40 minutes before the tide turns';
    expect(find.text(old), findsOneWidget);
    await lab.tap(old);
    expect(lab.desk.message.text, startsWith(old));
    await write(lab, 'Half a thought');
    await earlier(lab);
    await lab.tap(old);
    expect(lab.desk.message.text, startsWith(old));
    await lab.tap('Bring it back');
    expect(lab.desk.message.text, 'Half a thought');
    await lab.close();
  });

  testWidgets('starts with the template of the repository', (t) async {
    final lab = await open(t);
    await write(lab, 'Mine');
    await lab.write('../template', '# Say why, not only what.\n[area] \n\nTicket:\n');
    await lab.git(['config', 'commit.template', '../template']);
    await lab.refresh();
    expect(lab.desk.message.text, 'Mine', reason: 'what you wrote stays');
    await lab.tap(find.textContaining(RegExp('^Commit . files to')));
    lab.shell.goTo(Place.changes);
    await lab.write('new.txt', 'x\n');
    await lab.refresh();
    expect(lab.desk.message.text, '[area]\n\nTicket:');
    await lab.shot('message-template');
    // that alone says nothing yet, and is no draft either
    expect(find.text('Write a message first'), findsOneWidget);
    expect((lab.desk.draft, lab.shell.settings.drafts[lab.desk.path]), ('', null));
    // emptied by hand, it stays empty
    await write(lab, '');
    await lab.refresh();
    expect(lab.desk.message.text, '');
    await earlier(lab);
    expect(find.text('Say why, not only what.'), findsNWidgets(2), reason: 'in the empty field and in the menu');
    await lab.tap('The template');
    expect(lab.desk.message.text, '[area]\n\nTicket:');
    await write(lab, '[tides] Better\n\nTicket: 7');
    await lab.tap('Commit 1 file to storm-alerts');
    expect(await lab.git(['log', '-1', '--format=%B']), '[tides] Better\n\nTicket: 7');
    await lab.close();
  });

  testWidgets('shows the comments of a template in an empty field', (t) async {
    final lab = await open(t);
    await lab.write('../template', '# Say why, not only what.\n');
    await lab.git(['config', 'commit.template', '../template']);
    await lab.refresh();
    expect(lab.desk.message.text, '');
    expect(find.text('Say why, not only what.'), findsOneWidget);
    await lab.close();
  });

  testWidgets('commits and pushes in one go', (t) async {
    final lab = await open(t);
    await write(lab, 'Straight away');
    await lab.tap(find.bySemanticsLabel('More ways to commit'));
    await lab.shot('message-more');
    expect(find.text('Commit without checks'), findsNothing);
    await lab.tap('Commit and push');
    await lab.until(() => lab.shell.message?.text.startsWith('Pushed to') ?? false, 'the push');
    expect(await lab.git(['log', '-1', '--format=%s', '@{upstream}']), 'Straight away');
    // and with the keyboard
    await lab.write('new.txt', 'x\n');
    lab.shell.goTo(Place.changes);
    await lab.refresh();
    await write(lab, 'By key');
    for (final k in [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.shiftLeft]) {
      await t.sendKeyDownEvent(k);
    }
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    for (final k in [LogicalKeyboardKey.shiftLeft, LogicalKeyboardKey.controlLeft]) {
      await t.sendKeyUpEvent(k);
    }
    await lab.until(() => lab.desk.busy == null && lab.desk.ahead == 0, 'the push');
    await lab.rest();
    expect(await lab.git(['log', '-1', '--format=%s', '@{upstream}']), 'By key');
    await lab.close();
  });

  testWidgets('keeps the commit when the push is turned away', (t) async {
    final lab = await open(t);
    Directory('${lab.folder.path}/work/tidewatch-server.git').renameSync('${lab.folder.path}/work/away.git');
    await write(lab, 'Stays here');
    unawaitedCommit(lab, push: true);
    await lab.until(() => lab.shell.message?.trouble ?? false, 'the bad news');
    expect(await lab.git(['log', '-1', '--format=%s']), 'Stays here');
    expect(lab.desk.steps.first.what, 'Committed "Stays here"');
    await lab.close();
  });

  testWidgets('asks before a rewritten branch replaces the one on the server', (t) async {
    final lab = await open(t);
    await lab.git(['push', '-q', 'origin', 'HEAD']);
    await lab.git(['commit', '-q', '--amend', '-m', 'Said better']);
    await lab.refresh();
    expect(lab.desk.rewritten, isTrue);
    final there = await lab.git(['rev-parse', '@{upstream}']);
    await write(lab, 'On top');
    unawaitedCommit(lab, push: true);
    await lab.until(() => find.text('Replace origin/storm-alerts?').evaluate().isNotEmpty, 'the question');
    expect(await lab.git(['log', '-1', '--format=%s']), 'On top');
    expect(await lab.git(['rev-parse', '@{upstream}']), there);
    await lab.close();
  });

  testWidgets('commits anyway when a check says no', (t) async {
    final lab = await open(t);
    await check(lab, 'echo "Lint: two problems"; exit 1');
    final before = await lab.git(['rev-parse', 'HEAD']);
    await write(lab, 'Hurry');
    await lab.tap(find.textContaining(RegExp('^Commit . files to')));
    expect(lab.shell.message!.text, 'A check in this repository stopped the commit.');
    expect(lab.shell.message!.detail, contains('Lint: two problems'));
    expect((await lab.git(['rev-parse', 'HEAD']), lab.desk.message.text), (before, 'Hurry'));
    await lab.shot('message-check');
    await lab.tap('Commit anyway');
    expect(await lab.git(['log', '-1', '--format=%s']), 'Hurry');
    // or without asking it at all
    await lab.write('new.txt', 'x\n');
    lab.shell.goTo(Place.changes);
    await lab.refresh();
    await write(lab, 'Again');
    await lab.tap(find.bySemanticsLabel('More ways to commit'));
    await lab.tap('Commit without checks');
    expect(await lab.git(['log', '-1', '--format=%s']), 'Again');
    await lab.close();
  });

  testWidgets('says when the first line gets long, and fits a small window', (t) async {
    final lab = await open(t, size: const Size(760, 560));
    await write(lab, 'x' * 80);
    expect(find.text('First line too long: 80 of 72 letters'), findsOneWidget);
    await lab.shot('message-small');
    await lab.close();
  });

  test('knows a good first line', () {
    expect(messageHint(''), null);
    expect(messageHint('Short\n\nAnd ${'long ' * 40}'), null);
    expect(messageHint('é' * 50), null);
    expect(messageHint('x' * 60), '60 of 72 letters in the first line');
    expect(messageHint('One\nTwo'), 'Better leave the second line empty');
  });
}

void unawaitedCommit(Lab lab, {bool push = false}) {
  lab.desk.commit(push: push).ignore();
}
