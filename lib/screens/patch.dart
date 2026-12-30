import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';

/// Asks for a patch file, and shows what is in it before anything happens.
Future<void> choosePatch(BuildContext context, Shell shell) async {
  final from = await shell.askFile();
  if (from == null || shell.desk == null || paperStage.currentContext == null) return;
  // what asked may be gone by the time you chose one
  await showPaper(paperStage.currentContext!, label: 'Apply a patch', width: 680, builder: (_) => _Patch(shell, shell.desk!, from));
}

class _Patch extends StatefulWidget {
  const _Patch(this.shell, this.desk, this.from);
  final Shell shell;
  final Desk desk;
  final String from;

  @override
  State<_Patch> createState() => _PatchState();
}

class _PatchState extends State<_Patch> {
  PatchInfo? _patch;
  String? _trouble;

  @override
  void initState() {
    super.initState();
    widget.desk.session
        .readPatch(from: widget.from)
        .then(
          (p) {
            if (mounted) setState(() => _patch = p);
          },
          onError: (Object e) {
            if (mounted) setState(() => _trouble = (e as Problem).message);
          },
        );
  }

  void _go(bool commits) {
    Navigator.of(context).pop();
    widget.desk.applyPatch(widget.from, _patch!, commits: commits);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.shell,
    builder: (context, _) {
      final p = _patch, letters = p?.letters ?? const [], dim = Type.ui(color: Ink.dim);
      final able = p != null && widget.desk.busy == null && !widget.desk.merging && widget.desk.hunt == null;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 24, 28, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  baseName(widget.from),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.display(28, color: Ink.ink),
                ),
                const SizedBox(height: 6),
                if (_trouble case final t?)
                  Text(t, style: Type.ui(color: Ink.minus))
                else if (p == null)
                  const Reading('Reading the patch')
                else
                  Text(letters.isEmpty ? 'It changes ${plural(p.files.length, 'file')}.' : 'It holds ${plural(letters.length, 'commit')} and changes ${plural(p.files.length, 'file')}.', style: dim),
              ],
            ),
          ),
          if (p != null)
            Flexible(
              child: CustomScrollView(
                shrinkWrap: true,
                slivers: [
                  if (letters.isNotEmpty)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(28, 0, 28, 12),
                      sliver: SliverList.builder(
                        itemCount: letters.length,
                        itemBuilder: (_, i) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 5),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                letters[i].title,
                                style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
                              ),
                              Text(letters[i].author, style: Type.ui(size: 14, color: Ink.dim)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(28, 0, 28, 14),
                    sliver: SliverList.builder(itemCount: p.files.length, itemBuilder: (_, i) => _file(p.files[i])),
                  ),
                ],
              ),
            ),
          Container(height: 1.5, color: Ink.hairline),
          if (p?.trouble case final t?)
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 14, 28, 0),
              child: Text('It doesn\'t fit the files as they are now. $t${letters.isEmpty ? '' : ' As commits it may still work, as git then tries to merge.'}', style: Type.ui(color: Ink.ink)),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (letters.isNotEmpty) PaperButton(letters.length == 1 ? 'Add the commit' : 'Add the ${letters.length} commits', accent: true, onTap: able ? () => _go(true) : null),
                if (p != null && p.trouble == null) PaperButton('Only change the files', accent: letters.isEmpty, onTap: able ? () => _go(false) : null),
                PaperButton('Close', onTap: () => Navigator.of(context).pop()),
              ],
            ),
          ),
        ],
      );
    },
  );

  Widget _file(PatchedFile f) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      spacing: 12,
      children: [
        Expanded(
          child: Text(
            f.path,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Type.ui(size: 15, color: Ink.ink),
          ),
        ),
        if (f.binary)
          Text('binary', style: Type.ui(size: 14, color: Ink.dim))
        else ...[
          Text('+${grouped(f.added)}', style: Type.mono(14, color: Ink.plus)),
          Text('-${grouped(f.removed)}', style: Type.mono(14, color: Ink.minus)),
        ],
      ],
    ),
  );
}
