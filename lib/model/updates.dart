import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import '../engine/api/library.dart';
import 'opener.dart';
import 'settings.dart';
import 'words.dart';

/// A version of Merganser that is newer than this one.
class Update {
  const Update(this.version, this.notes, this.file, this.size, this.sum);
  final String version, notes;

  /// The package for this kind of computer: its name, how many bytes it has, and their SHA-256.
  final String file, sum;
  final int size;

  static final _number = RegExp(r'^\d{1,5}\.\d{1,5}\.\d{1,5}$'), _hash = RegExp(r'^[0-9a-f]{64}$');

  /// Whether [a] is a later version than [b]. What isn't a version is never later.
  static bool later(String a, String b) {
    if (!_number.hasMatch(a) || !_number.hasMatch(b)) return false;
    final x = a.split('.').map(int.parse).toList(), y = b.split('.').map(int.parse).toList();
    for (var i = 0; i < 3; i++) {
      if (x[i] != y[i]) return x[i] > y[i];
    }
    return false;
  }

  /// Reads `latest.json`, which `tool/release.sh` writes. Nothing when it doesn't make sense.
  static Update? read(String text, String arch) {
    try {
      final all = jsonDecode(text) as Map<String, dynamic>, version = all['version'] as String;
      final package = (all['packages'] as Map<String, dynamic>)[arch] as Map<String, dynamic>;
      final size = package['size'] as int, sum = package['sha256'] as String;
      if (!_number.hasMatch(version) || !_hash.hasMatch(sum) || size <= 0 || size > 500 << 20) return null;
      // the name isn't taken from there, as it becomes a file on this computer
      return Update(version, (all['notes'] as String? ?? '').trim(), _name(version, arch), size, sum);
    } catch (_) {
      return null;
    }
  }

  /// What `tool/release.sh` calls them.
  static String _name(String version, String arch) => switch (arch) {
    'macos' => 'merganser_${version}_universal.dmg',
    'windows_x64' => 'merganser_${version}_windows_x64.zip',
    _ => 'merganser_${version}_$arch.deb',
  };
}

enum UpdateState { idle, looking, getting, got }

/// Finds out about new versions, and fetches one when asked to. It never installs anything.
class Updates {
  Updates(this.settings, this.opener, {required this.tell});
  final Settings settings;
  final Opener opener;
  final void Function() tell;

  /// Which version this is. Only packages know; one built to work on it is empty and never looks.
  String version = const String.fromEnvironment('MERGANSER_VERSION');

  /// Tells this build from every other one, also from one with the same version.
  String build = const String.fromEnvironment('MERGANSER_BUILD');

  /// The program itself. It is looked up at the start, as another one may take its place later.
  String program = Platform.resolvedExecutable;

  /// The version that was installed while this one was running, if there is one.
  String? installed;
  String? _quiet, _there;

  /// Whether to say so at the edge of the window.
  bool get due => installed != null && _quiet != _there;

  /// Finds out whether another version took the place of this one. Every package has a file that says which it is.
  Future<void> lookAround() async {
    if (build.isEmpty) return;
    String there;
    try {
      there = (await File('${folderName(program)}/version').readAsString()).trim();
    } on FileSystemException {
      // it was removed, or is being replaced right now
      return;
    }
    if (_gone || there == _there) return;
    _there = there;
    final [version, ...rest] = there.split(' ');
    installed = version.isEmpty || rest.join() == build ? null : version;
    tell();
  }

  void notYet() {
    _quiet = _there;
    tell();
  }

  /// Ends this program; the tests put something else here.
  void Function() leave = () => exit(0);

  /// Starts the version that is installed now, in place of this one.
  Future<void> restart() async {
    settings.saveNow();
    await opener.start([program], folderName(program));
    leave();
  }

  /// Where the releases are.
  static const page = 'https://github.com/edijspolis/merganser/releases';
  String place = page;

  /// Which of the packages is for this computer.
  String arch = switch (Abi.current()) {
    Abi.linuxX64 => 'amd64',
    Abi.linuxArm64 => 'arm64',
    Abi.macosX64 || Abi.macosArm64 => 'macos',
    Abi.windowsX64 => 'windows_x64',
    _ => '',
  };

  bool get able => version.isNotEmpty && arch.isNotEmpty;

  /// A newer version, whether or not you want to hear about it.
  Update? found;
  UpdateState state = UpdateState.idle;

  /// What went wrong the last time you asked for something.
  String? trouble;

  /// How much of the package is here, from 0 to 1.
  double part = 0;

  /// The package that was fetched, and whether a program here installs those by clicking.
  String? file;
  bool clicks = false;

  bool _later = false, _gone = false;
  DateTime? _tried;
  HttpClient? _client;

  /// The version to tell about at the edge of the window.
  Update? get news => _later || !settings.checkUpdates || found == null || found!.version == settings.skipVersion ? null : found;

  void later() {
    _later = true;
    tell();
  }

  void skip() {
    settings
      ..skipVersion = found?.version
      ..save();
    tell();
  }

  void setCheck(bool on) {
    settings
      ..checkUpdates = on
      ..save();
    tell();
  }

  void dispose() {
    _gone = true;
    _client?.close(force: true);
  }

  static const _day = Duration(days: 1);

  /// Looks after the start and then once a day, or after an hour again when nobody answered.
  Future<void> lookIfDue() async {
    final now = DateTime.now(), at = DateTime.fromMillisecondsSinceEpoch(settings.checkedAt * 1000);
    if (!able || !settings.checkUpdates || state != UpdateState.idle) return;
    if (_tried case final t? when !t.isAfter(now) && now.difference(t) < const Duration(hours: 1)) return;
    // a clock that was set back doesn't keep anyone waiting
    if (_tried != null && !at.isAfter(now) && now.difference(at) < _day) return;
    await look(quietly: true);
  }

  Future<void> look({bool quietly = false}) async {
    if (!able || state != UpdateState.idle) return;
    _tried = DateTime.now();
    state = UpdateState.looking;
    trouble = null;
    tell();
    String? wrong;
    try {
      final text = await _read(Uri.parse('$place/latest/download/latest.json'));
      final all = Update.read(text, arch);
      if (all == null) {
        wrong = 'The answer about new versions made no sense.';
      } else {
        found = Update.later(all.version, version) ? all : null;
        settings
          ..checkedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000
          ..save();
      }
    } on _Refused catch (r) {
      wrong = r.text;
    } catch (_) {
      wrong = _silent;
    }
    if (_gone) return;
    state = UpdateState.idle;
    if (!quietly) trouble = wrong;
    tell();
  }

  static const _silent = 'GitHub can\'t be reached.';

  Future<String> _read(Uri from) async {
    final bytes = <int>[];
    await for (final some in await _open(from)) {
      bytes.addAll(some);
      if (bytes.length > 1 << 20) throw const _Refused('The answer about new versions made no sense.');
    }
    return utf8.decode(bytes);
  }

  Future<Stream<List<int>>> _open(Uri from) async {
    _client?.close(force: true);
    final client = _client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..userAgent = 'Merganser';
    final got = await (await client.getUrl(from)).close().timeout(const Duration(seconds: 30));
    // GitHub sends on to where it keeps files, which must be as safe as itself
    if (from.isScheme('https') && got.redirects.any((r) => r.location.hasScheme && !r.location.isScheme('https'))) throw const _Refused('There is no safe connection to GitHub.');
    if (got.statusCode == 404) throw const _Refused('There is no release to be found.');
    if (got.statusCode != 200) throw _Refused('GitHub couldn\'t do that (error ${got.statusCode}).');
    return got.timeout(const Duration(seconds: 30));
  }

  /// The folder for downloads; the tests put another one here.
  Future<String> Function() folder = _downloads;

  static Future<String> _downloads() async {
    if (!Platform.isLinux) {
      final dir = '${Settings.home()}${Platform.pathSeparator}Downloads';
      return await Directory(dir).exists() ? dir : Settings.home();
    }
    // not every desktop has it
    final dir = await askProgram(command: ['xdg-user-dir', 'DOWNLOAD']) ?? '';
    return dir.isNotEmpty && await Directory(dir).exists() ? dir : Settings.home();
  }

  /// Whether a click on a package does something here.
  Future<bool> Function() installer = _installer;

  static Future<bool> _installer() async => !Platform.isLinux || (await askProgram(command: ['xdg-mime', 'query', 'default', 'application/vnd.debian.binary-package']) ?? '').isNotEmpty;

  static Future<String> _sum(File f) async {
    final said = await askProgram(
      command: Platform.isWindows
          ? ['certutil', '-hashfile', f.path, 'SHA256']
          : Platform.isMacOS
          ? ['shasum', '-a', '256', '--', f.path]
          : ['sha256sum', '--', f.path],
    );
    return sumIn(said ?? '');
  }

  /// The SHA-256 in what such a program prints. On Windows it has a line of its own, on some with spaces in it.
  static String sumIn(String said) {
    for (final line in said.split('\n')) {
      final text = line.trim().toLowerCase();
      if (RegExp(r'^\\?([0-9a-f]{64})( |$)').firstMatch(text) case final m?) return m[1]!;
      final close = text.replaceAll(' ', '');
      if (Update._hash.hasMatch(close)) return close;
    }
    return '';
  }

  /// Fetches the package, makes sure that it is whole, and hands it to the program that installs packages.
  Future<void> get() async {
    final u = found;
    if (u == null || state != UpdateState.idle) return;
    state = UpdateState.getting;
    trouble = null;
    part = 0;
    tell();
    File? half;
    try {
      final to = File('${await folder()}${Platform.pathSeparator}${u.file}');
      if (!await to.exists() || await _sum(to) != u.sum) {
        half = File('${to.path}.part');
        final body = await _open(Uri.parse('$place/download/v${u.version}/${u.file}')), out = await half.open(mode: FileMode.write);
        try {
          var have = 0;
          await for (final some in body) {
            have += some.length;
            if (have > u.size) throw const _Refused(_broken);
            await out.writeFrom(some);
            final now = have / u.size;
            if (now - part < .01 && now < 1) continue;
            part = now;
            if (!_gone) tell();
          }
        } finally {
          await out.close();
        }
        if (await _sum(half) != u.sum) throw const _Refused(_broken);
        await half.rename(to.path);
      }
      clicks = await installer();
      if (_gone) return;
      file = to.path;
      state = UpdateState.got;
      tell();
      if (clicks) await open();
      return;
    } on _Refused catch (r) {
      trouble = r.text;
    } on FileSystemException catch (e) {
      trouble = 'It couldn\'t be saved. ${e.osError?.message ?? e.message}';
    } catch (_) {
      trouble = _silent;
    }
    try {
      await half?.delete();
    } on FileSystemException {
      // there was nothing yet
    }
    if (_gone) return;
    state = UpdateState.idle;
    tell();
  }

  static const _broken = 'What came isn\'t what was published, so it was thrown away.';

  Future<void> open() async {
    try {
      final program = switch (arch) {
        'macos' => 'open',
        'windows_x64' => 'explorer',
        _ => 'xdg-open',
      };
      await opener.start([program, file!], folderName(file!));
    } on ProcessException {
      clicks = false;
      if (!_gone) tell();
    }
  }

  /// How to put the new version in place of this one, where no installer does that.
  String? get steps => switch (arch) {
    'macos' => 'Quit Merganser, then drag the new one into Applications and replace the old one.',
    'windows_x64' => 'Close Merganser, then unpack the zip and put its merganser folder in place of the old one.',
    _ => null,
  };

  /// Installs it from a terminal, on Linux.
  String get command => 'sudo apt install \'${file!.replaceAll("'", r"'\''")}\'';
}

class _Refused implements Exception {
  const _Refused(this.text);
  final String text;
}
