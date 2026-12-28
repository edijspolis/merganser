import 'dart:math';

import 'package:flutter/widgets.dart';

import '../engine/api/library.dart';
import '../engine/api/types.dart';
import '../look/ink.dart';

/// Lines you wrote into a merged file, in the place of others.
class Stretch {
  Stretch(String path, this.part, this.from, this.to, this.lines) : shown = colourLines(path: path, lines: lines, open: true);

  /// The part of the file, and which of its lines are replaced. A decision is always replaced as a whole.
  final int part, from, to;

  /// As they go into the file.
  final List<String> lines;

  /// As they are drawn.
  final List<DiffLine> shown;
}

/// A piece of a merged file that is open for writing.
class Writing {
  Writing(this.file, this.part, this.from, this.to, this.plain, {this.spot, required List<String> lines, int caret = 0})
    : text = CodeText(file.path, lines.join('\n')),
      start = lines.join('\n'),
      indent = _indentOf(plain) {
    // at the end of the line that was clicked
    var at = 0;
    for (var i = 0; i < min(caret, lines.length); i++) {
      at += lines[i].length + 1;
    }
    if (caret < lines.length) at += lines[caret].length;
    text.selection = TextSelection.collapsed(offset: min(at, start.length));
  }
  final ClashFileInfo file;
  final int part, from, to;

  /// The number of the decision within its file, if it is one.
  final int? spot;
  final List<PlainPart> plain;
  final CodeText text;
  final String start;

  /// What the Tab key puts in.
  final String indent;

  bool isFor(ClashFileInfo f) => f.path == file.path && f.stamp == file.stamp;
  List<String> get lines => split(text.text);

  /// No text is no line at all.
  static List<String> split(String text) => text.isEmpty ? const [] : text.split('\n');

  static String _indentOf(List<PlainPart> parts) {
    int? least;
    for (final p in parts) {
      for (final l in p.text.followedBy(p.ours).followedBy(p.theirs)) {
        if (l.startsWith('\t')) return '\t';
        final n = l.length - l.trimLeft().length;
        if (n > 1 && n < l.length) least = min(least ?? n, n);
      }
    }
    return ' ' * (least ?? 4).clamp(2, 4);
  }

  /// What you wrote into a part without a decision, without the lines at both ends that are as they were.
  Stretch? stretch() {
    final was = plain[part].text, now = [...lines];
    var a = from, b = to;
    while (a < b && now.isNotEmpty && now.first == was[a]) {
      now.removeAt(0);
      a++;
    }
    while (a < b && now.isNotEmpty && now.last == was[b - 1]) {
      now.removeLast();
      b--;
    }
    return a == b && now.isEmpty ? null : Stretch(file.path, part, a, b, now);
  }

  /// Moves the selected lines in or out, or puts an indent in at the cursor.
  void shift({required bool out}) {
    final v = text.value, all = v.text, sel = v.selection;
    if (!sel.isValid) return;
    if (!out && !sel.textInside(all).contains('\n')) {
      text.value = TextEditingValue(
        text: all.replaceRange(sel.start, sel.end, indent),
        selection: TextSelection.collapsed(offset: sel.start + indent.length),
      );
      return;
    }
    final first = sel.start == 0 ? 0 : all.lastIndexOf('\n', sel.start - 1) + 1;
    final was = all.substring(first, sel.end).split('\n');
    String move(String l) => out ? (l.startsWith(indent) ? l.substring(indent.length) : l.trimLeft()) : (l.isEmpty ? l : '$indent$l');
    final moved = [for (final l in was) move(l)], head = moved.first.length - was.first.length;
    final more = moved.join().length - was.join().length;
    text.value = TextEditingValue(
      text: all.replaceRange(first, sel.end, moved.join('\n')),
      selection: TextSelection(baseOffset: max(first, sel.start + head), extentOffset: max(first, sel.end + more)),
    );
  }
}

/// Text in the colours of the file it is for, while you write it.
class CodeText extends TextEditingController {
  CodeText(this.path, String text) : super(text: text);
  final String path;

  (String, bool, TextStyle?)? _for;
  TextSpan? _span;

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    final now = (text, Ink.dark, style);
    if (_span case final span? when now == _for) return span;
    _for = now;
    final parts = <TextSpan>[], plain = style ?? const TextStyle(), size = plain.fontSize ?? 16;
    void add(String text, Color color) {
      // The font has no tabs. A space four times as large stands in, and is as long as the tab for the cursor.
      for (final (i, bit) in text.split('\t').indexed) {
        if (i > 0) {
          parts.add(
            TextSpan(
              text: ' ',
              style: TextStyle(fontSize: size * 4),
            ),
          );
        }
        if (bit.isNotEmpty) {
          parts.add(
            TextSpan(
              text: bit,
              style: TextStyle(color: color),
            ),
          );
        }
      }
    }

    final colors = Ink.code;
    for (final (i, line) in colourLines(path: path, lines: text.split('\n'), open: false).indexed) {
      if (i > 0) parts.add(const TextSpan(text: '\n'));
      var at = 0;
      for (final s in line.spans) {
        final end = min(at + (s >> 3), line.text.length);
        add(line.text.substring(at, end), colors[s & 7]);
        at = end;
      }
      add(line.text.substring(at), colors[0]);
    }
    return _span = TextSpan(style: plain, children: parts);
  }
}
