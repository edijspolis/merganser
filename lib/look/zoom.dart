import 'dart:math';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Makes everything in the window larger or smaller, as a browser does: the text, and with it all that has to have room
/// for it. That happens where Flutter turns its own measures into pixels, so nothing else has to know.
class ZoomBinding extends WidgetsFlutterBinding {
  ZoomBinding._();

  /// There is none in tests.
  static ZoomBinding? it;
  static ZoomBinding ensure() => it ??= ZoomBinding._();

  /// The window has to have room for this much, or things would no longer fit.
  static const least = Size(900, 600);

  double _wanted = 1;
  set wanted(double to) {
    if (to == _wanted) return;
    _wanted = to;
    handleMetricsChanged();
  }

  /// How large everything is in a window of this size.
  static double fitting(double wanted, Size window) => wanted <= 1 ? wanted : max(1, min(wanted, min(window.width / least.width, window.height / least.height)));

  double of(Size window) => fitting(_wanted, window);

  double _now = 1;

  @override
  ViewConfiguration createViewConfigurationFor(RenderView renderView) {
    final plain = super.createViewConfigurationFor(renderView);
    _now = of(plain.logicalConstraints.biggest);
    return ViewConfiguration(physicalConstraints: plain.physicalConstraints, logicalConstraints: plain.logicalConstraints / _now, devicePixelRatio: plain.devicePixelRatio * _now);
  }

  @override
  void handlePointerEvent(PointerEvent event) => super.handlePointerEvent(_now == 1 ? event : event.copyWith(position: event.position / _now, delta: event.delta / _now));
}

/// Tells everything inside how large the window is in the measures of [ZoomBinding].
class Zoomed extends StatefulWidget {
  const Zoomed({super.key, required this.child});
  final Widget child;

  @override
  State<Zoomed> createState() => _ZoomedState();
}

class _ZoomedState extends State<Zoomed> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final all = MediaQuery.of(context), zoom = ZoomBinding.it?.of(all.size) ?? 1.0;
    return MediaQuery(
      data: all.copyWith(size: all.size / zoom, devicePixelRatio: all.devicePixelRatio * zoom),
      child: widget.child,
    );
  }
}
