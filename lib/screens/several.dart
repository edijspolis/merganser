import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/ink.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';

/// Several commits that were picked together, and what can be done with all of them.
class SeveralSheet extends StatelessWidget {
  const SeveralSheet({super.key, required this.shell, required this.desk});
  final Shell shell;
  final Desk desk;

  @override
  Widget build(BuildContext context) {
    // newest first, like everywhere
    final all = desk.pickedRows, free = desk.busy == null && desk.hunt == null && !desk.merging;
    final copies = all.where((c) => !c.mine && c.parents < 2).toList(), back = all.where((c) => c.mine && c.parents > 0).toList();
    final merges = all.where((c) => !c.mine && c.parents > 1).length;
    String some(List<CommitRow> which) => which.length == all.length ? '' : '${which.length} ';
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(40, 96, 40, 22),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(plural(all.length, 'commit'), style: Type.display(headingSize(context), color: Ink.ink)),
                const SizedBox(height: 10),
                Text('Hold Ctrl and click to add or leave out single ones.', style: Type.ui(color: Ink.dim)),
                const SizedBox(height: 20),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (copies.isNotEmpty) PaperButton('Cherry-pick ${some(copies)}onto ${desk.hereName}', solid: true, onTap: free ? () => desk.cherryPickAll([...copies.reversed]) : null),
                    if (back.isNotEmpty) PaperButton('Revert ${some(back)}'.trim(), solid: copies.isEmpty, onTap: free ? () => desk.revertAll(back) : null),
                    if (all case [final newer, final older])
                      PaperButton('Compare them', onTap: () => shell.compare?.call(Version.commit(older.id, older.summary), Version.commit(newer.id, newer.summary))),
                    if (all.any((c) => c.parents < 2))
                      PaperButton(
                        'Save as a patch',
                        onTap: () => shell.savePatch(
                          desk,
                          ids: [
                            for (final c in all.reversed)
                              if (c.parents < 2) c.id,
                          ],
                          name: all.last.summary,
                        ),
                      ),
                    PaperButton(
                      'Copy the hashes',
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: all.map((c) => c.id).join('\n')));
                        shell.say(Message('Copied ${all.length} hashes'));
                      },
                    ),
                    PaperButton('Pick none', onTap: () => desk.select(all.first.id)),
                  ],
                ),
                if (merges > 0) ...[
                  const SizedBox(height: 14),
                  Text('${merges == 1 ? 'A merge' : '$merges merges'} can\'t be cherry-picked and ${merges == 1 ? 'stays' : 'stay'} behind.', style: Type.ui(size: 15, color: Ink.dim)),
                ],
              ],
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: SizedBox(height: 1.5, child: ColoredBox(color: Ink.hairline)),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 40),
          sliver: SliverFixedExtentList.builder(itemExtent: 60, itemCount: all.length, itemBuilder: (_, i) => _line(all[i])),
        ),
      ],
    );
  }

  Widget _line(CommitRow c) => Row(
    children: [
      Expanded(
        child: Tap(
          onTap: () => desk.select(c.id),
          tip: 'Look at this one only',
          hover: Ink.soft,
          radius: 16,
          inset: true,
          height: 60,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                c.summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
              ),
              Text(
                '${c.you ? 'You' : c.author}, ${ago(c.time)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.ui(size: 14, color: Ink.dim),
              ),
            ],
          ),
        ),
      ),
      Tap(
        onTap: () => desk.togglePick(c.id),
        label: 'Leave out ${c.summary}',
        tip: 'Leave it out',
        hover: Ink.soft,
        radius: 14,
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Center(widthFactor: 1, child: MarkIcon(Mark.close, size: 14, color: Ink.dim)),
      ),
    ],
  );
}
