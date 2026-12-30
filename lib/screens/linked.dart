import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide Ink;

import '../look/ink.dart';
import '../model/forge.dart';

/// A part of a text, and the page it leads to, if it does.
typedef Linked = ({String text, String? url});

final _links = RegExp(
  r'(https?://[^\s<>"]+)'
  // `#12` and `mara/tidewatch#12`, but nothing in the middle of a word, such as a colour or a place in an address
  r'|(?<![\p{L}\p{N}_/#&.-])((?:[\w.-]+/)+[\w.-]+)?([#!])(\d{1,9})(?![\p{L}\p{N}_])',
  unicode: true,
);

/// Finds the web addresses in a text, and what stands for an issue or a pull request of [home].
List<Linked> findLinks(String text, Project? home) {
  final all = <Linked>[];
  var at = 0;
  for (final m in _links.allMatches(text)) {
    var shown = m[0]!;
    String? url;
    if (m[1] != null) {
      shown = _trimmed(shown);
      url = isWebLink(shown) ? shown : null;
    } else if (home != null) {
      final project = '${home.server}/${m[2] ?? home.path}', n = m[4];
      url = switch ((home.kind, m[3])) {
        // it knows by itself which numbers are pull requests
        (ForgeKind.gitHub, '#') => '$project/issues/$n',
        (ForgeKind.gitLab, '#') => '$project/-/issues/$n',
        (ForgeKind.gitLab, '!') => '$project/-/merge_requests/$n',
        _ => null,
      };
    }
    if (url == null) continue;
    if (m.start > at) all.add((text: text.substring(at, m.start), url: null));
    all.add((text: shown, url: url));
    at = m.start + shown.length;
  }
  if (at < text.length) all.add((text: text.substring(at), url: null));
  return all;
}

/// An address without what belongs to the sentence around it.
String _trimmed(String url) {
  while (true) {
    final last = url[url.length - 1];
    final open = switch (last) {
      ')' => '(',
      ']' => '[',
      '}' => '{',
      _ => null,
    };
    // a bracket belongs to the address when it was opened there
    if (open != null ? open.allMatches(url).length >= last.allMatches(url).length : !'.,;:!?\'*`'.contains(last)) return url;
    url = url.substring(0, url.length - 1);
  }
}

/// A text whose links can be clicked.
class LinkedText extends StatefulWidget {
  const LinkedText(this.text, {super.key, required this.home, required this.onOpen, required this.style, this.maxLines, this.overflow});
  final String text;

  /// Whose issues the numbers in the text are.
  final Project? home;
  final ValueChanged<String> onOpen;
  final TextStyle style;
  final int? maxLines;
  final TextOverflow? overflow;

  @override
  State<LinkedText> createState() => _LinkedTextState();
}

class _LinkedTextState extends State<LinkedText> {
  final _taps = <TapGestureRecognizer>[];
  late List<Linked> _parts;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(LinkedText old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text || old.home?.web != widget.home?.web) _read();
  }

  void _read() {
    _forget();
    _parts = findLinks(widget.text, widget.home);
    for (final p in _parts) {
      if (p.url case final url?) _taps.add(TapGestureRecognizer()..onTap = () => widget.onOpen(url));
    }
  }

  void _forget() {
    for (final t in _taps) {
      t.dispose();
    }
    _taps.clear();
  }

  @override
  void dispose() {
    _forget();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    var n = 0;
    return Text.rich(
      TextSpan(
        children: [
          for (final p in _parts)
            p.url == null
                ? TextSpan(text: p.text)
                : TextSpan(
                    text: p.text,
                    recognizer: _taps[n++],
                    mouseCursor: SystemMouseCursors.click,
                    style: TextStyle(color: Ink.plus, decoration: TextDecoration.underline, decorationColor: Ink.plus.withValues(alpha: .4)),
                  ),
        ],
      ),
      maxLines: widget.maxLines,
      overflow: widget.overflow,
      style: widget.style,
    );
  }
}
