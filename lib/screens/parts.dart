import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';

/// How a submodule is, in a few words.
String partNote(PartInfo p) => [
  if (p.at == null)
    'not downloaded'
  else if (p.at == p.wanted)
    'up to date'
  else if (!p.known)
    'a newer commit belongs here'
  else ...[
    if (p.behind > 0) '${plural(p.behind, 'commit')} behind what belongs here',
    if (p.ahead > 0) '${plural(p.ahead, 'commit')} ahead of what belongs here',
  ],
  if (p.changed) 'changed files',
  if (p.branch != null) 'on ${p.branch}',
  if (p.loose > 0) '${plural(p.loose, 'commit')} on no branch',
].join(', ');

/// Opens a submodule as a repository of its own.
void openPart(Shell shell, String path) => unawaited(shell.open('${shell.desk!.path}/$path'));

/// Shows the repositories inside this one.
Future<void> showParts(BuildContext context, Shell shell) => showPaper(context, label: 'Submodules', width: 720, builder: (_) => _Parts(shell));

class _Parts extends StatelessWidget {
  const _Parts(this.shell);
  final Shell shell;

  void _close(BuildContext context, VoidCallback then) {
    Navigator.of(context).pop();
    then();
  }

  void _menu(BuildContext dialog, BuildContext context, Desk desk, PartInfo p, {Offset? at}) => showPaperMenu(context, at: at, [
    if (p.at != null) MenuEntry('Open ${baseName(p.path)}', note: 'As a repository of its own', onTap: () => _close(dialog, () => openPart(shell, p.path))),
    if (p.at == null)
      MenuEntry('Download it', note: 'From ${p.url}', onTap: () => _close(dialog, () => desk.updateParts([p])))
    else if (p.at != p.wanted)
      MenuEntry('Move it to the commit that belongs here', note: p.ahead > 0 ? 'Your commits in it stay on a branch' : '', onTap: () => _close(dialog, () => desk.updateParts([p]))),
    if (desk.busy == null && !desk.merging) MenuEntry('Remove it', note: 'From the next commit on', onTap: () => _close(dialog, () => shell.askRemovePart(p))),
    if (p.url.isNotEmpty)
      MenuEntry(
        'Copy the address',
        onTap: () => _close(dialog, () {
          Clipboard.setData(ClipboardData(text: p.url));
          shell.say(const Message('Copied the address'));
        }),
      ),
  ]);

  @override
  Widget build(BuildContext dialog) => ListenableBuilder(
    listenable: shell,
    builder: (context, _) {
      final desk = shell.desk;
      if (desk == null) return const SizedBox();
      final all = desk.parts, missing = all.where((p) => p.at == null).toList(), old = all.where((p) => p.at != null && p.at != p.wanted).toList(), able = desk.busy == null;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 24, 28, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Submodules', style: Type.display(28, color: Ink.ink)),
                const SizedBox(height: 6),
                Text('Other repositories inside this one. Each commit here says which of their commits belongs to it.', style: Type.ui(color: Ink.dim)),
              ],
            ),
          ),
          if (all.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 0, 28, 24),
              child: desk.partsRead ? Text('There are none here.', style: Type.ui(color: Ink.dim)) : const Reading('Looking into them'),
            )
          else
            Flexible(
              child: ListView.builder(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(8, 0, 8, 10), itemCount: all.length, itemBuilder: (_, i) => _line(dialog, desk, all[i])),
            ),
          Container(height: 1.5, color: Ink.hairline),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (old.isNotEmpty)
                  PaperButton('Update ${old.length == 1 ? baseName(old.single.path) : 'all ${old.length}'}', solid: true, onTap: able ? () => _close(dialog, () => desk.updateParts(old)) : null),
                if (missing.isNotEmpty)
                  PaperButton(
                    'Download ${missing.length == 1 ? baseName(missing.single.path) : 'all ${missing.length}'}',
                    solid: old.isEmpty,
                    onTap: able ? () => _close(dialog, () => desk.updateParts(missing)) : null,
                  ),
                PaperButton('Add one', onTap: able && !desk.merging ? () => _close(dialog, shell.askAddPart) : null),
                PaperButton('Close', onTap: () => Navigator.of(dialog).pop()),
              ],
            ),
          ),
        ],
      );
    },
  );

  Widget _line(BuildContext dialog, Desk desk, PartInfo p) {
    final note = partNote(p);
    Widget small(String text, TextStyle style) => Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
    return Builder(
      builder: (context) => Tap(
        onTap: () => _menu(dialog, context, desk, p),
        onRightTap: (at) => _menu(dialog, context, desk, p, at: at),
        label: [p.path, note, p.url].join(', '),
        hover: Ink.soft,
        radius: 16,
        inset: true,
        padding: const EdgeInsets.fromLTRB(20, 11, 22, 11),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  small(p.path, Type.ui(size: 17, weight: FontWeight.w600, color: Ink.ink)),
                  const SizedBox(height: 2),
                  small(p.url.isEmpty ? 'no address' : p.url, Type.mono(13, height: 1.5, color: Ink.dim)),
                  const SizedBox(height: 2),
                  small(note, Type.ui(size: 14, color: p.at == null || p.at != p.wanted ? Ink.ink : Ink.dim)),
                ],
              ),
            ),
            const SizedBox(width: 16),
            MarkIcon(Mark.chevron, size: 14, color: Ink.dim),
          ],
        ),
      ),
    );
  }
}

/// Offers to bring submodules to the commits that belong here, after a switch or a pull.
class PartsBar extends StatelessWidget {
  const PartsBar({super.key, required this.shell, required this.desk});
  final Shell shell;
  final Desk desk;

  @override
  Widget build(BuildContext context) {
    final due = desk.partsDue, missing = due.where((p) => p.at == null).length, one = due.length == 1, what = one ? baseName(due.single.path) : '${due.length} submodules';
    return OfferBar(missing == due.length ? '$what ${one ? 'isn\'t' : 'aren\'t'} downloaded' : '$what ${one ? 'isn\'t' : 'aren\'t'} at the commit that belongs here', [
      (missing == due.length ? 'Download' : 'Update', desk.busy == null ? () => desk.updateParts(due) : null),
      ('Look', () => showParts(context, shell)),
      ('Not now', desk.leaveParts),
    ]);
  }
}

/// Something about this commit that isn't as it should be, over the river, with what can be done about it.
class OfferBar extends StatelessWidget {
  const OfferBar(this.text, this.ways, {super.key});
  final String text;
  final List<(String, VoidCallback?)> ways;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.fromLTRB(20, 6, 20, 6),
    padding: const EdgeInsets.fromLTRB(18, 10, 10, 10),
    decoration: BoxDecoration(
      color: Ink.card,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: Ink.fieldLine, width: 1.5),
    ),
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 16,
      runSpacing: 8,
      children: [
        Text(text, style: Type.ui(size: 15, weight: FontWeight.w600)),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (word, onTap) in ways)
              Tap(
                onTap: onTap,
                color: Ink.tile,
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                center: true,
                child: Text(
                  word,
                  style: Type.ui(size: 15, weight: FontWeight.w600, color: onTap == null ? Ink.haze : Ink.foam),
                ),
              ),
          ],
        ),
      ],
    ),
  );
}

/// What is said in place of lines. For a submodule, that is also what it gained and lost.
class DiffNote extends StatelessWidget {
  const DiffNote(this.diff, {super.key});
  final DiffInfo diff;

  @override
  Widget build(BuildContext context) {
    final part = diff.moved, dim = Type.ui(color: Ink.dim);
    if (part == null || (part.came.isEmpty && part.left.isEmpty)) return Text(diff.note!, style: dim);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(diff.note!, style: dim),
        if (part.came.isNotEmpty) ..._list('${plural(part.came.length, 'commit')} came in', part.came),
        if (part.left.isNotEmpty) ..._list('${plural(part.left.length, 'commit')} went away', part.left),
        if (part.more > 0)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text('and ${grouped(part.more)} more', style: dim),
          ),
      ],
    );
  }

  List<Widget> _list(String title, List<PartCommit> all) => [
    Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 4),
      child: Text(
        title,
        style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
      ),
    ),
    for (final c in all)
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Wrap(
          spacing: 12,
          children: [
            Text(c.id.substring(0, 7), style: Type.mono(14, height: 1.6, color: Ink.dim)),
            Text(c.title, style: Type.ui(color: Ink.ink)),
            Text('${c.author}, ${ago(c.time)}', style: Type.ui(size: 14, height: 1.6, color: Ink.dim)),
          ],
        ),
      ),
  ];
}
