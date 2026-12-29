import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/screens/big.dart';
import 'package:merganser/screens/history.dart';

import 'lab.dart';

/// Big files that are kept in LFS. These need git-lfs, like the app does for them.
void main() {
  setUpAll(wake);
  final lacking = Process.runSync('git', ['lfs', 'version']).exitCode != 0;

  void noise(Lab lab, String path, int size, int seed) => File('${lab.repo}/$path').writeAsBytesSync([for (var i = 0; i < size; i++) ((i * 2654435761 + seed) >> 13) & 255]);

  /// Only the branches of this test, and a server in the folder next to it.
  Future<void> tidy(Lab lab) async {
    await lab.git(['stash', '-u', '-q']);
    await lab.git(['stash', 'drop', '-q']);
    final hub = '${lab.folder.path}/work/hub.git';
    await lab.git(['init', '-q', '--bare', hub]);
    await lab.git(['remote', 'set-url', 'origin', hub]);
  }

  testWidgets('keeps files in LFS, and gets them back', (t) async {
    final lab = await Lab.open(t);
    await tidy(lab);
    noise(lab, 'whale.wav', 300000, 1);
    await lab.refresh();
    lab.shell.askBigKind('*.wav');
    await lab.rest();
    await lab.shot('big-ask');
    await lab.tap('Keep them in LFS');
    await lab.until(() => lab.desk.state.big && lab.desk.busy == null, 'LFS to be set up');
    lab.shell
      ..hush()
      ..goTo(Place.changes);
    await lab.rest();
    unawaited(lab.desk.showChange('whale.wav'));
    await lab.rest();
    expect(find.textContaining('A big file, kept in LFS. It is 293 KB.'), findsOneWidget);
    await lab.shot('big-change');
    await lab.git(['add', '-A']);
    await lab.git(['commit', '-q', '-m', 'Record a whale']);
    await lab.git(['push', '-q', 'origin', 'HEAD']);
    await lab.git(['switch', '-q', '-c', 'louder']);
    noise(lab, 'whale.wav', 200000, 2);
    await lab.git(['commit', '-q', '-am', 'Louder']);
    await lab.git(['push', '-q', 'origin', 'HEAD']);
    await lab.git(['switch', '-q', 'storm-alerts']);
    lab.shell.goTo(Place.history);
    await lab.refresh();
    expect(lab.desk.bigDue, isEmpty);

    // switching fetches what it needs first
    final store = Directory('${lab.repo}/.git/lfs/objects');
    store.deleteSync(recursive: true);
    unawaited(lab.desk.switchTo(lab.desk.state.branches.firstWhere((b) => b.name == 'louder')));
    await lab.until(() => lab.desk.hereName == 'louder' && lab.desk.busy == null, 'the other branch');
    await lab.rest();
    expect(File('${lab.repo}/whale.wav').lengthSync(), 200000);

    // without the server git leaves what points to it, and the app offers to get it
    final hub = Directory('${lab.folder.path}/work/hub.git')..renameSync('${lab.folder.path}/work/away.git');
    store.deleteSync(recursive: true);
    unawaited(lab.desk.switchTo(lab.desk.state.branches.firstWhere((b) => b.name == 'storm-alerts')));
    await lab.until(() => lab.desk.hereName == 'storm-alerts' && lab.desk.busy == null, 'the first branch');
    await lab.rest();
    expect(lab.desk.bigDue.single.path, 'whale.wav');
    expect(lab.desk.changes, isEmpty);
    lab.shell.hush();
    await lab.rest();
    await lab.shot('big-bar');
    Directory('${lab.folder.path}/work/away.git').renameSync(hub.path);
    await lab.tap('Download 293 KB');
    await lab.until(() => lab.desk.busy == null, 'the download');
    await lab.rest();
    expect(File('${lab.repo}/whale.wav').lengthSync(), 300000);
    expect(find.byType(BigBar), findsNothing);
    await lab.close();
  }, skip: lacking);

  testWidgets('has a window that fits a small screen', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560));
    await tidy(lab);
    unawaited(lab.desk.trackBig('*.wav'));
    await lab.until(() => lab.desk.state.big && lab.desk.busy == null, 'LFS to be set up');
    for (final n in ['whale.wav', 'lib/a rather long name for a sound of the harbour at night.wav']) {
      File('${lab.repo}/$n').parent.createSync(recursive: true);
      noise(lab, n, 300000, n.length);
    }
    await lab.git(['add', '-A']);
    await lab.git(['commit', '-q', '-m', 'Sounds']);
    await lab.git(['push', '-q', 'origin', 'HEAD']);
    Directory('${lab.repo}/.git/lfs/objects').deleteSync(recursive: true);
    File('${lab.repo}/whale.wav').deleteSync();
    await lab.git(['-c', 'lfs.fetchexclude=*', 'checkout', '--', 'whale.wav']);
    await lab.refresh();
    showBig(lab.t.element(find.byType(BranchPills)), lab.shell);
    await lab.rest();
    await lab.until(() => find.text('293 KB, not downloaded').evaluate().isNotEmpty, 'the list of big files');
    await lab.shot('big-small');
    lab.shell.hush();
    await lab.tap('Clear old copies');
    await lab.until(() => lab.shell.message != null, 'an answer');
    expect(lab.shell.message!.text, startsWith('There is nothing to clear'));
    lab.shell.hush();
    showBig(lab.t.element(find.byType(BranchPills)), lab.shell);
    await lab.rest();
    await lab.tap('Download 1 file, 293 KB');
    await lab.until(() => lab.desk.busy == null && lab.desk.bigMissing.isEmpty, 'the download');
    await lab.close();
  }, skip: lacking);

  testWidgets('lets you go on without signing in', (t) async {
    final lab = await Lab.open(t);
    await tidy(lab);
    unawaited(lab.desk.trackBig('*.wav'));
    await lab.until(() => lab.desk.state.big && lab.desk.busy == null, 'LFS to be set up');
    await lab.git(['switch', '-q', '-c', 'loud']);
    noise(lab, 'whale.wav', 300000, 1);
    await lab.git(['add', '-A']);
    await lab.git(['commit', '-q', '-m', 'Record a whale']);
    await lab.git(['switch', '-q', 'storm-alerts']);
    Directory('${lab.repo}/.git/lfs/objects').deleteSync(recursive: true);
    final door = (await t.runAsync(() async {
      final door = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      door.listen((ask) {
        ask.response.statusCode = 401;
        ask.response.headers.set('WWW-Authenticate', 'Basic realm="x"');
        ask.response.close();
      });
      return door;
    }))!;
    await lab.git(['config', 'lfs.url', 'http://127.0.0.1:${door.port}/lfs']);
    await lab.refresh();
    void go() => unawaited(lab.desk.switchTo(lab.desk.state.branches.firstWhere((b) => b.name == 'loud')));
    go();
    await lab.until(() => find.text('Sign in').evaluate().isNotEmpty, 'the question');
    await lab.rest();
    await lab.tap('Cancel');
    expect(lab.desk.hereName, 'storm-alerts');
    go();
    await lab.until(() => lab.desk.hereName == 'loud' && lab.desk.busy == null, 'the branch');
    await lab.rest();
    expect(lab.desk.bigDue.single.path, 'whale.wav');
    await t.runAsync(() => door.close(force: true));
    await lab.close();
  }, skip: lacking);
}
