import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';

import 'lab.dart';

/// Walks through the screens at two sizes. With SHOTS set to a folder, it leaves pictures there.
void main() {
  setUpAll(wake);
  for (final (name, size) in const [('wide', Size(1440, 900)), ('small', Size(1024, 768))]) {
    testWidgets('every screen at $name size', (t) async {
      final lab = await Lab.open(t, size: size);
      await lab.shot('$name-1-history');
      lab.shell.goTo(Place.changes);
      await lab.rest();
      await lab.shot('$name-2-changes');
      lab.desk.merge(lab.desk.state.branches.firstWhere((b) => b.main));
      await lab.until(() => lab.desk.clash != null, 'the conflict');
      await lab.rest();
      await lab.shot('$name-3-merge');
      lab.shell.showLibrary();
      await lab.rest();
      await lab.shot('$name-4-repositories');
      await lab.close();
    });
  }
}
