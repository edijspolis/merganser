import 'package:flutter/widgets.dart';

/// The colours: dark water on the left, paper on the right, and the red of a merganser's bill.
abstract final class Ink {
  static const waterTop = Color(0xff0a342e), deep = Color(0xff062621), waterEnd = Color(0xff041a17);
  static const wave = Color(0xff0f3e36);

  // on water
  static const foam = Color(0xffeaf4ef), calm = Color(0xffc5ddd5), mist = Color(0xffa9ccc2), haze = Color(0xff9dc3b9);
  static const field = Color(0x99031613), fieldLine = Color(0xff2a6458);
  static const pill = Color(0xff0f4139), tile = Color(0xff125a4e), card = Color(0xff04201c), rule = Color(0xff17493f);
  static const plusOnWater = Color(0xff5fdcc6), minusOnWater = Color(0xffff9d8a);

  static const accent = Color(0xffff5236), onAccent = Color(0xff1d0803);
  static const idle = Color(0xff12453c), onIdle = calm;

  // on paper
  static const paper = Color(0xfff6f8f4), ink = Color(0xff0a2a26), dim = Color(0xff4f6b65), number = Color(0xff4c645d);
  static const hairline = Color(0xffdbe4de), soft = Color(0xffe2ebe5), outline = Color(0xffb9c8c0), blank = Color(0xffedf2ed);

  /// Behind the words that changed within such a line.
  static const addedWord = Color(0xffaee6d4), removedWord = Color(0xffffc8b8);
  static const added = Color(0xffd0f0e6), removed = Color(0xffffddd3), plus = Color(0xff0b6a5c), minus = Color(0xffb32d13);
  static const open = Color(0xffffe39b), ourTint = Color(0xffffddd3), theirTint = Color(0xffdfe9e4);

  static const ringOnWater = Color(0xfff2b632), ringOnPaper = Color(0xff0b6a5c);
  static const streak = Color(0xff1c8f7b);

  /// The default branch is foam, the branch you came with is the accent, the rest take turns.
  static const lanes = [foam, accent, Color(0xff27c2ae), Color(0xfff2b632), Color(0xff8fb4ff), Color(0xffff9fd0), Color(0xffb7dd5a), Color(0xffc3a1ff)];

  static Color lane(int n) => lanes[n % lanes.length];

  /// Code: plain, text, comment, keyword, number.
  static const code = [ink, plus, Color(0xff587069), Color(0xffa82a11), Color(0xff7a4c00)];
  static const codeOnWater = [foam, Color(0xff7fe3d0), mist, Color(0xffffb3a3), Color(0xffffd98a)];

  /// What `filter: brightness(1.14)` does.
  static Color lift(Color c) => Color.from(alpha: c.a, red: (c.r * 1.14).clamp(0, 1), green: (c.g * 1.14).clamp(0, 1), blue: (c.b * 1.14).clamp(0, 1));
}

abstract final class Type {
  static TextStyle _style(String family, double size, FontWeight weight, double height, Color? color, double spacing) => TextStyle(
    fontFamily: family,
    fontSize: size,
    fontWeight: weight,
    fontVariations: [FontVariation('wght', weight.value.toDouble())],
    height: height,
    leadingDistribution: TextLeadingDistribution.even,
    letterSpacing: spacing,
    color: color,
  );

  static TextStyle display(double size, {FontWeight weight = FontWeight.w600, double height = 1.06, Color? color, double spacing = 0}) =>
      _style('Funnel Display', size, weight, height, color, spacing);

  static TextStyle ui({double size = 16, FontWeight weight = FontWeight.w400, double height = 1.4, Color? color}) => _style('Funnel Sans', size, weight, height, color, 0);

  static TextStyle mono(double size, {FontWeight weight = FontWeight.w400, double height = 1.4, Color? color}) => _style('JetBrains Mono', size, weight, height, color, 0);
}
