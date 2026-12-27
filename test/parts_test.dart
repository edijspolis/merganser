import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/screens/history.dart';
import 'package:merganser/screens/parts.dart';

import 'lab.dart';

/// Repositories inside a repository.
void main() {
  setUpAll(wake);

  Future<void> who(Lab lab, String at) async {
    await lab.git(['config', 'user.name', 'Ann'], at: at);
    await lab.git(['config', 'user.email', 'ann@example.com'], at: at);
  }

  /// Another repository next to the sample, and one inside it. Returns the id of its newest commit.
  Future<String> nest(Lab lab) async {
    await lab.git(['stash', '-u', '-q']);
    await lab.git(['stash', 'drop', '-q']);
    final at = '${lab.folder.path}/work/charts';
    // git doesn't copy submodules from folders unless it is told to, and the tests have settings of their own
    if (Platform.environment['GIT_CONFIG_GLOBAL'] == null) fail('Run this with tool/test.sh');
    await lab.git(['config', '--global', 'protocol.file.allow', 'always']);
    await lab.git(['init', '-q', at]);
    await who(lab, at);
    for (final n in ['First', 'Second']) {
      await lab.write('chart.txt', '$n\n', at: at);
      await lab.git(['add', '.'], at: at);
      await lab.git(['commit', '-q', '-m', '$n chart'], at: at);
    }
    await lab.git(['submodule', '--quiet', 'add', at, 'lib/charts']);
    await lab.git(['commit', '-q', '-m', 'Add the charts']);
    await who(lab, '${lab.repo}/lib/charts');
    return lab.git(['rev-parse', 'HEAD'], at: at);
  }

  testWidgets('follows a branch, and keeps your commits', (t) async {
    final lab = await Lab.open(t), charts = '${lab.repo}/lib/charts';
    final second = await nest(lab);
    await lab.git(['switch', '-q', '-c', 'older']);
    await lab.git(['checkout', '-q', 'HEAD~1'], at: charts);
    await lab.git(['commit', '-q', '-am', 'Go back to the first chart']);
    await lab.refresh();
    expect((lab.desk.parts.length, lab.desk.partsDue.length), (1, 0));
    lab.desk.select(lab.desk.state.head!);
    await lab.rest();
    await lab.shot('parts-commit');
    expect(find.textContaining('1 commit went away'), findsOneWidget);

    unawaited(lab.desk.switchTo(lab.desk.state.branches.firstWhere((b) => b.name == 'storm-alerts')));
    await lab.rest();
    expect(lab.desk.partsDue.length, 1);
    expect(lab.desk.changes!.single.older, true);
    expect(lab.desk.ticked, 0, reason: 'nobody wants to commit that by accident');
    lab.shell.hush();
    await lab.rest();
    await lab.shot('parts-bar');
    // a commit nobody else has
    await lab.git(['commit', '-q', '--allow-empty', '-m', 'Mine'], at: charts);
    await lab.tap('Update');
    expect(lab.desk.parts.single.at, second);
    expect(find.textContaining('Your commits in lib/charts are on the branch kept-'), findsOneWidget);
    expect(find.byType(PartsBar), findsNothing);

    // something to commit
    await lab.git(['commit', '-q', '--allow-empty', '-m', 'Third chart'], at: charts);
    await lab.refresh();
    expect(lab.desk.ticked, 1);
    lab.shell.goTo(Place.changes);
    await lab.rest();
    expect(find.textContaining('1 commit came in'), findsOneWidget);
    lab.shell.hush();
    await lab.rest();
    await lab.shot('parts-change');
    await lab.tap('Open it');
    await lab.until(() => lab.shell.desk!.path.endsWith('charts') && lab.desk.state.complete, 'the submodule');
    await lab.rest();
    expect(lab.desk.count, 4);
    await lab.close();
  });

  testWidgets('offers what is new, and is quiet about what you never wanted', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560));
    await nest(lab);
    await lab.git(['submodule', '--quiet', 'deinit', '-f', '--all']);
    await lab.refresh();
    expect(lab.desk.partsDue.length, 0);
    showParts(lab.t.element(find.byType(BranchPills)), lab.shell);
    await lab.rest();
    expect(find.text('not downloaded'), findsOneWidget);
    await lab.shot('parts-small');
    await lab.tap('Download charts');
    expect(lab.desk.parts.single.at, lab.desk.parts.single.wanted);
    expect(lab.exists('lib/charts/chart.txt'), true);
    await lab.close();
  });
}
