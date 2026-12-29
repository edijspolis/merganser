import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/ink.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_menu.dart';
import 'commit_sheet.dart';

/// Several commits that were picked together, and what can be done with all of them.
class SeveralSheet extends StatelessWidget {
  const SeveralSheet({super.key, required this.shell, required this.desk});
  final Shell shell;
  final Desk desk;

  @override
  Widget build(BuildContext context) {
    // newest first, like everywhere
    final all = desk.pickedRows, merges = all.where((c) => !c.mine && c.parents > 1).length;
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
                  children: [for (final t in together(shell, desk)) PaperButton(t.name, solid: t.solid, onTap: t.act)],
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
