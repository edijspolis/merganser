import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/look/ink.dart';
import 'package:merganser/look/logo.dart';
import 'package:merganser/look/water.dart';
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
    // the colours stay for the next picture, too
    lab.shell.setLight(Light.day);
    await lab.rest();
    await lab.close();
  });

  // what GitHub shows with a link to the project, in the size it asks for
  testWidgets('social preview', (t) async {
    const size = Size(1280, 640);
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final from = '${Platform.environment['PICTURES']}/history.png', edge = GlobalKey();
    final window = (await t.runAsync(() async => (await (await ui.instantiateImageCodec(File(from).readAsBytesSync())).getNextFrame()).image))!;
    await t.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          key: edge,
          child: ColoredBox(
            color: Ink.deep,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // as high as the water of the window, so that both are equally dark where they meet
                const Positioned(left: 0, right: 0, top: _Flowing.top - 145 * _Flowing.scale, height: 900 * _Flowing.scale, child: Water()),
                CustomPaint(painter: _Flowing(window)),
                Positioned(
                  left: 72,
                  top: 0,
                  bottom: 0,
                  width: 500,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Logo(size: 132),
                      const SizedBox(height: 28),
                      Text('Merganser', style: Type.display(88, weight: FontWeight.w700, height: 1, spacing: -1.8)),
                      const SizedBox(height: 18),
                      Text('A fast git client where\nyour history is a river', style: Type.ui(size: 32, color: Ink.foam)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await t.pump();
    final box = t.renderObject<RenderRepaintBoundary>(find.byKey(edge));
    await t.runAsync(() async {
      final bytes = await (await box.toImage()).toByteData(format: ui.ImageByteFormat.png);
      File('${Platform.environment['PICTURES']}/social-preview.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    });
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
    await lab.more('Clean up');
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

/// The commits of the history on the right, coming out of the water.
class _Flowing extends CustomPainter {
  _Flowing(this.window);
  final ui.Image window;
  static const top = 34.0, scale = 670 / 700;

  @override
  void paint(Canvas canvas, Size size) {
    // the list without what is above it, in the pixels of a picture that is twice as large as the window
    const list = Rect.fromLTWH(0, 290, 1400, 1510);
    final to = Rect.fromLTWH(610, top, 670, list.height / 2 * scale);
    canvas
      ..saveLayer(to, Paint())
      ..drawImageRect(window, list, to, Paint()..filterQuality = FilterQuality.high)
      ..drawRect(
        to,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = ui.Gradient.linear(to.topLeft, to.topLeft + const Offset(40, 0), const [Color(0x00000000), Color(0xff000000)]),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_Flowing old) => false;
}
