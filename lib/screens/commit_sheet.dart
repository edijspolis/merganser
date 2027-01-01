import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Ink;

import '../engine/api/types.dart';
import '../look/code.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/split.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/settings.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'checks.dart';
import 'commit_menu.dart';
import 'parts.dart';
import 'file_sheet.dart';
import 'files_list.dart';
import 'linked.dart';
import 'pictures.dart';
import 'shelf.dart';
import 'signature.dart';
import 'tags.dart';

/// How large the headings on paper are.
double headingSize(BuildContext context) {
  final window = MediaQuery.sizeOf(context);
  return window.height <= 820 ? 28 : (window.width * .027).clamp(28, 40);
}

/// The chosen commit: who, when, which files, and what changed in them.
class CommitSheet extends StatefulWidget {
  const CommitSheet({super.key, required this.shell, required this.desk});
  final Shell shell;
  final Desk desk;

  @override
  State<CommitSheet> createState() => _CommitSheetState();
}

class _CommitSheetState extends State<CommitSheet> {
  final _scroll = ScrollController(), _sideways = Sideways();
  String? _shown;
  bool _allFiles = false, _wholeBody = false;
  final _folds = <String>{};

  @override
  void dispose() {
    _scroll.dispose();
    _sideways.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final desk = widget.desk, info = desk.info;
    if (info == null) {
      if (desk.count > 0) {
        return const Padding(
          padding: EdgeInsets.fromLTRB(40, 96, 40, 0),
          child: Align(alignment: Alignment.topLeft, child: Reading('Reading the commit')),
        );
      }
      return Padding(
        padding: const EdgeInsets.fromLTRB(40, 96, 40, 0),
        child: Text('Commits open up here', style: Type.display(40, color: Ink.dim)),
      );
    }
    if (_shown != info.id) {
      _shown = info.id;
      _allFiles = _wholeBody = false;
      _folds.clear();
      _sideways.to(0);
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }
    final diff = desk.diff, files = info.files;
    return SelectionArea(
      child: SidewaysArea(
        sideways: _sideways,
        on: !_allFiles && !widget.shell.settings.sideBySide && diff != null && diff.note == null,
        child: CustomScrollView(
          controller: _scroll,
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(40, 96, 40, 0),
              sliver: SliverToBoxAdapter(child: _about(context, info)),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(40, 26, 40, 0),
              sliver: SliverToBoxAdapter(
                child: FileTabs(
                  files: files,
                  folders: widget.shell.settings.rows == FileRows.folders,
                  open: desk.openingFile ?? diff?.path,
                  all: _allFiles,
                  onOpen: _openFile,
                  onMenu: (f, at) => _fileMenu(info, f, at),
                  onAll: () => setState(() => _allFiles = !_allFiles),
                ),
              ),
            ),
            if (_allFiles)
              FilesList(shell: widget.shell, files: files, open: diff?.path, folds: _folds, onOpen: _openFile, onMenu: (f, at) => _fileMenu(info, f, at))
            else ...[
              SliverPadding(
                padding: EdgeInsets.only(top: 14, bottom: 6),
                sliver: SliverToBoxAdapter(
                  child: SizedBox(height: 1.5, child: ColoredBox(color: Ink.hairline)),
                ),
              ),
              if (files.isEmpty)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(40, 12, 40, 0),
                  sliver: SliverToBoxAdapter(
                    child: info.cut
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 14,
                            children: [
                              Text('What came before this commit isn\'t on this computer, so nobody can tell what it changed.', style: Type.ui(color: Ink.dim)),
                              if (desk.state.remote != null) PaperButton('Get older commits', onTap: desk.busy != null ? null : () => desk.getOlder(Desk.someOlder)),
                            ],
                          )
                        : Text(info.parents.length > 1 ? 'This merge changed nothing by itself.' : 'This commit changes no files.', style: Type.ui(color: Ink.dim)),
                  ),
                ),
              if (files.where((f) => f.path == diff?.path).firstOrNull case final f?) SliverToBoxAdapter(child: _fileBar(context, info, f)),
              if (diff != null)
                DiffLines(
                  diff: diff,
                  sideways: _sideways,
                  split: widget.shell.settings.sideBySide,
                  onAll: () => desk.openFile(diff.path, all: true),
                  pictures: () => desk.session.commitPictures(id: info.id, path: diff.path),
                ),
            ],
            const SliverPadding(padding: EdgeInsets.only(bottom: 40)),
          ],
        ),
      ),
    );
  }

  /// The file on screen, if the commit left it there.
  CommitDeeds _deeds(CommitInfo c) => CommitDeeds(context, widget.shell, id: c.id, title: c.title, parents: c.parents.length, mine: c.mine, info: c, open: _openPath(c));

  String? _openPath(CommitInfo info) => info.files.where((f) => f.path == widget.desk.diff?.path && f.state != FileState.deleted).firstOrNull?.path;

  void _openFile(String path) {
    setState(() => _allFiles = false);
    _sideways.to(0);
    widget.desk.openFile(path);
  }

  /// What can be done with a file of the commit, for a click with the right button.
  void _fileMenu(CommitInfo info, FileInfo f, Offset at) {
    final shell = widget.shell, desk = widget.desk, until = info.id == desk.state.head ? null : info.id;
    final there = f.state != FileState.deleted, plain = there && f.state != FileState.submodule;
    showPaperMenu(context, at: at, width: 300, [
      MenuEntry(
        'History',
        note: 'The commits that changed this file',
        onTap: () => showFile(context, shell, f.path, at: until),
      ),
      if (plain) ...[
        MenuEntry(
          'Blame',
          note: 'Who last changed each line',
          onTap: () => showFile(context, shell, f.path, at: until, blame: true),
        ),
        MenuEntry(
          'Look at all of it',
          note: 'As it was in this commit',
          onTap: () => showShelf(context, shell, info.id, info.title, open: f.path),
        ),
        MenuEntry(
          'Save a copy',
          note: 'As it was in this commit',
          onTap: () => shell.saveOld(desk, info.id, f.path, (text, {trouble = false}) => shell.say(Message(text, trouble: trouble))),
        ),
        MenuEntry('Open in your editor', note: 'As it is now', onTap: () => shell.edit(f.path)),
      ],
      MenuEntry(
        'Copy the path',
        onTap: () {
          Clipboard.setData(ClipboardData(text: f.path));
          shell.say(Message('Copied ${f.path}'));
        },
      ),
    ]);
  }

  /// Where the open file is, and the ways into its story.
  Widget _fileBar(BuildContext context, CommitInfo info, FileInfo f) {
    // the newest version includes what you changed since
    final at = info.id == widget.desk.state.head ? null : info.id;
    return SelectionOff(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(40, 0, 28, 6),
        child: LayoutBuilder(
          builder: (context, box) => Row(
            children: [
              Expanded(
                child: Text(
                  f.path,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(size: 14, color: Ink.dim),
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: max(0, box.maxWidth - 8)),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  children: [
                    if (!(widget.desk.diff?.picture ?? false) && f.state != FileState.submodule) DiffWays(widget.shell),
                    QuietButton(
                      'History',
                      tip: 'The commits that changed this file',
                      onTap: () => showFile(context, widget.shell, f.path, at: at),
                    ),
                    if (f.state != FileState.deleted && f.state != FileState.submodule)
                      QuietButton(
                        'Blame',
                        tip: 'Who last changed each line',
                        onTap: () => showFile(context, widget.shell, f.path, at: at, blame: true),
                      ),
                    if (f.state != FileState.deleted && f.state != FileState.submodule) QuietButton('Edit', tip: 'As it is now, in your editor', onTap: () => widget.shell.edit(f.path)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _about(BuildContext context, CommitInfo info) {
    final row = widget.desk.rowOf(info.id);
    final tags = [
      if (row != null)
        for (final r in widget.desk.row(row).refs)
          if (r.kind == RefKind.tag) r.name,
    ];
    final checks = widget.shell.forges.checks(info.id);
    final desk = widget.desk, hunt = desk.hunt, body = info.body.trim(), long = body.length > 420 || '\n'.allMatches(body).length > 6;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LinkedText(
          info.title.isEmpty ? 'No message' : info.title,
          home: widget.shell.forges.home,
          onOpen: widget.shell.browse,
          style: Type.display(headingSize(context), color: Ink.ink),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            SelectionOff(
              child: Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: Ink.solid, shape: BoxShape.circle),
                child: Text(
                  initials(info.author, you: info.you),
                  style: Type.ui(weight: FontWeight.w700, height: 1, color: Ink.onSolid),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Tip(
                    info.email,
                    child: Text(
                      info.you ? 'You' : info.author,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
                    ),
                  ),
                  Tip(
                    _exactly(info.time),
                    child: Text(
                      '${ago(info.time)}, ${info.short}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Type.ui(size: 15, color: Ink.dim),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (tags.isNotEmpty || info.signed != null || checks?.state != null) ...[
          const SizedBox(height: 14),
          SelectionOff(
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (checks?.state != null) ChecksPill(shell: widget.shell, commit: info.id, checks: checks!),
                if (info.signed case final kind?) SignPill(shell: widget.shell, kind: kind, sign: desk.signs[info.id]),
                for (final t in tags.length > 9 ? tags.take(8) : tags)
                  Tap(
                    onTap: () => showTags(context, widget.shell, find: t),
                    label: 'Tag $t',
                    tip: 'Show this tag',
                    color: Ink.soft,
                    radius: 10,
                    height: 32,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    center: true,
                    child: Text(
                      t,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Type.ui(size: 14, weight: FontWeight.w600, color: Ink.ink),
                    ),
                  ),
                if (tags.length > 9) QuietButton('${tags.length - 8} more', height: 32, onTap: () => showTags(context, widget.shell)),
              ],
            ),
          ),
        ],
        if (body.isNotEmpty) ...[
          const SizedBox(height: 18),
          LinkedText(
            body,
            home: widget.shell.forges.home,
            onOpen: widget.shell.browse,
            maxLines: long && !_wholeBody ? 6 : null,
            overflow: long && !_wholeBody ? TextOverflow.ellipsis : null,
            style: Type.ui(size: 15, color: Ink.ink, height: 1.5),
          ),
          if (long) _quiet(_wholeBody ? 'Show less' : 'Show all of it', () => setState(() => _wholeBody = !_wholeBody)),
        ],
        const SizedBox(height: 20),
        SelectionOff(
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (hunt != null && (info.id != hunt.at || widget.shell.large) && hunt.found == null) ...[
                PaperButton('This one works', solid: true, onTap: desk.busy != null ? null : () => desk.markHunt(info.id, HuntMark.works)),
                PaperButton('This one is broken', solid: true, onTap: desk.busy != null ? null : () => desk.markHunt(info.id, HuntMark.broken)),
              ],
              if (hunt == null && !info.mine && info.parents.length < 2 && !info.cut)
                PaperButton('Cherry-pick onto ${desk.hereName}', solid: true, onTap: desk.busy != null ? null : () => desk.cherryPick(info.id)),
              if (hunt == null && info.mine && info.parents.isNotEmpty && !info.cut)
                PaperButton('Revert', solid: true, onTap: desk.busy != null ? null : () => desk.revert(info.id, merge: info.parents.length > 1)),
              if (hunt == null && info.id == desk.state.head)
                PaperButton('Amend', onTap: desk.busy != null ? null : desk.startAmending)
              else if (hunt == null && desk.state.loose.contains(info.id) && !desk.merging)
                PaperButton('Amend', onTap: desk.busy != null ? null : () => desk.startAmending(info.id)),
              if (hunt == null)
                PaperButton(
                  'Branch from here',
                  onTap: desk.busy != null ? null : () => widget.shell.askBranch(at: info.id, from: info.title),
                ),
              Builder(builder: (at) => PaperButton('More', onTap: () => showPaperMenu(at, _deeds(info).rare, width: 320))),
            ],
          ),
        ),
      ],
    );
  }

  static String _exactly(int seconds) {
    final t = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    String two(int n) => '$n'.padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }

  Widget _quiet(String text, VoidCallback onTap) => SelectionOff(
    child: Tap(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(
        text,
        style: Type.ui(size: 15, weight: FontWeight.w600, color: Ink.plus),
      ),
    ),
  );
}

/// The files as tabs. When there are many, the first few and a way to see all of them.
class FileTabs extends StatelessWidget {
  const FileTabs({super.key, required this.files, this.folders = false, required this.open, required this.all, required this.onOpen, this.onMenu, required this.onAll});
  final List<FileInfo> files;

  /// Files are listed in their folders, which helps with a few of them already.
  final bool folders;

  /// The path of the file whose lines are shown.
  final String? open;

  /// All files are shown in place of the lines.
  final bool all;
  final ValueChanged<String> onOpen;

  /// A click with the right button, and where.
  final void Function(FileInfo f, Offset at)? onMenu;
  final VoidCallback onAll;

  @override
  Widget build(BuildContext context) {
    const most = 8;
    var shown = files;
    if (all) {
      // the list has them, and needs the room
      shown = const [];
    } else if (files.length > most + 1) {
      shown = files.take(most).toList();
      final now = files.where((f) => f.path == open).firstOrNull;
      if (now != null && !shown.contains(now)) shown = [now, ...shown.take(most - 1)];
    }
    return SelectionOff(
      child: Wrap(
        spacing: 22,
        runSpacing: 6,
        children: [
          for (final f in shown)
            _Tab(
              on: f.path == open,
              tip: f.oldPath != null && f.oldPath != f.path ? '${f.path}, before ${f.oldPath}' : f.path,
              onTap: () => onOpen(f.path),
              onRightTap: onMenu == null ? null : (at) => onMenu!(f, at),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  Flexible(child: Text(baseName(f.path), maxLines: 1, overflow: TextOverflow.ellipsis)),
                  ...counts(f, size: 14, weight: FontWeight.w600),
                ],
              ),
            ),
          if (files.length > shown.length || (folders && files.length > 2)) _Tab(on: all, onTap: onAll, child: Text(all ? 'Back to the lines' : 'All ${grouped(files.length)} files')),
        ],
      ),
    );
  }
}

/// A file in the list of all of them.
class FileLine extends StatelessWidget {
  const FileLine(this.file, {super.key, this.depth, required this.on, required this.onTap, this.onRightTap});
  final FileInfo file;

  /// How many folders it is in, if these are shown around it.
  final int? depth;
  final bool on;
  final VoidCallback onTap;
  final void Function(Offset at)? onRightTap;

  @override
  Widget build(BuildContext context) => SelectionOff(
    child: Tap(
      onTap: onTap,
      onRightTap: onRightTap,
      color: on ? Ink.soft : null,
      hover: Ink.soft,
      radius: 12,
      inset: true,
      padding: EdgeInsets.only(left: 14 + folderIndent(depth ?? 0), right: 14),
      child: Row(
        children: [
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: baseName(file.path)),
                  if (depth == null)
                    TextSpan(
                      text: '  ${folderName(file.path)}',
                      style: Type.ui(size: 14, color: Ink.dim),
                    ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
            ),
          ),
          const SizedBox(width: 12),
          ...counts(file, size: 14).expand((w) => [w, const SizedBox(width: 8)]),
        ],
      ),
    ),
  );
}

/// "+12 -3" in the colours of the ground they're on.
List<Widget> counts(FileInfo f, {required double size, bool onWater = false, FontWeight weight = FontWeight.w400}) {
  final binary = Type.ui(size: size, color: onWater ? Ink.mist : Ink.dim);
  if (f.binary) return [Text('binary', style: binary)];
  return [
    Text(
      '+${grouped(f.added)}',
      style: Type.mono(size, weight: weight, color: onWater ? Ink.plusOnWater : Ink.plus),
    ),
    Text(
      '-${grouped(f.removed)}',
      style: Type.mono(size, weight: weight, color: onWater ? Ink.minusOnWater : Ink.minus),
    ),
  ];
}

class _Tab extends StatelessWidget {
  const _Tab({required this.on, required this.onTap, this.onRightTap, this.tip, required this.child});
  final bool on;
  final VoidCallback onTap;
  final void Function(Offset at)? onRightTap;
  final String? tip;
  final Widget child;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    onRightTap: onRightTap,
    selected: on,
    tip: tip,
    radius: 6,
    child: Container(
      constraints: const BoxConstraints(minHeight: 44),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: on ? Ink.accent : const Color(0x00000000), width: 3)),
      ),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: DefaultTextStyle(
          style: Type.ui(weight: FontWeight.w600, color: on ? Ink.ink : Ink.dim),
          child: child,
        ),
      ),
    ),
  );
}

/// A button on paper that is only its text.
class QuietButton extends StatelessWidget {
  const QuietButton(this.text, {super.key, required this.onTap, this.tip, this.height = 36});
  final String text;
  final VoidCallback? onTap;
  final String? tip;
  final double height;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    tip: tip,
    hover: Ink.soft,
    radius: 12,
    height: height,
    center: true,
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: Text(
      text,
      style: Type.ui(weight: FontWeight.w600, color: Ink.plus),
    ),
  );
}

/// A button on paper: dark, or just an outline.
class PaperButton extends StatelessWidget {
  const PaperButton(this.text, {super.key, required this.onTap, this.solid = false, this.accent = false, this.height = 44});
  final String text;
  final VoidCallback? onTap;
  final bool solid, accent;
  final double height;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    color: accent ? Ink.accent : (solid ? Ink.solid : null),
    hover: accent || solid ? null : Ink.soft,
    line: solid || accent ? null : Ink.outline,
    padding: const EdgeInsets.symmetric(horizontal: 18),
    child: ConstrainedBox(
      constraints: BoxConstraints(minHeight: height - (solid || accent ? 0 : 3)),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Type.ui(weight: accent ? FontWeight.w700 : FontWeight.w600, color: accent ? Ink.onAccent : (solid ? Ink.onSolid : Ink.ink)),
        ),
      ),
    ),
  );
}

/// The lines of a diff, built as they come into view.
/// Things that stand under lines of a diff, and what happens when someone wants to write about one.
class LineNotes {
  const LineNotes(this.all, {this.onLine});
  final List<({int line, bool old, bool outdated, Widget child})> all;
  final ValueChanged<DiffLine>? onLine;

  /// Sorts them by the line they are about. Those without a line here are under -1.
  Map<int, List<Widget>> sort(List<DiffLine> lines) {
    final sorted = <int, List<Widget>>{};
    for (final n in all) {
      final at = n.outdated || n.line == 0
          ? -1
          : lines.indexWhere((l) => l.state != LineState.gap && (n.old ? l.state != LineState.added && l.oldNo == n.line : l.state != LineState.removed && l.newNo == n.line));
      (sorted[at] ??= []).add(n.child);
    }
    return sorted;
  }
}

/// Lets you write about a line, by its numbers. A plus shows where while the mouse is on it.
class _Writable extends StatefulWidget {
  const _Writable({required this.line, required this.width, required this.onTap, required this.child});
  final DiffLine line;
  final double width;
  final ValueChanged<DiffLine>? onTap;
  final Widget child;

  @override
  State<_Writable> createState() => _WritableState();
}

class _WritableState extends State<_Writable> {
  bool _on = false;

  @override
  Widget build(BuildContext context) {
    final l = widget.line, go = widget.onTap;
    if (go == null || l.state == LineState.gap) return widget.child;
    return MouseRegion(
      onEnter: (_) => setState(() => _on = true),
      onExit: (_) => setState(() => _on = false),
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          Positioned(
            left: 0,
            top: 0,
            width: widget.width,
            height: PlainDiffLine.height,
            child: Semantics(
              container: true,
              button: true,
              label: 'Write about ${l.newNo > 0 ? 'line ${l.newNo}' : 'old line ${l.oldNo}'}',
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => go(l),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: _on
                        ? Container(
                            margin: const EdgeInsets.only(left: 4),
                            width: 21,
                            height: 21,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(color: Ink.accent, borderRadius: BorderRadius.circular(7)),
                            child: const MarkIcon(Mark.plus, size: 11, color: Ink.onAccent),
                          )
                        : null,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class DiffLines extends StatefulWidget {
  const DiffLines({super.key, required this.diff, required this.sideways, required this.split, required this.onAll, required this.pictures, this.notes});
  final DiffInfo diff;
  final Sideways sideways;

  /// Both versions are next to each other.
  final bool split;
  final VoidCallback onAll;

  /// Reads both versions, if this is a picture.
  final Future<Pictures> Function() pictures;

  /// What people wrote about its lines.
  final LineNotes? notes;

  @override
  State<DiffLines> createState() => _DiffLinesState();
}

class _DiffLinesState extends State<DiffLines> {
  DiffInfo? _read;
  List<(int?, int?)>? _pairs;
  int _digits = 1;

  /// The side that text is copied from, which is the one you start on. Both at once would be mixed up line by line.
  bool _old = false;

  @override
  Widget build(BuildContext context) {
    final diff = widget.diff, lines = diff.lines, sideways = widget.sideways, notes = widget.notes;
    final under = notes == null || notes.all.isEmpty ? const <int, List<Widget>>{} : notes.sort(lines);
    if (diff.note != null) {
      return SliverPadding(
        padding: const EdgeInsets.fromLTRB(40, 14, 40, 0),
        sliver: SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ...?under[-1],
              diff.picture ? PictureDiff(diff: diff, load: widget.pictures) : DiffNote(diff),
            ],
          ),
        ),
      );
    }
    if (!identical(diff, _read)) {
      _read = diff;
      _pairs = null;
      _digits = '${lines.fold(0, (n, l) => max(n, max(l.oldNo, l.newNo)))}'.length;
    }
    return SliverMainAxisGroup(
      slivers: [
        if (widget.split)
          ..._between([for (final p in _pairs ??= pairUp(lines)) (p.$1, p.$2)], under, (from, to) => _split(lines, _pairs!.sublist(from, to)))
        else
          SliverLayoutBuilder(
            builder: (_, box) {
              sideways.room(diff.widest * 14 * codeWidth + 14, box.crossAxisExtent - PlainDiffLine.numbers(_digits));
              Widget some(int from, int to) => SliverFixedExtentList.builder(
                itemExtent: PlainDiffLine.height,
                itemCount: to - from,
                itemBuilder: (_, i) => _Writable(
                  line: lines[from + i],
                  width: PlainDiffLine.numbers(_digits) - 20,
                  onTap: notes?.onLine,
                  child: PlainDiffLine(lines[from + i], sideways: sideways, digits: _digits),
                ),
              );
              if (under.isEmpty) return some(0, lines.length);
              return SliverMainAxisGroup(slivers: _between([for (var i = 0; i < lines.length; i++) (i, null)], under, some));
            },
          ),
        if (diff.hidden > 0) SliverToBoxAdapter(child: RestButton(diff.hidden, widget.onAll)),
      ],
    );
  }

  /// The rows, taken apart where something stands under one of them.
  List<Widget> _between(List<(int?, int?)> rows, Map<int, List<Widget>> under, Widget Function(int from, int to) some) {
    if (under.isEmpty) return [some(0, rows.length)];
    final out = <Widget>[
      if (under[-1] case final first?)
        SliverToBoxAdapter(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: first),
        ),
    ];
    var from = 0;
    for (final (i, (a, b)) in rows.indexed) {
      // an unchanged line is on both sides
      final here = [...?under[a], if (b != a) ...?under[b]];
      if (here.isEmpty) continue;
      out
        ..add(some(from, i + 1))
        ..add(
          SliverToBoxAdapter(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: here),
          ),
        );
      from = i + 1;
    }
    return [...out, if (from < rows.length) some(from, rows.length)];
  }

  Widget _split(List<DiffLine> lines, List<(int?, int?)> pairs) => SliverList.builder(
    itemCount: pairs.length,
    itemBuilder: (_, i) {
      final (a, b) = pairs[i];
      if (a != null && lines[a].state == LineState.gap) {
        return SizedBox(
          height: PlainDiffLine.height,
          child: GapLine(lines[a].text, height: PlainDiffLine.height, indent: 48),
        );
      }
      Widget half(int? n, bool old) => Listener(
        onPointerDown: (_) {
          if (_old != old) setState(() => _old = old);
        },
        child: n == null
            ? SplitHalf(line: null, old: old, digits: _digits, height: PlainDiffLine.height)
            : _Writable(
                line: lines[n],
                width: max(36, 8 + _digits * 14 * codeWidth),
                onTap: widget.notes?.onLine,
                child: SplitHalf(line: lines[n], old: old, digits: _digits, height: PlainDiffLine.height, copied: _old == old),
              ),
      );
      return SplitRow(half(a, true), half(b, false));
    },
  );
}

/// Opens the ways to look at a diff.
class DiffWays extends StatelessWidget {
  const DiffWays(this.shell, {super.key, this.spaces = true});
  final Shell shell;

  /// Spaces can be ignored here.
  final bool spaces;

  @override
  Widget build(BuildContext context) {
    final split = shell.settings.sideBySide, loose = spaces && shell.settings.ignoreSpaces;
    return Builder(
      builder: (context) => QuietButton(
        loose ? 'Spaces ignored' : 'View',
        tip: 'How changes are shown',
        onTap: () => showPaperMenu(context, [
          split
              ? MenuEntry('Unified', note: 'Old and new lines below each other', onTap: () => shell.showDiffs(sideBySide: false))
              : MenuEntry('Side by side', note: 'Old lines on the left, new ones on the right', onTap: () => shell.showDiffs(sideBySide: true)),
          if (spaces)
            loose
                ? MenuEntry('Show changed spaces', note: 'Every change counts again', onTap: () => shell.showDiffs(ignoreSpaces: false))
                : MenuEntry('Ignore spaces', note: 'Lines that differ only in spaces count as the same', onTap: () => shell.showDiffs(ignoreSpaces: true)),
        ]),
      ),
    );
  }
}

/// Offers the lines of a very long diff that aren't shown yet.
class RestButton extends StatelessWidget {
  const RestButton(this.lines, this.onTap, {super.key});
  final int lines;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SelectionOff(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(40, 16, 40, 0),
      child: Align(
        alignment: Alignment.centerLeft,
        child: PaperButton('Show the other ${plural(lines, 'line')}', onTap: onTap),
      ),
    ),
  );
}
