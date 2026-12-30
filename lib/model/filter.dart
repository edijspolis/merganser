import '../engine/api/types.dart';

/// What the filter of the history looks for, as you type it: words, and parts such as `author:mara`, `since:2026-12-01`,
/// `until:yesterday` and `file:src/alerts`. Quotes keep words together.
class CommitFilter {
  const CommitFilter({this.words = const [], this.author = '', this.since = '', this.until = '', this.file = ''});

  factory CommitFilter.parse(String text) {
    final words = <String>[], parts = <String, List<String>>{};
    for (final m in _pieces.allMatches(text)) {
      final value = m[2] ?? m[3] ?? m[4] ?? m[5] ?? '';
      if (value.trim().isEmpty) continue;
      m[1] == null ? words.add(value) : (parts[_same[m[1]!.toLowerCase()] ?? m[1]!.toLowerCase()] ??= []).add(value.trim());
    }
    String of(String name) => (parts[name] ?? const []).join(' ');
    // there is one day to begin and one to end with, so the last one counts
    return CommitFilter(words: words, author: of('author'), since: parts['since']?.last ?? '', until: parts['until']?.last ?? '', file: of('file'));
  }

  static final _pieces = RegExp(r'\b(author|since|after|until|before|file):(?:"([^"]*)"?|(\S*))|"([^"]*)"?|(\S+)', caseSensitive: false);
  static const _same = {'after': 'since', 'before': 'until'};
  static final _part = RegExp('^(author|since|after|until|before|file):|^"', caseSensitive: false);

  final List<String> words;
  final String author, since, until, file;

  bool get onlyWords => author.isEmpty && since.isEmpty && until.isEmpty && file.isEmpty;
  bool get isEmpty => words.isEmpty && onlyWords;

  /// One of the days can't be read, or isn't written to its end yet.
  bool get unclear => since.isNotEmpty && daysOf(since) == null || until.isNotEmpty && daysOf(until) == null;

  /// The words as you would type them.
  String get message => words.map((w) => _quoted(w, _part.hasMatch(w))).join(' ');

  /// All of it as you would type it.
  String get text => [
    if (words.isNotEmpty) message,
    for (final (name, value) in [('author', author), ('since', since), ('until', until), ('file', file)])
      if (value.trim().isNotEmpty) '$name:${_quoted(value.trim())}',
  ].join(' ');

  static String _quoted(String s, [bool always = false]) => always || s.contains(RegExp(r'\s')) ? '"${s.replaceAll('"', '')}"' : s.replaceAll('"', '');

  Sought get sought => Sought(words: words, author: author, since: _seconds(daysOf(since)?.$1), until: _seconds(daysOf(until)?.$2), file: file);

  static int? _seconds(DateTime? t) => t == null ? null : t.millisecondsSinceEpoch ~/ 1000;

  /// The first day of `2026`, `2026-12`, `2026-12-31`, `today`, `yesterday` or `7d`, `2w`, `3m`, `1y` ago, and the day
  /// after its last. Nothing when it is none of these.
  static (DateTime, DateTime)? daysOf(String text, {DateTime? now}) {
    now ??= DateTime.now();
    final s = text.trim().toLowerCase();
    (DateTime, DateTime) day(int y, int m, int d) => (DateTime(y, m, d), DateTime(y, m, d + 1));
    if (s == 'today') return day(now.year, now.month, now.day);
    if (s == 'yesterday') return day(now.year, now.month, now.day - 1);
    if (RegExp(r'^(\d{1,4})([dwmy])$').firstMatch(s) case final m?) {
      final n = int.parse(m[1]!);
      return switch (m[2]) {
        'd' => day(now.year, now.month, now.day - n),
        'w' => day(now.year, now.month, now.day - 7 * n),
        'm' => day(now.year, now.month - n, now.day),
        _ => day(now.year - n, now.month, now.day),
      };
    }
    final m = RegExp(r'^(\d{4})(?:-(\d{1,2})(?:-(\d{1,2}))?)?$').firstMatch(s);
    if (m == null) return null;
    final y = int.parse(m[1]!), month = int.tryParse(m[2] ?? ''), d = int.tryParse(m[3] ?? '');
    if (month == null) return (DateTime(y), DateTime(y + 1));
    if (month < 1 || month > 12) return null;
    if (d == null) return (DateTime(y, month), DateTime(y, month + 1));
    // the 31st of June would be a day in July
    return d < 1 || DateTime(y, month, d).month != month ? null : day(y, month, d);
  }
}
