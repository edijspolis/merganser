import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Which files may differ from the commit when it is written down what a package was made from.
void main() {
  late Directory at;
  final tool = File('tool/packing.dart').absolute.path;
  final dart = Platform.environment['FLUTTER_ROOT'] == null ? 'dart' : '${Platform.environment['FLUTTER_ROOT']}/bin/dart';
  const plugins = 'windows/flutter/generated_plugins.cmake', header = 'linux/flutter/generated_plugin_registrant.h';

  void git(List<String> args) {
    final r = Process.runSync('git', ['-c', 'user.name=T', '-c', 'user.email=t@example.invalid', '-c', 'core.autocrlf=false', ...args], workingDirectory: at.path);
    expect(r.exitCode, 0, reason: '${r.stderr}');
  }

  void write(String path, String text) => File('${at.path}/$path')
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);

  /// Notes the commit, and says what was wrong.
  (bool, String) origin() {
    final note = File('${at.path}/build/p.zip.origin');
    if (note.existsSync()) note.deleteSync();
    final r = Process.runSync(dart, [tool, 'origin', 'build/p.zip'], workingDirectory: at.path, stdoutEncoding: utf8);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    return (note.existsSync(), r.stdout as String);
  }

  setUp(() {
    at = Directory.systemTemp.createTempSync('packing');
    git(['init', '-q']);
    write('.gitignore', 'build/\n');
    write(plugins, 'list(APPEND\n  one\n)\n');
    write(header, '// made\n');
    write('lib/a.dart', 'one\n');
    write('build/p.zip', 'package');
    git(['add', '.']);
    git(['commit', '-qm', 'One']);
  });
  tearDown(() => at.deleteSync(recursive: true));

  test('new line endings from Flutter are no change', () {
    write(plugins, 'list(APPEND\r\n  one\r\n)\r\n');
    write(header, '// made\r\n');
    expect(origin().$1, isTrue);
    // also once they were added
    git(['add', '.']);
    expect(origin().$1, isTrue);
  });

  test('another plugin is one, and so is a file that is new or gone', () {
    write(plugins, 'list(APPEND\r\n  one\r\n  two\r\n)\r\n');
    write('linux/flutter/generated_new.cc', 'x\n');
    File('${at.path}/$header').deleteSync();
    final (fine, why) = origin();
    expect(fine, isFalse);
    for (final path in [plugins, header, 'linux/flutter/generated_new.cc']) {
      expect(why, contains(path));
    }
  });

  test('elsewhere, line endings count', () {
    write('lib/a.dart', 'one\r\n');
    final (fine, why) = origin();
    expect(fine, isFalse);
    expect(why, contains('lib/a.dart'));
  });
}
