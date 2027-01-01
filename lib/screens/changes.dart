import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/duck.dart';
import '../look/field.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/paper_tab.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/folders.dart';
import '../model/own.dart';
import '../model/settings.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'own.dart';
import 'commit_sheet.dart';
import 'files_list.dart';
import 'names.dart';
import 'notes.dart';
import 'partners.dart';
import 'parts.dart';
import 'patch.dart';
import 'file_sheet.dart';
import 'stashes.dart';
import 'turns.dart';

/// How large the headings on water are.
double titleSize(BuildContext context) => MediaQuery.sizeOf(context).height <= 820 ? 29 : 36;

/// In a low window, what isn't needed all the time makes room for the files.
bool isLow(BuildContext context) => MediaQuery.sizeOf(context).height <= 740;

/// From this many files on, the filter is there without being asked for.
const _manyFiles = 8;

/// The files you changed, and what to say about them.
class ChangesScreen extends StatefulWidget {
  const ChangesScreen({super.key, required this.shell, required this.desk, required this.filterFocus});
  final Shell shell;
  final Desk desk;
  final FocusNode filterFocus;

  @override
  State<ChangesScreen> createState() => _ChangesScreenState();
}

class _ChangesScreenState extends State<ChangesScreen> {
  double get _tall => shell.settings.rows == FileRows.roomy ? 68 : 38;
  bool get _inFolders => shell.settings.rows == FileRows.folders;
  late bool _wasInFolders = _inFolders;
  late double _wasTall = _tall;
  final _scroll = ScrollController(), _focus = FocusNode(), _list = GlobalKey();
  bool _focused = false;

  /// The open file was picked with the keyboard, which gets a ring around it.
  bool _byKeys = false;

  /// The folder you went to last, unless it was a file.
  String? _folder;

  Shell get shell => widget.shell;
  Desk get desk => widget.desk;

  /// What the list was made from, and the list. Making it takes a moment when there are very many files.
  (List<ChangeInfo>?, String, String, bool) _madeFrom = (null, '', '', false);
  List<ListLine> _lines = const [];
  List<ChangeInfo> _shown = const [];

  void _makeLines() {
    final from = (desk.changes, desk.fileFilter.text, desk.folds.join('\n'), _inFolders);
    if (from == _madeFrom) return;
    _madeFrom = from;
    _shown = desk.shownChanges;
    _lines = _inFolders ? folderLines([for (final c in _shown) c.file.path], desk.folds) : [for (var i = 0; i < _shown.length; i++) ListedFile(0, i)];
  }

  List<ChangeInfo> _filesIn(FolderHead h) => _shown.sublist(h.from, h.to);

  FolderHead? get _atFolder => _folder == null ? null : _lines.whereType<FolderHead>().where((h) => h.path == _folder).firstOrNull;

  /// Where you are in the list: at a folder, at the open file, or at the folded folder that it is in. While
  /// you pick [more], it is the other end of what is picked.
  int _at({bool more = false}) {
    if (_atFolder case final h?) return _lines.indexOf(h);
    final path = more ? desk.fileEdge : desk.openChange, file = _shown.indexWhere((c) => c.file.path == path);
    return file < 0
        ? -1
        : _lines.indexWhere(
            (l) => switch (l) {
              ListedFile(:final at) => at == file,
              FolderHead(:final folded, :final from, :final to) => folded && from <= file && file < to,
            },
          );
  }

  void _goToFolder(FolderHead h) {
    if (desk.severalFiles) desk.dropFilePicks();
    setState(() => _folder = h.path);
  }

  void _fold(FolderHead h, {bool byKeys = false}) {
    _byKeys = byKeys;
    _focus.requestFocus();
    _goToFolder(h);
    desk.fold([h.path], !h.folded);
  }

  @override
  void dispose() {
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Rows of another height leave the same file on top.
  void _keepTop() {
    final before = _wasTall, now = _wasTall = _tall;
    if (_wasInFolders != _inFolders) {
      // the lines are other ones, so what is open stays in sight
      _wasInFolders = _inFolders;
      _folder = null;
      if (_at() case final at when at >= 0) _reveal(at);
      return;
    }
    if (before == now || !_scroll.hasClients) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_list.currentContext?.findRenderObject() case final RenderSliver list when mounted && _scroll.hasClients) {
        final above = list.constraints.precedingScrollExtent, row = (_scroll.offset - above) / before;
        if (row > 0) _scroll.jumpTo((above + row * now).clamp(0.0, _scroll.position.maxScrollExtent));
      }
    });
  }

  /// Scrolls just far enough to show a file.
  void _reveal(int row) => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_list.currentContext?.findRenderObject() case final RenderSliver list when mounted && _scroll.hasClients) {
      // conflicts may be listed above
      final top = list.constraints.precedingScrollExtent + row * _tall, view = _scroll.position.viewportDimension;
      final to = top < _scroll.offset ? top : (top + _tall + 26 > _scroll.offset + view ? top + _tall + 26 - view : _scroll.offset);
      _scroll.jumpTo(to.clamp(0.0, _scroll.position.maxScrollExtent));
    }
  });

  /// Goes from the filter to the files it found.
  void _toList() {
    _byKeys = true;
    _folder = null;
    _focus.requestFocus();
    if (_at() case final at when at >= 0) _reveal(at);
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    _makeLines();
    final lines = _lines, keys = HardwareKeyboard.instance;
    if (e is KeyUpEvent || lines.isEmpty || keys.isAltPressed) return KeyEventResult.ignored;
    if (keys.isControlPressed || keys.isMetaPressed) {
      if (e.logicalKey != LogicalKeyboardKey.keyA) return KeyEventResult.ignored;
      _folder = null;
      desk.pickAllFiles();
      return KeyEventResult.handled;
    }
    final folder = _atFolder;
    if (e.logicalKey == LogicalKeyboardKey.space) {
      // holding it shouldn't flicker
      if (e is KeyDownEvent) desk.flipTicks(folder != null ? _filesIn(folder) : (desk.severalFiles ? desk.pickedFiles : [?desk.opened]));
      return KeyEventResult.handled;
    }
    final more = keys.isShiftPressed, at = _at(more: more), page = max(1, (_scroll.position.viewportDimension / _tall).floor() - 1);
    if (_inFolders && !more && (e.logicalKey == LogicalKeyboardKey.arrowLeft || e.logicalKey == LogicalKeyboardKey.arrowRight)) {
      final left = e.logicalKey == LogicalKeyboardKey.arrowLeft;
      if (folder != null && folder.folded != left) {
        _fold(folder, byKeys: true);
      } else if (left && at >= 0) {
        // out to the folder around it
        final out = lines.lastIndexWhere((l) => l is FolderHead && l.depth < lines[at].depth, at);
        if (out >= 0) {
          _byKeys = true;
          _goToFolder(lines[out] as FolderHead);
          _reveal(out);
        }
      }
      return KeyEventResult.handled;
    }
    final to = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowDown => at + 1,
      LogicalKeyboardKey.arrowUp => at - 1,
      LogicalKeyboardKey.pageDown => at + page,
      LogicalKeyboardKey.pageUp => at - page,
      LogicalKeyboardKey.home => 0,
      LogicalKeyboardKey.end => lines.length - 1,
      _ => null,
    };
    if (to == null) return KeyEventResult.ignored;
    _byKeys = true;
    var next = to.clamp(0, lines.length - 1);
    if (more) {
      // only files are picked, so this goes on past the folders
      final down = to > at;
      while (next >= 0 && next < lines.length && lines[next] is! ListedFile) {
        next += down ? 1 : -1;
      }
      if (next < 0 || next >= lines.length) return KeyEventResult.handled;
    }
    switch (lines[next]) {
      case final FolderHead h:
        _goToFolder(h);
      case ListedFile(at: final file):
        final path = _shown[file].file.path;
        if (_folder != null) setState(() => _folder = null);
        if (more) {
          desk.pickFilesTo(path);
        } else if (path != desk.openChange || desk.severalFiles) {
          desk.showChange(path);
        }
    }
    _reveal(next);
    return KeyEventResult.handled;
  }

  void _tap(String path) {
    _byKeys = false;
    _folder = null;
    _focus.requestFocus();
    final keys = HardwareKeyboard.instance;
    if (keys.isShiftPressed) return desk.pickFilesTo(path);
    if (keys.isControlPressed || keys.isMetaPressed) return desk.toggleFile(path);
    desk.showChange(path);
  }

  @override
  Widget build(BuildContext context) {
    _makeLines();
    _keepTop();
    final changes = desk.changes;
    if (changes == null) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Align(alignment: Alignment.topLeft, child: Reading('Looking for changed files')),
      );
    }
    if (changes.isEmpty && desk.clashes.isEmpty && desk.amending == null) return _Nothing(shell, desk);
    final shown = _shown, lines = _lines, filtered = shown.length < changes.length, picked = desk.pickedFiles;
    // the button is about what is picked, or else about all that can be seen
    final those = picked.isEmpty ? shown : picked, missing = those.any((c) => !desk.ticksOf(c).on), some = picked.isNotEmpty || filtered;
    final sums = _inFolders ? _TickSums(desk, shown) : null, keyed = _byKeys && _focused && FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    final atFolder = _atFolder;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
          child: Row(
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    picked.isNotEmpty
                        ? '${grouped(picked.length)} files picked'
                        : filtered
                        ? '${grouped(shown.length)} of ${plural(changes.length, 'file')}'
                        : '${plural(changes.length, 'file')} changed',
                    style: Type.display(titleSize(context)),
                  ),
                ),
              ),
              if (those.length > 1 || (some && those.isNotEmpty))
                Tap(
                  onTap: () => picked.isEmpty ? desk.tickAll(missing) : desk.flipTicks(picked),
                  radius: 12,
                  height: 36,
                  center: true,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text(
                    '${missing ? 'Tick' : 'Untick'} ${some ? grouped(those.length) : 'all'}',
                    style: Type.ui(size: 15, weight: FontWeight.w600, color: Ink.calm),
                  ),
                ),
              _More(shell, desk),
            ],
          ),
        ),
        if (changes.length >= _manyFiles || desk.filtering || desk.fileFilter.text.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
            child: _FileFilter(desk: desk, focus: widget.filterFocus, onDone: _toList),
          ),
        Expanded(
          child: Focus(
            focusNode: _focus,
            autofocus: true,
            onKeyEvent: _key,
            onFocusChange: (v) => setState(() => _focused = v),
            child: Semantics(
              container: true,
              explicitChildNodes: true,
              label: 'Changed files',
              child: CustomScrollView(
                controller: _scroll,
                slivers: [
                  if (TurnsBar.due(desk)) SliverToBoxAdapter(child: TurnsBar(shell, desk)),
                  if (shell.notes.any((n) => !n.copied)) SliverToBoxAdapter(child: NotesBar(shell)),
                  if (desk.clashes.isNotEmpty)
                    SliverToBoxAdapter(
                      child: _Clashes(shell: shell, desk: desk),
                    ),
                  if (shown.isEmpty && filtered)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        child: Text('No changed file has that in its name.', style: Type.ui(size: 17, color: Ink.calm)),
                      ),
                    ),
                  SliverFixedExtentList.builder(
                    key: _list,
                    itemExtent: _tall,
                    itemCount: lines.length,
                    // Tab goes on to the message, and the arrow keys walk through the files
                    itemBuilder: (_, i) => ExcludeFocus(
                      child: switch (lines[i]) {
                        final FolderHead h => _FolderRow(
                          shell: shell,
                          desk: desk,
                          head: h,
                          ticks: sums!.of(h),
                          ringed: keyed && h == atFolder,
                          files: () => _filesIn(h),
                          folders: () => [
                            for (final l in folderLines([for (final c in shown) c.file.path], const {}))
                              if (l is FolderHead) l.path,
                          ],
                          onTap: () => _fold(h),
                        ),
                        ListedFile(:final at, :final depth) => _FileRow(
                          shell: shell,
                          desk: desk,
                          change: shown[at],
                          depth: depth,
                          ringed: keyed && atFolder == null && shown[at].file.path == desk.fileEdge,
                          onTap: () => _tap(shown[at].file.path),
                        ),
                      },
                    ),
                  ),
                  const SliverPadding(padding: EdgeInsets.only(bottom: 30)),
                ],
              ),
            ),
          ),
        ),
        _Panel(shell, desk),
      ],
    );
  }
}

/// Finds changed files by their names as you type.
class _FileFilter extends StatelessWidget {
  const _FileFilter({required this.desk, required this.focus, required this.onDone});
  final Desk desk;
  final FocusNode focus;

  /// Enter and the down key go on to the files.
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => FieldFrame(
    height: 44,
    radius: 99,
    fill: null,
    padding: const EdgeInsets.only(left: 14, right: 4),
    child: Row(
      children: [
        const MarkIcon(Mark.search, width: 2, color: Ink.haze),
        const SizedBox(width: 8),
        Expanded(
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: (_, e) {
              if (e is KeyUpEvent || e.logicalKey != LogicalKeyboardKey.arrowDown) return KeyEventResult.ignored;
              onDone();
              return KeyEventResult.handled;
            },
            child: Field(controller: desk.fileFilter, focus: focus, label: 'Filter files', hint: 'Filter files', onChanged: (_) => desk.filterFiles(), onSubmitted: (_) => onDone()),
          ),
        ),
        if (desk.fileFilter.text.isNotEmpty)
          Tap(
            onTap: desk.stopFiltering,
            label: 'Show all files',
            radius: 99,
            height: 36,
            child: const SizedBox(
              width: 36,
              child: Center(child: MarkIcon(Mark.close, size: 12, color: Ink.calm)),
            ),
          ),
      ],
    ),
  );
}

/// What can be done with several files, all at once.
List<MenuEntry> _together(Shell shell, Desk desk, List<ChangeInfo> some) {
  final free = desk.busy == null && !desk.merging;
  final gone = [
    for (final c in some)
      if (canDiscard(c.file)) c,
  ];
  final n = plural(some.length, 'file'), these = some.length == 1 ? 'this file' : 'these $n';
  return [
    MenuEntry(some.any((c) => !desk.ticksOf(c).on) ? 'Tick $these' : 'Untick $these', note: 'Or press Space', onTap: () => desk.flipTicks(some)),
    if (free && gone.isNotEmpty) ...[
      MenuEntry('Stash $these', note: 'All their changes, ticked or not', onTap: () => desk.stashFiles(some)),
      MenuEntry('Throw away the changes to ${plural(gone.length, 'file')}', note: 'You can undo this', onTap: () => desk.discard(gone)),
    ],
    MenuEntry(
      'Save $these as a patch',
      note: 'A file to send to someone',
      onTap: () => shell.savePatch(desk, files: [for (final c in some) desk.pick(c.file.path, desk.ticksOf(c).on ? desk.ticksOf(c) : Ticks())], name: '${desk.name} changes'),
    ),
    MenuEntry(
      some.length == 1 ? 'Copy the path' : 'Copy the paths',
      onTap: () {
        Clipboard.setData(ClipboardData(text: some.map((c) => c.file.path).join('\n')));
        shell.say(Message('Copied ${plural(some.length, 'path')}'));
      },
    ),
  ];
}

/// What else can be done with the changes, and with those of others.
class _More extends StatelessWidget {
  const _More(this.shell, this.desk);
  final Shell shell;
  final Desk desk;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: () {
      final free = desk.busy == null && !desk.merging, n = desk.ticked, stashes = desk.state.stashes, low = isLow(context);
      showPaperMenu(context, width: 320, [
        if (desk.severalFiles) ..._together(shell, desk, desk.pickedFiles),
        if (free && n > 0 && desk.choosy) MenuEntry('Stash what is ticked', note: 'The rest stays here', onTap: desk.stashTicked),
        // in a higher window, these are below the message
        if (low && free && (desk.changes?.isNotEmpty ?? false)) MenuEntry('Stash everything for later', onTap: desk.stash),
        if (low && stashes.isNotEmpty) MenuEntry('Look at ${plural(stashes.length, 'stash')}', onTap: () => showStashes(context, shell)),
        if (n > 0)
          MenuEntry(
            'Save what is ticked as a patch',
            note: 'A file to send to someone',
            onTap: () => shell.savePatch(desk, name: '${desk.name} changes'),
          ),
        if (desk.changes?.isNotEmpty ?? false)
          for (final (rows, title, note) in const [
            (FileRows.roomy, 'Roomy rows', 'Two lines for each file'),
            (FileRows.compact, 'Compact rows', 'One line for each file'),
            (FileRows.folders, 'Folders', 'To fold them, and tick all in one at once'),
          ])
            if (shell.settings.rows != rows) MenuEntry(title, note: note, onTap: () => shell.showRows(rows)),
        MenuEntry('Apply a patch', note: 'From a file that someone sent you', onTap: () => choosePatch(context, shell)),
        if (free) MenuEntry('Add a submodule', note: 'Another repository inside this one', onTap: shell.askAddPart),
        ...ownEntries(shell, Spot.repository),
      ]);
    },
    label: 'More',
    tip: isLow(context) ? 'Stashes, patches, submodules' : 'Patches, stashing a part, submodules',
    radius: 12,
    height: 36,
    child: const SizedBox(
      width: 40,
      child: Center(child: MarkIcon(Mark.more, size: 16, color: Ink.calm)),
    ),
  );
}

/// Files with conflicts can't be committed yet; this leads to where they are settled.
class _Clashes extends StatelessWidget {
  const _Clashes({required this.shell, required this.desk});
  final Shell shell;
  final Desk desk;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
    child: Tap(
      onTap: () => shell.goTo(Place.merge),
      color: Ink.card,
      radius: 18,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(desk.clashes.length == 1 ? '${baseName(desk.clashes.first)} needs a decision' : '${desk.clashes.length} files need a decision', style: Type.ui(size: 17, weight: FontWeight.w600)),
          Text('Two sides changed the same lines. Pick what stays.', style: Type.ui(size: 14, color: Ink.mist)),
        ],
      ),
    ),
  );
}

String _kind(FileInfo f) => switch (f.state) {
  FileState.new_ => 'new',
  FileState.edited => 'edited',
  FileState.deleted => 'deleted',
  FileState.renamed => f.oldPath == null ? 'renamed' : 'was ${folderName(f.oldPath!) == folderName(f.path) ? baseName(f.oldPath!) : f.oldPath}',
  FileState.submodule => 'submodule',
  FileState.conflict => 'conflict',
};

/// Whether changes to it can be taken back here. A repository inside this one looks after itself.
bool canDiscard(FileInfo f) => f.state != FileState.submodule;

/// What taking back all changes to a file means.
String discardWord(FileInfo f) => switch (f.state) {
  FileState.new_ => 'Delete this new file',
  FileState.deleted => 'Bring the file back',
  _ => 'Throw these changes away',
};

/// Asks which files git should ignore, going by a new one.
void _askIgnore(BuildContext context, Desk desk, ChangeInfo c, Offset at) {
  final path = c.file.path, folder = folderName(path), ending = endingOf(path);
  showPaperMenu(context, at: at, width: 300, [
    MenuEntry('Only ${baseName(path)}', onTap: () => desk.ignore(c, IgnoreScope.file)),
    if (ending != null) MenuEntry('All $ending files', note: 'In every folder', onTap: () => desk.ignore(c, IgnoreScope.ending)),
    if (folder.isNotEmpty) MenuEntry('Everything in $folder', onTap: () => desk.ignore(c, IgnoreScope.folder)),
    MenuEntry('Only ${baseName(path)}, and just for you', note: 'Others who work on this won\'t know', onTap: () => desk.ignore(c, IgnoreScope.file, onlyHere: true)),
  ]);
}

/// How many of the files up to each one are ticked, so that no folder has to count its own.
class _TickSums {
  _TickSums(Desk desk, List<ChangeInfo> files) : _on = Int32List(files.length + 1), _partly = Int32List(files.length + 1) {
    for (final (i, c) in files.indexed) {
      final t = desk.ticksOf(c);
      _on[i + 1] = _on[i] + (t.on ? 1 : 0);
      _partly[i + 1] = _partly[i] + (t.on && t.partly ? 1 : 0);
    }
  }
  final Int32List _on, _partly;

  ({bool on, bool partly}) of(FolderHead h) {
    final on = _on[h.to] - _on[h.from];
    return (on: on > 0, partly: on > 0 && (on < h.length || _partly[h.to] > _partly[h.from]));
  }
}

/// A folder with changed files in it.
class _FolderRow extends StatelessWidget {
  const _FolderRow({required this.shell, required this.desk, required this.head, required this.ticks, required this.ringed, required this.files, required this.folders, required this.onTap});
  final Shell shell;
  final Desk desk;
  final FolderHead head;
  final ({bool on, bool partly}) ticks;
  final bool ringed;
  final List<ChangeInfo> Function() files;

  /// Every folder on the list.
  final List<String> Function() folders;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    void menu(Offset at) {
      // nobody should think that this is about the files that are picked
      if (desk.severalFiles) desk.dropFilePicks();
      final some = files();
      showPaperMenu(context, at: at, width: 320, title: head.path, [
        ..._together(shell, desk, some),
        if (some.any((c) => c.file.state != FileState.deleted)) MenuEntry('Show the folder', note: 'In the file manager', onTap: () => shell.showFolder('${head.path}/.')),
        MenuEntry('Fold all folders', onTap: () => desk.fold(folders(), true)),
        if (desk.folds.isNotEmpty) MenuEntry('Unfold all folders', onTap: () => desk.fold(desk.folds.toList(), false)),
      ]);
    }

    return Padding(
      padding: const EdgeInsets.only(left: 20, bottom: 4),
      child: Container(
        foregroundDecoration: ringed
            ? BoxDecoration(
                border: Border.all(color: Ink.ringOnWater, width: 3),
                borderRadius: _FileRow._side,
              )
            : null,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Tap(
              onTap: () => desk.flipTicks(files()),
              onRightTap: menu,
              label: 'Include everything in ${head.path} in the commit',
              selected: ticks.on,
              inset: true,
              radius: 18,
              child: SizedBox(
                width: 56,
                child: Center(
                  child: TickBox(on: ticks.on, partly: ticks.partly, onPaper: false),
                ),
              ),
            ),
            Expanded(
              child: Semantics(
                expanded: !head.folded,
                child: Tap(
                  onTap: onTap,
                  onRightTap: menu,
                  inset: true,
                  hover: const Color(0x1a96d7c6),
                  shape: const BorderRadius.horizontal(left: Radius.circular(14)),
                  padding: EdgeInsets.only(left: folderIndent(head.depth), right: 20),
                  child: Row(
                    children: [
                      RotatedBox(
                        quarterTurns: head.folded ? 3 : 0,
                        child: const MarkIcon(Mark.chevron, size: 12, color: Ink.mist),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          head.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Type.ui(size: 15, weight: FontWeight.w600, color: Ink.calm),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(plural(head.length, 'file'), style: Type.ui(size: 14, color: Ink.mist)),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({required this.shell, required this.desk, required this.change, required this.depth, required this.ringed, required this.onTap});
  final Shell shell;
  final Desk desk;
  final ChangeInfo change;
  final int depth;
  final bool ringed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final f = change.file, on = f.path == desk.openChange, ticks = desk.ticksOf(change), folder = folderName(f.path);
    final picked = desk.isFilePicked(f.path), rows = shell.settings.rows;
    final kind = change.older ? 'older than what belongs here' : _kind(f);
    void menu(Offset at) {
      if (picked) return unawaited(showPaperMenu(context, at: at, width: 320, _together(shell, desk, desk.pickedFiles)));
      // nobody should think that this is about the others, which are picked
      if (desk.severalFiles) desk.showChange(f.path);
      showPaperMenu(context, at: at, width: 280, [
        if (hasStory(f)) ...[
          MenuEntry('History', note: 'The commits that changed this file', onTap: () => showChanged(context, shell, f)),
          if (f.state != FileState.submodule) MenuEntry('Blame', note: 'Who last changed each line', onTap: () => showChanged(context, shell, f, blame: true)),
        ],
        if (f.state == FileState.new_ && f.binary && endingOf(f.path) != null)
          MenuEntry('Keep ${endingOf(f.path)} files in LFS', note: 'For big files that change often', onTap: () => shell.askBigKind(endingOf(f.path)!)),
        if (f.state == FileState.submodule) MenuEntry('Open it', note: 'As a repository of its own', onTap: () => openPart(shell, f.path)),
        if (f.state == FileState.new_) MenuEntry('Ignore', note: 'Keep it out of sight, and out of commits', onTap: () => _askIgnore(context, desk, change, at)),
        if (f.state != FileState.deleted && f.state != FileState.submodule) ...[
          MenuEntry('Open in your editor', onTap: () => shell.edit(f.path)),
          MenuEntry('Show its folder', note: 'In the file manager', onTap: () => shell.showFolder(f.path)),
        ],
        if (canDiscard(f)) MenuEntry(discardWord(f), note: 'You can undo this', onTap: () => desk.discard([change])),
        MenuEntry(
          'Save as a patch',
          note: 'A file to send to someone',
          onTap: () => shell.savePatch(desk, files: [desk.pick(f.path, ticks.on ? ticks : Ticks())], name: baseName(f.path)),
        ),
        MenuEntry(
          'Copy the path',
          onTap: () {
            Clipboard.setData(ClipboardData(text: f.path));
            shell.say(Message('Copied ${f.path}'));
          },
        ),
        ...ownEntries(shell, Spot.file, file: f.path),
      ]);
    }

    return Padding(
      padding: const EdgeInsets.only(left: 20, bottom: 4),
      child: CustomPaint(
        painter: on ? const PaperTab() : null,
        child: Container(
          decoration: picked && !on ? const BoxDecoration(color: Color(0x4096d7c6), borderRadius: _side) : null,
          foregroundDecoration: ringed
              ? BoxDecoration(
                  border: Border.all(color: on ? Ink.ringOnPaper : Ink.ringOnWater, width: 3),
                  borderRadius: _side,
                )
              : null,
          child: Ground(
            paper: on,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Tap(
                  onTap: () => picked ? desk.flipTicks(desk.pickedFiles) : desk.tick(change, !ticks.on),
                  onRightTap: menu,
                  label: 'Include ${f.path} in the commit',
                  selected: ticks.on,
                  inset: true,
                  radius: 18,
                  child: SizedBox(
                    width: 56,
                    child: Center(
                      child: TickBox(on: ticks.on, partly: ticks.partly, onPaper: on),
                    ),
                  ),
                ),
                Expanded(
                  child: Tap(
                    onTap: onTap,
                    onRightTap: menu,
                    selected: on || picked,
                    inset: true,
                    hover: on ? null : const Color(0x1a96d7c6),
                    shape: const BorderRadius.horizontal(left: Radius.circular(14)),
                    padding: EdgeInsets.only(left: folderIndent(depth), right: 20),
                    child: Row(
                      children: [
                        Expanded(
                          child: rows != FileRows.roomy
                              ? Text.rich(
                                  // most files are edited ones, and the folder is what can be cut off
                                  TextSpan(
                                    text: baseName(f.path),
                                    children: [
                                      TextSpan(
                                        text: '   ${[if (change.older || f.state != FileState.edited) kind, if (folder.isNotEmpty && rows == FileRows.compact) folder].join(', ')}',
                                        style: Type.ui(size: 14, color: on ? Ink.dim : Ink.mist),
                                      ),
                                    ],
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Type.ui(size: 16, weight: FontWeight.w600, color: on ? Ink.ink : Ink.foam),
                                )
                              : Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      baseName(f.path),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Type.ui(size: 17, weight: FontWeight.w600, color: on ? Ink.ink : Ink.foam),
                                    ),
                                    Text(
                                      '${folder.isEmpty ? '' : '$folder, '}$kind',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Type.ui(size: 14, color: on ? Ink.dim : Ink.mist),
                                    ),
                                  ],
                                ),
                        ),
                        ...counts(f, size: 14, onWater: !on, weight: FontWeight.w600).expand((w) => [const SizedBox(width: 12), w]),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static const _side = BorderRadius.horizontal(left: Radius.circular(18));
}

/// The message and the button that commits.
class _Panel extends StatelessWidget {
  const _Panel(this.shell, this.desk);
  final Shell shell;
  final Desk desk;

  /// Offers the template and what you wrote for earlier commits.
  Future<void> _earlier(BuildContext at) async {
    final List<String> all;
    try {
      all = await desk.session.yourMessages();
    } on Problem catch (p) {
      return shell.say(Message(p.message, detail: p.detail, trouble: true));
    }
    if (!at.mounted || shell.desk != desk) return;
    final start = desk.start;
    if (all.isEmpty && start.template.isEmpty) return shell.say(const Message('You have no commits here yet, so there are no earlier messages'));
    await showPaperMenu(at, title: 'Your earlier messages', width: 400, [
      if (start.template.isNotEmpty) MenuEntry('The template', note: start.guide, onTap: () => desk.useMessage(start.template)),
      for (final text in all) MenuEntry(text.split('\n').first, note: text.contains('\n') ? 'With more below' : '', onTap: () => desk.useMessage(text)),
    ]);
  }

  /// The ticked files that the filter hides. They are committed all the same.
  int get _unseen => desk.ticked - desk.shownChanges.where((c) => desk.ticksOf(c).on).length;

  @override
  Widget build(BuildContext context) {
    final amending = desk.amending != null, low = isLow(context), tall = low ? 48.0 : 58.0;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        // the list fades out as it goes under
        Positioned(
          top: -26,
          left: 0,
          right: 0,
          height: 27,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Ink.depth.withValues(alpha: 0), Ink.depth]),
              ),
            ),
          ),
        ),
        Container(
          color: Ink.depth,
          padding: const EdgeInsets.fromLTRB(20, 2, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(
                builder: (context, box) {
                  final narrow = box.maxWidth < 430;
                  return Row(
                    children: [
                      Expanded(
                        child: Text(
                          desk.amendingOlder ? 'Message of ${desk.amending!.substring(0, 7)}' : (amending ? 'Last message' : 'Message'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Type.ui(weight: FontWeight.w600),
                        ),
                      ),
                      if (!desk.merging && (desk.state.head != null || desk.start.template.isNotEmpty))
                        Builder(
                          builder: (at) => Tap(
                            onTap: () => _earlier(at),
                            tip: 'Start from a message you wrote before',
                            radius: 12,
                            height: 36,
                            center: true,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: Text(
                              'Earlier',
                              style: Type.ui(size: 15, weight: FontWeight.w600, color: Ink.calm),
                            ),
                          ),
                        ),
                      if (!desk.merging)
                        Tap(
                          onTap: () => showPartners(context, shell),
                          tip: 'Someone wrote this with you',
                          radius: 12,
                          height: 36,
                          center: true,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Text(
                            'Co-author',
                            style: Type.ui(size: 15, weight: FontWeight.w600, color: Ink.calm),
                          ),
                        ),
                      if (desk.state.head != null && !desk.merging)
                        Tap(
                          onTap: desk.busy != null ? null : (amending ? desk.stopAmending : desk.startAmending),
                          radius: 12,
                          height: 36,
                          center: true,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Text(
                            narrow ? (amending ? 'Stop' : 'Amend') : (amending ? 'Stop amending' : 'Amend last commit'),
                            style: Type.ui(size: 15, weight: FontWeight.w600, color: Ink.calm),
                          ),
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 4),
              if (amending && desk.published)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text('${desk.here!.upstream} has this commit already, so you\'ll have to force push after this.', style: Type.ui(size: 15, color: Ink.mist)),
                ),
              if (desk.amendingOlder)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text('What is ticked goes into that older commit.', style: Type.ui(size: 15, color: Ink.mist)),
                ),
              _MessageBox(desk.message, hint: desk.start.guide.isEmpty || amending ? 'What did you change?' : desk.start.guide, low: low),
              ListenableBuilder(
                listenable: desk.message,
                builder: (_, _) => switch (messageHint(desk.message.text)) {
                  final hint? => Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(hint, style: Type.ui(size: 15, color: Ink.mist)),
                  ),
                  null => const SizedBox(),
                },
              ),
              if (_unseen case final n when n > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('${n == 1 ? '1 ticked file isn\'t' : '${grouped(n)} ticked files aren\'t'} on the list, because of the filter.', style: Type.ui(size: 15, color: Ink.mist)),
                ),
              if (desk.partners.isNotEmpty) ...[const SizedBox(height: 8), PartnerChips(desk)],
              // an amended commit stays by whom it was
              if (!amending && shell.names.of(desk) != null) ...[const SizedBox(height: 6), CommitsAs(shell, desk)],
              const SizedBox(height: 10),
              ListenableBuilder(
                listenable: desk.message,
                builder: (_, _) {
                  final blocked = desk.blocked;
                  final files = plural(desk.ticked, 'file');
                  final does = !amending ? 'Commit $files to ${desk.hereName}' : (desk.ticked == 0 ? 'Amend the message' : 'Amend, adding $files');
                  final now = desk.busy;
                  if (now == 'Committing' || now == 'Amending') return MainButton(now!, height: tall, onTap: null);
                  final can = blocked == null && desk.busy == null, main = MainButton(blocked ?? does, height: tall, onTap: can ? desk.commit : null);
                  final more = [
                    if (desk.canPushAlong) MenuEntry('Commit and push', note: 'To ${desk.here!.upstream ?? desk.state.remote}', onTap: () => desk.commit(push: true)),
                    if (desk.start.checks && !desk.amendingOlder)
                      MenuEntry(amending ? 'Amend without checks' : 'Commit without checks', note: 'Skips what this repository runs before each commit', onTap: () => desk.commit(skip: true)),
                  ];
                  if (more.isEmpty) return main;
                  return Row(
                    spacing: 6,
                    children: [
                      Expanded(child: main),
                      Builder(
                        builder: (at) => Tap(
                          onTap: can ? () => showPaperMenu(at, more, width: 330) : null,
                          label: 'More ways to commit',
                          tip: 'More ways to commit',
                          color: can ? Ink.accent : Ink.idle,
                          radius: 18,
                          height: tall,
                          center: true,
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          child: MarkIcon(Mark.chevron, size: 16, color: can ? Ink.onAccent : Ink.onIdle),
                        ),
                      ),
                    ],
                  );
                },
              ),
              if (!low) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(child: _Quiet('Stash everything for later', desk.busy != null || desk.merging || (desk.changes?.isEmpty ?? true) ? null : desk.stash)),
                    if (desk.state.stashes case final all when all.isNotEmpty) Expanded(child: _Quiet(plural(all.length, 'stash'), () => showStashes(context, shell))),
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Where the message goes. In a low window it is a single line until you write something.
class _MessageBox extends StatefulWidget {
  const _MessageBox(this.text, {required this.hint, required this.low});
  final TextEditingController text;
  final String hint;
  final bool low;

  @override
  State<_MessageBox> createState() => _MessageBoxState();
}

class _MessageBoxState extends State<_MessageBox> {
  final _focus = FocusNode();
  late bool _open = widget.text.text.isNotEmpty;
  bool _pressed = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_settle);
    widget.text.addListener(_settle);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_pointer);
  }

  @override
  void didUpdateWidget(_MessageBox old) {
    super.didUpdateWidget(old);
    if (old.text == widget.text) return;
    old.text.removeListener(_settle);
    widget.text.addListener(_settle);
    _open = _focus.hasFocus || widget.text.text.isNotEmpty;
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_pointer);
    widget.text.removeListener(_settle);
    _focus.dispose();
    super.dispose();
  }

  /// Pressing the mouse elsewhere takes the focus away. What is under it must not move before it is let go, or the
  /// click would miss.
  void _pointer(PointerEvent e) {
    if (e is PointerDownEvent) _pressed = true;
    if (e is! PointerUpEvent && e is! PointerCancelEvent) return;
    _pressed = false;
    _settle();
  }

  void _settle() {
    final open = _focus.hasFocus || widget.text.text.isNotEmpty;
    if (open == _open || (!open && _pressed) || !mounted) return;
    setState(() => _open = open);
  }

  @override
  Widget build(BuildContext context) => FieldFrame(
    child: Field(
      controller: widget.text,
      focus: _focus,
      label: 'Message',
      hint: widget.hint,
      lines: 3,
      least: widget.low && !_open ? 1 : null,
      style: Type.ui(size: 17),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    ),
  );
}

class _Quiet extends StatelessWidget {
  const _Quiet(this.text, this.onTap);
  final String text;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    hover: const Color(0x1496d7c6),
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Center(
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: Type.ui(
            weight: FontWeight.w600,
            color: Ink.calm.withValues(alpha: onTap == null ? .5 : 1),
          ),
        ),
      ),
    ),
  );
}

class _Nothing extends StatelessWidget {
  const _Nothing(this.shell, this.desk);
  final Shell shell;
  final Desk desk;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(20, 14, 20, 40),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text('Nothing to commit', style: Type.display(titleSize(context))),
              ),
            ),
            _More(shell, desk),
          ],
        ),
        const SizedBox(height: 20),
        // these have room around them already
        if (TurnsBar.due(desk) || shell.notes.any((n) => !n.copied))
          Transform.translate(
            offset: const Offset(-20, 0),
            child: LayoutBuilder(
              builder: (_, box) => OverflowBox(
                fit: OverflowBoxFit.deferToChild,
                alignment: Alignment.topLeft,
                maxWidth: box.maxWidth + 40,
                child: Column(children: [if (TurnsBar.due(desk)) TurnsBar(shell, desk), if (shell.notes.any((n) => !n.copied)) NotesBar(shell)]),
              ),
            ),
          ),
        const Duck(168),
        const SizedBox(height: 18),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 290),
          child: Text(desk.state.head == null ? 'There are no files here yet.' : 'Your files match the last commit on ${desk.hereName}.', style: Type.ui(size: 18)),
        ),
        if (desk.state.stashes case [final s, ...final more]) ...[
          const SizedBox(height: 18),
          MainButton('Bring back the stash', height: 48, onTap: desk.busy != null ? null : () => desk.unstash(s)),
          const SizedBox(height: 10),
          Text(
            '"${s.name}", ${ago(s.time)}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Type.ui(size: 15, color: Ink.mist),
          ),
          const SizedBox(height: 6),
          Transform.translate(
            offset: const Offset(-12, 0),
            child: Tap(
              onTap: () => showStashes(context, shell),
              hover: const Color(0x1496d7c6),
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Center(
                widthFactor: 1,
                child: Text(
                  more.isEmpty ? 'Look inside' : 'Look at all ${more.length + 1} stashes',
                  style: Type.ui(weight: FontWeight.w600, color: Ink.calm),
                ),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}
