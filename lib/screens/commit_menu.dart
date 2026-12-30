import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/menu.dart';
import '../model/desk.dart';
import '../model/own.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'own.dart';
import 'shelf.dart';
import 'split.dart';
import 'tidy.dart';

/// What can be done with a commit besides the buttons next to its message. While something is under way, only what
/// changes nothing. [info] is there when the commit is open; otherwise it is read once it is needed.
class CommitDeeds {
  CommitDeeds(this.context, this.shell, {required this.id, required this.title, required this.parents, required this.mine, this.info, this.open});

  /// For a commit in the list.
  CommitDeeds.row(BuildContext context, Shell shell, CommitRow c) : this(context, shell, id: c.id, title: c.summary, parents: c.parents, mine: c.mine);

  final BuildContext context;
  final Shell shell;
  final String id, title;
  final int parents;

  /// The current branch contains it.
  final bool mine;
  final CommitInfo? info;

  /// The file to begin with when looking through all of them.
  final String? open;

  late final Desk desk = shell.desk!;
  late final Version? _now = desk.hereVersion;
  bool get _free => desk.busy == null;
  bool get _calm => _free && desk.hunt == null && !desk.merging;

  /// No server has it yet, so it can still be changed.
  bool get _own => _calm && desk.state.loose.contains(id);

  /// Nothing says what this one changed: what came before it stayed on the server.
  bool get _cut => info?.cut ?? (parents == 0 && desk.state.shallow);
  bool get _files => info?.files.isNotEmpty ?? !_cut;

  Future<void> _with(void Function(CommitInfo) act) async {
    final it = info ?? await desk.about(id);
    if (it != null && shell.desk == desk) act(it);
  }

  MenuEntry get browse => MenuEntry(
    'Browse files',
    note: 'All of them, as they were then',
    onTap: () => showShelf(context, shell, id, title, open: open),
  );

  List<MenuEntry> get split => [
    if (_own && _files)
      MenuEntry(
        'Split',
        note: 'Makes two commits out of it',
        onTap: () => _with((c) => c.files.isEmpty ? shell.say(const Message('This commit changes no files, so there is nothing to split')) : showSplit(context, shell, c)),
      ),
  ];

  List<MenuEntry> get tidy => [
    if (_own)
      MenuEntry(
        'Clean up',
        note: 'Reorder, squash, reword or drop commits',
        onTap: () => showTidy(context, shell, at: id),
      ),
  ];

  /// Without notes, the name has to say it all.
  List<MenuEntry> compare({bool named = false}) => [
    if (_now case final now?)
      MenuEntry(
        !named || id == now.id ? 'Compare' : 'Compare with ${desk.hereName}',
        note: id == now.id ? 'With another branch, a tag or a commit' : 'With where you are now',
        onTap: () {
          final it = Version.commit(id, title);
          id == now.id ? shell.compare?.call(null, now) : (mine ? shell.compare?.call(it, now) : shell.compare?.call(now, it));
        },
      ),
  ];

  List<MenuEntry> get tag => [
    if (_free)
      MenuEntry(
        'Tag it',
        note: 'Gives it a name, such as a version',
        onTap: () => shell.askTag(at: id, from: title),
      ),
  ];

  MenuEntry get copy => MenuEntry(
    'Copy hash',
    note: info?.short ?? id.substring(0, 7),
    onTap: () {
      Clipboard.setData(ClipboardData(text: id));
      shell.say(Message('Copied ${info?.short ?? id.substring(0, 7)}'));
    },
  );

  List<MenuEntry> get patch => [
    if (parents < 2 && _files)
      MenuEntry(
        'Save as a patch',
        note: 'A file to send to someone',
        onTap: () => shell.savePatch(desk, ids: [id], name: title),
      ),
  ];

  List<MenuEntry> get hunt => [
    if (_calm && _now != null && mine && id != _now.id)
      MenuEntry(
        'Find what broke since',
        note: 'Tries the commits in between',
        onTap: () => shell.askHunt(works: Version.commit(id, title), broken: _now),
      ),
  ];

  List<MenuEntry> get move => [
    if (_calm && desk.state.branch != null && desk.state.head != null && id != desk.state.head)
      MenuEntry('Move ${desk.hereName} here', note: 'The branch ends at this commit then', onTap: () => _with(shell.askMove)),
  ];

  List<MenuEntry> get own => ownEntries(shell, Spot.commit, commit: id);

  /// Under More, next to the buttons.
  List<MenuEntry> get rare => [browse, ...split, ...tidy, ...compare(), ...tag, copy, ...patch, ...hunt, ...move, ...own];

  /// Everything, for a click with the right button. [picking] has to do with other commits, too.
  List<MenuEntry> all(List<MenuEntry> picking) {
    final hunting = desk.hunt;
    return MenuEntry.groups([
      [
        if (_free && hunting != null && hunting.found == null) ...[
          MenuEntry('This one works', onTap: () => desk.markHunt(id, HuntMark.works)),
          MenuEntry('This one is broken', onTap: () => desk.markHunt(id, HuntMark.broken)),
        ],
        if (_calm && !mine && parents < 2 && !_cut) MenuEntry('Cherry-pick onto ${desk.hereName}', onTap: () => desk.cherryPick(id)),
        if (_calm && mine && parents > 0 && !_cut) MenuEntry('Revert', onTap: () => desk.revert(id, merge: parents > 1)),
        if (_calm && id == desk.state.head) MenuEntry('Amend', onTap: desk.startAmending) else if (_own) MenuEntry('Amend', onTap: () => desk.startAmending(id)),
        ...split,
        ...tidy,
      ],
      [
        if (_free && hunting == null)
          MenuEntry(
            'Branch from here',
            onTap: () => shell.askBranch(at: id, from: title),
          ),
        ...tag,
        ...move,
      ],
      [browse, ...compare(named: true), ...hunt],
      picking,
      [...patch, copy],
      own,
    ]);
  }
}

/// Something that can be done with all picked commits. Without [act], not now.
typedef Together = ({String name, bool solid, VoidCallback? act});

/// What can be done with several commits at once.
List<Together> together(Shell shell, Desk desk) {
  // newest first, like everywhere
  final all = desk.pickedRows, free = desk.busy == null && desk.hunt == null && !desk.merging;
  final copies = all.where((c) => !c.mine && c.parents < 2).toList(), back = all.where((c) => c.mine && c.parents > 0).toList();
  String some(List<CommitRow> which) => which.length == all.length ? '' : '${which.length} ';
  return [
    if (copies.isNotEmpty) (name: 'Cherry-pick ${some(copies)}onto ${desk.hereName}', solid: true, act: free ? () => desk.cherryPickAll([...copies.reversed]) : null),
    if (back.isNotEmpty) (name: 'Revert ${some(back)}'.trim(), solid: copies.isEmpty, act: free ? () => desk.revertAll(back) : null),
    if (all case [final newer, final older]) (name: 'Compare them', solid: false, act: () => shell.compare?.call(Version.commit(older.id, older.summary), Version.commit(newer.id, newer.summary))),
    if (all.any((c) => c.parents < 2))
      (
        name: 'Save as a patch',
        solid: false,
        act: () => shell.savePatch(
          desk,
          ids: [
            for (final c in all.reversed)
              if (c.parents < 2) c.id,
          ],
          name: all.last.summary,
        ),
      ),
    (
      name: 'Copy the hashes',
      solid: false,
      act: () {
        Clipboard.setData(ClipboardData(text: all.map((c) => c.id).join('\n')));
        shell.say(Message('Copied ${all.length} hashes'));
      },
    ),
    (name: 'Pick none', solid: false, act: () => desk.select(all.first.id)),
  ];
}

/// Opens the menu of a commit in the list, or of all picked ones when it is one of them.
void showCommitMenu(BuildContext context, Shell shell, CommitRow c, Offset at, {required void Function(Version older, Version newer) onBoth}) {
  final desk = shell.desk!, now = desk.selectedRow, other = now != null && desk.selected != c.id;
  if (desk.several && desk.isPicked(c.id)) {
    showPaperMenu(context, at: at, width: 300, brief: true, title: plural(desk.pickedRows.length, 'commit'), [
      for (final t in together(shell, desk))
        if (t.act case final act?) MenuEntry(t.name, onTap: act),
      MenuEntry('Leave this one out', starts: true, onTap: () => desk.togglePick(c.id)),
    ]);
    return;
  }
  final deeds = CommitDeeds.row(context, shell, c);
  showPaperMenu(
    context,
    at: at,
    width: 300,
    brief: true,
    title: c.summary,
    deeds.all([
      if (other && !desk.several)
        MenuEntry(
          'Compare with the selected one',
          onTap: () {
            final [older, newer] = [
              for (final r in desk.rowOf(c.id)! > now ? [c, desk.row(now)] : [desk.row(now), c]) Version.commit(r.id, r.summary),
            ];
            onBoth(older, newer);
          },
        ),
      if (other) MenuEntry('Pick this one, too', onTap: () => desk.togglePick(c.id)),
      if (other && !desk.several) MenuEntry('Pick everything up to here', onTap: () => desk.pickUpTo(c.id)),
    ]),
  );
}
