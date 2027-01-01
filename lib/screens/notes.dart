import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/code.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/tap.dart';
import '../model/notes.dart';
import '../model/shell.dart';
import 'commit_sheet.dart';

/// Lists what you wrote about lines, to copy all of it at once.
Future<void> showNotes(BuildContext context, Shell shell) => showPaper(context, label: 'Notes for Claude', width: 760, builder: (_) => _Notes(shell));

/// Your notes under the lines of a diff, and a way to write more. Says what the diff belongs to, unless that is your files.
LineNotes notesOn(Shell shell, DiffInfo diff, {String where = ''}) => LineNotes([
  for (final n in shell.notes)
    if (n.where == where)
      if (n.find(diff) case final at?) (line: n.old ? diff.lines[at].oldNo : diff.lines[at].newNo, old: n.old, outdated: false, child: _Under(shell, n)),
], onLines: (some) => shell.askNote(diff, some, where: where));

/// How many notes wait to be copied, above the changed files.
class NotesBar extends StatelessWidget {
  const NotesBar(this.shell, {super.key});
  final Shell shell;

  @override
  Widget build(BuildContext context) {
    final n = shell.notes.where((n) => !n.copied).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Row(
        spacing: 8,
        children: [
          Expanded(
            child: Tap(
              onTap: () => showNotes(context, shell),
              tip: 'What you wrote about lines',
              color: Ink.card,
              radius: 16,
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '${noteCount(n)} for Claude',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(size: 15, weight: FontWeight.w600),
                ),
              ),
            ),
          ),
          Tap(
            onTap: shell.copyNotes,
            label: 'Copy the notes',
            tip: 'Then paste them to Claude',
            color: Ink.card,
            radius: 16,
            height: 44,
            center: true,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text('Copy', style: Type.ui(size: 15, weight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}

/// A note under the line it is about.
class _Under extends StatelessWidget {
  const _Under(this.shell, this.note);
  final Shell shell;
  final Note note;

  @override
  Widget build(BuildContext context) {
    final waiting = shell.notes.where((n) => !n.copied).length;
    return Container(
      decoration: BoxDecoration(
        color: Ink.paper,
        border: Border.symmetric(horizontal: BorderSide(color: Ink.hairline, width: 1.5)),
      ),
      padding: const EdgeInsets.fromLTRB(40, 12, 40, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Your note${note.end > note.line ? ' on ${note.lines}' : ''}${note.copied ? ', copied' : ''}', style: Type.ui(size: 14, color: Ink.dim)),
          const SizedBox(height: 2),
          Text(note.text, style: Type.ui(color: Ink.ink)),
          Transform.translate(
            offset: const Offset(-12, 0),
            child: SelectionOff(
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ..._deeds(shell, note),
                  if (waiting > 0) QuietButton(waiting == 1 ? 'Copy for Claude' : 'Copy all $waiting for Claude', onTap: shell.copyNotes),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

List<Widget> _deeds(Shell shell, Note n) => [
  QuietButton('Change', onTap: () => shell.changeNote(n)),
  QuietButton('Remove', onTap: () => shell.removeNotes([n])),
];

class _Notes extends StatelessWidget {
  const _Notes(this.shell);
  final Shell shell;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: shell,
    builder: (context, _) {
      final all = shell.notes, waiting = all.where((n) => !n.copied).length;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 24, 28, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Notes for Claude', style: Type.display(28, color: Ink.ink)),
                const SizedBox(height: 8),
                Text(
                  all.isEmpty
                      ? 'Point at a line in Changes or in a commit, and click the plus at its left to write a note, or drag from there over several lines. Then copy all of them from here, and paste them to Claude.'
                      : waiting == 0
                      ? 'You copied these. They go away when you write the next one.'
                      : 'Copy them and paste them to Claude. Each says which lines it is about.',
                  style: Type.ui(color: Ink.dim),
                ),
                if (all.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      PaperButton(waiting == 0 ? 'Copy again' : 'Copy ${noteCount(waiting)}', solid: true, onTap: shell.copyNotes),
                      PaperButton('Remove all', onTap: () => shell.removeNotes(all)),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (all.isNotEmpty) ...[
            Container(height: 1.5, color: Ink.hairline),
            Flexible(
              child: ListView.builder(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(28, 6, 28, 14), itemCount: all.length, itemBuilder: (_, i) => _one(all[i])),
            ),
          ],
        ],
      );
    },
  );

  Widget _one(Note n) => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text([n.spot, if (n.where.isNotEmpty) 'in ${n.where}', if (n.copied) 'copied'].join(', '), style: Type.ui(size: 14, color: Ink.dim)),
        if (n.quoted(most: 4) case final code when code.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            code.join('\n'),
            softWrap: false,
            overflow: TextOverflow.fade,
            style: Type.mono(14, height: 1.5).copyWith(color: Ink.dim),
          ),
        ],
        const SizedBox(height: 4),
        Text(n.text, style: Type.ui(color: Ink.ink)),
        Transform.translate(
          offset: const Offset(-12, 0),
          child: Wrap(children: _deeds(shell, n)),
        ),
      ],
    ),
  );
}

/// What to call a commit in a note.
String commitPlace(CommitInfo c) => 'commit ${c.id.substring(0, 7)} ("${c.title}")';
