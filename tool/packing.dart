import 'dart:convert';
import 'dart:io';

/// What the packages of all systems have in common. The scripts that make them run it in the folder of the project:
///
///     dart tool/packing.dart rust <file> [targets]                the licences of the Rust libraries, in one file
///     dart tool/packing.dart licences <folder> <assets> [targets] all licences, as files that anyone can read
///     dart tool/packing.dart origin <package>                     writes down which commit a package was made from
///     dart tool/packing.dart check <package>...                   makes sure that they were all made from this commit
///
/// Targets are those of Rust that the package is for, or this computer when there are none.
void main(List<String> args) {
  switch (args) {
    case ['rust', final file, ...final targets]:
      File(file).writeAsStringSync(_rust(targets));
    case ['licences', final folder, final assets, ...final targets]:
      _licences(Directory(folder), assets, targets);
    case ['origin', final package]:
      _origin(File(package));
    case ['check', ...final packages] when packages.isNotEmpty:
      // all of them, so that everything that is wrong shows at once
      if ([for (final p in packages) _fits(File(p))].contains(false)) exit(1);
    default:
      _no('Say what to do: rust, licences, origin or check.');
  }
}

Never _no(String text) {
  stderr.writeln(text);
  exit(1);
}

String _run(String program, List<String> args, {String? at}) {
  final ProcessResult r;
  try {
    r = Process.runSync(program, args, workingDirectory: at, stdoutEncoding: utf8, stderrEncoding: const Utf8Codec(allowMalformed: true));
  } on ProcessException {
    _no('$program is needed for this, and can\'t be found.');
  }
  if (r.exitCode != 0) _no('$program ${args.join(' ')}\n${r.stderr}');
  return r.stdout as String;
}

/// The licences of the Rust libraries that end up in the engine, each text once.
String _rust(List<String> targets) {
  String tree(List<String> more) => _run('cargo', ['tree', '--locked', '--edges', 'normal', '--prefix', 'none', '--format', '{p}', ...more], at: 'engine');
  final used = {
    for (final t in targets.isEmpty ? [''] : targets)
      for (final line in const LineSplitter().convert(
        tree([
          if (t.isNotEmpty) ...['--target', t],
        ]),
      ))
        if (line.isNotEmpty) line.split(' ').take(2).join(' '),
  };
  final all = jsonDecode(_run('cargo', ['metadata', '--locked', '--format-version', '1'], at: 'engine')) as Map<String, dynamic>;
  final texts = <String, Set<String>>{};
  for (final p in (all['packages'] as List).cast<Map<String, dynamic>>()) {
    final name = p['name'] as String, version = p['version'] as String;
    if (!used.contains('$name v$version') || p['source'] == null) continue;
    final files = [
      for (final f in File(p['manifest_path'] as String).parent.listSync().whereType<File>())
        if (RegExp('^(LICEN[SC]E|COPYING|COPYRIGHT|NOTICE|UNLICENSE)', caseSensitive: false).hasMatch(f.uri.pathSegments.last)) f,
    ]..sort((a, b) => a.path.compareTo(b.path));
    // some only name their licence
    final found = files.isEmpty ? ['${p['license']}\n${p['repository']}'] : [for (final f in files) utf8.decode(f.readAsBytesSync(), allowMalformed: true).replaceAll('\r\n', '\n').trim()];
    for (final text in found) {
      texts.putIfAbsent(text, () => {}).add('$name $version');
    }
  }
  if (texts.isEmpty) _no('No Rust libraries were found, which can\'t be.');
  final line = '=' * 80;
  return [for (final MapEntry(key: text, value: users) in texts.entries) '$line\n${users.join(', ')}\n$line\n$text\n\n'].join();
}

/// For systems without a place of their own for such things.
void _licences(Directory to, String assets, List<String> targets) {
  final notices = File('$assets/NOTICES.Z');
  if (!notices.existsSync()) _no('${notices.path} isn\'t there. Build the app first.');
  if (to.existsSync()) to.deleteSync(recursive: true);
  to.createSync(recursive: true);
  void put(String name, String text) => File('${to.path}/$name').writeAsStringSync(text);
  put('README.txt', _about);
  put('GPL-3.txt', File('LICENSE').readAsStringSync());
  put('flutter.txt', utf8.decode(gzip.decode(notices.readAsBytesSync())));
  put('rust-libraries.txt', _rust(targets));
  for (final font in const ['FunnelDisplay', 'FunnelSans', 'JetBrainsMono']) {
    put('$font-OFL.txt', File('assets/fonts/$font-OFL.txt').readAsStringSync());
  }
}

const _about = '''
Merganser
Copyright (C) 2026 Edijs Polis
Source code: https://github.com/edijspolis/merganser

This program is free software: you can redistribute it and/or modify it under
the terms of the GNU General Public License as published by the Free Software
Foundation, either version 3 of the License, or (at your option) any later
version.

This program is distributed in the hope that it will be useful, but WITHOUT ANY
WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A
PARTICULAR PURPOSE. See the GNU General Public License for more details.

The whole text of the licence is in GPL-3.txt.

Merganser contains these parts made by others:

- Flutter and its packages: flutter.txt
- Rust libraries: rust-libraries.txt
- The fonts Funnel Display, Funnel Sans and JetBrains Mono, under the SIL Open
  Font License: the files that end with OFL.txt
''';

/// What Flutter and CocoaPods write into the project whenever they build for macOS.
const _written = ['macos/Podfile', 'macos/Podfile.lock', 'macos/Runner.xcodeproj/', 'macos/Runner.xcworkspace/', 'macos/Flutter/'];

/// Flutter writes these anew with every build, too, and on Windows with line endings of its own.
final _generated = RegExp(r'^(linux|windows)/flutter/generated_[^/]+$');

/// Only the line endings of this file differ from the commit. Anything else, such as another plugin, is a change.
bool _sameLines(String path) {
  String plain(String text) => text.replaceAll('\r\n', '\n');
  final file = File(path);
  return file.existsSync() && plain(utf8.decode(file.readAsBytesSync(), allowMalformed: true)) == plain(_run('git', ['show', 'HEAD:$path']));
}

/// The files that aren't as they are in the commit.
List<String> _changed() {
  bool counts(String line) {
    final path = line.substring(3);
    if (_written.any((w) => w.endsWith('/') ? path.startsWith(w) : path == w)) return false;
    // a new file has nothing to be compared with
    return line.startsWith('??') || line.startsWith('A') || !_generated.hasMatch(path) || !_sameLines(path);
  }

  return [
    for (final line in const LineSplitter().convert(_run('git', ['status', '--porcelain', '--untracked-files=all', '--no-renames'])))
      if (line.length > 3 && counts(line)) line,
  ];
}

File _note(File package) => File('${package.path}.origin');
String _commit() => _run('git', ['rev-parse', 'HEAD']).trim();
String _sum(File f) => _run('git', ['hash-object', '--no-filters', '--', f.path]).trim();

/// The same tools make the same program.
Map<String, String> _tools() => {
  'Dart': Platform.version.split(' ').first,
  'Rust': _run('rustc', ['--version']).split(' ')[1],
};

void _origin(File package) {
  final note = _note(package), changed = _changed();
  if (note.existsSync()) note.deleteSync();
  if (changed.isNotEmpty) {
    stdout.writeln('It is only for trying out, not for a release, as these files aren\'t committed:');
    changed.forEach(stdout.writeln);
    return;
  }
  note.writeAsStringSync('${const JsonEncoder.withIndent('  ').convert({'commit': _commit(), 'sum': _sum(package), 'tools': _tools()})}\n');
  stdout.writeln('For a release, copy these two into build/release/<version>/ where tool/release.sh runs, before you run that:');
  stdout.writeln('    ${package.path}');
  stdout.writeln('    ${note.path}');
}

bool _fits(File package) {
  final name = package.uri.pathSegments.last;
  bool no(String text) {
    stderr.writeln('$name $text');
    return false;
  }

  if (!package.existsSync()) return no('isn\'t there.');
  final note = _note(package);
  if (!note.existsSync()) return no('has no $name.origin next to it, which says what it was made from. Make it with the script for that system, and copy both.');
  final String commit, sum;
  final Map<String, dynamic> tools;
  try {
    final all = jsonDecode(note.readAsStringSync()) as Map<String, dynamic>;
    (commit, sum, tools) = (all['commit'] as String, all['sum'] as String, all['tools'] as Map<String, dynamic>);
  } catch (_) {
    return no('has a $name.origin that makes no sense. Make it again.');
  }
  if (sum != _sum(package)) return no('isn\'t the file that its $name.origin is about. Copy both again.');
  final here = _commit();
  if (commit != here) return no('was made from ${commit.length > 7 ? commit.substring(0, 7) : commit}, but this is ${here.substring(0, 7)}. Make it again from this one.');
  _tools().forEach((tool, version) {
    if (tools[tool] != version) stderr.writeln('Look out: $name was made with $tool ${tools[tool]}, and here it is $version. That works, but can lead to differences.');
  });
  return true;
}
