import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/shell.dart';
import 'package:merganser/screens/history.dart';

import 'lab.dart';

/// Names for commits.
void main() {
  setUpAll(wake);

  Future<String> server(Lab lab, List<String> args) => lab.git(args, at: '${lab.folder.path}/work/tidewatch-server.git');
  Future<void> keys(Lab lab, LogicalKeyboardKey key) async {
    await lab.t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await lab.t.sendKeyEvent(key);
    await lab.t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
  }

  Future<void> list(Lab lab) => keys(lab, LogicalKeyboardKey.keyT);
  Future<void> menu(Lab lab, String name) => lab.tap(find.bySemanticsLabel('What to do with $name'));
  Future<void> type(Lab lab, int field, String text) async {
    await lab.t.enterText(find.byType(EditableText).at(lab.t.widgetList(find.byType(EditableText)).length - 2 + field), text);
    await lab.rest();
  }

  testWidgets('tags a commit, with a message, and takes that back', (t) async {
    final lab = await Lab.open(t);
    await lab.more('Tag it');
    await lab.shot('tag-new');
    await lab.tap(find.text('Tag it').last);
    expect(find.text('Write a name first.'), findsOneWidget);
    await type(lab, 0, 'v2.4');
    await lab.tap(find.text('Tag it').last);
    expect(find.text('There already is a tag called v2.4.'), findsOneWidget);
    await type(lab, 0, 'v2.5 beta');
    await type(lab, 1, 'For the pier crew');
    await lab.tap(find.text('Tag it').last);
    expect(await lab.git(['tag', '-l', '--format=%(contents:subject)', 'v2.5-beta']), 'For the pier crew');
    expect(await lab.git(['rev-parse', 'v2.5-beta^{commit}']), lab.desk.state.head);
    expect(find.descendant(of: find.byType(RiverList), matching: find.text('v2.5-beta')), findsOneWidget);
    await lab.shot('tag-made');
    // from the commit into the list, which only shows this one
    await lab.tap(find.bySemanticsLabel('Tag v2.5-beta'));
    expect(find.textContaining('For the pier crew'), findsOneWidget);
    expect(find.bySemanticsLabel('What to do with v2.4'), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await lab.tap('Undo');
    expect(await lab.git(['tag']), 'v2.4');
    await lab.close();
  });

  testWidgets('lists them, finds them and goes there', (t) async {
    final lab = await Lab.open(t);
    for (var i = 0; i < 40; i++) {
      await lab.git(['tag', 'nightly-$i', 'HEAD~1']);
    }
    await lab.refresh();
    lab.desk.select(await lab.git(['rev-parse', 'HEAD~1']));
    await lab.rest();
    await lab.shot('tags-many');
    await lab.tap('32 more');
    await lab.until(() => find.bySemanticsLabel(RegExp('^What to do with nightly')).evaluate().isNotEmpty, 'the list of tags');
    await lab.shot('tags');
    for (var i = 0; i < 40; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    }
    await lab.rest();
    expect(find.bySemanticsLabel('What to do with v2.4').hitTestable(), findsOneWidget, reason: 'the list goes along');
    await t.enterText(find.byType(EditableText).last, 'v2');
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    final v24 = await lab.git(['rev-parse', 'v2.4']);
    expect((lab.desk.selected, find.bySemanticsLabel('Tag v2.4').evaluate().length), (v24, 1));
    await lab.shot('tag-commit');
    // the finder knows them, too
    lab.desk.select(lab.desk.state.head!);
    await lab.rest();
    await keys(lab, LogicalKeyboardKey.keyK);
    await t.enterText(find.byType(EditableText).last, 'v2.4');
    await lab.rest();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await lab.rest();
    expect(lab.desk.selected, v24);
    // and the list of branches leads here
    await keys(lab, LogicalKeyboardKey.keyB);
    await lab.tap('41 tags');
    expect(find.text('Which tag?'), findsOneWidget);
    await t.enterText(find.byType(EditableText).last, 'v2');
    await lab.rest();
    await menu(lab, 'v2.4');
    await lab.shot('tag-menu');
    await lab.tap(find.text('Branch from here').last);
    expect(find.textContaining('It starts at "v2.4"'), findsOneWidget);
    await lab.close();
  });

  testWidgets('compares with the server, pushes and gets them', (t) async {
    final lab = await Lab.open(t);
    await lab.git(['tag', 'mine-1']);
    await lab.git(['tag', '-a', 'mine-2', '-m', 'Second']);
    await lab.git(['tag', 'both', 'HEAD']);
    final some = await server(lab, ['rev-parse', 'main']);
    await server(lab, ['tag', 'both', some]);
    await server(lab, ['tag', 'theirs', some]);
    await lab.refresh();
    await list(lab);
    await lab.tap('Compare with origin');
    await lab.shot('tags-compared');
    expect(find.text('another one on origin'), findsOneWidget);
    expect(find.text('only here'), findsWidgets);
    await lab.tap('Get 1 tag from origin');
    expect(await lab.git(['rev-parse', 'theirs']), some);
    expect(await lab.git(['rev-parse', 'both']), lab.desk.state.head, reason: 'yours stays as it is');
    await list(lab);
    await lab.tap('Compare with origin');
    await lab.tap(find.textContaining(RegExp(r'^Push \d tags to origin$')));
    expect((await server(lab, ['tag'])).split('\n'), containsAll(['mine-1', 'mine-2', 'both', 'theirs']));
    expect(await server(lab, ['rev-parse', 'mine-2']), await lab.git(['rev-parse', 'mine-2']));
    await lab.git(['tag', '-d', 'both']);
    await lab.refresh();
    await list(lab);
    await lab.tap('Compare with origin');
    await lab.tap('Get 1 tag from origin');
    await list(lab);
    await lab.tap('Compare with origin');
    expect(find.text('origin has the same tags'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();

    // straight there with a new one
    await lab.more('Tag it');
    await type(lab, 0, 'v3');
    await lab.tap('Push it to origin, too');
    await lab.tap(find.text('Tag it').last);
    expect(await server(lab, ['tag', '-l', 'v3']), 'v3');
    expect(find.text('Undo'), findsNothing);

    // a server that can't be reached
    await lab.git(['remote', 'set-url', 'origin', '/nowhere/at-all']);
    await list(lab);
    await lab.tap('Compare with origin');
    await lab.shot('tags-trouble');
    expect(find.text('Compare with origin'), findsOneWidget);
    expect(find.text(lab.shell.message!.text), findsNWidgets(2), reason: 'also in the dialog');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await lab.more('Tag it');
    await type(lab, 0, 'v4');
    await lab.tap('Push it to origin, too');
    await lab.tap(find.text('Tag it').last);
    expect(find.textContaining('Tagged it v4, but it isn\'t on origin.'), findsOneWidget);
    expect(await lab.git(['tag', '-l', 'v4']), 'v4');
    await lab.close();
  });

  testWidgets('deletes here and on the server, and brings back', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560));
    await lab.git(['tag', '-a', 'v3', '-m', 'Three']);
    await lab.git(['push', '--quiet', 'origin', 'v3']);
    await lab.refresh();
    final v3 = await lab.git(['rev-parse', 'v3']);
    await list(lab);
    await lab.shot('tags-small');
    await t.tap(find.text('v3').last, buttons: kSecondaryButton);
    await lab.rest();
    await lab.tap('Delete v3');
    await lab.shot('tag-delete');
    await lab.tap(find.text('Delete').last);
    expect((await lab.git(['tag', '-l', 'v3']), await server(lab, ['tag', '-l', 'v3'])), ('', 'v3'), reason: 'nobody ticked the box');
    await lab.tap('Undo');
    expect(await lab.git(['rev-parse', 'v3']), v3);
    await list(lab);
    await menu(lab, 'v3');
    await lab.tap('Delete v3');
    await lab.tap('Delete it on origin, too, for everyone');
    await lab.tap(find.text('Delete').last);
    expect((await lab.git(['tag', '-l', 'v3']), await server(lab, ['tag', '-l', 'v3'])), ('', ''));
    await lab.tap('Undo');
    expect((await lab.git(['rev-parse', 'v3']), await server(lab, ['rev-parse', 'v3'])), (v3, v3));
    expect(lab.shell.screen, Screen.history);
    await lab.close();
  });
}
