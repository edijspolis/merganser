import 'dart:io';

import 'settings.dart';

/// A program on this computer that opens files or folders.
class Program {
  const Program(this.name, this.command, {this.takesFolder = false});
  final String name;
  final List<String> command;

  /// A terminal that has to be told where to start, instead of starting where it was called.
  final bool takesFolder;

  /// How the settings remember it.
  String get text => command.map((w) => w.contains(' ') ? '"$w"' : w).join(' ');
}

/// Opens files and folders in other programs.
class Opener {
  Opener(this.settings);
  final Settings settings;

  /// Starts a program and doesn't wait for it. The tests put something harmless here.
  Future<void> Function(List<String> command, String folder) start = _start;

  static Future<void> _start(List<String> command, String folder) async {
    // on Windows, some of these are scripts
    await Process.start(command.first, command.sublist(1), workingDirectory: folder, mode: ProcessStartMode.detached, runInShell: Platform.isWindows);
  }

  static const _editors = [
    Program('Visual Studio Code', ['code']),
    Program('VSCodium', ['codium']),
    Program('Cursor', ['cursor']),
    Program('Zed', ['zed']),
    Program('Zed', ['zeditor']),
    Program('Sublime Text', ['subl']),
    Program('IntelliJ IDEA', ['idea']),
    Program('Android Studio', ['studio']),
    Program('Kate', ['kate']),
    Program('Text Editor', ['gnome-text-editor']),
    Program('Text Editor', ['xed']),
    Program('gedit', ['gedit']),
    Program('Pluma', ['pluma']),
    Program('Mousepad', ['mousepad']),
    Program('Geany', ['geany']),
    Program('gVim', ['gvim']),
  ];

  static const _terminals = [
    Program('The usual one', ['x-terminal-emulator']),
    Program('GNOME Terminal', ['gnome-terminal']),
    Program('Konsole', ['konsole']),
    Program('Xfce Terminal', ['xfce4-terminal']),
    Program('Tilix', ['tilix']),
    Program('Ghostty', ['ghostty']),
    Program('kitty', ['kitty']),
    Program('Alacritty', ['alacritty']),
    Program('WezTerm', ['wezterm', 'start', '--cwd', '.']),
    Program('foot', ['foot']),
    Program('xterm', ['xterm']),
  ];

  Future<List<Program>>? _foundEditors, _foundTerminals;

  /// Looks for programs again, in case one was installed meanwhile.
  void lookAgain() => _foundEditors = _foundTerminals = null;

  /// The editors that are installed, the likeliest first.
  Future<List<Program>> editors() => _foundEditors ??= _findEditors();
  Future<List<Program>> terminals() => _foundTerminals ??= _findTerminals();

  static Future<List<Program>> _findEditors() async => [
    ...await _there(_editors),
    if (Platform.isMacOS) const Program('The usual one', ['open', '-t']),
    if (Platform.isWindows) const Program('Notepad', ['notepad']),
  ];

  static Future<List<Program>> _findTerminals() async => [
    if (Platform.isMacOS) const Program('Terminal', ['open', '-a', 'Terminal'], takesFolder: true),
    if (Platform.isWindows) ...[
      ...await _there(const [
        Program('Windows Terminal', ['wt', '-d'], takesFolder: true),
      ]),
      const Program('Command Prompt', ['cmd', '/c', 'start', 'cmd']),
    ],
    if (!Platform.isWindows) ...await _there(_terminals),
  ];

  static Future<List<Program>> _there(List<Program> some) async {
    final folders = (Platform.environment['PATH'] ?? '').split(Platform.isWindows ? ';' : ':').where((f) => f.isNotEmpty).toList();
    final endings = Platform.isWindows ? const ['.exe', '.cmd', '.bat'] : const [''];
    Future<bool> has(Program p) async {
      for (final folder in folders) {
        for (final end in endings) {
          if (await File('$folder${Platform.pathSeparator}${p.command.first}$end').exists()) return true;
        }
      }
      return false;
    }

    final there = await Future.wait(some.map(has));
    return [
      for (final (i, p) in some.indexed)
        if (there[i]) p,
    ];
  }

  /// Takes a command apart, where quotes keep words together.
  static List<String> words(String command) => [for (final m in RegExp(r'"([^"]*)"|(\S+)').allMatches(command)) m[1] ?? m[2]!];

  static Program _chosen(String? text, List<Program> all) {
    if (text == null) return all.first;
    return all.where((p) => p.text == text).firstOrNull ?? Program(words(text).first, words(text));
  }

  /// What was chosen, or the likeliest one. Nothing when there is none.
  Future<Program?> editor() async {
    final all = await editors();
    return settings.editor == null && all.isEmpty ? null : _chosen(settings.editor, all);
  }

  Future<Program?> terminal() async {
    final all = await terminals();
    return settings.terminal == null && all.isEmpty ? null : _chosen(settings.terminal, all);
  }

  /// Opens a file or a folder in the editor.
  Future<void> edit(Program p, String path, String folder) => start([...p.command, path], folder);

  Future<void> terminalIn(Program p, String folder) => start([...p.command, if (p.takesFolder) folder], folder);

  /// Shows a folder in the file manager.
  Future<void> show(String folder) => start([Platform.isWindows ? 'explorer' : (Platform.isMacOS ? 'open' : 'xdg-open'), folder], folder);
}
