import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/app.dart';
import 'package:merganser/engine/api/library.dart';
import 'package:merganser/engine/frb_generated.dart';
import 'package:merganser/look/motion.dart';
import 'package:merganser/model/claude.dart';
import 'package:merganser/model/desk.dart';
import 'package:merganser/model/opener.dart';
import 'package:merganser/model/settings.dart';
import 'package:merganser/model/shell.dart';
import 'package:merganser/screens/history.dart';

/// Loads the real engine and the real fonts. Build the engine first: `cargo build --release` in `engine/`.
Future<void> wake() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  final name = Platform.isWindows ? 'merganser_engine.dll' : (Platform.isMacOS ? 'libmerganser_engine.dylib' : 'libmerganser_engine.so');
  await RustLib.init(externalLibrary: ExternalLibrary.open('engine/target/release/$name'));
  for (final (family, file) in const [('Funnel Display', 'FunnelDisplay'), ('Funnel Sans', 'FunnelSans'), ('JetBrains Mono', 'JetBrainsMono')]) {
    await (FontLoader(family)..addFont(File('assets/fonts/$file.ttf').readAsBytes().then((b) => ByteData.view(b.buffer)))).load();
  }
}

/// Whether git runs on a pretended server in all tests.
final far = Platform.environment['MERGANSER_MOUNTS'] != null;

/// The app in a window of its own, with a sample repository in a folder that is thrown away.
class Lab {
  Lab(this.t, this.folder, this.shell, this.motion);

  final WidgetTester t;
  final Directory folder;
  final Shell shell;
  final Motion motion;

  /// Runs a program for real, which only a test may do that brings a harmless one.
  late final reallyRun = Opener(shell.settings).run;
  late final reallyErrand = Opener(shell.settings).errand;

  /// The programs that would have been started, and where.
  final started = <(List<String>, String)>[];

  /// The pages that would have opened in the browser.
  final pages = <String>[];

  static final _edge = GlobalKey();

  Desk get desk => shell.desk!;
  String get repo => '${folder.path}/work/tidewatch';

  static Future<Lab> open(WidgetTester t, {Size size = const Size(1440, 900), bool sample = true, bool still = true, bool watch = false}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    final folder = Directory.systemTemp.createTempSync('merganser');
    if (sample) await t.runAsync(() => makeSample(folder: '${folder.path}/work'));
    final settings = Settings('${folder.path}/settings')..load();
    if (Platform.environment['NIGHT'] != null) settings.light = Light.night;
    // every folder is on the pretended server that `tool/test.sh --far` sets up
    if (far) settings.servers['me@far.test'] = true;
    final motion = Motion()..still = still, shell = Shell(settings, watch: watch);
    final lab = Lab(t, folder, shell, motion);
    // nothing may open on the screen of whoever runs the tests
    shell.opener.start = (command, at) async => lab.started.add((command, at));
    shell.opener.run = (command, at) async {
      lab.started.add((command, at));
      return 0;
    };
    // something harmless in its place
    shell.opener.errand = (command, at, names) {
      lab.started.add((command, at));
      return Errand.start(command: ['true'], folder: at, names: const {});
    };
    // and nobody's own Claude may hear of this
    shell.claude = Claude(program: '${Directory.current.path}/engine/target/release/merganser-server', folder: '${folder.path}/claude');
    shell.toBrowser = (url) async {
      lab.pages.add(url);
      return true;
    };
    addTearDown(() => folder.deleteSync(recursive: true));
    addTearDown(t.view.reset);
    // folder dialogs are the desktop's; here, everyone who asks for one changes their mind
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/file_selector'), (_) async => null);
    await t.pumpWidget(
      RepaintBoundary(
        key: _edge,
        child: MerganserApp(shell: shell, motion: motion),
      ),
    );
    if (sample) {
      unawaited(shell.open(lab.repo));
      await lab.until(() => shell.desk != null, 'the repository to open');
      if (settings.servers.isNotEmpty) expect(lab.desk.server, 'far.test');
      unawaited(lab.desk.refresh());
      await lab.until(() => lab.desk.state.complete && lab.desk.changes != null && lab.desk.diff != null, 'everything to be read');
    }
    await lab.rest();
    return lab;
  }

  /// Lets the engine and the screen take turns until something is so.
  Future<void> until(bool Function() done, String what) async {
    for (final clock = Stopwatch()..start(); clock.elapsed < const Duration(seconds: 20);) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await t.pump(const Duration(milliseconds: 16));
      if (done()) return;
    }
    fail('Waited too long for $what. The app says: ${shell.message?.text} ${shell.message?.detail}');
  }

  /// Waits for the app to finish what it is doing, and for everything to stop moving.
  Future<void> rest() async {
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await t.pump(const Duration(milliseconds: 300));
    }
    await until(
      () =>
          shell.desk?.busy == null &&
          !(shell.desk?.settling ?? false) &&
          !(shell.desk?.readingCommit ?? false) &&
          !(shell.desk?.readingChange ?? false) &&
          !(shell.desk?.readingLines ?? false) &&
          !(shell.desk?.searching ?? false) &&
          shell.opening == null &&
          !shell.making,
      'the work to end',
    );
  }

  /// Taps on a text and lets the consequences play out.
  Future<void> tap(Object what) async {
    await t.tap(what is Finder ? what : find.text('$what'));
    await rest();
  }

  /// Does one of the rarer things with the selected commit.
  Future<void> more(String what) async {
    await tap('More');
    await tap(find.text(what).last);
  }

  /// The button of a branch.
  Finder branch(String name) => find.descendant(of: find.byType(BranchPills), matching: find.text(name));

  /// Runs git in the sample.
  Future<String> git(List<String> args, {String? at, Map<String, String>? env}) async {
    final r = await t.runAsync(() => Process.run('git', args, workingDirectory: at ?? repo, environment: env));
    if (r!.exitCode != 0) fail('git ${args.join(' ')}: ${r.stderr}');
    return '${r.stdout}'.trimRight();
  }

  /// Changes a file behind the app's back.
  Future<void> write(String path, String text, {String? at}) async {
    File('${at ?? repo}/$path')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  String read(String path) => File('$repo/$path').readAsStringSync();
  bool exists(String path) => File('$repo/$path').existsSync();

  /// What happens when the window comes back to the front.
  Future<void> refresh() async {
    var done = false;
    unawaited(desk.refresh().whenComplete(() => done = true));
    await until(() => done, 'another look');
    await rest();
  }

  /// Saves what is on screen when SHOTS names a folder.
  Future<void> shot(String name) async {
    final to = Platform.environment['SHOTS'];
    if (to == null) return;
    await t.pump();
    final box = _edge.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await t.runAsync(() async {
      final image = await box.toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$to/$name.png').writeAsBytesSync(Uint8List.sublistView(bytes!));
      image.dispose();
    });
  }

  /// Takes the app down again, so that no timer outlives the test.
  /// Presses a key together with Ctrl.
  Future<void> ctrl(LogicalKeyboardKey key) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(key);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await rest();
  }

  Future<void> close() async {
    await t.pumpWidget(const SizedBox());
    shell.dispose();
    motion.dispose();
    await t.pump(const Duration(seconds: 2));
  }
}
