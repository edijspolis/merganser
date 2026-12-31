import 'package:material_ui/material_ui.dart' hide Ink;

import 'ink.dart';
import 'motion.dart';
import 'tap.dart';

/// What all menus and paper dialogs open in.
final paperStage = GlobalKey<NavigatorState>();

/// Where to open something from. A menu stays open while the screen behind it changes, such as when another program
/// switches the branch, and what the menu belonged to may be gone by the time you pick something.
BuildContext _standing(BuildContext context) => context.mounted ? context : paperStage.currentContext ?? context;

class MenuEntry {
  const MenuEntry(this.title, {this.note = '', required this.onTap, this.starts = false}) : ways = const [];

  /// Opens a menu of its own with these, in the same place.
  const MenuEntry.ways(this.title, this.ways, {this.note = '', this.starts = false}) : onTap = _nothing;
  static void _nothing() {}

  final String title, note;
  final VoidCallback onTap;
  final List<MenuEntry> ways;

  /// The same entry, but [how] decides what happens around it.
  MenuEntry inside(void Function(VoidCallback act) how) =>
      ways.isEmpty ? MenuEntry(title, note: note, onTap: () => how(onTap), starts: starts) : MenuEntry.ways(title, [for (final w in ways) w.inside(how)], note: note, starts: starts);

  /// A line sets it and those after it apart from the ones before.
  final bool starts;

  /// One list out of several, with lines in between.
  static List<MenuEntry> groups(List<List<MenuEntry>> all) => [
    for (final (i, g) in all.where((g) => g.isNotEmpty).indexed)
      for (final (j, e) in g.indexed)
        e.ways.isEmpty ? MenuEntry(e.title, note: e.note, onTap: e.onTap, starts: i > 0 && j == 0) : MenuEntry.ways(e.title, e.ways, note: e.note, starts: i > 0 && j == 0),
  ];
}

/// Opens a small paper menu under the widget `context` belongs to, or at a point of the screen. A long one is [brief]:
/// it leaves out the notes. The [title] says what it is about.
Future<void> showPaperMenu(BuildContext context, List<MenuEntry> entries, {Offset? at, double width = 312, double? rightEdge, bool brief = false, String? title}) {
  Rect under() {
    final box = context.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  final anchor = at == null ? under() : at & Size.zero;
  return Navigator.of(context).push(_MenuRoute(anchor, entries, width, rightEdge, brief, title, MotionScope.time(context, 250)));
}

class _MenuRoute extends PopupRoute<void> {
  _MenuRoute(this.anchor, this.entries, this.width, this.rightEdge, this.brief, this.title, this.transitionDuration);
  final Rect anchor;
  final List<MenuEntry> entries;
  final double width;
  final double? rightEdge;
  final bool brief;
  final String? title;

  @override
  final Duration transitionDuration;
  @override
  Duration get reverseTransitionDuration => Duration.zero;
  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => true;
  @override
  String get barrierLabel => 'Close menu';

  @override
  Widget buildPage(BuildContext context, Animation<double> a, Animation<double> _) {
    final ease = CurvedAnimation(parent: a, curve: Curves.ease);
    return CustomSingleChildLayout(
      delegate: _MenuPlace(anchor, rightEdge),
      child: FadeTransition(
        opacity: ease,
        child: AnimatedBuilder(
          animation: ease,
          builder: (_, child) => Transform.translate(offset: Offset(0, 16 * (1 - ease.value)), child: child),
          child: Ground(
            paper: true,
            child: Container(
              width: width,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Ink.paper,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Ink.hairline, width: 1.5),
                boxShadow: const [BoxShadow(color: Color(0x73000000), blurRadius: 50, offset: Offset(0, 20))],
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (title case final title?)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Type.ui(size: 14, color: Ink.dim),
                        ),
                      ),
                    for (final (i, e) in entries.indexed) ...[
                      if (e.starts) Container(height: 1.5, color: Ink.hairline, margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 5)),
                      Tap(
                        autofocus: i == 0,
                        onTap: () {
                          final navigator = Navigator.of(context)..pop();
                          e.ways.isEmpty ? e.onTap() : navigator.push(_MenuRoute(anchor, e.ways, width, rightEdge, brief, e.title, transitionDuration));
                        },
                        hover: Ink.soft,
                        radius: 13,
                        inset: true,
                        padding: EdgeInsets.symmetric(horizontal: 14, vertical: brief ? 6 : 11),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              e.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
                            ),
                            if (e.note.isNotEmpty && !brief) Text(e.note, style: Type.ui(size: 14, color: Ink.dim)),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MenuPlace extends SingleChildLayoutDelegate {
  _MenuPlace(this.anchor, this.rightEdge);
  final Rect anchor;
  final double? rightEdge;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints c) => BoxConstraints(maxWidth: c.maxWidth - 32, maxHeight: c.maxHeight - 32);

  @override
  Offset getPositionForChild(Size size, Size child) {
    final right = (rightEdge ?? size.width - 16) - child.width;
    final x = anchor.left > right ? right : anchor.left;
    var y = anchor.bottom + (anchor.height > 0 ? 8 : 2);
    if (y + child.height > size.height - 16) y = anchor.top - child.height - (anchor.height > 0 ? 8 : 2);
    return Offset(x < 16 ? 16 : x, y < 16 ? 16 : y);
  }

  @override
  bool shouldRelayout(_MenuPlace old) => old.anchor != anchor || old.rightEdge != rightEdge;
}

/// Shows a paper dialog near the top of the window, over darkened water.
Future<T?> showPaper<T>(BuildContext context, {required String label, double width = 680, required WidgetBuilder builder}) {
  context = _standing(context);
  final time = MotionScope.time(context, 250);
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: const Color(0xa802120f),
    transitionDuration: time,
    transitionBuilder: (_, a, _, child) {
      final ease = CurvedAnimation(parent: a, curve: Curves.ease);
      return FadeTransition(
        opacity: ease,
        child: AnimatedBuilder(
          animation: ease,
          builder: (_, child) => Transform.translate(offset: Offset(0, 16 * (1 - ease.value)), child: child),
          child: child,
        ),
      );
    },
    pageBuilder: (context, _, _) => Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 84, 16, 16),
        child: Ground(
          paper: true,
          child: Semantics(
            scopesRoute: true,
            namesRoute: true,
            explicitChildNodes: true,
            label: label,
            child: Container(
              constraints: BoxConstraints(maxWidth: width),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: Ink.paper,
                borderRadius: BorderRadius.circular(26),
                boxShadow: const [BoxShadow(color: Color(0x80000000), blurRadius: 80, offset: Offset(0, 30))],
              ),
              child: Material(
                type: MaterialType.transparency,
                child: DefaultTextStyle(
                  style: Type.ui(color: Ink.ink),
                  child: Builder(builder: builder),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
