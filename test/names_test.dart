import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/names.dart';
import 'package:merganser/model/settings.dart';
import 'package:merganser/screens/names.dart';

import 'lab.dart';

void main() {
  setUpAll(wake);

  test('reads an address whichever way it is written', () {
    for (final a in [
      'git@github.com:Harbour-Works/tidewatch.git',
      'https://github.com/harbour-works/tidewatch',
      'https://mara:secret@github.com/harbour-works/tidewatch.git/',
      'ssh://git@ssh.github.com:443/harbour-works/tidewatch.git',
      'github.com/harbour-works/tidewatch',
      'github.com:22/harbour-works/tidewatch',
    ]) {
      expect(plainAddress(a), 'github.com/harbour-works/tidewatch', reason: a);
    }
    expect(plainAddress('git@github-work:acme/x.git'), 'github-work/acme/x');
    expect(plainAddress('https://git.example.com:8443'), 'git.example.com');
    for (final a in ['', '/srv/git/x.git', '../x', '~/work', r'C:\work', 'file:///srv/x']) {
      expect(plainAddress(a), null, reason: a);
    }
  });

  test('finds whom a repository is for', () {
    const mine = Alias('Mara', 'mara@home.example', ['github.com']);
    const work = Alias('Mara Lind', 'mara@work.example', ['github.com/harbour-works', '/code/work']);
    const team = Alias('Mara (team)', 'team@work.example', ['github.com/harbour-works/secret', '/code/work/team']);
    const none = Alias('Nobody', 'x@y', []);
    String? at(String path, [List<String> there = const []]) => whoFits([none, mine, work, team], path, there)?.email;
    expect(at('/code/x'), null);
    expect(at('/code/x', ['git@github.com:someone/x.git']), 'mara@home.example');
    expect(at('/code/x', ['git@github.com:harbour-works/x.git']), 'mara@work.example');
    expect(at('/code/x', ['git@github.com:harbour-works/secret.git']), 'team@work.example');
    // only whole names count
    expect(at('/code/x', ['git@github.com:harbour-works-2/x.git']), 'mara@home.example');
    expect(at('/code/x', ['git@github.company.com:harbour-works/x.git']), null);
    expect(at('/code/workshop'), null);
    expect(at('/code/work'), 'mara@work.example');
    expect(at('/code/work/team/x'), 'team@work.example');
    // a folder says more than a whole server, and less than a part of one
    expect(at('/code/work/x', ['https://github.com/someone/x']), 'mara@work.example');
    expect(at('/code/work/team', ['https://github.com/harbour-works/x']), 'mara@work.example');
    // where it pushes to comes first
    expect(at('/code/x', ['https://github.com/me/x', 'https://github.com/harbour-works/x']), 'mara@home.example');
    expect(at('/code/x', ['https://elsewhere.test/me/x', 'https://github.com/harbour-works/x']), 'mara@work.example');
    expect(
      whoFits(
        [
          Alias('M', 'm@x', ['~/work/']),
        ],
        '${Settings.home()}/work/x',
        [],
      )?.email,
      'm@x',
    );
  }, skip: Platform.isWindows);

  Future<Lab> open(WidgetTester t, {Size size = const Size(1440, 900)}) async {
    final lab = await Lab.open(t, size: size);
    // the sample brings a name of its own
    await lab.git(['config', '--unset', 'user.name']);
    await lab.git(['config', '--unset', 'user.email']);
    await lab.git(['remote', 'set-url', 'origin', 'git@git.work.test:harbour-works/tidewatch.git']);
    await lab.git(['remote', 'set-url', '--push', 'origin', 'git@git.work.test:harbour-works/tidewatch.git']);
    return lab;
  }

  // read from the file, as a git of this test would get in the way of the engine's
  Future<String> mail(Lab lab) async => RegExp(r'email = (\S+)').firstMatch(lab.read('.git/config'))?[1] ?? 'none';

  test('a repository that is forgotten leaves no choice behind for the next one in its folder', () {
    final at = Directory.systemTemp.createTempSync('merganser');
    final settings = Settings(at.path)..named.addAll({'/code/picked': '', '/code/written': 'Mara <mara@work.example>'});
    settings
      ..forget('/code/picked')
      ..forget('/code/written')
      ..saveNow();
    expect(settings.named, {'/code/written': 'Mara <mara@work.example>'});
    at.deleteSync(recursive: true);
  });

  testWidgets('a repository gets the name that is for it', (t) async {
    final lab = await open(t);
    await lab.tap(find.textContaining('Changes'));
    expect(find.byType(CommitsAs), findsNothing);
    await lab.ctrl(LogicalKeyboardKey.comma);
    await t.ensureVisible(find.text('Other names'));
    await lab.shot('names-settings');
    await lab.tap(
      find.descendant(
        of: find.ancestor(of: find.text('Other names'), matching: find.byType(Row)).first,
        matching: find.text('Add one'),
      ),
    );
    final fields = find.byType(EditableText);
    Finder field(String label) => fields.at(fields.evaluate().length - (label == 'Name' ? 3 : 2));
    await lab.tap('Keep it');
    expect(find.text('Write the name first.'), findsOneWidget);
    await t.enterText(field('Name'), 'Mara Lind');
    await t.enterText(field('Email'), 'nonsense');
    await lab.tap('Keep it');
    expect(find.text('That doesn\'t look like an email address.'), findsOneWidget);
    await t.enterText(field('Email'), 'mara@work.example');
    await t.pump();
    expect(find.text('That doesn\'t look like an email address.'), findsNothing);
    await lab.tap('Add git.work.test/harbour-works');
    await lab.shot('names-form');
    await lab.tap('Keep it');
    await lab.until(() => lab.shell.message != null, 'the name');
    await lab.rest();
    await lab.shot('names-list');
    expect(lab.shell.message!.text, 'Commits in tidewatch are by Mara Lind now, mara@work.example');
    expect(await mail(lab), 'mara@work.example');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    expect(find.textContaining('As Mara Lind, mara@work.example', findRichText: true), findsOneWidget);
    await lab.shot('names-changes');
    await t.enterText(find.byType(EditableText).last, 'From work');
    await t.pump();
    await lab.tap(find.textContaining(RegExp(r'^Commit \d+ files')));
    await lab.until(() => lab.shell.message!.text.startsWith('Committed'), 'the commit');
    await lab.rest();
    expect(await lab.git(['log', '-1', '--format=%an <%ae> %cn %s']), 'Mara Lind <mara@work.example> Mara Lind From work');

    // what Merganser wrote goes along with the list
    lab.shell.settings.people[0] = const Alias('Mara L.', 'mara@new.example', ['git.work.test']);
    await t.runAsync(lab.shell.names.settleAll);
    expect(await mail(lab), 'mara@new.example');
    lab.shell.settings.people.clear();
    await t.runAsync(lab.shell.names.settleAll);
    expect(await mail(lab), 'none');
    expect(lab.shell.settings.named, isEmpty);
    await lab.rest();
    await lab.close();
  });

  testWidgets('what you pick by hand stays', (t) async {
    final lab = await open(t, size: const Size(900, 600));
    lab.shell.settings.people.addAll(const [
      Alias('Mara', 'mara@home.example'),
      Alias('Mara Lind', 'mara@work.example', ['git.work.test']),
    ]);
    await t.runAsync(lab.shell.names.settleAll);
    expect(await mail(lab), 'mara@work.example');
    await lab.tap(find.textContaining('Changes'));
    await lab.shot('names-low');
    await lab.tap(find.byType(CommitsAs));
    await lab.shot('names-menu');
    await lab.tap(find.text('mara@home.example'));
    await lab.until(() => lab.shell.names.of(lab.desk)?.email == 'mara@home.example', 'the picked name');
    expect(await mail(lab), 'mara@home.example');
    await t.runAsync(lab.shell.names.settleAll);
    expect(await mail(lab), 'mara@home.example');
    // the one for this place counts as picked by Merganser again
    await lab.tap(find.byType(CommitsAs));
    await lab.tap(find.text('mara@work.example, for this place'));
    await lab.until(() => lab.shell.settings.named[lab.desk.path] != '', 'the other name');
    expect(lab.shell.settings.named[lab.desk.path], 'Mara Lind <mara@work.example>');
    // taking back what it did means hands off
    await t.runAsync(() => lab.shell.names.pick(lab.desk, null));
    await t.runAsync(lab.shell.names.settleAll);
    expect(await mail(lab), 'none');
    // until the repository is forgotten, as another one in this folder gets the name for its place
    lab.shell.settings.forget(lab.desk.path);
    await t.runAsync(lab.shell.names.settleAll);
    expect(await mail(lab), 'mara@work.example');
    // what was set elsewhere stays, too
    lab.shell.settings.named.clear();
    await lab.rest();
    await lab.git(['config', 'user.email', 'by@hand.example']);
    await t.runAsync(lab.shell.names.settleAll);
    expect(await mail(lab), 'by@hand.example');
    await lab.rest();
    await lab.close();
  });
}
