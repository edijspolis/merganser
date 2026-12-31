import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../look/ink.dart';
import '../look/menu.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/shell.dart';
import '../model/words.dart';

/// The open repositories along the top of the window, when there is more than one.
class TabStrip extends StatefulWidget {
  const TabStrip(this.shell, {super.key});
  final Shell shell;
  static const height = 46.0;

  @override
  State<TabStrip> createState() => _TabStripState();
}

class _TabStripState extends State<TabStrip> {
  final _scroll = ScrollController();
  RepoTab? _shown;
  Shell get shell => widget.shell;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Brings the tab on screen into view.
  void _reveal(int at, double wide) => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || !_scroll.hasClients) return;
    final view = _scroll.position, from = at * wide;
    if (from < view.pixels) return _scroll.jumpTo(from);
    if (from + wide > view.pixels + view.viewportDimension) _scroll.jumpTo(min(view.maxScrollExtent, from + wide - view.viewportDimension));
  });

  @override
  Widget build(BuildContext context) => Container(
    height: TabStrip.height,
    color: Ink.night,
    padding: const EdgeInsets.only(left: 12, right: 8),
    child: LayoutBuilder(
      builder: (context, box) {
        final tabs = shell.tabs, on = shell.tab, wide = ((box.maxWidth - 44) / tabs.length).clamp(150.0, 230.0);
        if (!identical(on, _shown)) {
          _shown = on;
          if (on != null) _reveal(tabs.indexOf(on), wide);
        }
        return Row(
          children: [
            Flexible(
              child: SizedBox(
                width: wide * tabs.length,
                child: ListView.builder(
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  itemExtent: wide,
                  itemCount: tabs.length,
                  itemBuilder: (_, i) => Padding(
                    padding: const EdgeInsets.fromLTRB(0, 6, 4, 6),
                    child: _Tab(shell, tabs[i], on: identical(tabs[i], on)),
                  ),
                ),
              ),
            ),
            Tap(
              onTap: shell.showLibrary,
              label: 'Open another repository',
              tip: 'Open another repository',
              radius: 10,
              hover: Ink.pill,
              child: const SizedBox(width: 36, height: 34, child: Center(child: MarkIcon(Mark.plus, size: 14))),
            ),
          ],
        );
      },
    ),
  );
}

class _Tab extends StatelessWidget {
  const _Tab(this.shell, this.tab, {required this.on});
  final Shell shell;
  final RepoTab tab;
  final bool on;

  @override
  Widget build(BuildContext context) {
    // two of the same name are told apart by where they are
    final same = shell.tabs.where((t) => t.name == tab.name).length > 1, where = same ? ', ${baseName(folderName(tab.path))}' : '';
    final color = on ? Ink.night : Ink.calm;
    return Listener(
      onPointerDown: (e) => e.buttons == kMiddleMouseButton ? shell.closeTab(tab) : null,
      child: Container(
        decoration: BoxDecoration(color: on ? Ink.foam : Ink.field, borderRadius: BorderRadius.circular(10)),
        child: Row(
          children: [
            Expanded(
              child: Tap(
                onTap: () => shell.showTab(tab),
                onRightTap: (at) => showPaperMenu(context, [
                  MenuEntry('Close', note: 'Ctrl+W closes the one on screen', onTap: () => shell.closeTab(tab)),
                  if (shell.tabs.length > 1) MenuEntry('Close the others', onTap: () => shell.closeOthers(tab)),
                  if (shell.closedTab case final path?) MenuEntry('Reopen ${baseName(path)}', note: 'Ctrl+Shift+T', onTap: shell.reopenTab),
                ], at: at),
                selected: on,
                tip: tab.path,
                hover: on ? const Color(0x00000000) : Ink.pill,
                radius: 10,
                inset: true,
                padding: const EdgeInsets.only(left: 14, right: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${tab.name}$where',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Type.ui(size: 15, weight: on ? FontWeight.w600 : FontWeight.w500, color: color),
                      ),
                    ),
                    if (tab.desk?.busy != null || shell.opening == tab.path) Dots(color: color),
                  ],
                ),
              ),
            ),
            Tap(
              onTap: () => shell.closeTab(tab),
              label: 'Close ${tab.name}',
              radius: 8,
              hover: on ? const Color(0x22000000) : Ink.pill,
              inset: true,
              child: SizedBox(
                width: 30,
                height: 30,
                child: Center(child: MarkIcon(Mark.close, size: 10, color: color)),
              ),
            ),
            const SizedBox(width: 2),
          ],
        ),
      ),
    );
  }
}
