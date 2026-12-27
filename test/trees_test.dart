import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/screens/history.dart';
import 'package:merganser/screens/trees.dart';

import 'lab.dart';

/// Several folders for one repository.
void main() {
  setUpAll(wake);

  Future<void> folders(Lab lab, String wait) async {
    showTrees(lab.t.element(find.byType(BranchPills)), lab.shell);
    await lab.until(() => find.textContaining(wait).evaluate().isNotEmpty, 'the folders');
    await lab.rest();
  }

  testWidgets('gives a branch a folder, goes there, and removes it', (t) async {
    final lab = await Lab.open(t), other = '${lab.repo}-offline-tables', first = lab.desk.path;
    await t.tap(lab.branch('offline-tables'), buttons: 2);
    await lab.rest();
    await lab.shot('trees-menu');
    await lab.tap('Open in its own folder');
    await lab.shot('trees-ask');
    await lab.tap('Make the folder');
    expect(File('$other/package.json').existsSync() || Directory(other).listSync().length > 1, true);
    expect((lab.desk.state.branch, lab.desk.state.branches.firstWhere((b) => b.name == 'offline-tables').elsewhere != null), ('storm-alerts', true));
    // a click on it leads there
    lab.shell.hush();
    await lab.tap(lab.branch('offline-tables'));
    await lab.shot('trees-go');
    await lab.t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    unawaited(lab.desk.switchTo(lab.desk.state.branches.firstWhere((b) => b.name == 'offline-tables')));
    await lab.rest();
    expect(lab.desk.state.branch, 'storm-alerts');
    await lab.tap('Go there');
    await lab.until(() => lab.shell.desk?.state.branch == 'offline-tables' && lab.desk.state.complete, 'the other folder');
    await lab.rest();
    expect(lab.desk.path, isNot(first));
    await lab.write('notes.txt', 'mine', at: other);
    unawaited(lab.shell.open(first));
    await lab.until(() => lab.shell.desk?.path == first && lab.desk.state.complete && lab.shell.opening == null, 'the first folder');
    await lab.rest();
    await folders(lab, '1 change');
    await lab.shot('trees');
    await lab.tap(find.text('offline-tables').last);
    await lab.tap('Remove tidewatch-offline-tables');
    await lab.until(() => find.text('Remove it').evaluate().isNotEmpty, 'the question');
    await lab.rest();
    expect(find.textContaining('You haven\'t committed notes.txt'), findsOneWidget);
    await lab.shot('trees-remove');
    await lab.tap('Remove it');
    expect(Directory(other).existsSync(), false);
    expect((lab.desk.state.stashes.first.name, lab.desk.state.branches.any((b) => b.elsewhere != null)), ('From the folder tidewatch-offline-tables', false));
    await lab.close();
  });

  testWidgets('starts a branch in a folder, and forgets one that is gone', (t) async {
    final lab = await Lab.open(t, size: const Size(760, 560));
    await folders(lab, 'you are here');
    await lab.tap('New folder');
    await t.enterText(find.byType(EditableText).at(find.byType(EditableText).evaluate().length - 2), 'storm-alerts');
    await lab.tap('Make the folder');
    expect(find.textContaining('only be open in one folder'), findsOneWidget);
    await t.enterText(find.byType(EditableText).at(find.byType(EditableText).evaluate().length - 2), 'an idea');
    await lab.tap('Make the folder');
    final made = Directory('${lab.repo}-an-idea');
    expect(made.existsSync(), true);
    made.deleteSync(recursive: true);
    lab.shell.hush();
    await lab.refresh();
    await folders(lab, 'the folder is gone');
    await lab.shot('trees-small');
    await lab.tap(find.text('an-idea').last);
    await lab.tap('Take it off the list');
    await lab.until(() => find.text('Take it off').evaluate().isNotEmpty, 'the question');
    await lab.rest();
    await lab.tap('Take it off');
    expect(lab.desk.state.branches.firstWhere((b) => b.name == 'an-idea').elsewhere, null);
    await lab.close();
  });
}
