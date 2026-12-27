import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lab.dart';

/// The servers of a repository.
void main() {
  setUpAll(wake);

  Future<void> open(Lab lab) async {
    await lab.t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await lab.t.sendKeyEvent(LogicalKeyboardKey.keyB);
    await lab.t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    await lab.tap(find.textContaining(RegExp(r'^(Remotes|\d+ remotes?)$')));
  }

  /// Presses the button of a dialog, and waits for what the app says when that is done.
  Future<void> press(Lab lab, String button, Pattern says) async {
    await lab.t.tap(find.text(button));
    await lab.until(() => find.textContaining(says).evaluate().isNotEmpty, '"$says"');
    await lab.rest();
  }

  Future<void> menu(Lab lab, String name) async {
    await open(lab);
    await lab.tap(find.bySemanticsLabel(RegExp('^$name, ')).last);
  }

  Future<void> fill(Lab lab, List<String?> texts) async {
    final fields = find.descendant(of: find.bySemanticsLabel(RegExp('^(Add a remote|Change .*)\$')), matching: find.byType(EditableText));
    for (final (i, text) in texts.indexed) {
      if (text != null) await lab.t.enterText(fields.at(i), text);
    }
    await lab.rest();
  }

  /// The project this one was forked from, with a commit on main that nobody here has.
  Future<String> project(Lab lab) async {
    final at = '${lab.folder.path}/project';
    await lab.git(['clone', '-q', '${lab.folder.path}/work/tidewatch-server.git', at], at: lab.folder.path);
    await lab.git(['-c', 'user.name=Mara', '-c', 'user.email=mara@example.com', 'commit', '-q', '--allow-empty', '-m', 'News from the project'], at: at);
    await lab.git(['branch', 'idea'], at: at);
    return at;
  }

  testWidgets('adds the project you forked and merges what is new there', (t) async {
    final lab = await Lab.open(t);
    final at = await project(lab), before = await lab.git(['config', '--local', '--list']);
    await lab.git(['stash', '-u', '-q']);
    await lab.git(['switch', '-q', 'main']);
    await lab.git(['merge', '-q', '--ff-only', 'origin/main']);
    await lab.refresh();
    await open(lab);
    expect(find.textContaining('tidewatch-server.git'), findsOneWidget);
    await lab.shot('remotes-one');
    await lab.tap('Add a remote');
    await fill(lab, [null, '']);
    await press(lab, 'Add', 'Write its address first.');
    await fill(lab, ['origin', at]);
    await press(lab, 'Add', 'There already is a remote called origin.');
    await lab.shot('remote-add');
    await fill(lab, ['upstream', at]);
    await press(lab, 'Add', 'Added upstream with');
    final up = lab.desk.state.branches.firstWhere((b) => b.name == 'upstream/main');
    expect((up.short, up.fresh, lab.desk.state.remotes.join(' ')), ('upstream/main', 1, 'origin upstream'));
    await lab.shot('remotes-river');
    await open(lab);
    await lab.shot('remotes-two');
    await lab.tap(find.bySemanticsLabel(RegExp('^upstream, ')).last);
    await lab.shot('remotes-menu');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    lab.desk.merge(up);
    await lab.rest();
    expect(await lab.git(['log', '-1', '--format=%s', 'HEAD^{/News}']), 'News from the project');
    expect(lab.desk.state.branches.any((b) => b.name == 'upstream/main'), false);
    // and all of it goes away again
    await menu(lab, 'upstream');
    await lab.tap('Remove upstream');
    await lab.shot('remote-remove');
    await lab.tap('Remove');
    expect((lab.desk.state.remotes.join(' '), await lab.git(['config', '--local', '--list'])), ('origin', before));
    await lab.tap('Undo');
    expect(await lab.git(['rev-parse', '--verify', 'upstream/idea']), up.id);
    await lab.close();
  });

  testWidgets('changes, prunes and pushes', (t) async {
    final lab = await Lab.open(t);
    final at = await project(lab);
    await lab.git(['remote', 'add', 'other', at]);
    await lab.git(['fetch', '-q', 'other']);
    await lab.git(['branch', '-D', 'idea'], at: at);
    await lab.refresh();
    await menu(lab, 'other');
    await lab.tap('Forget deleted branches');
    expect(find.text('Forgot other/idea'), findsOneWidget);
    await lab.tap('Undo');
    expect(await lab.git(['branch', '-r', '--list', 'other/idea']), contains('other/idea'));
    await menu(lab, 'other');
    await lab.tap('Push storm-alerts to other');
    expect(find.text('Pushed to other/storm-alerts'), findsOneWidget);
    expect(await lab.git(['rev-parse', 'storm-alerts'], at: at), lab.desk.state.head);
    expect(lab.desk.here!.upstream, 'origin/storm-alerts');
    await menu(lab, 'other');
    await lab.tap('Rename or change the address');
    await fill(lab, ['a b', null, null]);
    await press(lab, 'Save', 'Git can\'t use that name');
    await fill(lab, ['mara', null, 'https://ann:secret@example.com/x.git']);
    await press(lab, 'Save', 'other is now mara');
    await open(lab);
    expect(find.text('pushes to https://ann@example.com/x.git'), findsOneWidget);
    expect(find.textContaining('secret'), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await lab.tap('Undo');
    expect(lab.desk.state.remotes, contains('other'));
    await lab.close();
  });

  testWidgets('connects a repository that is only here, and says when an address is wrong', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560));
    await lab.git(['remote', 'remove', 'origin']);
    await lab.refresh();
    await open(lab);
    expect(find.textContaining('only on this computer'), findsOneWidget);
    await lab.shot('remotes-none');
    await lab.tap('Add a remote');
    await fill(lab, [null, '${lab.folder.path}/nowhere']);
    await press(lab, 'Add', 'Added origin, but its branches aren\'t here yet. There\'s no repository at that address');
    await lab.shot('remote-wrong');
    await lab.tap('Undo');
    expect(lab.desk.state.remotes, isEmpty);
    await lab.git(['init', '-q', '--bare', 'new.git'], at: lab.folder.path);
    await open(lab);
    await lab.tap('Add a remote');
    await fill(lab, [null, '${lab.folder.path}/new.git']);
    await press(lab, 'Add', 'Added origin, which has no branches yet');
    await lab.tap('Publish');
    expect(lab.desk.here!.upstream, 'origin/storm-alerts');
    await lab.close();
  });
}
