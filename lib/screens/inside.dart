import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Ink;

import '../engine/api/types.dart';
import '../look/code.dart';
import '../look/ink.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/shell.dart';
import 'commit_sheet.dart';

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
  });

  final Shell shell;

  /// What the list is called.
  final String back;
  final VoidCallback onBack;
  final String title, about;
  final Widget? more;
  final List<Widget> buttons;
  final Future<List<FileInfo>> Function() files;
  final Future<DiffInfo> Function(String path, {required bool all, required bool loose}) diff;
  final Future<Pictures> Function(String path) pictures;

  @override
  State<Inside> createState() => _InsideState();
}

class _InsideState extends State<Inside> {
  final _scroll = ScrollController(), _sideways = Sideways();
  List<FileInfo>? _files;
  DiffInfo? _diff;
  bool _allFiles = false;

  /// The file whose lines are on their way.
  String? _opening;
  late bool _loose = widget.shell.settings.ignoreSpaces;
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

  /// Reads the open file again when spaces are to be ignored, or not any more.
  void _ways() {
    final now = widget.shell.settings.ignoreSpaces;
    if (now == _loose) return;
    _loose = now;
    if (_diff case final d?) unawaited(_show(d.path, all: d.hidden == 0 && d.lines.length > 4000, again: true));
  }

  Future<void> _look() async {
    try {
      final files = await widget.files();
      if (!mounted) return;
      setState(() => _files = files);
      if (files.isNotEmpty) await _show(files.first.path);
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
                            const MarkIcon(Mark.back, size: 15, color: Ink.dim),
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
                    Wrap(spacing: 8, runSpacing: 8, children: widget.buttons),
                    const SizedBox(height: 18),
                    if (widget.more case final more?) ...[more, const SizedBox(height: 18)],
                    if (files != null) FileTabs(files: files, open: _opening ?? diff?.path, all: _allFiles, onOpen: _show, onAll: () => setState(() => _allFiles = !_allFiles)),
                  ],
                ),
              ),
            ),
            if (_allFiles && files != null)
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 8),
                sliver: SliverFixedExtentList.builder(
                  itemExtent: 40,
                  itemCount: files.length,
                  itemBuilder: (_, i) => FileLine(files[i], on: files[i].path == diff?.path, onTap: () => _show(files[i].path)),
                ),
              )
            else ...[
              const SliverPadding(
                padding: EdgeInsets.only(top: 14, bottom: 6),
                sliver: SliverToBoxAdapter(
                  child: SizedBox(height: 1.5, child: ColoredBox(color: Ink.hairline)),
                ),
              ),
              if (_trouble ?? (files != null && files.isEmpty ? 'There are no changed files in it.' : null) case final text?)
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
                DiffLines(diff: diff, sideways: _sideways, split: split, onAll: () => _show(diff.path, all: true), pictures: () => widget.pictures(diff.path)),
              ],
            ],
            const SliverPadding(padding: EdgeInsets.only(bottom: 32)),
          ],
        ),
      ),
    );
  }
}
