/// How the app says things.
library;

import '../engine/api/types.dart';

String plural(int n, String word) {
  if (n == 1) return '1 $word';
  final many = word.endsWith('ch') || word.endsWith('sh') ? '${word}es' : (word.endsWith('ry') ? '${word.substring(0, word.length - 1)}ies' : '${word}s');
  return '${grouped(n)} $many';
}

/// "one", "one and two", "one, two and three".
String listed(List<String> all) => all.length < 2 ? all.join() : '${all.take(all.length - 1).join(', ')} and ${all.last}';

/// How often something is there.
String times(int n) => n == 1 ? 'once' : (n == 2 ? 'twice' : '${grouped(n)} times');

/// The size of a file.
String weight(int bytes) => bytes < 1024 ? '$bytes bytes' : (bytes < 1048576 ? '${(bytes / 1024).ceil()} KB' : '${(bytes / 1048576).toStringAsFixed(1)} MB');

/// 92058 → 92,058
String grouped(int n) => '$n'.replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]},');

String baseName(String path) => path.substring(path.lastIndexOf(RegExp(r'[/\\]')) + 1);

/// What to call a request to Claude Code: by its first line.
String turnName(TurnInfo t) {
  final line = t.text.trim().split('\n').first.trim();
  return line.isEmpty ? 'A request' : line;
}

String folderName(String path) {
  final at = path.lastIndexOf(RegExp(r'[/\\]'));
  return at < 0 ? '' : path.substring(0, at);
}

const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

/// "12 min ago", "yesterday", "3 March 2024". Takes seconds, as git keeps them.
String ago(int seconds, {DateTime? now}) {
  now ??= DateTime.now();
  final then = DateTime.fromMillisecondsSinceEpoch(seconds * 1000), gone = now.difference(then);
  if (gone.inSeconds < 50) return 'just now';
  if (gone.inMinutes < 60) return '${gone.inMinutes < 1 ? 1 : gone.inMinutes} min ago';
  final days = DateTime.utc(now.year, now.month, now.day).difference(DateTime.utc(then.year, then.month, then.day)).inDays;
  if (days == 0 || gone.inHours < 6) return gone.inHours == 1 ? '1 hour ago' : '${gone.inHours} hours ago';
  if (days == 1) return 'yesterday';
  if (days < 7) return '$days days ago';
  if (days < 14) return 'last week';
  if (days < 60) return '${days ~/ 7} weeks ago';
  final date = '${then.day} ${_months[then.month - 1]}';
  return then.year == now.year ? date : '$date ${then.year}';
}

/// The one or two letters on a person's disc.
String initials(String name, {bool you = false}) {
  if (you) return 'Me';
  final words = name.split(RegExp(r'[\s._-]+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return '?';
  String letter(String w) => String.fromCharCode(w.runes.first);
  if (words.length == 1) return letter(words[0]).toUpperCase() + (words[0].runes.length > 1 ? String.fromCharCode(words[0].runes.elementAt(1)).toLowerCase() : '');
  return (letter(words.first) + letter(words.last)).toUpperCase();
}

/// `*.psd` for a file of that kind.
String? endingOf(String path) {
  final name = baseName(path), dot = name.lastIndexOf('.');
  return dot < 1 || dot == name.length - 1 ? null : '*${name.substring(dot)}';
}

/// What could be better about the first line of a message, or nothing.
String? messageHint(String text) {
  final lines = text.trimLeft().split('\n'), first = lines.first.trimRight().runes.length;
  if (first > 72) return 'First line too long: $first of 72 letters';
  if (lines.length > 1 && lines[1].trim().isNotEmpty) return 'Better leave the second line empty';
  return first > 50 ? '$first of 72 letters in the first line' : null;
}

/// Adds people to the end of a commit message, the way GitHub and GitLab read it. Those in it already stay as they are.
String withPartners(String message, List<Person> people) {
  final text = message.trimRight(), low = text.toLowerCase();
  final lines = [
    for (final p in people)
      if (!low.contains('<${p.email.toLowerCase()}>')) 'Co-authored-by: ${p.name} <${p.email}>',
  ];
  if (lines.isEmpty) return message;
  // more such lines go right below, and anything else gets an empty line in between
  final parts = text.split(RegExp(r'\n\s*\n')), signed = parts.length > 1 && parts.last.split('\n').every(RegExp(r'^[A-Za-z][A-Za-z-]*: \S').hasMatch);
  return '$text${signed ? '\n' : '\n\n'}${lines.join('\n')}';
}
