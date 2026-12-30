import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';

import 'lab.dart';

/// A menu stays open while the screen behind it changes, as other programs work on the same files.
void main() {
  setUpAll(wake);

  testWidgets('the menu of a commit works after the branch changed underneath', (t) async {
    final lab = await Lab.open(t);
    await lab.tap('More');
    await lab.git(['stash', '--quiet', '--include-untracked']);
    await lab.git(['switch', '--quiet', 'main']);
    await lab.refresh();
    await lab.tap('Browse files');
    expect(t.takeException(), null);
    expect(find.bySemanticsLabel(RegExp('The files at')), findsWidgets);
    await lab.close();
  });

  testWidgets('the menu of a commit works after its screen went away', (t) async {
    final lab = await Lab.open(t);
    await lab.tap('More');
    lab.shell.goTo(Place.changes);
    await lab.rest();
    await lab.tap('Browse files');
    expect(t.takeException(), null);
    expect(find.bySemanticsLabel(RegExp('The files at')), findsWidgets);
    await lab.shot('menu-later');
    await lab.close();
  });

  testWidgets('the menu of a branch works after the branch is gone', (t) async {
    final lab = await Lab.open(t);
    await lab.tap(lab.branch('offline-tables'));
    await lab.git(['branch', '--quiet', '-D', 'offline-tables']);
    await lab.refresh();
    expect(lab.branch('offline-tables'), findsNothing);
    await lab.tap('Where it has been');
    expect(t.takeException(), null);
    await lab.close();
  });
}
