import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';

import 'lab.dart';

/// Bringing back commits that no branch has any more.
void main() {
  setUpAll(wake);

  Future<void> commit(Lab lab, String says) async {
    await lab.write('$says.txt', '$says\n');
    await lab.git(['add', '$says.txt']);
    await lab.git(['commit', '-q', '-m', says]);
  }

  /// A deleted branch with two commits, a commit that was moved away from, and a deleted stash.
  Future<Lab> start(WidgetTester t, {Size size = const Size(1440, 900)}) async {
    final lab = await Lab.open(t, size: size);
    await lab.git(['stash', '-u', '-q', '-m', 'Gust warnings']);
    await lab.git(['stash', 'drop', '-q']);
    await lab.git(['switch', '-q', '-c', 'fog-horn']);
    await commit(lab, 'Add a horn');
    await commit(lab, 'Sound it in fog');
    await lab.git(['switch', '-q', 'storm-alerts']);
    await lab.git(['branch', '-q', '-D', 'fog-horn']);
    await commit(lab, 'Too early');
    await lab.git(['reset', '-q', '--hard', 'HEAD~1']);
    await lab.refresh();
    return lab;
  }

  Future<void> open(Lab lab) async {
    await lab.t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await lab.t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await lab.t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    await lab.t.enterText(find.byType(EditableText).last, 'lost commits');
    await lab.rest();
    await lab.t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.until(() => find.text('Searching').evaluate().isEmpty, 'the search');
    await lab.rest();
  }

  testWidgets('finds a deleted branch and starts it again', (t) async {
    final lab = await start(t);
    await open(lab);
    expect(find.textContaining('On fog-horn, which is deleted'), findsOneWidget);
    expect(find.textContaining('On storm-alerts, before that was moved'), findsOneWidget);
    await lab.shot('recover');
    await lab.tap('Sound it in fog');
    await lab.until(() => find.textContaining('Sound it in fog.txt').evaluate().isNotEmpty, 'its files');
    await lab.rest();
    await lab.shot('recover-inside');
    await lab.tap('Add a horn');
    await lab.until(() => find.textContaining('Add a horn.txt').evaluate().isNotEmpty, 'its files');
    await lab.rest();
    // Escape goes one step back at a time
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    expect(find.text('Lost commits'), findsOneWidget);
    await lab.tap('Sound it in fog');
    await lab.tap(find.text('Branch from here').last);
    await lab.shot('recover-name');
    await lab.tap('Start the branch');
    expect((lab.desk.state.branch, lab.exists('Add a horn.txt'), lab.exists('Sound it in fog.txt')), ('fog-horn', true, true));
    await open(lab);
    expect(find.textContaining('fog-horn, which'), findsNothing, reason: 'it is found');
    await lab.close();
  });

  testWidgets('takes single commits, and moves the branch', (t) async {
    final lab = await start(t, size: const Size(760, 560));
    final head = lab.desk.state.head!;
    await open(lab);
    await lab.shot('recover-small');
    await lab.tap('Too early');
    await lab.until(() => find.textContaining('Too early.txt').evaluate().isNotEmpty, 'its files');
    await lab.rest();
    await lab.shot('recover-inside-small');
    await lab.tap('Move storm-alerts here');
    await lab.until(() => find.text('Move it').evaluate().isNotEmpty, 'the question');
    await lab.rest();
    expect(find.textContaining('1 commit comes in.'), findsOneWidget);
    await lab.tap('Move it');
    expect((await lab.git(['rev-parse', 'HEAD~1']), lab.exists('Too early.txt')), (head, true));
    await open(lab);
    await lab.tap('Sound it in fog');
    await lab.until(() => find.textContaining('Sound it in fog.txt').evaluate().isNotEmpty, 'its files');
    await lab.rest();
    await lab.tap('Cherry-pick onto storm-alerts');
    expect((await lab.git(['log', '-2', '--format=%s'])).split('\n'), ['Sound it in fog', 'Too early']);
    await lab.close();
  });

  testWidgets('finds deleted stashes when it searches everywhere', (t) async {
    final lab = await start(t);
    await open(lab);
    expect(find.text('Gust warnings'), findsNothing);
    await lab.tap('Search everywhere');
    await lab.until(() => find.text('Gust warnings').evaluate().isNotEmpty, 'the stash');
    await lab.rest();
    await lab.shot('recover-deep');
    await lab.tap('Gust warnings');
    await lab.until(() => find.text('notes.txt').evaluate().isNotEmpty, 'its files');
    await lab.rest();
    await lab.shot('recover-stash');
    await lab.tap('Put it back with your stashes');
    expect(lab.desk.state.stashes.single.name, 'Gust warnings');
    await lab.tap('Bring it back');
    expect((lab.exists('notes.txt'), lab.desk.state.stashes.length), (true, 0));
    lab.shell.goTo(Place.history);
    await lab.rest();
    await lab.close();
  });

  testWidgets('says when nothing is lost', (t) async {
    final lab = await Lab.open(t);
    await open(lab);
    await lab.shot('recover-none');
    expect(find.text('Nothing is lost, as far as git knows.'), findsOneWidget);
    await lab.close();
  });
}
