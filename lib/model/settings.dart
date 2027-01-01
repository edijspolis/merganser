import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'names.dart';
import 'notes.dart';
import 'own.dart';

/// A repository the app knows about.
class Known {
  Known(this.path, this.opened);
  final String path;

  /// When it was last opened here, in seconds.
  int opened;
}

/// When the paper is light.
enum Light { day, night, system }

/// How changed files are listed: on two lines each, on one, or in their folders.
enum FileRows { roomy, compact, folders }

/// What the app remembers between runs, in one small file of its own.
class Settings {
  Settings(this.folder);

  /// Where programs of this kind keep their things on each system.
  static String usualFolder() {
    final env = Platform.environment;
    if (Platform.isWindows) return '${env['APPDATA'] ?? env['USERPROFILE'] ?? '.'}\\Merganser';
    final home = env['HOME'] ?? '.';
    if (Platform.isMacOS) return '$home/Library/Application Support/Merganser';
    final data = env['XDG_DATA_HOME'];
    return '${data == null || data.isEmpty ? '$home/.local/share' : data}/merganser';
  }

  static String home() => Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'] ?? '.';

  final String folder;
  final repositories = <Known>[];

  /// The repository that was open last, to start with next time.
  String? last;
  String? cloneInto;
  Light light = Light.system;
  bool sideBySide = false, ignoreSpaces = false, stillWater = false;

  FileRows rows = FileRows.roomy;

  /// How large everything in the window is, in percent.
  int textSize = 100;
  static const textSizes = [90, 100, 110, 125, 150];

  /// The share of the window you gave the details of a commit, or nothing for the usual one.
  double? details;

  /// Minutes between two fetches that nobody asked for, or 0 for none.
  int fetchEvery = 10;
  static const fetchChoices = [0, 5, 10, 30, 60];

  /// Servers with folders that are mounted here, as `user@host`, and whether git runs there for those.
  final servers = <String, bool>{};

  /// Servers of your own, and whether they are GitHub or GitLab.
  final forges = <String, String>{};

  /// Clones from the list of your repositories go over SSH.
  bool cloneOverSsh = false;

  /// Clones get only the recent part of the history.
  bool cloneRecent = false;

  /// The commands of the editor, the terminal and the merge tool you chose, or nothing for the likeliest ones.
  String? editor, terminal, merger;

  /// Your own commands, in the order of the menus.
  final own = <OwnCommand>[];

  /// Names of yours besides the usual one, and where they are used.
  final people = <Alias>[];

  /// The names that Merganser wrote into repositories by itself, or nothing for those it leaves alone.
  final named = <String, String>{};

  /// The repositories that are open in tabs, from left to right.
  List<String> tabs = [];

  /// Looks for new versions of Merganser, when it last did, in seconds, and the version you don't want to hear about.
  bool checkUpdates = true;
  int checkedAt = 0;
  String? skipVersion;

  /// Unfinished commit messages by repository.
  final drafts = <String, String>{};

  /// What you wrote about lines of code, by repository.
  final notes = <String, List<Note>>{};

  File get _file => File('$folder/settings.json');

  void load() {
    try {
      final all = jsonDecode(_file.readAsStringSync()) as Map<String, dynamic>;
      repositories.addAll([for (final r in all['repositories'] as List? ?? []) Known(r['path'] as String, r['opened'] as int? ?? 0)]);
      last = all['last'] as String?;
      cloneInto = all['cloneInto'] as String?;
      light = Light.values.where((l) => l.name == all['light']).firstOrNull ?? Light.system;
      sideBySide = all['sideBySide'] == true;
      ignoreSpaces = all['ignoreSpaces'] == true;
      stillWater = all['stillWater'] == true;
      // until 2.0.0, there were only two of them
      rows = FileRows.values.where((r) => r.name == all['rows']).firstOrNull ?? (all['compact'] == true ? FileRows.compact : FileRows.roomy);
      if (all['textSize'] case final int n when textSizes.contains(n)) textSize = n;
      if (all['details'] case final num n when n > 0 && n < 1) details = n.toDouble();
      if (all['fetchEvery'] case final int n when fetchChoices.contains(n)) fetchEvery = n;
      servers.addAll((all['servers'] as Map? ?? {}).cast<String, bool>());
      forges.addAll((all['forges'] as Map? ?? {}).cast<String, String>());
      cloneOverSsh = all['cloneOverSsh'] == true;
      cloneRecent = all['cloneRecent'] == true;
      editor = all['editor'] as String?;
      terminal = all['terminal'] as String?;
      merger = all['merger'] as String?;
      own.addAll((all['own'] as List? ?? []).map(OwnCommand.read).nonNulls);
      people.addAll((all['people'] as List? ?? []).map(Alias.read).nonNulls);
      named.addAll((all['named'] as Map? ?? {}).cast<String, String>());
      tabs = [for (final t in all['tabs'] as List? ?? []) t as String];
      checkUpdates = all['checkUpdates'] != false;
      checkedAt = all['checkedAt'] as int? ?? 0;
      skipVersion = all['skipVersion'] as String?;
      drafts.addAll((all['drafts'] as Map? ?? {}).cast<String, String>());
      for (final MapEntry(:key, :value) in (all['notes'] as Map? ?? {}).entries) {
        notes[key as String] = [...(value as List).map(Note.read).nonNulls];
      }
    } on FileSystemException {
      // the first run
    } catch (_) {
      // unreadable: set it aside instead of writing over it
      if (_file.existsSync()) _file.renameSync('${_file.path}.broken');
    }
  }

  Timer? _soon;

  /// Saves in a moment, so that a burst of changes is written once.
  void save() {
    _soon?.cancel();
    _soon = Timer(const Duration(milliseconds: 400), _write);
  }

  String get _text => const JsonEncoder.withIndent('  ').convert({
    'repositories': [
      for (final r in repositories) {'path': r.path, 'opened': r.opened},
    ],
    'last': last,
    'cloneInto': cloneInto,
    'light': light.name,
    'sideBySide': sideBySide,
    'ignoreSpaces': ignoreSpaces,
    'stillWater': stillWater,
    'rows': rows.name,
    'textSize': textSize,
    'details': details,
    'fetchEvery': fetchEvery,
    'servers': servers,
    'forges': forges,
    'cloneOverSsh': cloneOverSsh,
    'cloneRecent': cloneRecent,
    'editor': editor,
    'terminal': terminal,
    'merger': merger,
    'own': [for (final c in own) c.json],
    'people': [for (final p in people) p.json],
    'named': named,
    'tabs': tabs,
    'checkUpdates': checkUpdates,
    'checkedAt': checkedAt,
    'skipVersion': skipVersion,
    'drafts': drafts,
    'notes': {
      for (final MapEntry(:key, :value) in notes.entries) key: [for (final n in value) n.json],
    },
  });

  Future<void>? _writing;
  bool _closed = false;

  /// Writes without making the window wait for the disk, one time after the other.
  Future<void> _write() async {
    while (_writing != null) {
      await _writing;
    }
    if (_closed) return;
    final text = _text;
    await (_writing = () async {
      try {
        await Directory(folder).create(recursive: true);
        // written next to the old one first, so a crash can't leave half a file
        final next = await File('${_file.path}.new').writeAsString(text, flush: true);
        if (!_closed) await next.rename(_file.path);
      } on FileSystemException {
        // a full or read-only disk must not stop anyone from working
      }
    }().whenComplete(() => _writing = null));
  }

  /// Writes for the last time, before the app goes away.
  void saveNow() {
    _soon?.cancel();
    _closed = true;
    try {
      Directory(folder).createSync(recursive: true);
      File('${_file.path}.last')
        ..writeAsStringSync(_text, flush: true)
        ..renameSync(_file.path);
    } on FileSystemException {
      // a full or read-only disk must not stop anyone from working
    }
  }

  /// Puts a repository on the list, or moves it to the top of it.
  void remember(String path) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    repositories.removeWhere((r) => r.path == path);
    repositories.insert(0, Known(path, now));
    last = path;
    save();
  }

  /// Adds without opening. Returns whether it was new.
  bool add(String path) {
    if (repositories.any((r) => r.path == path)) return false;
    repositories.add(Known(path, 0));
    save();
    return true;
  }

  void forget(String path) {
    repositories.removeWhere((r) => r.path == path);
    drafts.remove(path);
    notes.remove(path);
    // another one may come to the same folder. A name that Merganser wrote is still in this one, and goes on with the list
    if (named[path] == '') named.remove(path);
    if (last == path) last = null;
    save();
  }
}
