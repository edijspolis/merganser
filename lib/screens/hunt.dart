import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/ink.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../model/desk.dart';
import '../model/words.dart';

/// What you found out about a commit, as a sign on its row.
class HuntSign extends StatelessWidget {
  const HuntSign(this.mark, {super.key, required this.onPaper});
  final HuntMark mark;
  final bool onPaper;

  static String word(HuntMark m) => switch (m) {
    HuntMark.works => 'works',
    HuntMark.broken => 'broken',
    HuntMark.skip => 'couldn\'t be tried',
  };

  @override
  Widget build(BuildContext context) => MarkIcon(
    switch (mark) {
      HuntMark.works => Mark.circleTick,
      HuntMark.broken => Mark.circleCross,
      HuntMark.skip => Mark.circleDash,
    },
    size: 18,
    width: 1.8,
    color: switch (mark) {
      HuntMark.works => onPaper ? Ink.plus : Ink.plusOnWater,
      HuntMark.broken => onPaper ? Ink.minus : Ink.minusOnWater,
      HuntMark.skip => onPaper ? Ink.dim : Ink.haze,
    },
  );
}

/// The search for the commit that broke something: what to try now, and what came of it.
class HuntBar extends StatelessWidget {
  const HuntBar({super.key, required this.desk, required this.onShow});
  final Desk desk;
  final void Function(String id) onShow;

  /// What a commit says, as far as it is known.
  String _title(String? id) {
    final row = id == null ? null : desk.rowOf(id), text = row == null ? '' : desk.row(row).summary;
    return text.isEmpty ? (id == null ? 'it' : id.substring(0, 7)) : '"$text"';
  }

  @override
  Widget build(BuildContext context) {
    final h = desk.hunt!, able = desk.busy == null, at = h.at, found = h.found;
    final trying = found == null && h.either.isEmpty && h.broken != null && h.works.isNotEmpty;
    final (title, about) = found != null
        ? ('${_title(found)} broke it', 'Everything before it works. ${desk.goHome} when you\'ve seen enough.')
        : h.either.isNotEmpty
        ? ('One of these ${h.either.length} broke it', 'They couldn\'t be tried, so that is as close as it gets.')
        : trying
        ? (
            'Does ${_title(at)} work?',
            'Your files are at this commit now, so try it. ${plural(h.left, 'commit')} may still be the one, ${h.steps == 1 ? 'so this is the last try' : 'and it takes about ${h.steps} tries'}.',
          )
        : (h.broken == null ? 'Pick a commit that is broken' : 'Pick an older commit that still worked', 'Then say so next to the commit.');
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 6, 20, 6),
      padding: const EdgeInsets.fromLTRB(18, 14, 14, 14),
      decoration: BoxDecoration(
        color: Ink.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Ink.fieldLine, width: 1.5),
      ),
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        label: 'Looking for what broke',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Type.ui(size: 18, weight: FontWeight.w700, height: 1.3),
            ),
            const SizedBox(height: 2),
            Text(about, style: Type.ui(size: 14, color: Ink.mist)),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (trying && at != null) ...[
                  _button('It works', able ? () => desk.markHunt(at, HuntMark.works) : null, mark: HuntMark.works),
                  _button('It\'s broken', able ? () => desk.markHunt(at, HuntMark.broken) : null, mark: HuntMark.broken),
                  _button('Can\'t tell', able ? () => desk.markHunt(at, HuntMark.skip) : null, tip: 'Skips this commit and tries one next to it'),
                ],
                if (found != null) _button('Show it', () => onShow(found)),
                if (h.back) _button('Take back', able ? desk.backHunt : null, tip: 'Takes your last answer back'),
                _button(desk.goHome, able ? desk.stopHunt : null, tip: 'Ends the search'),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _button(String text, VoidCallback? onTap, {HuntMark? mark, String? tip}) => Tap(
    onTap: onTap,
    tip: tip,
    color: Ink.tile,
    height: 44,
    padding: const EdgeInsets.symmetric(horizontal: 15),
    center: true,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 8,
      children: [
        if (mark != null) HuntSign(mark, onPaper: false),
        Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Type.ui(weight: FontWeight.w600, color: onTap == null ? Ink.haze : Ink.foam),
        ),
      ],
    ),
  );
}
