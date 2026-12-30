import 'package:flutter/widgets.dart';

import '../look/field.dart';
import '../look/ink.dart';
import '../look/logo.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/filter.dart';
import '../model/shell.dart';
import '../model/words.dart';

/// Below this width the filter sits next to the branches instead of in the header.
const narrowWindow = 1180.0;

/// The top of the water: which repository, which screen, and the filter.
class Header extends StatelessWidget {
  const Header({super.key, required this.shell, required this.filter});
  final Shell shell;

  /// The filter, when it belongs up here.
  final Widget? filter;

  @override
  Widget build(BuildContext context) {
    final desk = shell.desk;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
      child: LayoutBuilder(
        builder: (context, box) {
          if (shell.screen == Screen.repositories) {
            return SizedBox(
              height: 48,
              child: Align(alignment: Alignment.centerLeft, child: desk == null ? null : _back(desk, box.maxWidth)),
            );
          }
          final merging = desk!.merging, room = box.maxWidth, repo = _repository(desk, room), tabs = _tabs(desk, merging);
          if (room < 420) return Wrap(spacing: 16, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [repo, tabs]);
          return Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(child: repo),
                    const SizedBox(width: 16),
                    tabs,
                  ],
                ),
              ),
              if (filter != null) ...[const SizedBox(width: 16), SizedBox(width: (room * .31).clamp(160, 250), child: filter)],
            ],
          );
        },
      ),
    );
  }

  Widget _back(Desk desk, double room) => Tap(
    onTap: () => shell.goTo(desk.place),
    radius: 16,
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: SizedBox(
      height: 48,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const MarkIcon(Mark.back),
          const SizedBox(width: 10),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: room - 60),
            child: Text(
              'Back to ${desk.name}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Type.ui(weight: FontWeight.w600),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _repository(Desk desk, double room) {
    final showName = room > 560;
    return Tap(
      onTap: shell.showLibrary,
      label: '${desk.name}, all repositories',
      tip: showName ? 'All repositories' : '${desk.name}, all repositories',
      radius: 16,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Logo(),
          if (showName) ...[
            const SizedBox(width: 12),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    desk.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Type.display(22, weight: FontWeight.w700, height: 1.1),
                  ),
                  if (desk.server case final server?)
                    Text(
                      desk.cutOff ? 'Connecting to $server again' : 'on $server',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Type.ui(size: 13, height: 1.3, color: desk.cutOff ? Ink.minusOnWater : Ink.haze),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(width: 12),
          const MarkIcon(Mark.chevron, size: 16, width: 2.4),
        ],
      ),
    );
  }

  Widget _tabs(Desk desk, bool merging) => Semantics(
    container: true,
    explicitChildNodes: true,
    label: 'Screens',
    child: Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: Ink.field, borderRadius: BorderRadius.circular(99)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 2,
        children: [
          _tab('History', Place.history),
          _tab('Changes', Place.changes, count: desk.changes?.length ?? 0),
          if (merging) _tab(_title(underwayWord(desk.state.underway)), Place.merge),
        ],
      ),
    ),
  );

  static String _title(String word) => word[0].toUpperCase() + word.substring(1);

  Widget _tab(String text, Place place, {int count = 0}) {
    final on = shell.desk!.place == place, color = on ? Ink.night : const Color(0xffd5e7e0);
    return Tap(
      onTap: () => shell.goTo(place),
      selected: on,
      color: on ? Ink.foam : null,
      radius: 99,
      height: 44,
      padding: EdgeInsets.only(left: 18, right: count > 0 ? 16 : 18),
      center: true,
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(text: text),
            if (count > 0)
              TextSpan(
                text: ' ${grouped(count)}',
                style: Type.ui(weight: FontWeight.w500, color: color.withValues(alpha: .75)),
              ),
          ],
        ),
        maxLines: 1,
        style: Type.ui(weight: FontWeight.w600, color: color),
      ),
    );
  }
}

/// Finds commits in the history as you type.
class FilterField extends StatelessWidget {
  const FilterField({super.key, required this.desk, required this.controller, required this.focus, required this.onNext, required this.onCode, required this.onForm, this.height = 48});
  final Desk desk;
  final TextEditingController controller;
  final FocusNode focus;

  /// Enter goes to the next commit that matches.
  final VoidCallback onNext;

  /// Looks for the text in what the commits changed instead.
  final VoidCallback onCode;
  final double height;

  /// Opens the form that writes a filter for you.
  final VoidCallback onForm;

  @override
  Widget build(BuildContext context) {
    final hits = desk.hits, what = CommitFilter.parse(desk.filter);
    return FieldFrame(
      height: height,
      radius: 99,
      fill: null,
      padding: const EdgeInsets.only(left: 6, right: 14),
      child: LayoutBuilder(
        builder: (context, box) => Row(
          children: [
            Tap(
              onTap: onForm,
              label: 'Filter by author, date or file',
              tip: 'Filter by author, date or file',
              radius: 99,
              height: 34,
              color: what.onlyWords ? null : Ink.pill,
              child: SizedBox(
                width: 34,
                child: Center(child: MarkIcon(Mark.funnel, width: 2, color: what.onlyWords ? Ink.haze : Ink.foam)),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Field(
                controller: controller,
                focus: focus,
                label: 'Filter commits',
                hint: 'Filter commits',
                onChanged: desk.search,
                onSubmitted: (_) {
                  onNext();
                  focus.requestFocus();
                },
              ),
            ),
            if (desk.searching) ...[
              const SizedBox(width: 8),
              const Dots(color: Ink.haze),
            ] else if (what.unclear) ...[
              const SizedBox(width: 8),
              Tap(
                onTap: onForm,
                label: 'Which day? Write it like 2026-12-31',
                tip: 'Write a day like 2026-12-31, yesterday or 7d',
                color: Ink.pill,
                radius: 99,
                height: 30,
                center: true,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  'Which day?',
                  style: Type.ui(size: 14, weight: FontWeight.w600, color: Ink.foam),
                ),
              ),
            ] else if (hits != null) ...[
              const SizedBox(width: 8),
              if (hits.isEmpty && what.onlyWords)
                Tap(
                  onTap: onCode,
                  label: 'None. Search the code instead',
                  tip: 'No message, author or hash has this. Look for it in the code of all commits',
                  color: Ink.pill,
                  radius: 99,
                  height: 30,
                  center: true,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text(
                    box.maxWidth < 210 ? 'Code' : 'Search code',
                    style: Type.ui(size: 14, weight: FontWeight.w600, color: Ink.foam),
                  ),
                )
              else
                Semantics(
                  liveRegion: true,
                  child: Text('${hits.isEmpty ? 'None' : grouped(hits.length)} found', style: Type.ui(size: 14, color: Ink.haze)),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
