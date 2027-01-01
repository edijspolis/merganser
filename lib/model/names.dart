import 'dart:async';
import 'dart:io';

import '../engine/api/library.dart';
import '../engine/api/types.dart';
import 'desk.dart';
import 'settings.dart';

/// A name and an email address of yours, and the repositories they are for.
class Alias {
  const Alias(this.name, this.email, [this.places = const []]);
  final String name, email;

  /// Servers, a part of one such as `github.com/harbour-works`, and folders.
  final List<String> places;

  /// The way git writes it.
  String get text => '$name <$email>';

  bool same(Identity? who) => who != null && who.name == name && who.email == email;

  Map<String, dynamic> get json => {'name': name, 'email': email, 'places': places};

  static Alias? read(Object? o) => switch (o) {
    {'name': final String name, 'email': final String email} => Alias(name, email, [
      if (o['places'] case final List<dynamic> all)
        for (final p in all)
          if (p is String) p,
    ]),
    _ => null,
  };
}

/// Tells folders from servers.
bool isFolder(String place) => place.startsWith('/') || place.startsWith('~') || RegExp(r'^[A-Za-z]:[\\/]|^\\\\').hasMatch(place);

/// An address without what differs between the ways to write it, such as `github.com/mara/tidewatch`. Nothing for a folder.
String? plainAddress(String address) {
  var it = address.trim();
  if (it.isEmpty || isFolder(it) || it.startsWith('.') || it.toLowerCase().startsWith('file:')) return null;
  final scheme = it.indexOf('://');
  if (scheme >= 0) it = it.substring(scheme + 3);
  // who signs in, which is in front of the first slash
  final slash = it.indexOf('/'), at = it.lastIndexOf('@', slash < 0 ? it.length : slash);
  if (at >= 0) it = it.substring(at + 1);
  // a port, or the colon of git@host:path
  it = it.replaceFirstMapped(RegExp(r'^([^/:]+):\d+(?=/|$)'), (m) => m[1]!).replaceFirst(':', '/');
  it = it.replaceAll(RegExp('/+'), '/').replaceAll(RegExp(r'^/|/$'), '').toLowerCase();
  if (it.endsWith('.git')) it = it.substring(0, it.length - 4);
  // the same servers under the names they have for strict firewalls
  it = it.replaceFirst(RegExp(r'^(ssh|www)\.github\.com(?=/|$)'), 'github.com').replaceFirst(RegExp(r'^altssh\.gitlab\.com(?=/|$)'), 'gitlab.com');
  return it.isEmpty ? null : it;
}

/// A folder written out in full, with slashes only.
String plainFolder(String folder) {
  final home = Settings.home();
  var it = folder.trim();
  if (it == '~' || it.startsWith('~/') || it.startsWith(r'~\')) it = home + it.substring(1);
  it = it.replaceAll(r'\', Platform.isWindows ? '/' : r'\');
  if (it.length > 1) it = it.replaceFirst(RegExp(r'/+$'), '');
  return Platform.isWindows ? it.toLowerCase() : it;
}

/// Writes a place the same way each time.
String plainPlace(String place) => isFolder(place.trim()) ? plainFolder(place) : plainAddress(place) ?? '';

bool _within(String what, String place) => what == place || what.startsWith(place.endsWith('/') ? place : '$place/');

/// Whom a repository is for, by its folder and the addresses of its servers, the one it pushes to first. What says more
/// about it counts: a part of a server, then a folder, then a whole server. Among those, the longest one does.
Alias? whoFits(List<Alias> people, String path, List<String> addresses) {
  final here = plainFolder(path), there = [for (final a in addresses) ?plainAddress(a)];
  (int, int)? best;
  Alias? found;
  void weigh(Alias p, int kind, int length) {
    if (best != null && (kind < best!.$1 || kind == best!.$1 && length <= best!.$2)) return;
    best = (kind, length);
    found = p;
  }

  for (final address in there.isEmpty ? [''] : there) {
    for (final p in people) {
      for (final place in p.places) {
        final it = plainPlace(place);
        if (it.isEmpty) continue;
        if (isFolder(place)) {
          if (_within(here, it)) weigh(p, 2, it.length);
        } else if (_within(address, it)) {
          weigh(p, it.contains('/') ? 3 : 1, it.length);
        }
      }
    }
    if (found != null) return found;
  }
  return null;
}

/// Sees to it that each repository has the right one of your names. They go into the settings of the repository itself, so
/// that git uses them in a terminal, too. What you set there by other means is left alone.
class Names {
  Names(this.settings, {required this.tell, required this.say, required this.all});
  final Settings settings;
  final void Function() tell;
  final void Function(Message) say;

  /// The repositories that are open.
  final Iterable<Desk> Function() all;

  final _seen = Expando<String>(), _who = Expando<Identity>(), _fits = Expando<Alias>();
  final _turns = Expando<Future<void>>();
  bool _gone = false;

  void dispose() => _gone = true;

  /// Who commits in a repository, when there is more than one to choose from.
  Identity? of(Desk d) => settings.people.isEmpty ? null : _who[d];

  /// The one from the list whose place this is.
  Alias? fitting(Desk d) => _fits[d];

  /// Hears about everything that happens to the repository on screen.
  void follow(Desk? d) {
    if (_gone || d == null) return;
    final now = '${d.remoteEdits} ${d.state.remotes.join('\n')}';
    if (now == _seen[d]) return;
    _seen[d] = now;
    unawaited(settle(d));
  }

  /// Looks at all open repositories again, after the list has changed.
  Future<void> settleAll() => Future.wait([for (final d in all().toList()) settle(d)]);

  Future<void> settle(Desk d) => _inTurn(d, () async {
    final ours = settings.named[d.path];
    if (settings.people.isEmpty && (ours ?? '').isEmpty) return;
    final (who, fits) = await _look(d);
    // what someone else put there stays, and so does what you picked
    if (ours == '' || who.own && ours != '${who.name} <${who.email}>') return;
    if (fits == null) {
      if (who.own) await _write(d, null);
      if (ours != null) _keep(d, null);
      return;
    }
    if (fits.same(who)) return;
    await _write(d, fits);
    _keep(d, fits.text);
    say(Message('Commits in ${d.name} are by ${fits.name} now, ${fits.email}', action: 'Undo', onAction: () => pick(d, null)));
  });

  /// Uses one of them in a repository whatever its place is, or the usual one.
  Future<void> pick(Desk d, Alias? p) => _inTurn(d, () async {
    final (_, fits) = await _look(d);
    await _write(d, p);
    _keep(d, identical(p, fits) ? p?.text : '');
    final now = _who[d];
    say(Message(now == null || now.email.isEmpty ? 'Commits in ${d.name} are by your usual name again' : 'Commits in ${d.name} are by ${now.name} now, ${now.email}'));
  });

  /// One thing after the other, for each repository.
  Future<void> _inTurn(Desk d, Future<void> Function() what) => _turns[d] = (_turns[d] ?? Future<void>.value()).then((_) async {
    if (_gone) return;
    try {
      await what();
    } on Problem catch (p) {
      if (!_gone) say(Message('Your name for ${d.name} could not be set. ${p.message}', detail: p.detail, trouble: true));
    }
    if (!_gone) tell();
  });

  Future<(Identity, Alias?)> _look(Desk d) async {
    final who = await gitIdentity(path: d.path), remotes = d.state.remotes.isEmpty ? const <RemoteInfo>[] : await d.session.remotes();
    final main = d.state.remote;
    final addresses = [
      for (final r in [...remotes.where((r) => r.name == main), ...remotes.where((r) => r.name != main)]) r.pushUrl ?? r.url,
    ];
    _who[d] = who;
    return (who, _fits[d] = whoFits(settings.people, d.path, addresses));
  }

  Future<void> _write(Desk d, Alias? p) async {
    await d.session.setIdentity(name: p?.name ?? '', email: p?.email ?? '', everywhere: false);
    _who[d] = await gitIdentity(path: d.path);
    // which commits are yours goes by the address
    unawaited(d.refresh());
  }

  /// Remembers what was written by itself, so that it can change along with the list. Nothing in it means hands off.
  void _keep(Desk d, String? text) {
    text == null ? settings.named.remove(d.path) : settings.named[d.path] = text;
    settings.save();
  }
}
