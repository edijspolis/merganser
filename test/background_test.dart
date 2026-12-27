import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/engine/api/library.dart';
import 'package:merganser/look/tap.dart';
import 'package:merganser/model/settings.dart';

import 'lab.dart';
import 'sign_in_test.dart' show serve;

/// Fetching by itself, and the settings.
void main() {
  setUpAll(wake);

  Future<void> open(Lab lab) async {
    await lab.t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await lab.t.sendKeyEvent(LogicalKeyboardKey.comma);
    await lab.t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
  }

  /// Somebody else pushes to the branch you are on.
  Future<void> news(Lab lab) async {
    final at = '${lab.folder.path}/theirs', server = '${lab.folder.path}/work/tidewatch-server.git';
    await lab.git(['clone', '-q', '-b', 'storm-alerts', server, at], at: lab.folder.path);
    await lab.git(['-c', 'user.name=Mara', '-c', 'user.email=mara@example.com', 'commit', '-q', '--allow-empty', '-m', 'Louder horn'], at: at);
    await lab.git(['push', '-q'], at: at);
  }

  Future<void> due(Lab lab) async {
    await lab.t.runAsync(lab.shell.fetchIfDue);
    await lab.rest();
  }

  testWidgets('shows what is new without a word, and not too often', (t) async {
    final lab = await Lab.open(t);
    await news(lab);
    lab.shell.setFetchEvery(0);
    await due(lab);
    expect((lab.desk.behind, lab.desk.fetchedAt), (0, null));
    lab.shell.setFetchEvery(5);
    await due(lab);
    expect((lab.desk.behind, lab.shell.message), (1, null));
    expect(find.text('Pull 1'), findsOneWidget);
    // it isn't time for another one yet
    final last = lab.desk.fetchedAt;
    await due(lab);
    expect(lab.desk.fetchedAt, last);
  });

  testWidgets('never asks who you are, and waits after a wrong password', (t) async {
    final lab = await Lab.open(t);
    final server = (await t.runAsync(() => serve('${lab.folder.path}/work')))!, at = 'http://127.0.0.1:${server.port}';
    addTearDown(() => server.close(force: true));
    await lab.git(['remote', 'set-url', 'origin', '$at/tidewatch-server.git']);
    await lab.refresh();
    await due(lab);
    expect(lab.desk.fetchTrouble, isNotNull);
    expect((lab.desk.fetchWaits, lab.shell.message), (false, null));
    expect(find.text('Sign in'), findsNothing);

    signIn(server: at, user: 'ann', password: 'wrong', keep: false);
    await t.runAsync(lab.desk.fetchQuietly);
    await lab.rest();
    expect(lab.desk.fetchWaits, true);
    expect(await t.runAsync(lab.desk.fetchQuietly), false);
    await open(lab);
    expect(find.textContaining('Fetch tidewatch yourself once'), findsOneWidget);
    await lab.shot('settings-trouble');

    signIn(server: at, user: 'ann', password: 'nna', keep: false);
    await t.runAsync(lab.desk.fetch);
    await lab.rest();
    expect((lab.desk.fetchWaits, lab.desk.fetchTrouble), (false, null));
    expect(find.textContaining('Last asked the servers of tidewatch just now'), findsOneWidget);
  });

  testWidgets('every setting counts at once and is remembered', (t) async {
    final lab = await Lab.open(t);
    await lab.tap(find.byWidgetPredicate((w) => w is Tap && w.label == 'Settings'));
    // every section is there, in this order
    final tops = [
      for (final title in ['Look', 'Servers', 'You and your folders']) t.getTopLeft(find.text(title)).dy,
    ];
    expect(tops, [...tops]..sort());
    await lab.shot('settings');
    for (final choice in ['30 min', 'Side by side', 'Ignore', 'Flowing']) {
      await lab.tap(find.text(choice).last);
    }
    expect(lab.motion.still, false);
    await lab.tap(find.text('Still'));
    expect(lab.motion.still, true);
    await t.ensureVisible(find.text('Change'));
    await lab.rest();
    await lab.tap('Change');
    await lab.shot('settings-you');
    final fields = find.descendant(of: find.bySemanticsLabel('Your name and email'), matching: find.byType(EditableText));
    await t.enterText(fields.at(0), 'Ann Example');
    await t.enterText(fields.at(1), 'ann');
    await lab.tap('Save');
    expect(find.textContaining('doesn\'t look like an email'), findsOneWidget);
    // saving would change git's settings for the other tests, too; the engine's tests do that
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    expect(find.textContaining('In tidewatch: You, you@example.com'), findsOneWidget);
    lab.shell.settings.saveNow();
    final now = Settings('${lab.folder.path}/settings')..load();
    expect((now.fetchEvery, now.sideBySide, now.ignoreSpaces, now.stillWater), (30, true, true, true));
  });

  testWidgets('fits a small window, and opens without a repository', (t) async {
    final lab = await Lab.open(t, size: const Size(720, 560));
    await open(lab);
    await lab.shot('settings-small');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    lab.shell.showLibrary();
    await lab.rest();
    await lab.shot('settings-library');
  });
}
