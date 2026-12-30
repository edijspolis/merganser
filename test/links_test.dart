import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/forge.dart';
import 'package:merganser/model/shell.dart';
import 'package:merganser/screens/commit_sheet.dart';
import 'package:merganser/screens/linked.dart';

import 'lab.dart';

/// Links in messages, the menu of a file in a commit, and the filter of the repositories.
void main() {
  setUpAll(wake);

  const hub = Project(ForgeKind.gitHub, 'https://github.com', 'mara/tidewatch'), lab = Project(ForgeKind.gitLab, 'https://git.example.com', 'sea/deep/boat');
  List<String> urls(String text, [Project? home = hub]) => [for (final l in findLinks(text, home)) ?l.url];

  test('finds web addresses', () {
    expect(urls('See https://a.example/x?y=1#z, and (http://b.example/c_(d)).'), ['https://a.example/x?y=1#z', 'http://b.example/c_(d)']);
    expect(urls('<https://a.example> "https://b.example/" **https://c.example/d**'), ['https://a.example', 'https://b.example/', 'https://c.example/d']);
    // nothing that could start a program
    expect(urls('file:///etc/passwd javascript:alert(1) ssh://x https:// ftp://a.b'), isEmpty);
    const text = 'Fix #12: see https://a.example/#13. Done';
    expect(findLinks(text, hub).map((l) => l.text).join(), text);
  });

  test('finds issues and pull requests', () {
    expect(urls('Fix the tide (#12), closes #7'), ['https://github.com/mara/tidewatch/issues/12', 'https://github.com/mara/tidewatch/issues/7']);
    expect(urls('As in flutter/flutter#345.'), ['https://github.com/flutter/flutter/issues/345']);
    expect(urls('!3 and #4', lab), ['https://git.example.com/sea/deep/boat/-/merge_requests/3', 'https://git.example.com/sea/deep/boat/-/issues/4']);
    expect(urls('colour #123abc, C#12, a_#3, ## 4, #, great!3 &#39; #1234567890'), isEmpty);
    expect(urls('#12', null), isEmpty);
    expect(urls('!12'), isEmpty);
  });

  testWidgets('opens a link of a message', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['commit', '--quiet', '--allow-empty', '-m', 'Read https://title.example/a', '-m', 'More at https://body.example/b, and so on.']);
    await lab.refresh();
    lab.desk.select(lab.desk.row(0).id);
    await lab.rest();
    await lab.shot('links');
    Future<void> tapOn(String link) async {
      await t.tapOnText(find.textRange.ofSubstring(link, descendentOf: find.byType(CommitSheet)));
      await lab.rest();
    }

    await tapOn('https://title.example/a');
    await tapOn('https://body.example/b');
    expect(lab.pages, ['https://title.example/a', 'https://body.example/b']);
    await lab.close();
  });

  testWidgets('a file of a commit has a menu', (t) async {
    final lab = await Lab.open(t), info = lab.desk.info!, file = info.files.last;
    Future<void> menu() async {
      await t.tap(
        find.descendant(of: find.byType(FileTabs), matching: find.textContaining(file.path.split('/').last)),
        buttons: kSecondaryButton,
      );
      await lab.rest();
    }

    await menu();
    await lab.shot('file-menu');
    expect(find.text('As it was in this commit'), findsNWidgets(2));
    final to = '${lab.folder.path}/copy.txt';
    lab.shell.askPlace = (_) async => to;
    await lab.tap('Save a copy');
    await lab.until(() => File(to).existsSync(), 'the copy');
    await lab.rest();
    expect(File(to).readAsStringSync().trimRight(), await lab.git(['show', '${info.id}:${file.path}']));
    await menu();
    await lab.tap('Look at all of it');
    expect(find.bySemanticsLabel(RegExp('The files at')), findsWidgets);
    expect(t.takeException(), null);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();

    // of a deleted one, there is only its story
    await lab.git(['rm', '--quiet', file.path]);
    await lab.git(['commit', '--quiet', '-m', 'Take it out', '--', file.path]);
    await lab.refresh();
    lab.desk.select(lab.desk.row(0).id);
    await lab.rest();
    await t.tap(
      find.descendant(of: find.byType(FileTabs), matching: find.textContaining('schedule.test.ts')),
      buttons: kSecondaryButton,
    );
    await lab.rest();
    expect(find.text('Copy the path'), findsOneWidget);
    expect(find.text('Save a copy'), findsNothing);
    await lab.close();
  });

  testWidgets('filters the repositories', (t) async {
    final lab = await Lab.open(t), shell = lab.shell;
    shell.showLibrary();
    await lab.rest();
    expect(find.bySemanticsLabel('Filter repositories'), findsNothing);
    for (final name in ['harbour', 'harbour-tools', 'lantern', 'mast', 'rudder']) {
      final at = '${lab.folder.path}/$name';
      Directory(at).createSync();
      await lab.git(['init', '--quiet', '-b', name == 'mast' ? 'storm' : 'main'], at: at);
      shell.settings.add(at);
    }
    shell.showLibrary();
    await lab.rest();
    await lab.ctrl(LogicalKeyboardKey.keyF);
    t.testTextInput.enterText('HARB');
    await lab.rest();
    await lab.shot('repositories-filter');
    expect(find.text('harbour'), findsOneWidget);
    expect(find.text('harbour-tools'), findsOneWidget);
    expect(find.text('lantern'), findsNothing);
    t.testTextInput.enterText('nowhere');
    await lab.rest();
    expect(find.text('No repository here is called that.'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    expect(find.text('harbour'), findsOneWidget);
    // also by the branch, and Enter opens the first
    await lab.ctrl(LogicalKeyboardKey.keyF);
    t.testTextInput.enterText('storm mast');
    await lab.rest();
    await t.testTextInput.receiveAction(TextInputAction.done);
    await lab.until(() => shell.desk?.path == '${lab.folder.path}/mast', 'it to open');
    await lab.rest();
    expect(shell.screen, Screen.history);
    await lab.close();
  });
}
