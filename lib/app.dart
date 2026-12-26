import 'package:material_ui/material_ui.dart' hide Ink;

import 'look/ink.dart';
import 'look/motion.dart';
import 'model/shell.dart';
import 'screens/frame.dart';

class MerganserApp extends StatelessWidget {
  const MerganserApp({super.key, required this.shell, required this.motion});
  final Shell shell;
  final Motion motion;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Merganser',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      fontFamily: 'Funnel Sans',
      splashFactory: NoSplash.splashFactory,
      textSelectionTheme: const TextSelectionThemeData(selectionColor: Color(0x6627c2ae), cursorColor: Ink.ringOnWater, selectionHandleColor: Ink.accent),
    ),
    builder: (context, child) => MediaQuery.withClampedTextScaling(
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
    home: Frame(shell: shell),
  );
}
