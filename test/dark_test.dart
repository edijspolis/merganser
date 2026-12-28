import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/look/ink.dart';
import 'package:merganser/model/settings.dart';

import 'lab.dart';

/// How well one colour can be read on another, from 1 to 21.
double contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (max(x, y) + .05) / (min(x, y) + .05);
}

/// The colour of one spot of the window.
Future<Color> spot(Lab lab, Offset at) async {
  final box = lab.t.renderObject<RenderRepaintBoundary>(find.byType(RepaintBoundary).first);
  return (await lab.t.runAsync(() async {
    final picture = await box.toImage(), bytes = (await picture.toByteData(format: ui.ImageByteFormat.rawStraightRgba))!;
    final i = (at.dy.toInt() * picture.width + at.dx.toInt()) * 4;
    return Color.fromARGB(bytes.getUint8(i + 3), bytes.getUint8(i), bytes.getUint8(i + 1), bytes.getUint8(i + 2));
  }))!;
}

void main() {
  setUpAll(wake);
  tearDown(() => Ink.dark = false);

  for (final dark in [false, true]) {
    test('everything can be read by ${dark ? 'night' : 'day'}', () {
      Ink.dark = dark;
      final poor = <String>[];
      void check(String what, Color text, Color ground, [double least = 4.5]) {
        final c = contrast(text, ground);
        if (c < least) poor.add('$what ${c.toStringAsFixed(2)}');
      }

      final grounds = {'paper': Ink.paper, 'blank': Ink.blank, 'soft': Ink.soft};
      for (final MapEntry(key: name, value: ground) in grounds.entries) {
        check('ink on $name', Ink.ink, ground, 7);
        check('dim on $name', Ink.dim, ground);
        check('number on $name', Ink.number, ground);
        check('plus on $name', Ink.plus, ground);
        check('minus on $name', Ink.minus, ground);
        check('merged on $name', Ink.merged, ground);
        check('hint on $name', Ink.hint, ground, 4.3);
      }
      for (final (i, c) in Ink.code.indexed) {
        for (final MapEntry(key: name, value: ground) in {
          'paper': Ink.paper,
          'added': Ink.added,
          'removed': Ink.removed,
          'addedWord': Ink.addedWord,
          'removedWord': Ink.removedWord,
          'ourTint': Ink.ourTint,
          'theirTint': Ink.theirTint,
        }.entries) {
          check('code $i on $name', c, ground, dark ? 4.5 : (i == 2 ? 3.6 : 4.3));
        }
      }
      check('number on added', Ink.number, Ink.added);
      check('number on removed', Ink.number, Ink.removed);
      check('ink on open', Ink.ink, Ink.open);
      check('ink on chosen', Ink.ink, Ink.chosen);
      check('onSolid on solid', Ink.onSolid, Ink.solid, 7);
      check('foam on night', Ink.foam, Ink.night, 7);
      check('ring on paper', Ink.ringOnPaper, Ink.paper, 3);
      for (final water in [Ink.waterTop, Ink.deep, Ink.waterEnd]) {
        for (final c in [Ink.foam, Ink.calm, Ink.mist, Ink.haze, Ink.plusOnWater, Ink.minusOnWater]) {
          check('$c on water', c, water);
        }
      }
      expect(poor, isEmpty);
    });
  }

  testWidgets('goes dark and light again while it is open', (t) async {
    final lab = await Lab.open(t);
    lab.shell.setLight(Light.day);
    await lab.rest();
    // the right edge next to the title is paper, the lower left corner water
    const paper = Offset(1434, 130), water = Offset(4, 896);
    final day = await spot(lab, paper), wet = await spot(lab, water);
    expect(day, Ink.paper);

    await lab.t.tap(find.bySemanticsLabel('Settings').first);
    await lab.rest();
    await lab.shot('dark-settings-day');
    await lab.tap('Dark');
    expect(Ink.dark, isTrue);
    await lab.shot('dark-settings');
    await t.tapAt(const Offset(5, 5));
    await lab.rest();
    expect(await spot(lab, paper), Ink.paper);
    expect(contrast(await spot(lab, paper), day), greaterThan(8));
    expect(await spot(lab, water), isNot(wet), reason: 'the water is painted once and has to be painted again');
    await lab.shot('dark-history');

    // what was chosen is still there the next time
    lab.shell.settings.saveNow();
    expect((Settings(lab.shell.settings.folder)..load()).light, Light.night);

    lab.shell.setLight(Light.day);
    await lab.rest();
    expect(await spot(lab, paper), day);
    expect(await spot(lab, water), wet);
  });

  testWidgets('follows the system unless told otherwise', (t) async {
    addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
    final lab = await Lab.open(t);
    lab.shell.setLight(Light.system);
    expect(Ink.dark, isFalse);
    t.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await lab.rest();
    expect(Ink.dark, isTrue);
    expect(await spot(lab, const Offset(1434, 130)), Ink.paper);
    lab.shell.setLight(Light.day);
    await lab.rest();
    expect(Ink.dark, isFalse);
    t.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await lab.rest();
    expect(Ink.dark, isFalse);
  });
}
