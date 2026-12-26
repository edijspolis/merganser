import 'dart:io';
import 'dart:typed_data' as typed;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/look/duck.dart';

/// Draws the app icon in every size the systems ask for. Run it after changing the duck:
///
///     flutter test tool/draw_icons.dart
void main() {
  Future<List<int>> draw(int size, {double margin = 0}) async {
    final recorder = ui.PictureRecorder(), canvas = Canvas(recorder);
    final edge = size * margin, inner = size - 2 * edge;
    canvas.translate(edge, edge);
    const DuckTilePainter().paint(canvas, Size.square(inner));
    final image = await recorder.endRecording().toImage(size, size);
    return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
  }

  testWidgets('icons', (t) async {
    await t.runAsync(() async {
      File('assets/icon/merganser.png').writeAsBytesSync(await draw(256));
      // Linux looks in a folder for each size
      for (final size in const [16, 24, 32, 48, 64, 128, 256, 512]) {
        File('linux/packaging/share/icons/hicolor/${size}x$size/apps/app.merganser.merganser.png')
          ..createSync(recursive: true)
          ..writeAsBytesSync(await draw(size));
      }
      // macOS wants some air around it
      for (final size in const [16, 32, 64, 128, 256, 512, 1024]) {
        File('macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_$size.png').writeAsBytesSync(await draw(size, margin: size < 64 ? 0 : .09));
      }
      // an .ico is a list of pictures with a table in front
      final sizes = const [16, 24, 32, 48, 64, 128, 256], pictures = [for (final s in sizes) await draw(s)];
      final table = typed.BytesBuilder()..add([0, 0, 1, 0, sizes.length, 0]);
      var at = 6 + 16 * sizes.length;
      List<int> four(int n) => [n & 255, n >> 8 & 255, n >> 16 & 255, n >> 24 & 255];
      for (final (i, s) in sizes.indexed) {
        table.add([s & 255, s & 255, 0, 0, 1, 0, 32, 0, ...four(pictures[i].length), ...four(at)]);
        at += pictures[i].length;
      }
      for (final p in pictures) {
        table.add(p);
      }
      File('windows/runner/resources/app_icon.ico').writeAsBytesSync(table.toBytes());
    });
  });
}
