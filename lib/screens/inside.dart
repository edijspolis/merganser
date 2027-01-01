import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Ink;

import '../engine/api/types.dart';
import '../look/code.dart';
import '../look/ink.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/settings.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';
import 'files_list.dart';

/// What is in a stash or a lost commit, in place of the list it was picked from. Needs a key that tells them apart.
class Inside extends StatefulWidget {
  const Inside({
    super.key,
    required this.shell,
    required this.back,
    required this.onBack,
    required this.title,
    required this.about,
    this.more,
    required this.buttons,
    required this.files,
    required this.diff,
    required this.pictures,
    this.nothing = 'There are no changed files in it.',
    this.notes,
    this.first,
  });

  final Shell shell;

  /// What the list is called.
  final String back;
  final VoidCallback onBack;
  final String title, about;
  final Widget? more;
  final List<Widget> buttons;

  /// Without this, what it needs is still being read. Needs another key once it is there.
  final Future<List<FileInfo>> Function()? files;
  final Future<DiffInfo> Function(String path, {required bool all, required bool loose}) diff;
  final Future<Pictures> Function(String path) pictures;

  /// What to say when there are no files.
  final String nothing;

  /// What people wrote about the lines of a file.
  final LineNotes Function(DiffInfo diff)? notes;

  /// The path of the file to begin with.
  final String? first;

  @override
  State<Inside> createState() => _InsideState();
}

class _InsideState extends State<Inside> {
  final _scroll = ScrollController(), _sideways = Sideways();
  List<FileInfo>? _files;
  DiffInfo? _diff;
  bool _allFiles = false;
  final _folds = <String>{};

  /// The file whose lines are on their way.
  String? _opening;
  late bool _loose = widget.shell.settings.ignoreSpaces;
  late FileRows _rows = widget.shell.settings.rows;
  String? _trouble;

  @override
  void initState() {
    super.initState();
    widget.shell.addListener(_ways);
    _look();
  }

  @override
  void dispose() {
    widget.shell.removeListener(_ways);
    _scroll.dispose();
    _sideways.dispose();
    super.dispose();
  }

  /// Reads the open file again when spaces are to be ignored, or not any more, and lists the files in another way.
  void _ways() {
    if (_rows != widget.shell.settings.rows) setState(() => _rows = widget.shell.settings.rows);
    final now = widget.shell.settings.ignoreSpaces;
    if (now == _loose) return;
    _loose = now;
    if (_diff case final d?) unawaited(_show(d.path, all: d.hidden == 0 && d.lines.length > 4000, again: true));
  }

  Future<void> _look() async {
    if (widget.files == null) return;
    try {
      final files = await widget.files!();
      if (!mounted) return;
      setState(() => _files = files);
      if (files.isNotEmpty) await _show((files.where((f) => f.path == widget.first).firstOrNull ?? files.first).path);
    } on Problem catch (p) {
      if (mounted) setState(() => _trouble = p.message);
    }
  }

  Future<void> _show(String path, {bool all = false, bool again = false}) async {
    final how = _loose;
    setState(() => _opening = path);
    try {
      final next = await widget.diff(path, all: all, loose: how);
      // only the file that was opened last matters
      if (!mounted || _opening != path) return;
      if (how != _loose) return await _show(path, all: all, again: again);
      if (!all && !again) {
        _sideways.to(0);
        if (_scroll.hasClients) _scroll.jumpTo(0);
      }
      setState(() {
        _diff = next;
        _opening = null;
        _allFiles = false;
      });
    } on Problem catch (p) {
      if (mounted) setState(() => _trouble = p.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final files = _files, diff = _diff, split = widget.shell.settings.sideBySide;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, e) {
        if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
        widget.onBack();
        return KeyEventResult.handled;
      },
      child: SidewaysArea(
        sideways: _sideways,
        on: !_allFiles && !split && diff != null && diff.note == null,
        child: CustomScrollView(
          controller: _scroll,
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(40, 20, 40, 0),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Transform.translate(
                      offset: const Offset(-12, 0),
                      child: Tap(
                        onTap: widget.onBack,
                        autofocus: true,
                        hover: Ink.soft,
                        height: 44,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 10,
                          children: [
                            MarkIcon(Mark.back, size: 15, color: Ink.dim),
                            Text(
                              widget.back,
                              style: Type.ui(weight: FontWeight.w600, color: Ink.dim),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      widget.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: Type.display(28, color: Ink.ink),
                    ),
                    const SizedBox(height: 6),
                    Text(widget.about, style: Type.ui(size: 15, color: Ink.dim)),
                    const SizedBox(height: 18),
                    Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: widget.buttons),
                    const SizedBox(height: 18),
                    if (widget.more case final more?) ...[more, const SizedBox(height: 18)],
                    if (files != null && files.isNotEmpty)
                      FileTabs(files: files, folders: _rows == FileRows.folders, open: _opening ?? diff?.path, all: _allFiles, onOpen: _show, onAll: () => setState(() => _allFiles = !_allFiles)),
                  ],
                ),
              ),
            ),
            if (_allFiles && files != null)
              FilesList(shell: widget.shell, files: files, open: diff?.path, folds: _folds, onOpen: _show)
            else ...[
              SliverPadding(
                padding: EdgeInsets.only(top: 14, bottom: 6),
                sliver: SliverToBoxAdapter(
                  child: SizedBox(height: 1.5, child: ColoredBox(color: Ink.hairline)),
                ),
              ),
              if (_trouble ?? (files != null && files.isEmpty ? widget.nothing : null) case final text?)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(40, 12, 40, 0),
                  sliver: SliverToBoxAdapter(
                    child: Text(text, style: Type.ui(color: Ink.dim)),
                  ),
                )
              else if (diff == null)
                const SliverPadding(
                  padding: EdgeInsets.fromLTRB(40, 12, 40, 0),
                  sliver: SliverToBoxAdapter(child: Reading('Reading the changes')),
                )
              else ...[
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(40, 0, 28, 6),
                  sliver: SliverToBoxAdapter(
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            diff.path,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Type.ui(size: 14, color: Ink.dim),
                          ),
                        ),
                        if (!diff.picture) DiffWays(widget.shell),
                      ],
                    ),
                  ),
                ),
                DiffLines(diff: diff, sideways: _sideways, split: split, onAll: () => _show(diff.path, all: true), pictures: () => widget.pictures(diff.path), notes: widget.notes?.call(diff)),
              ],
            ],
            const SliverPadding(padding: EdgeInsets.only(bottom: 32)),
          ],
        ),
      ),
    );
  }
}

/// A commit in one line.
class CommitLine extends StatelessWidget {
  const CommitLine(this.commit, {super.key, required this.onTap, this.on = false, this.who = false});
  final BareCommit commit;
  final VoidCallback? onTap;

  /// It is the one on screen.
  final bool on;

  /// Says who made it, too.
  final bool who;

  @override
  Widget build(BuildContext context) {
    final about = '${who ? '${commit.you ? 'You' : commit.author}, ' : ''}${ago(commit.time)}';
    return Tap(
      onTap: onTap,
      label: '${commit.title}, $about',
      selected: on,
      color: on ? Ink.blank : null,
      hover: Ink.soft,
      radius: 12,
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          Expanded(
            child: Text(
              commit.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Type.ui(size: 15, weight: on ? FontWeight.w600 : FontWeight.w400, color: Ink.ink),
            ),
          ),
          const SizedBox(width: 16),
          Text(about, style: Type.ui(size: 14, color: Ink.dim)),
        ],
      ),
    );
  }
}
