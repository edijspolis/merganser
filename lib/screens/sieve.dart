import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/field.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/filter.dart';
import '../model/words.dart';
import 'commit_sheet.dart';

/// Puts a filter for the history together. It is written into the [field] as you go, and the history follows.
Future<void> showSieve(BuildContext context, Desk desk, TextEditingController field) => showPaper(context, label: 'Filter commits', width: 600, builder: (_) => _Sieve(desk, field));

class _Sieve extends StatefulWidget {
  const _Sieve(this.desk, this.field);
  final Desk desk;
  final TextEditingController field;

  @override
  State<_Sieve> createState() => _SieveState();
}

class _SieveState extends State<_Sieve> {
  late final CommitFilter _was = CommitFilter.parse(widget.field.text);
  late final _words = TextEditingController(text: _was.message), _author = TextEditingController(text: _was.author), _file = TextEditingController(text: _was.file);
  late final _since = TextEditingController(text: _was.since), _until = TextEditingController(text: _was.until);
  List<Person> _people = const [];

  /// How many people are offered at a time.
  static const _most = 5;

  Desk get desk => widget.desk;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void dispose() {
    for (final c in [_words, _author, _file, _since, _until]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _read() async {
    try {
      final all = await desk.session.people();
      if (mounted) setState(() => _people = all);
    } on Problem {
      // you can still type a name
    }
  }

  CommitFilter get _now => CommitFilter(words: CommitFilter.parse(_words.text).words, author: _author.text, since: _since.text.trim(), until: _until.text.trim(), file: _file.text);

  void _changed() {
    final text = _now.text;
    setState(() => widget.field.text = text);
    desk.search(text);
  }

  void _clear() {
    for (final c in [_words, _author, _file, _since, _until]) {
      c.clear();
    }
    _changed();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: desk,
    builder: (context, _) {
      final now = _now, typed = _author.text.trim().toLowerCase();
      final names = {'you', for (final p in _people) p.name};
      final shown = names.where((n) => n.toLowerCase().contains(typed)).take(_most).toList();
      final year = '${DateTime.now().year}';
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(28, 24, 28, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Which commits?', style: Type.display(28, color: Ink.ink)),
                  const SizedBox(height: 16),
                  _part('Words in the message', _words, 'fix alarm'),
                  _part('Author', _author, 'Name or email', first: true),
                  if (shown.isNotEmpty && !(shown.length == 1 && shown.first.toLowerCase() == typed))
                    _chips([for (final n in shown) (n == 'you' ? 'You' : n, n.toLowerCase() == typed, () => _author.text = n)]),
                  Row(
                    spacing: 12,
                    children: [
                      Expanded(child: _part('From', _since, '2026-12-01')),
                      Expanded(child: _part('Until', _until, '2026-12-31')),
                    ],
                  ),
                  _chips([
                    for (final (name, since) in [('Any time', ''), ('Today', 'today'), ('7 days', '7d'), ('30 days', '30d'), ('This year', year)])
                      (
                        name,
                        _since.text.trim() == since && _until.text.trim().isEmpty,
                        () {
                          _since.text = since;
                          _until.clear();
                        },
                      ),
                  ]),
                  _part('File or folder', _file, 'src/alerts or *.dart'),
                ],
              ),
            ),
          ),
          Container(height: 1.5, color: Ink.hairline),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 28, 14),
            child: Row(
              spacing: 8,
              children: [
                PaperButton('Done', solid: true, onTap: () => Navigator.of(context).pop()),
                if (!now.isEmpty) PaperButton('Clear', onTap: _clear),
                const SizedBox(width: 4),
                Expanded(child: _count(now)),
              ],
            ),
          ),
        ],
      );
    },
  );

  Widget _count(CommitFilter now) {
    if (now.unclear) return Text('Write a day like 2026-12-31, yesterday or 7d.', style: Type.ui(size: 15, color: Ink.minus));
    if (now.isEmpty) return Text('All commits are shown.', style: Type.ui(size: 15, color: Ink.dim));
    if (desk.searching) return const Reading('Looking');
    final n = desk.hits?.length;
    return Semantics(
      liveRegion: true,
      child: Text(n == null ? '' : (n == 0 ? 'No commit is like that.' : '${plural(n, 'commit')} found'), style: Type.ui(size: 15, color: Ink.dim)),
    );
  }

  Widget _part(String label, TextEditingController text, String hint, {bool first = false}) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: Type.ui(size: 15, weight: FontWeight.w600, color: Ink.ink),
        ),
        const SizedBox(height: 6),
        FieldFrame(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Center(
            child: Field(controller: text, label: label, hint: hint, autofocus: first, onChanged: (_) => _changed(), onSubmitted: (_) => Navigator.of(context).pop()),
          ),
        ),
      ],
    ),
  );

  Widget _chips(List<(String, bool, VoidCallback)> all) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final (text, on, pick) in all)
          Tap(
            onTap: () {
              pick();
              _changed();
            },
            selected: on,
            color: on ? Ink.chosen : Ink.soft,
            radius: 99,
            height: 34,
            center: true,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Text(
              text,
              style: Type.ui(size: 15, weight: FontWeight.w600, color: Ink.ink),
            ),
          ),
      ],
    ),
  );
}
