import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import 'ink.dart';

/// Width of a character of the code font, as a share of its size.
const codeWidth = .6;

/// A line of code in its colours. With [marks], the words that changed stand out.
TextSpan codeSpan(DiffLine line, TextStyle style, {bool marks = true}) {
  final colors = Ink.code;
  final text = line.text, marked = marks ? line.marks : const <int>[], behind = line.state == LineState.added ? Ink.addedWord : Ink.removedWord;
  final parts = <TextSpan>[];
  var at = 0, mark = 0;
  void add(int end, Color? color) {
    while (at < end) {
      while (mark < marked.length && marked[mark + 1] <= at) {
        mark += 2;
      }
      final on = mark < marked.length && marked[mark] <= at;
      final next = mark == marked.length ? end : min(end, on ? marked[mark + 1] : marked[mark]);
      parts.add(
        TextSpan(
          text: text.substring(at, next),
          style: TextStyle(color: color, backgroundColor: on ? behind : null),
        ),
      );
      at = next;
    }
  }

  for (final span in line.spans) {
    add(min(at + (span >> 3), text.length), colors[span & 7]);
  }
  add(text.length, null);
  return TextSpan(
    style: style.copyWith(color: colors[0]),
    children: parts,
  );
}

/// How far a block of code is moved sideways. All of its lines share one of these.
class Sideways extends ChangeNotifier {
  double _at = 0, _most = 0;
  double get at => _at;
  double get most => _most;

  /// Sets the room there is. Called while laying out, so it tells nobody.
  void room(double content, double view) {
    _most = max(0, content - view);
    _at = _at.clamp(0, _most);
  }

  void move(double by) => to(_at + by);

  void to(double x) {
    final next = x.clamp(0.0, _most);
    if (next == _at) return;
    _at = next;
    notifyListeners();
  }
}

/// Moves code sideways with a trackpad, a tilting wheel, or the wheel and Shift; and with the bar at the bottom.
class SidewaysArea extends StatelessWidget {
  const SidewaysArea({super.key, required this.sideways, this.on = true, required this.child});
  final Sideways sideways;

  /// Whether what is showing right now moves sideways.
  final bool on;
  final Widget child;

  void _signal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || !on || sideways.most <= 0) return;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final by = shift && e.scrollDelta.dx == 0 ? e.scrollDelta.dy : e.scrollDelta.dx;
    if (by == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (_) => sideways.move(by));
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerSignal: _signal,
    child: RawGestureDetector(
      gestures: {
        HorizontalDragGestureRecognizer: GestureRecognizerFactoryWithHandlers<HorizontalDragGestureRecognizer>(
          () => HorizontalDragGestureRecognizer(supportedDevices: {PointerDeviceKind.trackpad, PointerDeviceKind.touch}),
          (r) => r.onUpdate = (d) => sideways.move(-d.delta.dx),
        ),
      },
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          child,
          if (on) Positioned(left: 0, right: 0, bottom: 0, child: _SidewaysBar(sideways)),
        ],
      ),
    ),
  );
}

class _SidewaysBar extends StatelessWidget {
  const _SidewaysBar(this.sideways);
  final Sideways sideways;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, box) => ListenableBuilder(
      listenable: sideways,
      builder: (_, _) {
        if (sideways.most <= 0) return const SizedBox();
        final view = box.maxWidth, thumb = max(40.0, view * view / (view + sideways.most)), room = view - thumb;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragUpdate: (d) => sideways.move(d.delta.dx / room * sideways.most),
          child: SizedBox(
            height: 14,
            child: Align(
              alignment: Alignment(sideways.at / sideways.most * 2 - 1, 0),
              child: Container(
                width: thumb,
                height: 6,
                decoration: BoxDecoration(color: Ink.outline, borderRadius: BorderRadius.circular(3)),
              ),
            ),
          ),
        );
      },
    ),
  );
}

/// Moves its child, and only paints it anew when that happens.
class SidewaysLine extends SingleChildRenderObjectWidget {
  const SidewaysLine({super.key, required this.sideways, required super.child});
  final Sideways sideways;

  @override
  RenderBox createRenderObject(BuildContext context) => _RenderSideways(sideways);

  @override
  void updateRenderObject(BuildContext context, RenderBox renderObject) => (renderObject as _RenderSideways).sideways = sideways;
}

class _RenderSideways extends RenderProxyBox {
  _RenderSideways(this._sideways);
  Sideways _sideways;
  set sideways(Sideways value) {
    if (value == _sideways) return;
    if (attached) {
      _sideways.removeListener(markNeedsPaint);
      value.addListener(markNeedsPaint);
    }
    _sideways = value;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _sideways.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _sideways.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void performLayout() {
    child!.layout(BoxConstraints(minHeight: constraints.minHeight, maxHeight: constraints.maxHeight), parentUsesSize: true);
    size = constraints.constrain(Size(constraints.maxWidth, child!.size.height));
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) => transform.translateByDouble(-_sideways.at, 0, 0, 1);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) => result.addWithPaintOffset(
    offset: Offset(-_sideways.at, 0),
    position: position,
    hitTest: (r, p) => child!.hitTest(r, position: p),
  );

  @override
  void paint(PaintingContext context, Offset offset) {
    context.pushClipRect(needsCompositing, offset, Offset.zero & size, (context, offset) => context.paintChild(child!, offset.translate(-_sideways.at, 0)));
  }
}

/// A line of a diff the way History shows it: two numbers, a sign and the code.
class PlainDiffLine extends StatelessWidget {
  const PlainDiffLine(this.line, {super.key, required this.sideways, required this.digits});
  final DiffLine line;
  final Sideways sideways;

  /// Digits of the largest line number.
  final int digits;

  static const height = 27.0;
  static double numbers(int digits) => max(34, 10 + digits * 14 * codeWidth) * 2 + 6 + 20;

  @override
  Widget build(BuildContext context) {
    if (line.state == LineState.gap) return GapLine(line.text, height: height, indent: numbers(digits));
    final added = line.state == LineState.added, removed = line.state == LineState.removed;
    final style = Type.mono(14, height: height / 14), number = style.copyWith(color: Ink.number);
    final width = max(34.0, 10 + digits * 14 * codeWidth);
    return ColoredBox(
      color: added ? Ink.added : (removed ? Ink.removed : const Color(0x00000000)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SelectionOff(
            child: SizedBox(
              width: width,
              child: Text(line.oldNo == 0 ? '' : '${line.oldNo}', textAlign: TextAlign.right, style: number),
            ),
          ),
          SelectionOff(
            child: Padding(
              padding: const EdgeInsets.only(right: 10),
              child: SizedBox(
                width: width - 4,
                child: Text(line.newNo == 0 ? '' : '${line.newNo}', textAlign: TextAlign.right, style: number),
              ),
            ),
          ),
          SelectionOff(
            child: SizedBox(
              width: 20,
              child: Text(
                added ? '+' : (removed ? '-' : ''),
                style: Type.mono(14, height: height / 14, weight: FontWeight.w600, color: added ? Ink.plus : Ink.minus),
              ),
            ),
          ),
          Expanded(
            child: SidewaysLine(
              sideways: sideways,
              child: Text.rich(codeSpan(line, style), softWrap: false, maxLines: 1, textScaler: TextScaler.noScaling),
            ),
          ),
          // Copied along with the code, so that lines stay lines. At the end of the code itself it would be skipped,
          // because a selection that runs over a line ends where its last visible character does.
          SizedBox(width: 0, child: Text('\n', style: style, softWrap: false, maxLines: 1)),
        ],
      ),
    );
  }
}

/// Keeps line numbers and signs out of what gets copied.
class SelectionOff extends StatelessWidget {
  const SelectionOff({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => SelectionContainer.disabled(child: child);
}

/// Stands for the unchanged lines that aren't shown, and says what they belong to.
class GapLine extends StatelessWidget {
  const GapLine(this.inside, {super.key, required this.height, required this.indent});
  final String inside;
  final double height, indent;

  @override
  Widget build(BuildContext context) => SelectionOff(
    child: Container(
      color: Ink.blank,
      padding: EdgeInsets.only(left: indent, right: 12),
      alignment: Alignment.centerLeft,
      child: Text(
        inside.isEmpty ? '···' : inside,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Type.mono(13, color: Ink.dim, height: 1.2),
      ),
    ),
  );
}
