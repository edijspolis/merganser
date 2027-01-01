import 'dart:math';

import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/code.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../model/folders.dart';
import '../model/settings.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';

/// How far in something stands that is in so many folders. Very deep ones don't go on forever.
double folderIndent(int depth) => min(depth, 6) * 18;

/// All files of a commit, or of whatever else can only be looked at, in one list or in their folders. It is a sliver.
class FilesList extends StatefulWidget {
  const FilesList({super.key, required this.shell, required this.files, required this.open, required this.folds, required this.onOpen, this.onMenu});
  final Shell shell;
  final List<FileInfo> files;

  /// The path of the file whose lines are shown.
  final String? open;

  /// The folded folders. They outlive this list, which goes away while lines are shown.
  final Set<String> folds;
  final ValueChanged<String> onOpen;

  /// A click with the right button on a file, and where.
  final void Function(FileInfo f, Offset at)? onMenu;

  @override
  State<FilesList> createState() => _FilesListState();
}

class _FilesListState extends State<FilesList> {
  List<ListLine>? _lines;

  @override
  void didUpdateWidget(FilesList old) {
    super.didUpdateWidget(old);
    if (!identical(old.files, widget.files)) _lines = null;
  }

  void _fold(VoidCallback change) => setState(() {
    change();
    _lines = null;
  });

  /// Every folder that can be folded, also those in folded ones.
  Iterable<String> get _folders => folderLines([for (final f in widget.files) f.path], const {}).whereType<FolderHead>().map((h) => h.path);

  @override
  Widget build(BuildContext context) {
    final inFolders = widget.shell.settings.rows == FileRows.folders, files = widget.files;
    final lines = inFolders ? _lines ??= folderLines([for (final f in widget.files) f.path], widget.folds) : null;
    return SliverMainAxisGroup(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(40, 16, 40, 4),
          sliver: SliverToBoxAdapter(
            child: SelectionOff(
              child: Align(
                alignment: Alignment.centerLeft,
                child: Choices(const {false: 'One list', true: 'Folders'}, value: inFolders, onPick: widget.shell.showFolders),
              ),
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 8),
          sliver: SliverFixedExtentList.builder(
            itemExtent: 40,
            itemCount: lines?.length ?? files.length,
            itemBuilder: (_, i) => switch (lines?[i]) {
              null => _file(files[i], null),
              ListedFile(:final at, :final depth) => _file(files[at], depth),
              final FolderHead h => _folder(h),
            },
          ),
        ),
      ],
    );
  }

  Widget _file(FileInfo f, int? depth) =>
      FileLine(f, depth: depth, on: f.path == widget.open, onTap: () => widget.onOpen(f.path), onRightTap: widget.onMenu == null ? null : (at) => widget.onMenu!(f, at));

  Widget _folder(FolderHead h) => SelectionOff(
    child: Semantics(
      expanded: !h.folded,
      child: Tap(
        onTap: () => _fold(() => h.folded ? widget.folds.remove(h.path) : widget.folds.add(h.path)),
        onRightTap: (at) => showPaperMenu(context, at: at, width: 280, title: h.path, [
          MenuEntry('Fold all folders', onTap: () => _fold(() => widget.folds.addAll(_folders))),
          if (widget.folds.isNotEmpty) MenuEntry('Unfold all folders', onTap: () => _fold(widget.folds.clear)),
        ]),
        hover: Ink.soft,
        radius: 12,
        inset: true,
        padding: EdgeInsets.only(left: 14 + folderIndent(h.depth), right: 22),
        child: Row(
          children: [
            RotatedBox(
              quarterTurns: h.folded ? 3 : 0,
              child: MarkIcon(Mark.chevron, size: 12, color: Ink.dim),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                h.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.ui(weight: FontWeight.w600, color: Ink.dim),
              ),
            ),
            const SizedBox(width: 12),
            Text(plural(h.length, 'file'), style: Type.ui(size: 14, color: Ink.dim)),
          ],
        ),
      ),
    ),
  );
}
