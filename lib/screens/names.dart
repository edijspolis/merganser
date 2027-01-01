import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/library.dart';
import '../engine/api/types.dart';
import '../look/field.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/tap.dart';
import '../model/desk.dart';
import '../look/svg.dart';
import '../model/names.dart';
import '../model/settings.dart';
import '../model/shell.dart';
import 'commit_sheet.dart';

/// Lists the names you commit by, and where each is used.
Future<void> showNames(BuildContext context, Shell shell) => showPaper(context, label: 'Your names', width: 760, builder: (_) => _Names(shell));

/// Says who commits here, when you have more than one name, and lets you pick another.
class CommitsAs extends StatelessWidget {
  const CommitsAs(this.shell, this.desk, {super.key});
  final Shell shell;
  final Desk desk;

  Future<void> _choose(BuildContext at) async {
    final now = shell.names.of(desk), fits = shell.names.fitting(desk);
    Identity? usual;
    try {
      usual = await gitIdentity();
    } on Problem catch (_) {
      // then it isn't on the list
    }
    if (!at.mounted || shell.desk != desk) return;
    String note(String email, bool on, {bool place = false}) => [email, if (on) 'used now' else if (place) 'for this place'].join(', ');
    final known = shell.settings.people.any((p) => p.same(now));
    await showPaperMenu(at, title: 'Who commits in ${desk.name}?', width: 360, [
      for (final p in shell.settings.people)
        MenuEntry(
          p.name,
          note: note(p.email, p.same(now), place: identical(p, fits)),
          onTap: () => shell.names.pick(desk, p),
        ),
      if (usual != null && usual.email.isNotEmpty && !shell.settings.people.any((p) => p.same(usual)))
        MenuEntry(usual.name, note: note('${usual.email}, as usual', !known && now?.email == usual.email), onTap: () => shell.names.pick(desk, null)),
      MenuEntry('Change the list', note: 'Your names, and where each is used', starts: true, onTap: () => showNames(at, shell)),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final who = shell.names.of(desk);
    if (who == null) return const SizedBox();
    final says = who.email.isEmpty ? 'Nobody yet' : '${who.name}, ${who.email}';
    return Align(
      alignment: Alignment.centerLeft,
      child: Builder(
        builder: (at) => Tap(
          onTap: () => _choose(at),
          label: 'Commits as $says',
          tip: 'Who commits here',
          radius: 12,
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              Flexible(
                child: Text.rich(
                  TextSpan(
                    text: 'As ',
                    children: [
                      TextSpan(
                        text: says,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(size: 15, color: Ink.mist),
                ),
              ),
              MarkIcon(Mark.chevron, size: 12, color: Ink.mist),
            ],
          ),
        ),
      ),
    );
  }
}

class _Names extends StatefulWidget {
  const _Names(this.shell);
  final Shell shell;

  @override
  State<_Names> createState() => _NamesState();
}

class _NamesState extends State<_Names> {
  final _name = TextEditingController(), _email = TextEditingController(), _places = TextEditingController();
  final _second = FocusNode(), _third = FocusNode();
  late bool _writing = _all.isEmpty;

  /// The one that is being changed, or nothing for a new one.
  Alias? _old;
  String? _wrong;

  /// What the open repository would have as a place.
  List<String> _near = const [];

  List<Alias> get _all => widget.shell.settings.people;

  @override
  void initState() {
    super.initState();
    unawaited(_lookAround());
  }

  @override
  void dispose() {
    for (final c in [_name, _email, _places]) {
      c.dispose();
    }
    _second.dispose();
    _third.dispose();
    super.dispose();
  }

  Future<void> _lookAround() async {
    final d = widget.shell.desk;
    if (d == null) return;
    final found = <String>{};
    try {
      for (final r in await d.session.remotes()) {
        final parts = (plainAddress(r.pushUrl ?? r.url) ?? '').split('/');
        // without the repository itself
        if (parts.length > 1) found.add(parts.sublist(0, parts.length > 2 ? parts.length - 1 : 1).join('/'));
      }
    } on Problem catch (_) {
      // then only the folder
    }
    found.add(_short(File(d.path).parent.path));
    if (mounted) setState(() => _near = found.take(3).toList());
  }

  static String _short(String folder) {
    final home = Settings.home();
    return !Platform.isWindows && folder.startsWith('$home/') ? '~${folder.substring(home.length)}' : folder;
  }

  List<String> get _written => [
    for (final p in _places.text.split(RegExp(r'[,\n]')))
      if (p.trim().isNotEmpty) p.trim(),
  ];

  void _addPlace(String p) => setState(() {
    _places.text = [..._written, p].join(', ');
    _wrong = null;
  });

  Future<void> _addFolder() async {
    final folder = await getDirectoryPath(confirmButtonText: 'Use this folder');
    if (folder != null && mounted) _addPlace(_short(folder));
  }

  void _write(Alias? p) => setState(() {
    _old = p;
    _name.text = p?.name ?? _all.firstOrNull?.name ?? '';
    _email.text = p?.email ?? '';
    _places.text = p?.places.join(', ') ?? '';
    _wrong = null;
    _writing = true;
  });

  String? _trouble(Alias p) {
    if (p.name.isEmpty) return 'Write the name first.';
    if (!p.email.contains('@') || p.email.contains(' ')) return 'That doesn\'t look like an email address.';
    for (final o in _all) {
      if (identical(o, _old)) continue;
      if (o.name == p.name && o.email == p.email) return 'This one is on the list already.';
      for (final place in p.places) {
        if (o.places.any((x) => plainPlace(x) == plainPlace(place))) return '$place is used for ${o.email} already.';
      }
    }
    return null;
  }

  void _changed() {
    widget.shell.settings.save();
    unawaited(widget.shell.names.settleAll());
  }

  /// Repositories are known by where their folder really is, whatever links lead there.
  static Future<String> _real(String place) async {
    if (!isFolder(place)) return place;
    try {
      final real = await Directory(plainFolder(place)).resolveSymbolicLinks();
      return plainFolder(real) == plainFolder(place) ? place : _short(real);
    } on FileSystemException {
      return place;
    }
  }

  Future<void> _keep() async {
    final p = Alias(_name.text.trim(), _email.text.trim(), await Future.wait(_written.map(_real)));
    if (!mounted || !_writing) return;
    if (_trouble(p) case final wrong?) return setState(() => _wrong = wrong);
    final at = _old == null ? -1 : _all.indexOf(_old!);
    at < 0 ? _all.add(p) : _all[at] = p;
    setState(() => _writing = false);
    _changed();
  }

  void _remove(Alias p) {
    final at = _all.indexOf(p);
    _all.removeAt(at);
    setState(() {});
    _changed();
    widget.shell.say(
      Message(
        'Removed ${p.email}',
        action: 'Undo',
        onAction: () {
          _all.insert(at.clamp(0, _all.length), p);
          if (mounted) setState(() {});
          _changed();
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(28, 24, 28, 28),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(_writing ? (_old == null ? 'Another name' : 'Change ${_old!.email}') : 'Your names', style: Type.display(28, color: Ink.ink)),
        const SizedBox(height: 6),
        ...(_writing ? _form() : _list()),
      ],
    ),
  );

  List<Widget> _list() => [
    Text('Each is used where it belongs, and your usual name everywhere else. The line above the commit button says which one it is.', style: Type.ui(color: Ink.dim)),
    const SizedBox(height: 14),
    for (final p in _all)
      Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: Ink.hairline, width: 1.5)),
        ),
        child: Row(
          spacing: 8,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.email,
                    style: Type.ui(size: 17, weight: FontWeight.w600, color: Ink.ink),
                  ),
                  Text(p.name, style: Type.ui(size: 15, color: Ink.ink)),
                  Text(p.places.isEmpty ? 'Only where you pick it yourself' : 'For ${p.places.join(', ')}', style: Type.ui(size: 14, color: Ink.dim)),
                ],
              ),
            ),
            PaperButton('Change', onTap: () => _write(p)),
            PaperButton('Remove', onTap: () => _remove(p)),
          ],
        ),
      ),
    const SizedBox(height: 10),
    Align(
      alignment: Alignment.centerLeft,
      child: PaperButton('Add a name', solid: true, onTap: () => _write(null)),
    ),
  ];

  List<Widget> _field(String label, String hint, TextEditingController c, {FocusNode? focus, FocusNode? next}) => [
    Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 6),
      child: Text(
        label,
        style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
      ),
    ),
    FieldFrame(
      child: Field(
        controller: c,
        focus: focus,
        label: label,
        hint: hint,
        autofocus: focus == null,
        style: Type.ui(size: 17, color: Ink.ink),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        // what was wrong may be right now, and the places below depend on what is written
        onChanged: (_) => setState(() => _wrong = null),
        onSubmitted: (_) => next == null ? _keep() : next.requestFocus(),
      ),
    ),
  ];

  List<Widget> _form() {
    final has = _written.map(plainPlace).toSet(), near = _near.where((p) => !has.contains(plainPlace(p))).toList();
    return [
      Text('Git writes it into your commits in the places below. Commits you made before stay as they are.', style: Type.ui(color: Ink.dim)),
      ..._field('Name', 'Mara Lind', _name, next: _second),
      ..._field('Email', 'mara@work.example', _email, focus: _second, next: _third),
      ..._field('Use it for', 'github.com/your-company, ~/work', _places, focus: _third),
      const SizedBox(height: 10),
      Text('Servers, a company or group on one, or folders, with commas between them. Leave it empty to only pick this name by hand.', style: Type.ui(size: 15, color: Ink.dim)),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final p in near) PaperButton('Add $p', onTap: () => _addPlace(p)),
          PaperButton('Choose a folder', onTap: _addFolder),
        ],
      ),
      if (_wrong case final wrong?)
        Padding(
          padding: const EdgeInsets.only(top: 14),
          child: Semantics(
            liveRegion: true,
            child: Text(
              wrong,
              style: Type.ui(weight: FontWeight.w600, color: Ink.minus),
            ),
          ),
        ),
      const SizedBox(height: 18),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          PaperButton('Keep it', accent: true, height: 48, onTap: _keep),
          PaperButton('Cancel', height: 48, onTap: () => _all.isEmpty ? Navigator.of(context).pop() : setState(() => _writing = false)),
        ],
      ),
    ];
  }
}
