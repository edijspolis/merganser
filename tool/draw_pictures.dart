import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/model/settings.dart';

import '../test/lab.dart';

/// Takes the pictures of the README, of the real screens with the sample repository. `tool/pictures.sh` runs it.
void main() {
  setUpAll(wake);
  const size = Size(1280, 800);

  /// Saves the window at twice its size, with round corners and nothing behind them.
  Future<void> picture(Lab lab, String name) async {
    await lab.rest();
    final box = lab.t.renderObject<RenderRepaintBoundary>(find.byType(RepaintBoundary).first);
    await lab.t.runAsync(() async {
      final window = await box.toImage(pixelRatio: 2);
      final recorder = ui.PictureRecorder(), all = Offset.zero & box.size * 2;
      Canvas(recorder)
        ..clipRRect(RRect.fromRectAndRadius(all, const Radius.circular(24)))
        ..drawImage(window, Offset.zero, Paint());
      final image = await recorder.endRecording().toImage(all.width.round(), all.height.round());
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('${Platform.environment['PICTURES']}/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  testWidgets('history', (t) async {
    final lab = await Lab.open(t);
    await picture(lab, 'history');
    lab.shell.setLight(Light.night);
    await picture(lab, 'history-dark');
    await lab.close();
  });

  testWidgets('changes', (t) async {
    final lab = await Lab.open(t, size: size);
    lab.shell.goTo(Place.changes);
    await lab.rest();
    await lab.tap(find.bySemanticsLabel('Include notes.txt in the commit'));
    await lab.tap('curve.ts');
    for (final s in ['const rough', 'ctx.lineWidth = rough']) {
      await lab.tap(find.bySemanticsLabel(RegExp('^Added, .*${RegExp.escape(s)}')).first);
    }
    await t.enterText(find.byType(EditableText).last, 'Show the gusts above the tide');
    await picture(lab, 'changes');
    await lab.close();
  });

  testWidgets('merge', (t) async {
    final lab = await Lab.open(t, size: size);
    lab.desk.merge(lab.desk.state.branches.firstWhere((b) => b.main));
    await lab.until(() => lab.desk.clash != null, 'the conflict');
    await lab.rest();
    await lab.tap('const LEAD_MINUTES = settings.lead ?? 30;');
    await picture(lab, 'merge');
    await lab.close();
  });

  testWidgets('clean up', (t) async {
    final lab = await Lab.open(t, size: size);
    await lab.git(['stash', '-u', '-q']);
    for (final (file, says) in const [
      ('bell.ts', 'Ring the harbour bell in fog'),
      ('bell.ts', 'Fix a typo in the bell'),
      ('horn.ts', 'Try a foghorn'),
      ('bell.ts', 'Ring it twice when a crew is out'),
    ]) {
      await lab.write('src/$file', '// $says\n');
      await lab.git(['add', '.']);
      await lab.git(['commit', '-q', '-m', says]);
    }
    await lab.refresh();
    lab.desk.select(lab.desk.state.head!);
    await lab.rest();
    await lab.tap('Clean up');
    await lab.until(() => find.textContaining('No server has these yet').evaluate().isNotEmpty, 'the commits');
    await lab.rest();
    for (final (title, how) in const [('Fix a typo in the bell', 'Squash and forget its message'), ('Try a foghorn', 'Drop')]) {
      await lab.tap(find.bySemanticsLabel('What to do with $title'));
      await lab.tap(how);
    }
    await picture(lab, 'clean-up');
    await lab.close();
  });

  testWidgets('search', (t) async {
    final lab = await Lab.open(t, size: size);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await lab.rest();
    await t.enterText(find.byType(EditableText).last, 'SOUNDS');
    await t.pump(const Duration(milliseconds: 500));
    await lab.until(() => find.textContaining('commits found').evaluate().isNotEmpty, 'the commits');
    await picture(lab, 'search');
    await lab.close();
  });
}
