import 'dart:async';

import 'package:flutter/widgets.dart';

import 'app.dart';
import 'engine/frb_generated.dart';
import 'look/motion.dart';
import 'model/settings.dart';
import 'model/shell.dart';

/// Opens the repository given on the command line, or the one that was open last.
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  final settings = Settings(Settings.usualFolder())..load();
  final motion = Motion()..still = settings.stillWater || WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations;
  final shell = Shell(settings);
  runApp(MerganserApp(shell: shell, motion: motion));
  final path = args.where((a) => !a.startsWith('-')).firstOrNull ?? settings.last;
  if (path != null) unawaited(shell.open(path));
}
