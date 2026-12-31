import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/model/own.dart';
import 'package:merganser/model/settings.dart';
import 'package:merganser/screens/own.dart';

import 'lab.dart';

/// Commands of your own in the menus.
void main() {
  setUpAll(wake);

  OwnCommand on(Spot spot, String command, {String name = 'Try it', bool asks = false}) => OwnCommand(name: name, command: command, spot: spot, asks: asks);
  List<String> filled(String command, {String branch = 'main', String file = 'a.txt'}) => on(Spot.file, command).filled({'BRANCH': branch, 'COMMIT': 'abc', 'FILE': file}, home: '/home/me');
  final unfit = throwsA(isA<Unfit>());

  test('takes a command apart', () {
    expect(OwnCommand.words('  a  "b c" d\'e f\'g "" --x="1 2"  '), ['a', 'b c', 'de fg', '', '--x=1 2']);
    expect(
      OwnCommand.words(
        r'C:\bin\x.exe "it'
        "'"
        's"',
      ),
      [r'C:\bin\x.exe', "it's"],
    );
    expect(OwnCommand.words('  '), isEmpty);
    expect(() => OwnCommand.words('a "b'), unfit);
  });

  test('puts names into a command, and never makes them a part of it', () {
    expect(filled(r'~/bin/x $BRANCH --at=${COMMIT}z $BRANCHES $HOME'), ['/home/me/bin/x', 'main', '--at=abcz', r'$BRANCHES', r'$HOME']);
    // a word stays one word, whatever is in it
    expect(filled(r'x $FILE', file: r'a b;$(id) "c".txt'), ['x', r'a b;$(id) "c".txt']);
    expect(filled(r'x $BRANCH', branch: r'$COMMIT'), ['x', r'$COMMIT']);
    // a shell looks the names up itself
    expect(filled(r'''sh -ec 'echo "$BRANCH"' $BRANCH''', branch: 'a;b'), ['sh', '-ec', r'echo "$BRANCH"', 'a;b']);
    expect(filled(r'sudo /bin/bash -c "x $FILE"', file: 'a;b').last, r'x $FILE');
    // others would read them as code
    expect(() => filled(r'ssh host deploy $BRANCH', branch: 'a;b'), unfit);
    expect(() => filled(r'ssh host rm $FILE', file: 'a b'), unfit);
    expect(() => filled(r'cmd.exe /c x $BRANCH', branch: 'a&b'), unfit);
    expect(() => filled(r'''python3 -c "print('$BRANCH')"''', branch: "a'b"), unfit);
    expect(filled(r'ssh host deploy $BRANCH', branch: 'fix/ā-1.2'), ['ssh', 'host', 'deploy', 'fix/ā-1.2']);
    expect(filled(r'git tag -m "of $FILE" x', file: 'a b'), ['git', 'tag', '-m', 'of a b', 'x']);
  });

  test('says what is wrong with a command', () {
    expect(on(Spot.commit, r'x $COMMIT $BRANCH').trouble, null);
    expect(on(Spot.commit, r'x $FILE').trouble, contains(r'know $FILE'));
    expect(on(Spot.commit, ' ').trouble, contains('Write a command'));
    expect(on(Spot.commit, "x 'y").trouble, contains('has no end'));
    expect(on(Spot.commit, 'x', name: ' ').trouble, contains('name'));
  });

  test('remembers them', () {
    final folder = Directory.systemTemp.createTempSync('merganser');
    addTearDown(() => folder.deleteSync(recursive: true));
    (Settings(folder.path)..own.add(on(Spot.branch, r'x "$BRANCH"', asks: true))).saveNow();
    final again = Settings(folder.path)..load();
    expect(again.own.single.json, {'name': 'Try it', 'command': r'x "$BRANCH"', 'for': 'branch', 'asks': true});
    // what a newer version wrote doesn't take the rest away
    expect(OwnCommand.read({'name': 'a', 'command': 'b', 'for': 'moon'}), null);
    expect(OwnCommand.read('x'), null);
  });

  testWidgets('adds, changes and removes one', (t) async {
    final lab = await Lab.open(t), own = lab.shell.settings.own;
    unawaited(showOwn(t.element(find.text('Find').first), lab.shell));
    await lab.rest();
    await lab.shot('own-new');
    Finder field(int n) => find.byType(EditableText).at(find.byType(EditableText).evaluate().length - 2 + n);
    await t.enterText(field(0), 'Deploy');
    await t.enterText(field(1), r'./deploy.sh $FILE');
    await lab.tap('Keep it');
    expect(find.text(r'Only commands for a changed file know $FILE.'), findsOneWidget);
    expect(own, isEmpty);
    await lab.tap('A branch');
    await t.enterText(field(1), r'./deploy.sh $BRANCH');
    await lab.tap('Ask before it runs');
    await lab.tap('Keep it');
    expect(own.single.json, {'name': 'Deploy', 'command': r'./deploy.sh $BRANCH', 'for': 'branch', 'asks': true});
    await lab.shot('own-list');
    await lab.tap('Change');
    await t.enterText(field(0), 'Ship');
    await lab.tap('Keep it');
    expect(own.single.name, 'Ship');
    await lab.tap('Remove');
    expect(own, isEmpty);
    lab.shell.message!.onAction!();
    await lab.rest();
    expect(own.single.name, 'Ship');
    await lab.close();
  });

  testWidgets('runs one from every menu', (t) async {
    final lab = await Lab.open(t), shell = lab.shell, desk = lab.desk;
    shell.settings.own.addAll([
      on(Spot.commit, r'check $COMMIT $BRANCH', name: 'Check it'),
      on(Spot.branch, r'deploy $BRANCH $COMMIT', name: 'Deploy it', asks: true),
      on(Spot.file, r'tidy $FILE', name: 'Tidy it'),
      on(Spot.repository, 'npm test', name: 'Run the tests'),
    ]);
    Future<void> shut() async {
      Navigator.of(t.element(find.text('It printed nothing.'))).pop();
      await lab.rest();
    }

    final id = desk.info!.id;
    await lab.more('Check it');
    expect(
      lab.started,
      [
        (['check', id, 'storm-alerts'], lab.repo),
      ].map((e) => isA<(List<String>, String)>().having((x) => (x.$1.join(' '), x.$2), 'command', (e.$1.join(' '), e.$2))),
    );
    expect(find.textContaining('Done in'), findsOneWidget);
    await shut();

    // this one asks first
    await lab.tap(lab.branch('offline-tables'));
    await lab.shot('own-menu');
    // the menu may be longer than the window
    await t.ensureVisible(find.text('Deploy it'));
    await lab.rest();
    await lab.tap('Deploy it');
    expect(lab.started.length, 1);
    expect(find.textContaining('deploy offline-tables '), findsOneWidget);
    await lab.tap('Run it');
    final tip = await lab.git(['rev-parse', 'offline-tables']);
    expect(lab.started.last.$1, ['deploy', 'offline-tables', tip]);
    await shut();

    shell.goTo(Place.changes);
    await lab.rest();
    await lab.tap(find.bySemanticsLabel('More').last);
    await lab.tap('Run the tests');
    expect(lab.started.last.$1, ['npm', 'test']);
    await shut();
    final path = desk.changes!.first.file.path;
    shell.runOwn(shell.settings.own[2], file: path);
    await lab.rest();
    expect(lab.started.last.$1, ['tidy', path]);
    await lab.close();
  });

  testWidgets('shows what it prints, and goes on without its window', (t) async {
    final lab = await Lab.open(t), shell = lab.shell;
    shell.opener.errand = lab.reallyErrand;
    void run(String script, String name) => shell.runOwn(on(Spot.repository, "sh -c '$script'", name: name));
    // it changes a file, which shows up by itself
    run(r'echo "on $BRANCH"; echo made > made.txt; sleep .3; echo wrong >&2; exit 4', 'Make it');
    await lab.until(() => find.textContaining('on storm-alerts\nwrong').evaluate().isNotEmpty, 'its words');
    await lab.until(() => find.textContaining('with the code 4').evaluate().isNotEmpty, 'its end');
    await lab.rest();
    await lab.shot('own-run');
    expect(lab.desk.changes!.map((c) => c.file.path), contains('made.txt'));
    expect(shell.message?.text, isNot('Make it failed'));
    Navigator.of(t.element(find.text('Copy all'))).pop();
    await lab.rest();

    // closed too early
    run('sleep .4; echo late', 'Take long');
    await lab.until(() => find.textContaining('Running for').evaluate().isNotEmpty, 'the window');
    await t.pump(const Duration(milliseconds: 400));
    Navigator.of(t.element(find.text('Stop'))).pop();
    await lab.until(() => shell.message?.text == 'Take long is done', 'the message');
    await lab.rest();
    await lab.tap('Show it');
    expect(find.text('late'), findsOneWidget);
    Navigator.of(t.element(find.text('Copy all'))).pop();
    await lab.rest();

    run('echo first; sleep 30', 'Never end');
    await lab.until(() => find.text('first').evaluate().isNotEmpty, 'its words');
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.text('Stop'));
    await lab.until(() => find.textContaining('Stopped after').evaluate().isNotEmpty, 'it to stop');
    Navigator.of(t.element(find.text('Copy all'))).pop();
    await lab.rest();

    shell.runOwn(on(Spot.repository, 'nothing-like-it', name: 'Not there'));
    await lab.until(() => find.text("nothing-like-it didn't start").evaluate().isNotEmpty, 'the bad news');
    await lab.rest();
    await lab.shot('own-missing');
    expect(shell.runs.length, 4);
    await lab.close();
  });
}
