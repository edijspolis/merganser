import 'dart:math';

import '../engine/api/types.dart';
import 'words.dart';

/// Something you wrote about one or more lines of code, for Claude or whoever else is to change it.
class Note {
  const Note({required this.path, required this.line, int? end, this.old = false, required this.code, this.quote = '', required this.text, this.where = '', this.copied = false}) : end = end ?? line;

  /// Begins one about lines that follow each other in a diff. The numbers are those of now, unless all of them were removed.
  factory Note.on(String path, List<DiffLine> lines, {String where = ''}) {
    final now = lines.where((l) => l.state != LineState.removed).toList(), old = now.isEmpty, some = old ? lines : now;
    return Note(
      path: path,
      line: old ? some.first.oldNo : some.first.newNo,
      end: old ? some.last.oldNo : some.last.newNo,
      old: old,
      code: some.map((l) => l.text).join('\n'),
      quote: some.length == lines.length
          ? ''
          : [
              for (final l in lines)
                '${switch (l.state) {
                  LineState.added => '+',
                  LineState.removed => '-',
                  _ => ' ',
                }} ${l.text}',
            ].join('\n'),
      text: '',
      where: where,
    );
  }

  final String path;

  /// The numbers of the first and the last line, in the version before when they are removed ones.
  final int line, end;
  final bool old;

  /// What the lines say. They move while someone works on them, and this finds them again.
  final String code;

  /// The same with the removed lines in between, marked as in a diff. Empty when there are none.
  final String quote;

  final String text;

  /// What the line was seen in, such as a commit. Empty for your files as they are.
  final String where;

  /// You took it along already. It goes away when you write the next one.
  final bool copied;

  Note copy({String? text, bool? copied}) => Note(path: path, line: line, end: end, old: old, code: code, quote: quote, text: text ?? this.text, where: where, copied: copied ?? this.copied);

  /// Such as "lines 3 to 5".
  String get lines => '${old ? 'removed ' : ''}${line == end ? 'line $line' : 'lines $line to $end'}';

  String get spot => '$path, $lines';

  Map<String, Object> get json => {'path': path, 'line': line, 'end': end, 'old': old, 'code': code, 'quote': quote, 'text': text, 'where': where, 'copied': copied};

  static Note? read(Object? o) => switch (o) {
    {'path': final String path, 'line': final int line, 'code': final String code, 'text': final String text} => Note(
      path: path,
      line: line,
      end: o['end'] is int ? o['end'] as int : null,
      old: o['old'] == true,
      code: code,
      quote: o['quote'] is String ? o['quote'] as String : '',
      text: text,
      where: o['where'] is String ? o['where'] as String : '',
      copied: o['copied'] == true,
    ),
    _ => null,
  };

  /// The last of its lines in a diff: of those that say the same, the nearest. Nothing when they are gone, or only some are left.
  int? find(DiffInfo diff) {
    if (diff.path != path) return null;
    final wanted = code.split('\n');
    final side = [
      for (final (i, l) in diff.lines.indexed)
        if (l.state != LineState.gap && (l.state == LineState.removed) == old) i,
    ];
    int? best;
    var far = 0;
    for (var s = 0; s + wanted.length <= side.length; s++) {
      var n = 0;
      while (n < wanted.length && diff.lines[side[s + n]].text == wanted[n]) {
        n++;
      }
      if (n < wanted.length) continue;
      final first = diff.lines[side[s]], away = ((old ? first.oldNo : first.newNo) - line).abs();
      if (best == null || away < far) (best, far) = (side[s + n - 1], away);
    }
    return best;
  }

  /// What the lines say, as far to the left as they go. Of many, only the first.
  List<String> quoted({int most = 12}) {
    final all = (quote.isEmpty ? code : quote).split('\n');
    // the marks of a diff stay where they are
    final from = quote.isEmpty ? 0 : 2, full = all.where((l) => l.length > from && l.substring(from).trim().isNotEmpty);
    final edge = full.fold<int?>(null, (n, l) {
      final own = l.length - from - l.substring(from).trimLeft().length;
      return n == null || own < n ? own : n;
    });
    String cut(String l) {
      final it = (l.substring(0, min(from, l.length)) + l.substring(min(from + (edge ?? 0), l.length))).trimRight();
      return it.length > 200 ? '${it.substring(0, 200)}...' : it;
    }

    return [
      if (full.isNotEmpty) ...[for (final l in all.take(all.length == most + 1 ? most + 1 : most)) cut(l), if (all.length > most + 1) '(and ${all.length - most} more lines)'],
    ];
  }
}

/// The notes as one text that makes sense without the app.
String notesText(Iterable<Note> notes) {
  final places = <String, List<Note>>{};
  for (final n in notes) {
    (places[n.where] ??= []).add(n);
  }
  final out = StringBuffer('Here ${notes.length == 1 ? 'is a note' : 'are ${notes.length} notes'} on the code. Line numbers may have moved since, so go by the quoted lines.\n');
  // your own files first, which need no heading
  for (final where in [if (places.containsKey('')) '', ...places.keys.where((w) => w.isNotEmpty)]) {
    if (where.isNotEmpty) out.write('\nIn $where:\n');
    final some = places[where]!..sort((a, b) => a.path == b.path ? a.line - b.line : a.path.compareTo(b.path));
    for (final n in some) {
      out.write('\n${n.path}:${n.line}${n.end > n.line ? '-${n.end}' : ''}${n.old ? ' (${n.end > n.line ? 'removed lines, by their old numbers' : 'a removed line, by its old number'})' : ''}\n');
      for (final l in n.quoted()) {
        out.write(l.isEmpty ? '>\n' : '> $l\n');
      }
      out.write('${n.text.trim()}\n');
    }
  }
  return out.toString();
}

/// How many there are, such as "3 notes".
String noteCount(int n) => plural(n, 'note');
