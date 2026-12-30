import 'package:material_ui/material_ui.dart' hide Ink;

import 'look/dusk.dart';
import 'look/ink.dart';
import 'look/menu.dart';
import 'look/motion.dart';
import 'look/zoom.dart';
import 'model/shell.dart';
import 'screens/frame.dart';

class MerganserApp extends StatelessWidget {
  const MerganserApp({super.key, required this.shell, required this.motion});
  final Shell shell;
  final Motion motion;

  @override
  Widget build(BuildContext context) => Dusk(shell: shell, builder: _app);

  Widget _app(BuildContext context) => MaterialApp(
    title: 'Merganser',
    navigatorKey: paperStage,
    debugShowCheckedModeBanner: false,
    // for the little menu to copy and paste
    theme: ThemeData(
      brightness: Ink.dark ? Brightness.dark : Brightness.light,
      fontFamily: 'Funnel Sans',
      splashFactory: NoSplash.splashFactory,
      textSelectionTheme: const TextSelectionThemeData(selectionColor: Color(0x6627c2ae), cursorColor: Ink.ringOnWater, selectionHandleColor: Ink.accent),
    ),
    builder: (context, child) => Zoomed(
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.2,
        child: MotionScope(
          motion: motion,
          child: Material(
            color: Ink.deep,
            child: DefaultTextStyle(
              style: Type.ui(color: Ink.foam),
              child: child!,
            ),
          ),
        ),
      ),
    ),
    themeAnimationDuration: Duration.zero,
    home: Frame(shell: shell),
  );
}
