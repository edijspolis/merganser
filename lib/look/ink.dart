import 'package:flutter/widgets.dart';

/// The colours: dark water on the left, paper on the right, and the red of a merganser's bill. At night the paper is dark,
/// too, and the water a little darker still, so that the paper stands out from it.
abstract final class Ink {
  /// It is night. Whoever changes this has to have everything drawn again, see [Dusk].
  static bool dark = false;

  static Color _pick(int day, int night) => Color(dark ? night : day);

  static Color get waterTop => _pick(0xff0a342e, 0xff06251f);
  static Color get deep => _pick(0xff062621, 0xff041916);
  static Color get waterEnd => _pick(0xff041a17, 0xff02110f);
  static Color get wave => _pick(0xff0f3e36, 0xff0b2f28);

  /// Behind the message, at the lower end of the water.
  static Color get depth => _pick(0xff051e1a, 0xff031411);

  // on water
  static const foam = Color(0xffeaf4ef), calm = Color(0xffc5ddd5), mist = Color(0xffa9ccc2), haze = Color(0xff9dc3b9);
  static const field = Color(0x99031613), fieldLine = Color(0xff2a6458);
  static const pill = Color(0xff0f4139), tile = Color(0xff125a4e), card = Color(0xff04201c), rule = Color(0xff17493f);
  static const plusOnWater = Color(0xff5fdcc6), minusOnWater = Color(0xffff9d8a);

  static const accent = Color(0xffff5236), onAccent = Color(0xff1d0803);
  static const idle = Color(0xff12453c), onIdle = calm;

  /// Dark by day and by night: text on foam, and what floats above everything with foam on it.
  static const night = Color(0xff0a2a26);

  // on paper
  static Color get paper => _pick(0xfff6f8f4, 0xff1e2a28);
  static Color get ink => _pick(0xff0a2a26, 0xffe6f0eb);
  static Color get dim => _pick(0xff4f6b65, 0xffa3bab2);
  static Color get number => _pick(0xff4c645d, 0xff9db3ab);
  static Color get hairline => _pick(0xffdbe4de, 0xff34443f);
  static Color get soft => _pick(0xffe2ebe5, 0xff2c3b38);
  static Color get outline => _pick(0xffb9c8c0, 0xff566c65);
  static Color get blank => _pick(0xffedf2ed, 0xff182220);

  /// The one of some choices that is on.
  static Color get chosen => _pick(0xffffffff, 0xff4a625b);

  /// What stands out on paper, such as the first of some buttons, and the text on it.
  static Color get solid => _pick(0xff0a2a26, 0xffdce9e3);
  static Color get onSolid => _pick(0xffeaf4ef, 0xff0a2a26);

  /// Behind the words that changed within such a line.
  static Color get addedWord => _pick(0xffaee6d4, 0xff1d5c4e);
  static Color get removedWord => _pick(0xffffc8b8, 0xff743527);
  static Color get added => _pick(0xffd0f0e6, 0xff15372f);
  static Color get removed => _pick(0xffffddd3, 0xff4a2720);
  static Color get plus => _pick(0xff0b6a5c, 0xff62d9c4);
  static Color get minus => _pick(0xffb32d13, 0xffff9d8a);
  static Color get open => _pick(0xffffe39b, 0xff5a4615);
  static Color get ourTint => _pick(0xffffddd3, 0xff4a2720);
  static Color get theirTint => _pick(0xffdfe9e4, 0xff33443f);
  static Color get merged => _pick(0xff6a3fc0, 0xffc3a1ff);
  static Color get hint => _pick(0xff587069, 0xff9db3ab);

  static const ringOnWater = Color(0xfff2b632);
  static Color get ringOnPaper => _pick(0xff0b6a5c, 0xfff2b632);
  static const streak = Color(0xff1c8f7b);

  /// The default branch is foam, the branch you came with is the accent, the rest take turns.
  static const lanes = [foam, accent, Color(0xff27c2ae), Color(0xfff2b632), Color(0xff8fb4ff), Color(0xffff9fd0), Color(0xffb7dd5a), Color(0xffc3a1ff)];

  static Color lane(int n) => lanes[n % lanes.length];

  /// Code: plain, text, comment, keyword, number.
  static List<Color> get code => dark ? _codeAtNight : _codeByDay;
  static const _codeByDay = [night, Color(0xff0b6a5c), Color(0xff587069), Color(0xffa82a11), Color(0xff7a4c00)];
  static const _codeAtNight = [Color(0xffe6f0eb), Color(0xff7fe3d0), Color(0xffb8cdc5), Color(0xffffb3a3), Color(0xffffd98a)];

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
