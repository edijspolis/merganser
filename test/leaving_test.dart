import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/own.dart';
import 'package:merganser/model/shell.dart';

import 'lab.dart';

/// Closing the app must not lose anything in silence.
void main() {
  setUpAll(wake);

  /// What happens when someone closes the window. The answer comes once they decided.
  List<AppExitResponse> close() {
    final got = <AppExitResponse>[];
    unawaited(WidgetsBinding.instance.handleRequestAppExit().then(got.add));
    return got;
  }

  Future<Lab> merging(WidgetTester t) async {
    final lab = await Lab.open(t);
    await lab.tap(lab.branch('main'));
    await lab.tap('Merge into storm-alerts');
    await lab.until(() => lab.shell.screen == Screen.merge, 'the merge screen');
    await lab.rest();
    return lab;
  }

  Future<void> write(Lab lab) async {
    await lab.tap('Write it yourself');
    await lab.t.enterText(find.byType(EditableText).last, 'mine');
    await lab.rest();
  }

  testWidgets('asks before lines of a merge are lost', (t) async {
    final lab = await merging(t), desk = lab.desk;
    // nothing to lose: a side is picked again in a moment, and an open field without a change is nothing
    var got = close();
    await lab.rest();
    expect(got, [AppExitResponse.exit]);
    await lab.tap('Write it yourself');
    got = close();
    await lab.rest();
    expect(got, [AppExitResponse.exit]);
    await lab.tap('Never mind');

    // while the field is open, and afterwards
    await write(lab);
    got = close();
    await lab.rest();
    expect(find.textContaining('You wrote lines in the merge of tidewatch.'), findsOneWidget);
    await lab.shot('leaving');
    // an impatient second click
    final second = close();
    await lab.rest();
    expect((got.length, second.single), (0, AppExitResponse.cancel));
    await lab.tap('Cancel');
    expect(got, [AppExitResponse.cancel]);
    await lab.tap('Done');
    expect(desk.wrote, true);
    got = close();
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    expect(got, [AppExitResponse.cancel]);
    got = close();
    await lab.rest();
    await lab.tap('Close anyway');
    expect(got, [AppExitResponse.exit]);

    // a restart for a new version is the same
    var left = 0;
    lab.shell.updates.leave = () => left++;
    unawaited(lab.shell.restart());
    await lab.rest();
    await lab.tap('Cancel');
    expect((left, lab.started.length), (0, 0));

    // once the merge is cancelled there is nothing left to lose
    await lab.tap('Cancel merge');
    got = close();
    await lab.rest();
    expect((desk.wrote, got.single), (false, AppExitResponse.exit));
    await lab.close();
  });

  testWidgets('asks before the tab with such lines goes', (t) async {
    final lab = await merging(t), shell = lab.shell;
    await write(lab);
    final other = '${lab.folder.path}/other';
    Directory(other).createSync();
    await lab.git(['init', '--quiet'], at: other);
    unawaited(shell.open(other));
    await lab.until(() => shell.desk?.path == other, 'the other one');
    await lab.rest();
    // closing the app counts what is in other tabs, too
    final got = close();
    await lab.rest();
    await lab.tap('Cancel');
    expect(got, [AppExitResponse.cancel]);

    unawaited(shell.closeOthers(shell.tabs.last));
    await lab.rest();
    expect((shell.tabs.length, shell.message?.text), (2, 'tidewatch stayed open, as you wrote lines in the merge there'));
    shell.forget(lab.repo);
    await lab.rest();
    await lab.tap('Cancel');
    expect((shell.tabs.length, shell.settings.repositories.length), (2, 2));
    shell.closeTab(shell.tabs.first);
    await lab.rest();
    expect(shell.tabs.length, 2);
    await lab.tap('Close anyway');
    expect(shell.tabs.single.path, other);
    await lab.close();
  });

  testWidgets('asks while a command runs', (t) async {
    final lab = await Lab.open(t), shell = lab.shell;
    shell.opener.errand = lab.reallyErrand;
    shell.runOwn(const OwnCommand(name: 'Deploy', command: 'sleep 30', spot: Spot.repository));
    await lab.until(() => find.textContaining('Running for').evaluate().isNotEmpty, 'its window');
    await t.pump(const Duration(milliseconds: 400));
    var got = close();
    await lab.rest();
    expect(find.text('Deploy is still running, and may stop halfway.'), findsOneWidget);
    await lab.tap('Cancel');
    expect(got, [AppExitResponse.cancel]);
    shell.runs.single.stop();
    await lab.until(() => !shell.runs.single.running, 'it to stop');
    await lab.rest();
    got = close();
    await lab.rest();
    expect(got, [AppExitResponse.exit]);
    await lab.close();
  });
}
