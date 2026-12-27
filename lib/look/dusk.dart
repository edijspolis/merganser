import 'package:flutter/widgets.dart';

import '../model/settings.dart';
import '../model/shell.dart';
import 'ink.dart';

/// Turns day into night and back, as Settings or the system want it.
class Dusk extends StatefulWidget {
  const Dusk({super.key, required this.shell, required this.builder});
  final Shell shell;
  final WidgetBuilder builder;

  @override
  State<Dusk> createState() => _DuskState();
}

class _DuskState extends State<Dusk> with WidgetsBindingObserver {
  bool get _wanted => switch (widget.shell.settings.light) {
    Light.day => false,
    Light.night => true,
    Light.system => WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark,
  };

  @override
  void initState() {
    super.initState();
    Ink.dark = _wanted;
    WidgetsBinding.instance.addObserver(this);
    widget.shell.addListener(_look);
  }

  @override
  void dispose() {
    widget.shell.removeListener(_look);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() => _look();

  void _look() {
    if (Ink.dark == _wanted) return;
    Ink.dark = _wanted;
    // the colours aren't handed down, so that everything can use them; all of it has to be built and painted again
    void build(Element e) {
      e.markNeedsBuild();
      e.visitChildren(build);
    }

    void paint(RenderObject o) {
      o.markNeedsPaint();
      o.visitChildren(paint);
    }

    build(context as Element);
    if (context.findRenderObject() case final o?) paint(o);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}
