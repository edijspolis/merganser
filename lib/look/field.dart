import 'package:material_ui/material_ui.dart' hide Ink;

import 'ink.dart';
import 'tap.dart';

/// A text field without decoration of its own; whoever uses it draws the frame.
class Field extends StatelessWidget {
  const Field({
    super.key,
    required this.controller,
    required this.label,
    this.hint = '',
    this.style,
    this.hintColor,
    this.focus,
    this.onChanged,
    this.onSubmitted,
    this.autofocus = false,
    this.secret = false,
    this.lines = 1,
    this.least,
    this.padding = EdgeInsets.zero,
    this.enabled = true,
  });

  final TextEditingController controller;
  final String label, hint;
  final TextStyle? style;
  final Color? hintColor;
  final FocusNode? focus;
  final ValueChanged<String>? onChanged, onSubmitted;
  final bool autofocus, enabled;

  /// Shows dots in place of what you type.
  final bool secret;
  final int lines;

  /// With fewer than [lines], it starts with these and grows as you type.
  final int? least;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final paper = Ground.isPaper(context), plain = style ?? Type.ui();
    // without a colour of its own, a text field would take the theme's, which knows nothing of water
    final base = plain.copyWith(color: plain.color ?? (paper ? Ink.ink : Ink.foam));
    return Semantics(
      label: label,
      child: TextField(
        controller: controller,
        focusNode: focus,
        autofocus: autofocus,
        enabled: enabled,
        obscureText: secret,
        autocorrect: !secret,
        enableSuggestions: !secret,
        minLines: least ?? lines,
        maxLines: lines,
        style: base,
        cursorColor: paper ? Ink.plus : Ink.ringOnWater,
        cursorWidth: 2,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        decoration: InputDecoration(
          isCollapsed: true,
          contentPadding: padding,
          border: InputBorder.none,
          hintText: hint,
          hintMaxLines: least,
          hintStyle: base.copyWith(color: hintColor ?? (paper ? Ink.hint : Ink.haze)),
        ),
      ),
    );
  }
}

/// The dark, outlined frame of fields on water. It lights up while you type in it.
class FieldFrame extends StatefulWidget {
  const FieldFrame({super.key, required this.child, this.radius = 16, this.height, this.fill = Ink.field, this.padding = EdgeInsets.zero});
  final Widget child;
  final double radius;
  final double? height;
  final Color? fill;
  final EdgeInsets padding;

  @override
  State<FieldFrame> createState() => _FieldFrameState();
}

class _FieldFrameState extends State<FieldFrame> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final paper = Ground.isPaper(context);
    final line = _focused ? (paper ? Ink.ringOnPaper : Ink.ringOnWater) : (paper ? Ink.outline : Ink.fieldLine);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (v) => setState(() => _focused = v),
      child: Container(
        height: widget.height,
        padding: widget.padding,
        decoration: BoxDecoration(color: paper ? null : widget.fill, borderRadius: BorderRadius.circular(widget.radius)),
        // painted on top, so the thicker line of a focused field doesn't move the text
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(widget.radius),
          border: Border.all(color: line, width: _focused ? 2.5 : 1.5),
        ),
        child: widget.child,
      ),
    );
  }
}
