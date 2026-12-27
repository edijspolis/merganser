import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'ink.dart';

/// What a control lies on, which decides the colour of its focus ring.
class Ground extends InheritedWidget {
  const Ground({super.key, required this.paper, required super.child});
  final bool paper;

  static bool isPaper(BuildContext context) => context.dependOnInheritedWidgetOfExactType<Ground>()?.paper ?? false;

  @override
  bool updateShouldNotify(Ground old) => old.paper != paper;
}

/// Anything that can be pressed: with the mouse, the keyboard or a screen reader.
class Tap extends StatefulWidget {
  const Tap({
    super.key,
    required this.onTap,
    this.child,
    this.builder,
    this.color,
    this.hover,
    this.line,
    this.lineWidth = 1.5,
    this.radius = 14,
    this.height,
    this.padding = EdgeInsets.zero,
    this.center = false,
    this.label,
    this.tip,
    this.selected,
    this.inset = false,
    this.onRightTap,
    this.autofocus = false,
    this.shape,
  });

  final VoidCallback? onTap;
  final Widget? child;

  /// Builds the child when it looks different under the mouse.
  final Widget Function(BuildContext context, bool hovered)? builder;
  final Color? color;

  /// The colour under the mouse; a little lighter than [color] unless given.
  final Color? hover;
  final Color? line;
  final double lineWidth, radius;
  final double? height;
  final EdgeInsets padding;
  final bool center, inset, autofocus;

  /// Read out in place of the text inside.
  final String? label;
  final String? tip;
  final bool? selected;
  final void Function(Offset at)? onRightTap;
  final BorderRadius? shape;

  @override
  State<Tap> createState() => _TapState();
}

class _TapState extends State<Tap> {
  bool _hovered = false, _focused = false;

  @override
  Widget build(BuildContext context) {
    final w = widget, on = w.onTap != null;
    final radius = w.shape ?? BorderRadius.circular(w.radius);
    final color = _hovered && on ? (w.hover ?? (w.color == null ? null : Ink.lift(w.color!))) : w.color;
    Widget body = w.builder?.call(context, _hovered && on) ?? w.child!;
    if (w.center) body = Center(widthFactor: 1, heightFactor: 1, child: body);
    body = AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      height: w.height,
      padding: w.padding,
      decoration: BoxDecoration(
        color: color,
        borderRadius: radius,
        border: w.line == null ? null : Border.all(color: w.line!, width: w.lineWidth),
      ),
      child: body,
    );
    // the ring is painted, not laid out, so nothing moves when focus does
    body = CustomPaint(foregroundPainter: _focused ? _Ring(Ground.isPaper(context) ? Ink.ringOnPaper : Ink.ringOnWater, radius, w.inset ? -3 : 3) : null, child: body);
    body = FocusableActionDetector(
      enabled: on,
      autofocus: w.autofocus,
      mouseCursor: on ? SystemMouseCursors.click : MouseCursor.defer,
      onShowFocusHighlight: (v) => setState(() => _focused = v),
      onShowHoverHighlight: (v) => setState(() => _hovered = v),
      shortcuts: const {SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(), SingleActivator(LogicalKeyboardKey.space): ActivateIntent()},
      actions: {ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => w.onTap?.call())},
      child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: w.onTap, onSecondaryTapUp: w.onRightTap == null ? null : (d) => w.onRightTap!(d.globalPosition), child: body),
    );
    // one button with a name, instead of a button around some text
    body = MergeSemantics(
      child: Semantics(button: true, enabled: on, selected: w.selected, label: w.label, excludeSemantics: w.label != null, onTap: w.onTap, child: body),
    );
    return w.tip == null ? body : Tip(w.tip!, child: body);
  }
}

class _Ring extends CustomPainter {
  _Ring(this.color, this.radius, this.out);
  final Color color;
  final BorderRadius radius;
  final double out;

  @override
  void paint(Canvas canvas, Size size) {
    final box = radius.toRRect(Offset.zero & size).inflate(out < 0 ? -1.5 : 3.5);
    canvas.drawRRect(
      box,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_Ring old) => old.color != color || old.radius != radius;
}

/// A short hint under the mouse.
class Tip extends StatefulWidget {
  const Tip(this.text, {super.key, required this.child});
  final String text;
  final Widget child;

  @override
  State<Tip> createState() => _TipState();
}

class _TipState extends State<Tip> {
  final _portal = OverlayPortalController();
  int _visit = 0;

  void _enter(_) {
    final visit = ++_visit;
    Future.delayed(const Duration(milliseconds: 600), () {
      if (mounted && visit == _visit) _portal.show();
    });
  }

  void _leave(_) {
    _visit++;
    if (_portal.isShowing) _portal.hide();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: _enter,
    onExit: _leave,
    child: Listener(
      onPointerDown: _leave,
      child: OverlayPortal(
        controller: _portal,
        overlayChildBuilder: (_) {
          final box = context.findRenderObject() as RenderBox?;
          if (box == null || !box.hasSize) return const SizedBox();
          final over = Overlay.of(context).context.findRenderObject()! as RenderBox;
          return CustomSingleChildLayout(
            delegate: _TipPlace(box.localToGlobal(Offset.zero, ancestor: over) & box.size),
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  color: Ink.ink,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Ink.fieldLine),
                ),
                child: Text(widget.text, style: Type.ui(size: 14, color: Ink.foam)),
              ),
            ),
          );
        },
        child: widget.child,
      ),
    ),
  );
}

class _TipPlace extends SingleChildLayoutDelegate {
  _TipPlace(this.over);
  final Rect over;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints c) => BoxConstraints(maxWidth: c.maxWidth.clamp(0, 520), maxHeight: 200);

  @override
  Offset getPositionForChild(Size size, Size child) {
    final x = (over.center.dx - child.width / 2).clamp(8.0, size.width - child.width - 8), below = over.bottom + 8;
    return Offset(x, below + child.height > size.height - 8 ? over.top - child.height - 8 : below);
  }

  @override
  bool shouldRelayout(_TipPlace old) => old.over != over;
}

/// The big red button, or the quiet version of it when there is nothing to press yet.
class MainButton extends StatelessWidget {
  const MainButton(this.text, {super.key, required this.onTap, this.height = 58});
  final String text;
  final VoidCallback? onTap;
  final double height;

  @override
  Widget build(BuildContext context) {
    final on = onTap != null;
    return Tap(
      onTap: onTap,
      color: on ? Ink.accent : Ink.idle,
      radius: 18,
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 8),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: height - 16),
        child: Center(
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: Type.ui(size: 18, weight: FontWeight.w700, color: on ? Ink.onAccent : Ink.onIdle, height: 1.25),
          ),
        ),
      ),
    );
  }
}

/// A few choices next to each other, one of which is on.
class Choices<T> extends StatelessWidget {
  const Choices(this.all, {super.key, required this.value, required this.onPick, this.padding = 18});
  final Map<T, String> all;
  final T value;
  final ValueChanged<T> onPick;

  /// The room on both sides of a text.
  final double padding;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(color: Ink.soft, borderRadius: BorderRadius.circular(16)),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final MapEntry(key: what, value: text) in all.entries)
          Tap(
            onTap: () => onPick(what),
            selected: what == value,
            color: what == value ? const Color(0xffffffff) : null,
            radius: 13,
            height: 44,
            center: true,
            padding: EdgeInsets.symmetric(horizontal: padding),
            child: Text(
              text,
              style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
            ),
          ),
      ],
    ),
  );
}

/// A box to tick: full, empty, or partly full.
class TickBox extends StatelessWidget {
  const TickBox({super.key, required this.on, this.partly = false, required this.onPaper});
  final bool on, partly, onPaper;

  @override
  Widget build(BuildContext context) => CustomPaint(size: const Size.square(26), painter: _TickPainter(on, partly, onPaper));
}

class _TickPainter extends CustomPainter {
  _TickPainter(this.on, this.partly, this.onPaper);
  final bool on, partly, onPaper;

  @override
  void paint(Canvas canvas, Size size) {
    final box = RRect.fromRectAndRadius((Offset.zero & size).deflate(1.25), const Radius.circular(8));
    if (on) canvas.drawRRect(box.inflate(1.25), Paint()..color = Ink.accent);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = onPaper ? Ink.dim : Ink.mist;
    if (!on) return canvas.drawRRect(box, line);
    line
      ..color = Ink.onAccent
      ..strokeWidth = 2.6;
    if (partly) return canvas.drawLine(const Offset(8, 13), const Offset(18, 13), line);
    canvas.drawPath(
      Path()
        ..moveTo(8.5, 13.5)
        ..lineTo(11.8, 16.5)
        ..lineTo(17.5, 9.8),
      line,
    );
  }

  @override
  bool shouldRepaint(_TickPainter old) => old.on != on || old.partly != partly || old.onPaper != onPaper;
}
