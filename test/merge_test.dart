import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/model/shell.dart';

import 'lab.dart';

/// Conflicts, settled by clicking.
void main() {
  setUpAll(wake);

  Future<Lab> clash(WidgetTester t, {Size size = const Size(1440, 900)}) async {
    final lab = await Lab.open(t, size: size);
    await lab.tap(lab.branch('main'));
    await lab.tap('Merge into storm-alerts');
    await lab.until(() => lab.shell.screen == Screen.merge, 'the merge screen');
    await lab.rest();
    return lab;
  }

  testWidgets('settles both decisions and finishes', (t) async {
    final lab = await clash(t);
    expect(find.text('Merging main into storm-alerts'), findsOneWidget);
    expect(find.text('2 decisions left'), findsOneWidget);
    expect(find.text('Pick a side'), findsOneWidget);
    await lab.tap('const LEAD_MINUTES = settings.lead ?? 30;');
    expect(find.text('1 decision left'), findsOneWidget);
    await lab.shot('merge-theirs');
    await lab.tap('Next decision');
    await lab.tap('Keep both');
    expect(find.text('Everything is settled'), findsOneWidget);
    await lab.shot('merge-both');
    await lab.tap('Finish the merge');
    final text = lab.read('src/alerts/schedule.ts');
    expect(text, allOf(contains('settings.lead ?? 30'), contains('sound: SOUNDS.storm'), contains('unit: settings.depthUnit'), isNot(contains('<<<<')), isNot(contains('= 40'))));
    expect((await lab.git(['rev-list', '--parents', '-1', 'HEAD'])).split(' ').length, 3);
    expect(lab.shell.screen, Screen.history);
    // your own unfinished work is still there
    expect(await lab.git(['status', '--porcelain']), contains('notes.txt'));
    await lab.tap('Undo');
    expect(await lab.git(['log', '-1', '--format=%s']), 'Warn crews 40 minutes before the tide turns');
    expect(await lab.git(['status', '--porcelain']), contains('notes.txt'));
    await lab.close();
  });

  testWidgets('cancels', (t) async {
    final lab = await clash(t);
    final files = await lab.git(['stash', 'list']);
    await lab.tap('Cancel merge');
    expect(lab.shell.screen, Screen.history);
    expect(find.text('Cancelled the merge, everything is as it was'), findsOneWidget);
    expect(await lab.git(['status', '--porcelain']), contains('src/chart/curve.ts'));
    expect(await lab.git(['stash', 'list']), files);
    expect(lab.desk.merging, false);
    await lab.close();
  });

  testWidgets('holds other work until it is done', (t) async {
    final lab = await clash(t);
    lab.shell.goTo(Place.history);
    await lab.rest();
    await lab.tap(lab.branch('offline-tables'));
    await lab.tap('Switch to offline-tables');
    expect(find.text('Finish or cancel the merge first'), findsOneWidget);
    await lab.tap('Show it');
    expect(lab.shell.screen, Screen.merge);
    lab.shell.goTo(Place.changes);
    await lab.rest();
    expect(find.text('Finish the merge first'), findsOneWidget);
    expect(find.text('schedule.ts needs a decision'), findsOneWidget);
    await lab.shot('changes-while-merging');
    await lab.close();
  });

  testWidgets('settles a file one side deleted', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['stash', '--include-untracked']);
    await lab.git(['checkout', '--quiet', '-b', 'tidy']);
    await lab.git(['rm', '--quiet', 'src/alerts/schedule.ts']);
    await lab.git(['commit', '--quiet', '-m', 'Drop the schedule']);
    await lab.git(['checkout', '--quiet', 'storm-alerts']);
    await lab.write('src/alerts/schedule.ts', '${lab.read('src/alerts/schedule.ts')}// more\n');
    await lab.git(['commit', '--quiet', '-am', 'More schedule']);
    await lab.refresh();
    lab.desk.merge(lab.desk.state.branches.firstWhere((b) => b.name == 'tidy'));
    await lab.until(() => lab.shell.screen == Screen.merge, 'the conflict');
    await lab.rest();
    expect(find.text('tidy deleted schedule.ts, and storm-alerts changed it. Pick what stays.'), findsOneWidget);
    await lab.shot('merge-deleted');
    await lab.tap('Delete the file');
    await lab.tap('Finish the merge');
    expect(lab.exists('src/alerts/schedule.ts'), false);
    expect(lab.desk.merging, false);
    await lab.close();
  });

  testWidgets('gets through many decisions, with the water moving', (t) async {
    final lab = await Lab.open(t, still: false);
    await lab.git(['stash', '--include-untracked']);
    String text(String who, {bool gone = false}) => [
      for (var i = 0; i < 9; i++) ...['// part $i', if (!(gone && i == 0)) 'const value$i = "$who";', 'same();', 'same();', 'same();', 'same();'],
    ].join('\n');
    Future<void> commit(String who, {bool gone = false}) async {
      await lab.write('src/a.ts', '${text(who, gone: gone)}\n');
      File('${lab.repo}/logo.bin').writeAsBytesSync([0, 1, 2, ...who.codeUnits]);
      await lab.git(['add', '.']);
      await lab.git(['commit', '--quiet', '-m', 'As $who sees it']);
    }

    await commit('nobody');
    await lab.git(['checkout', '--quiet', '-b', 'theirs']);
    await commit('them');
    await lab.git(['checkout', '--quiet', 'storm-alerts']);
    await commit('us', gone: true);
    await lab.refresh();
    lab.desk.merge(lab.desk.state.branches.firstWhere((b) => b.name == 'theirs'));
    await lab.until(() => lab.shell.screen == Screen.merge, 'the conflict');
    await lab.rest();
    expect(lab.desk.decisions.length, 10);
    expect(find.text('Decision 1 of 10, 0 settled'), findsOneWidget);
    // a file that can't be split
    expect(find.text('This file can only be taken whole, from one side or the other.'), findsOneWidget);
    await lab.shot('merge-whole');
    await lab.tap(find.bySemanticsLabel(RegExp('^Theirs, theirs')));
    expect(find.text('All of it comes from theirs'), findsOneWidget);
    await lab.tap(find.bySemanticsLabel('The next decision'));
    expect(find.text('These lines are gone here'), findsOneWidget);
    await lab.tap(find.bySemanticsLabel(RegExp('^Yours, storm-alerts')));
    expect(find.text('Nothing stays here'), findsOneWidget);
    await lab.shot('merge-many');
    await lab.tap(find.bySemanticsLabel('The decision before'));
    expect(find.text('Decision 1 of 10, 2 settled'), findsOneWidget);
    for (var i = 0; i < 8; i++) {
      await lab.tap('Next decision');
      await lab.tap(i.isEven ? find.bySemanticsLabel(RegExp('^Theirs, theirs')) : find.text('Keep both'));
    }
    await lab.shot('merge-many-done');
    await lab.tap('Finish the merge');
    final now = lab.read('src/a.ts');
    expect(now, allOf(isNot(contains('value0')), contains('// part 1\nconst value1 = "them";\nsame();'), contains('const value2 = "us";\nconst value2 = "them";')));
    expect(File('${lab.repo}/logo.bin').readAsBytesSync().length, 3 + 'them'.length);
    await lab.close();
  });

  testWidgets('works in a small window', (t) async {
    final lab = await clash(t, size: const Size(900, 600));
    await lab.shot('merge-tiny');
    await lab.tap('Keep both');
    await lab.tap('Next decision');
    await lab.tap('Keep both');
    await lab.tap('Finish the merge');
    expect(lab.desk.merging, false);
    await lab.shot('history-tiny');
    lab.shell.goTo(Place.changes);
    await lab.rest();
    await lab.shot('changes-tiny');
    lab.shell.showLibrary();
    await lab.rest();
    await lab.shot('repositories-tiny');
    await lab.close();
  });
}
