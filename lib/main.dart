import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;

import 'app.dart';
import 'engine/frb_generated.dart';
import 'look/motion.dart';
import 'look/zoom.dart';
import 'model/settings.dart';
import 'model/shell.dart';

/// Opens the repository given on the command line, or the one that was open last.
Future<void> main(List<String> args) async {
  final zoom = ZoomBinding.ensure();
  await RustLib.init(externalLibrary: _engine());
  final settings = Settings(Settings.usualFolder())..load();
  zoom.wanted = settings.textSize / 100;
  final motion = Motion()..still = settings.stillWater || WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations;
  final shell = Shell(settings);
  runApp(MerganserApp(shell: shell, motion: motion));
  final path = args.where((a) => !a.startsWith('-')).firstOrNull ?? settings.last;
  if (path != null) unawaited(shell.open(path));
}

/// The engine that came with the app. Left to itself, the bridge would first look in the folder the app was started
/// from, and `merganser .` in someone else's repository would run whatever they put there.
ExternalLibrary _engine() {
  final here = File(Platform.resolvedExecutable).parent.path;
  return ExternalLibrary.open(
    Platform.isWindows
        ? '$here\\merganser_engine.dll'
        : Platform.isMacOS
        ? '$here/../Frameworks/merganser_engine.framework/merganser_engine'
        : '$here/lib/libmerganser_engine.so',
  );
}
