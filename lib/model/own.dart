import 'dart:async';

import 'package:flutter/foundation.dart';

import '../engine/api/library.dart';
import '../engine/api/types.dart';

/// What a command of your own is about, and so which menu it is in.
enum Spot {
  commit('A commit', 'commits'),
  branch('A branch', 'branches'),
  file('A changed file', 'changed files'),
  repository('The repository', 'the repository');

  const Spot(this.title, this.many);
  final String title, many;
}

/// Why a command can't run as it is, in words for the person.
class Unfit implements Exception {
  const Unfit(this.why);
  final String why;
}

/// A command of your own, which is in the menus next to what Merganser can do.
class OwnCommand {
  const OwnCommand({required this.name, required this.command, required this.spot, this.asks = false});
  final String name, command;
  final Spot spot;

  /// It only runs after another question.
  final bool asks;

  static OwnCommand? read(Object? from) => switch (from) {
    {'name': final String name, 'command': final String command, 'for': final String spot} when Spot.values.any((s) => s.name == spot) => OwnCommand(
      name: name,
      command: command,
      spot: Spot.values.byName(spot),
      asks: from['asks'] == true,
    ),
    _ => null,
  };

  Map<String, Object> get json => {'name': name, 'command': command, 'for': spot.name, 'asks': asks};

  /// Takes a command apart. Quotes of both kinds keep words together, also in the middle of one. A backslash is only a
  /// backslash, as in the paths of Windows.
  static List<String> words(String command) {
    final all = <String>[], word = StringBuffer();
    String? quote;
    var within = false;
    for (final c in command.split('')) {
      if (quote != null) {
        c == quote ? quote = null : word.write(c);
      } else if (c == '"' || c == "'") {
        quote = c;
        within = true;
      } else if (c.trim().isEmpty) {
        if (within) all.add('$word');
        word.clear();
        within = false;
      } else {
        word.write(c);
        within = true;
      }
    }
    if (quote != null) throw Unfit('A quote ($quote) has no end.');
    if (within) all.add('$word');
    return all;
  }

  static final _names = RegExp(r'\$(?:(BRANCH|COMMIT|FILE)\b|\{(BRANCH|COMMIT|FILE)\})');
  static const _shells = {'sh', 'bash', 'zsh', 'dash', 'ksh', 'fish'};

  /// These put their words together and read them once more, as a command.
  static const _rereaders = {'ssh', 'cmd', 'powershell', 'pwsh', 'wsl', 'eval'};

  static String _program(String word) => word.split(RegExp(r'[/\\]')).last.toLowerCase().replaceFirst(RegExp(r'\.exe$'), '');

  /// The words to run, with the names filled in. Names of branches and files can come from anyone, so none of them may
  /// turn into a part of the command: each stays within its word, and where something reads that word as code, a name
  /// that could mean something there is refused. What a shell gets after `-c` stays as it is, as the shell itself knows
  /// the names.
  List<String> filled(Map<String, String> names, {String? home}) {
    final all = words(command);
    if (all.isEmpty) throw const Unfit('Write a command first.');
    final rereader = all.map(_program).where(_rereaders.contains).firstOrNull;
    var shell = false, code = false;
    return [
      for (final w in all)
        () {
          final untouched = code;
          code = shell && RegExp(r'^-[a-z]*c$').hasMatch(w);
          shell = !untouched && (shell || _shells.contains(_program(w)));
          final risky = RegExp(rereader != null ? r'''[^\p{L}\p{N}./_@+=:,#-]''' : r'''['"\\$`;&|<>(){}\n\r]''', unicode: true);
          final read = rereader != null || w.contains(RegExp(r'''[\s'"`();]'''));
          for (final m in _names.allMatches(w)) {
            final name = m[1] ?? m[2]!, value = names[name];
            if (value == null) throw Unfit(name == 'FILE' ? r'Only commands for a changed file know $FILE.' : 'There is no ${name.toLowerCase()} here to put in the place of \$$name.');
            if (!untouched && read && risky.hasMatch(value)) {
              throw Unfit('"$value" has characters that ${rereader ?? 'the command'} could take for a part of the command.');
            }
          }
          if (untouched) return w;
          final path = home != null && w.startsWith('~/') ? '$home${w.substring(1)}' : w;
          return path.replaceAllMapped(_names, (m) => names[m[1] ?? m[2]]!);
        }(),
    ];
  }

  /// What is wrong with it, or nothing.
  String? get trouble {
    if (name.trim().isEmpty) return 'Give it a name for the menu.';
    try {
      filled({'BRANCH': 'x', 'COMMIT': 'x', if (spot == Spot.file) 'FILE': 'x'});
      return null;
    } on Unfit catch (e) {
      return e.why;
    }
  }
}

/// One run of such a command, from start to end. It goes on when nobody looks.
class OwnRun extends ChangeNotifier {
  OwnRun(this.name, this.words, this.folder, Future<Errand> starting) {
    unawaited(_follow(starting));
  }

  final String name, folder;
  final List<String> words;

  String text = '';
  bool cut = false;

  /// The code it ended with.
  int? code;

  /// Why it didn't even start.
  Problem? trouble;

  /// You asked it to stop.
  bool stopping = false;

  /// Its window is open.
  bool watched = false;

  bool get running => code == null && trouble == null;
  bool get well => code == 0;

  final _clock = Stopwatch()..start();
  Duration get took => _clock.elapsed;

  final _over = Completer<void>();
  Future<void> get over => _over.future;

  Errand? _errand;
  bool _gone = false;

  Future<void> _follow(Future<Errand> starting) async {
    try {
      final e = _errand = await starting;
      if (stopping) e.stop();
      var turn = 0;
      while (!_gone) {
        // first the end, then the words, so that the last ones aren't missed
        final code = e.ended(), now = e.turn();
        if (now != turn) {
          turn = now;
          text = e.said();
          cut = e.cut();
        }
        if (code != null) {
          _clock.stop();
          this.code = code;
          break;
        }
        notifyListeners();
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
    } on Problem catch (p) {
      _clock.stop();
      trouble = p;
    }
    if (!_gone) notifyListeners();
    _over.complete();
  }

  void stop() {
    if (!running) return;
    stopping = true;
    _errand?.stop();
    notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    super.dispose();
  }
}
