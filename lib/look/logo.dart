import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'svg.dart';

/// The logo: a merganser looking out of a round window. It is `assets/icon/merganser.svg`, shape by shape.
class Logo extends StatelessWidget {
  const Logo({super.key, this.size = 48});
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: const LogoPainter());
}

class LogoPainter extends CustomPainter {
  const LogoPainter();

  /// The room around the ring in the drawing, which is left out here.
  static const _field = Rect.fromLTRB(12, 12, 1228, 1228);

  static Paint _fill(int color) => Paint()..color = Color(color);

  static final List<(Path, Paint)> _parts = [
    (svgPath('M510 756C590 735.33 669 737.33 747 762C800 823 831 923 788 1018C762.67 1070.67 734 1109 702 1133C626.77 1150.48 547 1159 455 1123L397 925Z'), fadeOver(const Rect.fromLTRB(397, 741.87, 808.26, 1148.06), 0.8, 0xffb74b25, 0xff77301d)),
    (svgPath('M747 762Q810 843 799 921Q716 1081 454 1120L497 847Z'), _fill(0xffa73f20)),
    (svgPath('M228 646C276 611.33 322 603.67 366 623C407.33 639.67 446.33 681 483 747L557 789L703 656C699.67 610.67 761.89 569.13 846.56 547.13L845 396C796.33 296 715.67 245.67 603 245C522.33 244.33 442.33 266.67 363 312C309 341.33 261.33 346.33 220 327C227.33 361.67 248.67 389.33 284 410C253.33 449.33 210 471.67 154 477C190 513.67 229.67 535.33 273 542Z'), _fill(0xff00545a)),
    (svgPath('M220 327Q290 358 379 310Q494 245 603 245Q762 245 821 390Q848 490 750 560Q665 633 541 610Q429 570 367 574Q287 578 227 646L314 446Q237 520 154 477Q239 468 284 410Q238 378 220 327Z'), fadeOver(const Rect.fromLTRB(154, 245, 826.83, 646), 0.8, 0xff00998d, 0xff006d72)),
    (svgPath('M220 327Q290 358 379 310Q494 245 603 245Q762 245 821 390Q729 282 603 286Q499 285 388 342Q283 398 220 327Z'), _fill(0xff00bba9)),
    (svgPath('M381 472Q435 327 565 309Q650 297 710 338Q547 330 442 467Z'), _fill(0xff37c5b7)),
    (svgPath('M821 391Q907 446 1077 475Q1122 480 1120 505Q1119 525 1081 529Q926 550 862 548Q818 549 798 519Q826 468 821 391Z'), _fill(0xffff5536)),
    (svgPath('M849 474Q929 494 1096 507Q959 512 867 501Q838 496 839 484Q839 473 849 474Z'), _fill(0xff81251b)),
    (svgPath('M474 638Q595 710 705 652L754 765Q630 837 479 756Q505 697 474 638Z'), _fill(0xfff5f8fa)),
    (svgPath('M112 762C231.33 704.67 354 698.67 480 744C508.67 757.33 529.33 772.33 542 789L470 850L116 774Z'), _fill(0xff052c3a)),
    (svgPath('M116 774C234 720 355.33 713.67 480 755C510 766.33 530.33 778 541 790C521.67 831.33 472 862.67 392 884L171 900L133.45 825.58Z'), _fill(0xff071c29)),
    (svgPath('M133.45 825.58C241.45 792.91 349 794 459 828C382.33 860.67 286.33 884.67 171 900ZM182 914C365.33 892.67 485 851.33 541 790C588.33 858 593 928 555 1000C530.33 1048 497 1089 455 1123C333.67 1090.33 242.67 1020.67 182 914Z'), fadeOver(const Rect.fromLTRB(133.45, 790, 580.38, 1123), 0.5, 0xffedf4f6, 0xffa9c5cf)),
    (svgPath('M221.82 973.59C306.49 978.26 382.86 964.37 466.2 933.04C405.53 985.7 330.2 1006.37 240.2 995.04L231.51 985.1ZM283.05 1036.2C371.72 1030.87 437 1016 509 990C452.33 1044.67 395.17 1067.17 307.84 1055.17L296.47 1046.82Z'), _fill(0xff638b9d)),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / _field.width;
    // the renderer on Linux makes squares of circles that are scaled down a lot, so these are drawn as large as they will be
    void circle(double x, double y, double r, Paint paint) => canvas.drawCircle((Offset(x, y) - _field.topLeft) * scale, r * scale, paint);
    final middle = size.center(Offset.zero);
    circle(620, 620, 607.5, _fill(0xff00c8b7));
    circle(620, 620, 584.5, Paint()..shader = ui.Gradient.radial(middle, 596 * scale, const [Color(0xff092638), Color(0xff03111e)]));
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(Rect.fromCircle(center: middle, radius: 585 * scale), Radius.circular(585 * scale)));
    canvas.scale(scale);
    canvas.translate(-_field.left, -_field.top);
    for (final (path, paint) in _parts) {
      canvas.drawPath(path, paint);
    }
    canvas.restore();
    circle(699, 423, 42, _fill(0xffff5335));
    circle(703, 420, 23, _fill(0xff080e15));
  }

  @override
  bool shouldRepaint(LogoPainter old) => false;
}
