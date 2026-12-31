import 'dart:io';

import '../engine/api/library.dart';
import '../engine/api/types.dart';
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

/// The versions of a file that a merge tool works with, by what git calls them.
typedef Sides = ({String base, String local, String remote, String merged});

/// Opens files and folders in other programs.
class Opener {
  Opener(this.settings);
  final Settings settings;

  /// Starts a program and doesn't wait for it. The tests put something harmless here.
  Future<void> Function(List<String> command, String folder) start = _start;

  static Future<void> _start(List<String> command, String folder) async {
    final [name, ...rest] = command;
    final program = Platform.isWindows ? await _whereabouts(name, folder) : name;
    if (program == null) throw ProcessException(name, rest, 'It isn\'t on this computer.');
    if (Platform.isWindows) {
      // the engine gives it a window if it works in a console, and hands names to a script so that none turns into a command
      try {
        await Running.start(command: [program, ...rest], folder: folder);
      } on Problem catch (p) {
        throw ProcessException(name, rest, p.detail);
      }
      return;
    }
    await Process.start(program, rest, workingDirectory: folder, mode: ProcessStartMode.detached);
  }

  /// Where a program is on Windows. Its shell must not look for it, nor start it: it would take a part of a name such
  /// as `a&b` for a command, and a script in the repository for the program.
  static Future<String?> _whereabouts(String name, String folder) async {
    final named = name.contains(RegExp(r'[/\\]')), absolute = RegExp(r'^([a-zA-Z]:)?[/\\]').hasMatch(name);
    final paths = [if (named) absolute ? name : '$folder\\$name' else for (final place in _places()) '$place\\$name'];
    for (final path in paths) {
      for (final end in [if (name.split(RegExp(r'[/\\]')).last.contains('.')) '', '.exe', '.cmd', '.bat', '.com']) {
        if (await _isThere('$path$end')) return '$path$end';
      }
    }
    return null;
  }

  /// Programs from the Microsoft Store, such as Windows Terminal, are links that nothing can follow but Windows itself.
  static Future<bool> _isThere(String path) async => await File(path).exists() || Platform.isWindows && await FileSystemEntity.type(path, followLinks: false) == FileSystemEntityType.link;

  /// The folders with programs. One that depends on where you are could be in the repository.
  static List<String> _places() => [
    for (final f in (Platform.environment['PATH'] ?? '').split(Platform.isWindows ? ';' : ':').map((f) => f.replaceAll('"', '')))
      if (Platform.isWindows ? RegExp(r'^([a-zA-Z]:)?[/\\]').hasMatch(f) : f.isNotEmpty) f,
  ];

  /// Runs a program until it ends, and tells how. What it prints goes where Merganser's own words go.
  Future<int> Function(List<String> command, String folder) run = _run;

  /// Runs a command of your own, whose words someone may follow.
  Future<Errand> Function(List<String> command, String folder, Map<String, String> names) errand = _errand;

  static Future<Errand> _errand(List<String> command, String folder, Map<String, String> names) => Errand.start(command: command, folder: folder, names: names);

  /// The engine runs it. If Dart waited for it, it would also collect the git commands that end meanwhile.
  static Future<int> _run(List<String> command, String folder) async {
    final it = await Running.start(command: command, folder: folder);
    while (true) {
      if (it.ended() case final code?) return code;
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
  }

  /// Merge tools and how each wants to hear about the files, as git does it.
  static const _mergers = [
    Program('Meld', ['meld', '--auto-merge', r'--output=$MERGED', r'$LOCAL', r'$BASE', r'$REMOTE']),
    Program('KDiff3', ['kdiff3', r'$BASE', r'$LOCAL', r'$REMOTE', '-o', r'$MERGED']),
    Program('Beyond Compare', ['bcompare', r'$LOCAL', r'$REMOTE', r'$BASE', r'-mergeoutput=$MERGED']),
    Program('P4Merge', ['p4merge', r'$BASE', r'$REMOTE', r'$LOCAL', r'$MERGED']),
    Program('Sublime Merge', ['smerge', 'mergetool', r'$BASE', r'$LOCAL', r'$REMOTE', '-o', r'$MERGED']),
    Program('Visual Studio Code', ['code', '--wait', '--merge', r'$REMOTE', r'$LOCAL', r'$BASE', r'$MERGED']),
    Program('VSCodium', ['codium', '--wait', '--merge', r'$REMOTE', r'$LOCAL', r'$BASE', r'$MERGED']),
    Program('Cursor', ['cursor', '--wait', '--merge', r'$REMOTE', r'$LOCAL', r'$BASE', r'$MERGED']),
    Program('IntelliJ IDEA', ['idea', 'merge', r'$LOCAL', r'$REMOTE', r'$BASE', r'$MERGED']),
    Program('Android Studio', ['studio', 'merge', r'$LOCAL', r'$REMOTE', r'$BASE', r'$MERGED']),
  ];

  /// What git calls some of them in its setting `merge.tool`.
  static const _gitNames = {'meld': 'meld', 'kdiff3': 'kdiff3', 'bc': 'bcompare', 'bc3': 'bcompare', 'bc4': 'bcompare', 'p4merge': 'p4merge', 'smerge': 'smerge', 'vscode': 'code'};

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

  Future<List<Program>>? _foundEditors, _foundTerminals, _foundMergers;

  /// Looks for programs again, in case one was installed meanwhile.
  void lookAgain() => _foundEditors = _foundTerminals = _foundMergers = null;

  /// The editors that are installed, the likeliest first.
  Future<List<Program>> editors() => _foundEditors ??= _findEditors();
  Future<List<Program>> terminals() => _foundTerminals ??= _findTerminals();

  /// The merge tools that are installed, with the one git was told about first.
  Future<List<Program>> mergers() => _foundMergers ??= _findMergers();

  static Future<List<Program>> _findMergers() async {
    final all = await _there(_mergers);
    final first = _gitNames[await askProgram(command: ['git', 'config', '--global', '--get', 'merge.tool'])];
    final at = all.indexWhere((p) => p.command.first == first);
    if (at > 0) all.insert(0, all.removeAt(at));
    return all;
  }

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
    final folders = _places();
    final endings = Platform.isWindows ? const ['.exe', '.cmd', '.bat'] : const [''];
    Future<bool> has(Program p) async {
      for (final folder in folders) {
        for (final end in endings) {
          if (await _isThere('$folder${Platform.pathSeparator}${p.command.first}$end')) return true;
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

  Future<Program?> merger() async {
    final all = await mergers();
    return settings.merger == null && all.isEmpty ? null : _chosen(settings.merger, all);
  }

  /// Lets a merge tool settle a file, and waits until it is closed. Some hand over to a program that runs already, and
  /// are done at once.
  Future<int> merge(Program p, Sides s, String folder) {
    String filled(String word) => word.replaceAllMapped(
      RegExp(r'\$(BASE|LOCAL|REMOTE|MERGED)\b'),
      (m) => switch (m[1]) {
        'BASE' => s.base,
        'LOCAL' => s.local,
        'REMOTE' => s.remote,
        _ => s.merged,
      },
    );
    return run([for (final w in p.command) filled(w)], folder);
  }

  /// Opens a file or a folder in the editor.
  Future<void> edit(Program p, String path, String folder) => start([...p.command, path], folder);

  Future<void> terminalIn(Program p, String folder) => start(terminalWords(p, folder), folder);

  /// How to start a terminal in a folder.
  static List<String> terminalWords(Program p, String folder) => switch (p.command) {
    // it is started there, and would take what comes after a `;` in the name for a command
    ['wt', '-d'] => ['wt', '-d', '.'],
    // it gets a window without `start`, which would look in the folder first
    ['cmd', '/c', 'start', 'cmd'] => [Platform.environment['COMSPEC'] ?? r'C:\Windows\System32\cmd.exe'],
    _ => [...p.command, if (p.takesFolder) folder],
  };

  /// Shows a folder in the file manager.
  Future<void> show(String folder) => start(shows(folder, Platform.operatingSystem), folder);

  /// What shows a folder on a system. Explorer takes a slash for the start of an option, and git writes paths with them.
  static List<String> shows(String folder, String system) => switch (system) {
    'windows' => ['explorer', folder.replaceAll('/', r'\')],
    'macos' => ['open', folder],
    _ => ['xdg-open', folder],
  };
}
