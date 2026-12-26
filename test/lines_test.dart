import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/desk.dart';

import 'lab.dart';

/// Throwing single lines away, and changed pictures.
void main() {
  setUpAll(wake);

  Future<Lab> open(WidgetTester t, {Size size = const Size(1440, 900)}) async {
    final lab = await Lab.open(t, size: size);
    lab.shell.goTo(Place.changes);
    await lab.rest();
    return lab;
  }

  Finder line(String text) => find.bySemanticsLabel(RegExp('^(Added|Removed), .*${RegExp.escape(text)}'));
  Future<void> menu(Lab lab, String text) async {
    await lab.t.tap(line(text).first, buttons: kSecondaryButton);
    await lab.rest();
  }

  const curve = 'src/chart/curve.ts';

  testWidgets('throws a line away and puts it back', (t) async {
    final lab = await open(t);
    await lab.tap('curve.ts');
    final before = lab.read(curve);
    await menu(lab, 'drawGusts(ctx, path, wind)');
    await lab.shot('line-menu');
    await lab.tap('Throw this line away');
    expect(lab.read(curve), before.replaceFirst('  drawGusts(ctx, path, wind);\n', ''));
    await lab.shot('line-gone');
    await lab.tap('Undo');
    expect(lab.read(curve), before);

    // a whole change, seen side by side
    await lab.tap('Side by side');
    await menu(lab, 'LINE.calm;');
    await lab.tap('Throw away this change');
    expect(lab.read(curve), contains('ctx.lineWidth = LINE.calm;'));
    expect(lab.read(curve), isNot(contains('LINE.rough')));
    expect(lab.read(curve), contains('drawGusts(ctx, path, wind)'));
    await lab.tap('Undo');
    expect(lab.read(curve), before);
    await lab.tap('Unified');
    await menu(lab, 'ctx.lineWidth = LINE.calm;');
    await lab.tap('Bring this line back');
    expect(lab.read(curve), contains('  ctx.lineWidth = LINE.calm;\n  ctx.lineWidth = rough'));
    await lab.close();
  });

  testWidgets('throws away what was left out, and the rest keeps its ticks', (t) async {
    final lab = await open(t);
    await lab.tap('curve.ts');
    final before = lab.read(curve);
    for (final s in ['import { drawGusts }', 'const rough', 'drawLabels(ctx, points, {']) {
      await t.tap(line(s));
      await lab.rest();
    }
    // one that isn't left out goes, and the three stay out
    await menu(lab, 'drawGusts(ctx, path, wind)');
    await lab.tap('Throw this line away');
    expect(find.bySemanticsLabel(RegExp('^Added, left out')), findsNWidgets(3));
    expect(find.bySemanticsLabel(RegExp('^Added, left out: import { drawGusts }')), findsOneWidget);
    await lab.shot('lines-left-out');
    await lab.tap('Throw away the 3 lines left out');
    expect(find.bySemanticsLabel(RegExp('left out:')), findsNothing);
    final now = lab.read(curve);
    expect((now.contains('drawGusts'), now.contains('const rough'), now.contains('avoid: wind'), now.contains('points, wind')), (false, false, false, true));
    await lab.tap('Undo');
    expect(find.bySemanticsLabel(RegExp('^Added, left out')), findsNWidgets(3), reason: 'they come back as they were');
    expect(before, contains('drawGusts(ctx, path, wind)'));
    await lab.close();
  });

  testWidgets('says so when the file changed in the meantime', (t) async {
    final lab = await open(t);
    await lab.tap(find.text('notes.txt').first);
    await menu(lab, 'ask Mara');
    // all of a new file has a button of its own
    expect(find.text('Throw away this change'), findsNothing);
    await lab.write('notes.txt', 'Something else\n');
    await lab.tap('Throw this line away');
    expect(lab.shell.message!.text, contains('changed in the meantime'));
    expect(lab.read('notes.txt'), 'Something else\n');
    await lab.close();
  });

  /// A round thing on nothing, as a PNG.
  Future<void> paint(Lab lab, String path, int w, int h, Color color) async {
    await lab.t.runAsync(() async {
      final r = ui.PictureRecorder(), size = Size(w.toDouble(), h.toDouble());
      Canvas(r).drawOval(Offset.zero & size, Paint()..color = color);
      final image = await r.endRecording().toImage(w, h);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      File('${lab.repo}/$path')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(Uint8List.sublistView(bytes));
    });
  }

  Future<void> sees(Lab lab, Pattern label, [Matcher many = findsOneWidget]) async {
    final what = find.bySemanticsLabel(label);
    await lab.until(() => what.evaluate().isNotEmpty, '$label');
    await lab.rest();
    expect(what, many);
  }

  testWidgets('shows a picture before and after', (t) async {
    final lab = await open(t);
    await paint(lab, 'art/logo.png', 600, 400, const Color(0xff27c2ae));
    await paint(lab, 'art/icon.png', 16, 16, const Color(0xffff5236));
    await paint(lab, 'art/old.png', 40, 40, const Color(0xff8fb4ff));
    await lab.git(['add', 'art']);
    await lab.git(['commit', '--quiet', '-m', 'Add pictures', '--', 'art']);
    await paint(lab, 'art/logo.png', 900, 400, const Color(0xfff2b632));
    await paint(lab, 'art/icon.png', 32, 32, const Color(0xff0b6a5c));
    await paint(lab, 'art/new.png', 5000, 2500, const Color(0xffff9fd0));
    await lab.git(['mv', 'art/old.png', 'art/moved.png']);
    File('${lab.repo}/art/broken.png').writeAsBytesSync([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0]);
    await lab.refresh();
    await lab.tap('logo.png');
    await sees(lab, RegExp('^Before, 600 × 400, '));
    await sees(lab, RegExp('^After, 900 × 400, '));
    await lab.shot('picture');
    // it changes again while you look at it
    await paint(lab, 'art/logo.png', 300, 400, const Color(0xfff2b632));
    await lab.refresh();
    await sees(lab, RegExp('^After, 300 × 400, '));
    await lab.tap('icon.png');
    await sees(lab, RegExp('^After, 32 × 32, '));
    await lab.shot('picture-icon');
    await lab.tap('new.png');
    await sees(lab, RegExp('^New, 5000 × 2500, '));
    await lab.tap('moved.png');
    await sees(lab, RegExp('^The file moved'));
    await lab.tap('broken.png');
    await sees(lab, RegExp('^Not a text file, 10 bytes'));
    // in a commit and in the story of the file
    lab.shell.goTo(Place.history);
    lab.desk.select(lab.desk.state.head!);
    await lab.rest();
    await lab.tap(find.text('logo.png').first);
    await sees(lab, RegExp('^New, 600 × 400, '));
    await lab.shot('picture-commit');
    await lab.tap(find.text('History').last);
    await sees(lab, RegExp('^New, 600 × 400, '), findsWidgets);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await lab.rest();
    await lab.close();
  });

  testWidgets('puts pictures below each other in a small window', (t) async {
    final lab = await open(t, size: const Size(760, 700));
    await paint(lab, 'logo.png', 300, 200, const Color(0xff27c2ae));
    await lab.git(['add', 'logo.png']);
    await lab.git(['commit', '--quiet', '-m', 'Add a picture', '--', 'logo.png']);
    await paint(lab, 'logo.png', 300, 200, const Color(0xfff2b632));
    await lab.refresh();
    await lab.tap('logo.png');
    await sees(lab, RegExp('^After, 300 × 200, '));
    await lab.shot('picture-small');
    // stashed, it looks the same
    await lab.git(['stash', 'push', '--quiet', '-u', '-m', 'Two pictures']);
    await lab.refresh();
    await lab.tap('Look inside');
    await lab.tap(find.text('Two pictures').last);
    await lab.tap(find.text('logo.png').last);
    await sees(lab, RegExp('^After, 300 × 200, '));
    await lab.close();
  });
}
