import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/engine/api/types.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/model/opener.dart';
import 'package:merganser/model/settings.dart';
import 'package:merganser/model/words.dart';
import 'package:merganser/screens/partners.dart';
import 'package:merganser/screens/several.dart';
import 'package:merganser/screens/settings.dart';

import 'lab.dart';

/// Small things that are needed every day.
void main() {
  setUpAll(wake);

  Finder row(String title) => find.bySemanticsLabel(RegExp('^${RegExp.escape(title)}, '));

  Future<void> click(Lab lab, String title, {LogicalKeyboardKey? holding}) async {
    if (holding != null) await lab.t.sendKeyDownEvent(holding);
    await lab.t.tap(row(title));
    await lab.t.pump();
    if (holding != null) await lab.t.sendKeyUpEvent(holding);
    await lab.rest();
  }

  /// Opens the menu of something.
  Future<void> menu(Lab lab, Finder what) async {
    await lab.t.tap(what, buttons: kSecondaryButton);
    await lab.rest();
  }

  testWidgets('picks several commits, and copies and reverts them', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '-u', '-q']);
    await lab.git(['switch', '-q', '-c', 'extras', 'main']);
    for (final n in ['One', 'Two', 'Three']) {
      await lab.write('$n.txt', '$n\n');
      await lab.git(['add', '.']);
      await lab.git(['commit', '-q', '-m', 'Extra $n']);
    }
    await lab.git(['switch', '-q', 'storm-alerts']);
    await lab.refresh();
    final before = lab.desk.state.head;

    await click(lab, 'Extra Three');
    await click(lab, 'Extra One', holding: LogicalKeyboardKey.shiftLeft);
    expect(find.byType(SeveralSheet), findsOneWidget);
    expect([for (final c in lab.desk.pickedRows) c.summary], ['Extra Three', 'Extra Two', 'Extra One']);
    await click(lab, 'Extra Two', holding: LogicalKeyboardKey.controlLeft);
    expect(find.text('Compare them'), findsOneWidget);
    await click(lab, 'Extra Two', holding: LogicalKeyboardKey.controlLeft);
    await lab.shot('several');
    await lab.tap('Cherry-pick onto storm-alerts');
    expect(await lab.git(['log', '-n', '3', '--format=%s']), 'Extra Three\nExtra Two\nExtra One');
    expect(lab.desk.several, false);
    expect(find.text('Cherry-picked 3 commits onto storm-alerts'), findsOneWidget);

    // and back again, with one that has to be left where it is
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    for (var i = 0; i < 2; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await lab.rest();
    }
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(lab.desk.pickedRows.length, 3);
    await lab.tap('Revert');
    expect(await lab.git(['log', '-n', '3', '--format=%s']), 'Revert "Extra One"\nRevert "Extra Two"\nRevert "Extra Three"');
    await lab.tap('Undo');
    expect(await lab.git(['log', '-n', '1', '--format=%s']), 'Extra Three');
    await lab.git(['reset', '-q', '--hard', before!]);
    await lab.refresh();
    await click(lab, 'Extra Three');
    await menu(lab, row('Extra One').first);
    await lab.shot('several-menu');
    await lab.tap('Pick this one, too');
    expect(lab.desk.pickedRows.length, 2);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    expect(lab.desk.several, false);
    await lab.close();
  });

  testWidgets('picks every commit in between, whatever branch it is on', (t) async {
    final lab = await Lab.open(t);
    String title(int i) => lab.desk.row(i).summary;
    List<int> picked() => [for (final c in lab.desk.pickedRows) lab.desk.rowOf(c.id)!];
    expect({for (var i = 0; i < 5; i++) lab.desk.row(i).lane}.length, greaterThan(2));

    await click(lab, title(0));
    await click(lab, title(4), holding: LogicalKeyboardKey.shiftLeft);
    expect(picked(), [0, 1, 2, 3, 4]);
    await lab.shot('several-branches');
    await click(lab, title(2), holding: LogicalKeyboardKey.controlLeft);
    expect(picked(), [0, 1, 3, 4]);
    await click(lab, title(6), holding: LogicalKeyboardKey.controlLeft);
    expect(picked(), [0, 1, 3, 4, 6]);
    // from below, too, and shorter again
    await click(lab, title(5));
    expect(picked(), isEmpty);
    await click(lab, title(1), holding: LogicalKeyboardKey.shiftRight);
    expect(picked(), [1, 2, 3, 4, 5]);
    await click(lab, title(3), holding: LogicalKeyboardKey.shiftRight);
    expect(picked(), [3, 4, 5]);

    await click(lab, title(0));
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    for (final (key, n) in [(LogicalKeyboardKey.arrowDown, 1), (LogicalKeyboardKey.arrowDown, 2), (LogicalKeyboardKey.arrowDown, 3), (LogicalKeyboardKey.arrowUp, 2)]) {
      await t.sendKeyEvent(key);
      await lab.rest();
      expect(picked(), [for (var i = 0; i <= n; i++) i]);
    }
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await lab.close();
  });

  testWidgets('ignores files, and takes that back', (t) async {
    final lab = await Lab.open(t);
    for (final f in ['logs/a.tmp', 'logs/b.tmp', 'c.tmp']) {
      await lab.write(f, 'x\n');
    }
    await lab.refresh();
    lab.shell.goTo(Place.changes);
    await lab.rest();
    final n = lab.desk.changes!.length;
    await menu(lab, find.text('a.tmp').first);
    await lab.shot('ignore-file');
    await lab.tap('Ignore');
    await lab.shot('ignore');
    await lab.tap('All *.tmp files');
    expect(lab.desk.changes!.length, n - 3 + 1);
    expect(lab.read('.gitignore'), endsWith('*.tmp\n'));
    await lab.tap('Undo');
    expect(lab.desk.changes!.length, n);
    await menu(lab, find.text('a.tmp').first);
    await lab.tap('Ignore');
    await lab.tap('Everything in logs');
    expect(lab.read('.gitignore'), endsWith('/logs/\n'));
    await lab.close();
  });

  testWidgets('opens files and folders elsewhere', (t) async {
    final lab = await Lab.open(t);
    lab.shell.settings
      ..editor = '"/opt/my editor/run" --wait'
      ..terminal = 'term -x';
    lab.shell.goTo(Place.changes);
    await lab.rest();
    final path = lab.desk.openChange!;
    await lab.tap('Edit');
    await lab.until(() => lab.started.isNotEmpty, 'the editor');
    expect(lab.started.single.$1, ['/opt/my editor/run', '--wait', '${lab.desk.path}/$path']);
    unawaited(lab.shell.openTerminal());
    await lab.until(() => lab.started.length == 2, 'the terminal');
    unawaited(lab.shell.showFolder('src/wind.ts'));
    await lab.until(() => lab.started.length == 3, 'the file manager');
    expect(lab.started[1].$1, ['term', '-x']);
    expect(lab.started[1].$2, lab.desk.path);
    expect(lab.started[2].$1.last, '${lab.desk.path}/src');
    unawaited(lab.shell.edit('gone.txt'));
    await lab.until(() => lab.shell.message?.trouble ?? false, 'the answer');
    expect(lab.shell.message!.text, 'gone.txt isn\'t in your files any more');
    lab.shell.opener.start = (_, _) async => throw Exception('no such program');
    await lab.tap('Edit');
    await lab.until(() => lab.shell.message?.detail.contains('no such program') ?? false, 'the trouble');
    expect(lab.shell.message!.text, contains('Settings lets you choose another editor'));
    lab.shell.hush();
    unawaited(showSettings(t.element(find.text('Edit')), lab.shell));
    await lab.rest();
    await t.ensureVisible(find.text('Editor'));
    await lab.rest();
    await lab.until(() => find.text('/opt/my editor/run').evaluate().isNotEmpty, 'the programs');
    await lab.shot('programs');
    expect(find.text('/opt/my editor/run'), findsOneWidget);
    await lab.close();
  });

  testWidgets('says who wrote it with you', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560));
    lab.shell.goTo(Place.changes);
    await lab.rest();
    await lab.tap('Co-author');
    await lab.until(() => find.text('Priya Nair').evaluate().isNotEmpty, 'the people');
    await lab.rest();
    await lab.shot('partners');
    await lab.tap('Priya Nair');
    await lab.tap('Done');
    expect(find.byType(PartnerChips), findsOneWidget);
    await t.enterText(find.byType(EditableText).last, 'Together');
    await lab.rest();
    await lab.shot('partners-small');
    unawaited(lab.desk.commit());
    await lab.rest();
    final said = await lab.git(['log', '-1', '--format=%B']);
    expect(said, matches(RegExp(r'^Together\n\nCo-authored-by: Priya Nair <[^>]+>$')));
    expect(lab.desk.partners, isEmpty);
    // amending adds to that, and leaves who is there already
    unawaited(lab.desk.startAmending());
    await lab.rest();
    expect(lab.desk.blocked, isNotNull);
    lab.desk.setPartner(const Person(name: 'Bo', email: 'bo@example.com'), true);
    unawaited(lab.desk.commit());
    await lab.rest();
    expect(await lab.git(['log', '-1', '--format=%B']), '$said\nCo-authored-by: Bo <bo@example.com>');
    await lab.close();
  });

  test('puts names under a message', () {
    const a = Person(name: 'A', email: 'a@x'), b = Person(name: 'B', email: 'b@x');
    expect(withPartners('Hi\n', const []), 'Hi\n');
    expect(withPartners('Hi\n', const [a, b]), 'Hi\n\nCo-authored-by: A <a@x>\nCo-authored-by: B <b@x>');
    expect(withPartners('Hi\n\nSigned-off-by: C <c@x>', const [a]), 'Hi\n\nSigned-off-by: C <c@x>\nCo-authored-by: A <a@x>');
    expect(withPartners('Fix: this', const [a]), 'Fix: this\n\nCo-authored-by: A <a@x>');
    expect(withPartners('Hi\n\nCo-Authored-By: A <A@x>', const [a]), 'Hi\n\nCo-Authored-By: A <A@x>');
  });

  test('takes commands apart', () {
    expect(Opener.words('"/my apps/ed" -n  x'), ['/my apps/ed', '-n', 'x']);
    expect(const Program('x', ['/my apps/ed', '-n']).text, '"/my apps/ed" -n');
    expect(Opener.words('  '), isEmpty);
    // git writes paths with slashes on Windows, too, where Explorer needs the others
    expect(Opener.shows('C:/work/my project', 'windows'), ['explorer', r'C:\work\my project']);
    expect(Opener.shows('/work/project', 'macos'), ['open', '/work/project']);
    expect(Opener.shows('/work/project', 'linux'), ['xdg-open', '/work/project']);
  });

  test('starts terminals in a folder with any name', () {
    List<String> words(List<String> command, {bool takes = false}) => Opener.terminalWords(Program('x', command, takesFolder: takes), r'C:\a;calc');
    expect(words(['wt', '-d'], takes: true), ['wt', '-d', '.']);
    expect(words(['cmd', '/c', 'start', 'cmd']).last, isNot('cmd'));
    expect(words(['open', '-a', 'Terminal'], takes: true), ['open', '-a', 'Terminal', r'C:\a;calc']);
    expect(words(['kitty']), ['kitty']);
  });

  test('takes no name for a command on Windows', () async {
    final at = Directory.systemTemp.createTempSync('merganser'), start = Opener(Settings(at.path)).start;
    bool there(String name) => FileSystemEntity.typeSync('${at.path}/$name') != FileSystemEntityType.notFound;
    Future<void> wait(String name) async {
      for (var i = 0; i < 500 && !there(name); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(there(name), true, reason: name);
    }

    // a script in the repository that is called like a program, and names that go on with a command
    File('${at.path}/git.cmd').writeAsStringSync('@md taken\r\n');
    await start(['git', 'init', '-q', 'a&md,hurt'], at.path);
    await wait('a&md,hurt/.git/HEAD');
    final script = File('${at.path}/tool.cmd')..writeAsStringSync('@git.exe init -q %*\r\n');
    await start([script.path, 'b&md,hurt'], at.path);
    await wait('b&md,hurt/.git/HEAD');
    await start([script.path, '100%OS%'], at.path);
    await wait('100%OS%/.git/HEAD');
    expect((there('hurt'), there('taken')), (false, false));
    await expectLater(start(['nothing-like-it'], at.path), throwsA(isA<ProcessException>()));
    final broken = File('${at.path}/broken.exe')..writeAsStringSync('not a program');
    await expectLater(start([broken.path], at.path), throwsA(isA<ProcessException>().having((e) => e.message, 'why', isNotEmpty)));
    // what was started may hold on to the folder for a moment
    await Future<void>.delayed(const Duration(seconds: 1));
    at.deleteSync(recursive: true);
  }, skip: !Platform.isWindows);
}
