import 'dart:convert';
import 'dart:io';

import 'settings.dart';

/// Has Claude Code tell Merganser when a request begins and when it is done, through its own settings. It runs a small
/// program of ours then, which writes down how the files look.
class Claude {
  Claude({String? program, String? folder}) : program = program ?? _ours(), folder = folder ?? _usualFolder();

  /// The program it is to run. Only the packages for Linux have it.
  final String? program;

  /// Where Claude Code keeps its settings.
  final String folder;

  static String _usualFolder() {
    final set = Platform.environment['CLAUDE_CONFIG_DIR'];
    return set == null || set.isEmpty ? '${Settings.home()}/.claude' : set;
  }

  static String? _ours() {
    if (Platform.isWindows) return null;
    final it = Platform.environment['MERGANSER_SERVER'] ?? '${File(Platform.resolvedExecutable).parent.path}/merganser-server';
    return File(it).existsSync() ? it : null;
  }

  static const _events = ['UserPromptSubmit', 'Stop'], _mark = 'merganser-server\' claude';

  File get _file => File('$folder/settings.json');

  /// Whether it can be switched on here: with Claude Code on this computer, and our program.
  bool able = false;

  /// Whether Claude Code tells us.
  bool on = false;

  /// Merganser may be gone one day, and then nobody should hear of it with each request.
  String get _command {
    final it = '\'${program!.replaceAll('\'', '\'\\\'\'')}\'';
    return 'test ! -x $it || $it claude';
  }

  static bool _isOurs(Object? hook) => hook is Map && hook['command'] is String && (hook['command'] as String).endsWith(_mark);

  static List<Object?> _list(Object? o) => o is List ? o : const [];

  Future<Map<String, dynamic>> _read() async {
    if (!await _file.exists()) return {};
    final text = await _file.readAsString();
    return text.trim().isEmpty ? {} : jsonDecode(text) as Map<String, dynamic>;
  }

  Future<void> look() async {
    able = program != null && await Directory(folder).exists();
    if (!able) return;
    try {
      final hooks = (await _read())['hooks'];
      bool tells(String event) => hooks is Map && _list(hooks[event]).any((g) => g is Map && _list(g['hooks']).any((h) => h is Map && h['command'] == _command));
      on = _events.every(tells);
    } catch (_) {
      on = false;
    }
  }

  /// Switches it on or off, and leaves everything else in those settings as it is. Returns what went wrong.
  Future<String?> set(bool v) async {
    const no = 'Nothing was changed.';
    try {
      final all = await _read(), old = all['hooks'];
      if (old != null && old is! Map) return 'The hooks in Claude\'s settings look different than they should. $no';
      final hooks = <String, dynamic>{...?(old as Map?)?.cast<String, dynamic>()};
      for (final event in {...hooks.keys, if (v) ..._events}) {
        final groups = hooks[event];
        if (groups != null && groups is! List) {
          if (_events.contains(event)) return 'The hooks in Claude\'s settings look different than they should. $no';
          continue;
        }
        final ours = _list(groups).any((g) => g is Map && _list(g['hooks']).any(_isOurs));
        final kept = [
          for (final g in _list(groups))
            if (g is Map && _list(g['hooks']).any(_isOurs))
              if (_list(g['hooks']).any((h) => !_isOurs(h)))
                {
                  ...g,
                  'hooks': [
                    for (final h in _list(g['hooks']))
                      if (!_isOurs(h)) h,
                  ],
                }
              else
                ...const []
            else
              g,
          if (v && _events.contains(event))
            {
              'hooks': [
                {'type': 'command', 'command': _command, 'timeout': 20},
              ],
            },
        ];
        if (kept.isEmpty && ours) {
          hooks.remove(event);
        } else {
          hooks[event] = kept;
        }
      }
      if (hooks.isEmpty && old != null) {
        all.remove('hooks');
      } else if (hooks.isNotEmpty) {
        all['hooks'] = hooks;
      }
      await _write('${const JsonEncoder.withIndent('  ').convert(all)}\n');
      await look();
      return null;
    } on FileSystemException catch (e) {
      return 'Claude\'s settings can\'t be changed: ${e.osError?.message ?? e.message}.';
    } catch (_) {
      return 'Claude\'s settings in $folder/settings.json can\'t be read. $no';
    }
  }

  Future<void> _write(String text) async {
    // some keep the real file elsewhere, and put a link here
    final to = await _file.exists() ? await _file.resolveSymbolicLinks() : _file.path, next = File('$to.merganser');
    // a copy has the same rights as the old one
    if (await _file.exists()) await File(to).copy(next.path);
    await next.writeAsString(text, flush: true);
    await next.rename(to);
  }
}
