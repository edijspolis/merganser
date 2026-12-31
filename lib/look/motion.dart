import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The clock behind everything that keeps moving: the river, the duck, the ribbons.
///
/// Every tick redraws the window, so it doesn't tick for nobody. The water slows down and comes to rest when
/// there was no input for a while, stands still when the window is in the background or the person asked for
/// stillness, and ticks less often where drawing would keep a large window from listening.
class Motion extends ChangeNotifier with WidgetsBindingObserver {
  Motion({this.rest = const Duration(seconds: 15)}) {
    WidgetsBinding.instance.addObserver(this);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_pointer);
    HardwareKeyboard.instance.addHandler(_key);
    _wake();
  }

  /// How long the water flows on without input.
  final Duration rest;
  static const _calming = 2.0;

  final _clock = Stopwatch()..start();
  Timer? _timer;
  Duration _touched = Duration.zero, _ticked = Duration.zero;
  bool _focused = true, _still = false;

  /// From 0, at rest, to 1, in full flow.
  double _speed = 1;

  static final _x11 = Platform.isLinux && (Platform.environment['GDK_BACKEND'] == 'x11' || !Platform.environment.containsKey('WAYLAND_DISPLAY'));

  /// Milliseconds from one tick to the next. On X11, Flutter copies every frame from the graphics card to memory and
  /// back. That takes 18 ms for a full HD window, and 45 for one in 4K, so 20 a second have
  /// to do there, and fewer in larger windows.
  static int beat(Size window, {required bool x11}) => x11 ? max(50, window.width * window.height ~/ 60000) : 33;

  /// The same for this window, as it is now.
  static int get pace => beat(WidgetsBinding.instance.platformDispatcher.views.firstOrNull?.physicalSize ?? Size.zero, x11: _x11);

  /// Seconds the water has been moving.
  double get seconds => _seconds;
  double _seconds = 0;

  /// Nothing moves by itself, ever.
  bool get still => _still;
  set still(bool value) {
    if (value == _still) return;
    _still = value;
    value ? _stop() : _wake();
    notifyListeners();
  }

  void _pointer(PointerEvent _) => _wake();

  bool _key(KeyEvent _) {
    _wake();
    return false;
  }

  void _wake() {
    _touched = _clock.elapsed;
    if (_timer != null || _still || !_focused) return;
    _ticked = _touched;
    _next();
  }

  void _next() {
    _timer = Timer(Duration(milliseconds: pace), _tick);
  }

  void _tick() {
    final now = _clock.elapsed, passed = min((now - _ticked).inMicroseconds / 1e6, .25);
    _ticked = now;
    _speed = (_speed + (now - _touched > rest ? -passed / _calming : passed * 2)).clamp(0.0, 1.0);
    if (_speed == 0) return _stop();
    _seconds += passed * Curves.easeInOut.transform(_speed);
    _next();
    notifyListeners();
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _focused = state == AppLifecycleState.resumed;
    _focused ? _wake() : _stop();
  }

  @override
  void didChangeAccessibilityFeatures() => still = WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations || still;

  @override
  void dispose() {
    _stop();
    WidgetsBinding.instance.removeObserver(this);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_pointer);
    HardwareKeyboard.instance.removeHandler(_key);
    super.dispose();
  }
}

/// Hands the clock down the tree.
class MotionScope extends InheritedWidget {
  const MotionScope({super.key, required this.motion, required super.child});
  final Motion motion;

  @override
  bool updateShouldNotify(MotionScope oldWidget) => oldWidget.motion != motion;

  static Motion of(BuildContext context) => context.getInheritedWidgetOfExactType<MotionScope>()!.motion;

  /// How long a one-off movement should take: no time at all when stillness was asked for.
  static Duration time(BuildContext context, int ms) => of(context).still ? Duration.zero : Duration(milliseconds: ms);
}

/// Lets something new rise into view.
class Rise extends StatefulWidget {
  const Rise({super.key, this.ms = 500, required this.child});
  final int ms;
  final Widget child;

  @override
  State<Rise> createState() => _RiseState();
}

class _RiseState extends State<Rise> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller.duration == null) {
      _controller.duration = MotionScope.time(context, widget.ms);
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = CurvedAnimation(parent: _controller, curve: Curves.ease);
    return FadeTransition(
      opacity: t,
      child: AnimatedBuilder(
        animation: t,
        builder: (_, child) => Transform.translate(offset: Offset(0, 16 * (1 - t.value)), child: child),
        child: widget.child,
      ),
    );
  }
}
