import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../look/field.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/forge.dart';
import '../model/forges.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';

/// Shows your repositories on GitHub and GitLab, to clone them.
Future<void> showOnline(BuildContext context, Shell shell) => showPaper(context, label: 'Your repositories online', width: 760, builder: (_) => _Online(shell));

class _Online extends StatefulWidget {
  const _Online(this.shell);
  final Shell shell;

  @override
  State<_Online> createState() => _OnlineState();
}

class _OnlineState extends State<_Online> {
  static const _tall = 66.0;
  final _text = TextEditingController(), _scroll = ScrollController(), _focus = FocusNode();
  String? _server;
  List<Listed>? _all;
  ForgeTrouble? _trouble;
  bool _busy = false, _more = false;
  int _at = 0, _page = 0, _turn = 0;

  Shell get shell => widget.shell;
  Forges get forges => shell.forges;

  @override
  void initState() {
    super.initState();
    _server = forges.accounts.keys.firstOrNull;
    if (_server != null) unawaited(_load());
  }

  @override
  void dispose() {
    _turn++;
    _text.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _load({bool next = false}) async {
    final account = forges.accounts[_server];
    if (account == null) return;
    final turn = ++_turn, page = next ? _page + 1 : 1;
    setState(() {
      _busy = true;
      _trouble = null;
      if (!next) _all = null;
    });
    try {
      final got = await yourRepositories(forges.access(account.kind, _server!), page);
      if (!mounted || turn != _turn) return;
      setState(() {
        _page = page;
        _more = got.more;
        _all = [...?_all, ...got.all];
      });
    } on ForgeTrouble catch (t) {
      if (mounted && turn == _turn) setState(() => _trouble = t);
    } finally {
      if (mounted && turn == _turn) setState(() => _busy = false);
    }
  }

  void _signIn(ForgeKind kind, String? server) {
    final before = {...forges.accounts.keys};
    shell.askToken(
      kind,
      server: server,
      then: () {
        if (!mounted) return;
        _server = server ?? forges.accounts.keys.where((s) => !before.contains(s)).firstOrNull ?? _server;
        unawaited(_load());
      },
    );
  }

  void _clone(Listed r) {
    if (shell.cloning != null) return setState(() => _trouble = const ForgeTrouble(ForgeProblem.other, 'Another clone is still running.'));
    Navigator.of(context).pop();
    shell.url.text = shell.settings.cloneOverSsh ? r.ssh : r.https;
    unawaited(shell.clone());
  }

  void _step(int by, int count) {
    if (count == 0) return;
    setState(() => _at = (_at + by) % count);
    if (!_scroll.hasClients) return;
    final top = 8 + _at * _tall, view = _scroll.position;
    if (top < view.pixels) {
      _scroll.jumpTo((top - 8).clamp(0, view.maxScrollExtent));
    } else if (top + _tall > view.pixels + view.viewportDimension) {
      _scroll.jumpTo((top + _tall + 8 - view.viewportDimension).clamp(0, view.maxScrollExtent));
    }
  }

  KeyEventResult _key(List<Listed> all, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    switch (e.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        _step(1, all.length);
      case LogicalKeyboardKey.arrowUp:
        _step(-1, all.length);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when _focus.hasFocus:
        if (_at < all.length) _clone(all[_at]);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// The servers one can sign in to and hasn't.
  List<(String, VoidCallback)> get _others => [
    for (final MapEntry(key: server, value: kind) in Forges.usual.entries)
      if (!forges.accounts.containsKey(server)) (kind.title, () => _signIn(kind, server)),
    for (final server in shell.settings.forges.keys)
      if (!forges.accounts.containsKey(server) && forges.kindOf(server) != null) (server.split('://').last, () => _signIn(forges.kindOf(server)!, server)),
    ('Your own GitLab', () => _signIn(ForgeKind.gitLab, null)),
  ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: shell,
    builder: (context, _) {
      if (!forges.accounts.containsKey(_server)) return _welcome();
      final words = _text.text.toLowerCase().split(' ').where((w) => w.isNotEmpty);
      final fitting = [
        for (final r in _all ?? const <Listed>[])
          if (words.every('${r.path} ${r.about}'.toLowerCase().contains)) r,
      ];
      if (_at >= fitting.length) _at = 0;
      return Focus(canRequestFocus: false, skipTraversal: true, onKeyEvent: (_, e) => _key(fitting, e), child: _repositories(fitting));
    },
  );

  Widget _welcome() => Padding(
    padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Your repositories online', style: Type.display(28, color: Ink.ink)),
        const SizedBox(height: 12),
        Text('Sign in to see them all here, and clone one with a click.', style: Type.ui(color: Ink.dim)),
        const SizedBox(height: 18),
        Wrap(spacing: 8, runSpacing: 8, children: [for (final (text, go) in _others) PaperButton(text, onTap: go)]),
      ],
    ),
  );

  Widget _repositories(List<Listed> fitting) {
    final account = forges.accounts[_server]!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 76,
          child: Center(
            child: Field(
              controller: _text,
              focus: _focus,
              autofocus: true,
              label: 'Find a repository',
              hint: 'Which repository?',
              style: Type.display(26, weight: FontWeight.w500, height: 1.3, color: Ink.ink),
              padding: const EdgeInsets.symmetric(horizontal: 28),
              onChanged: (_) => setState(() => _at = 0),
            ),
          ),
        ),
        Stack(
          children: [
            Container(height: 1.5, color: Ink.hairline),
            FlowLine(on: _busy && _all != null, height: 3),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (forges.accounts.length > 1)
                Choices(
                  {for (final s in forges.accounts.keys) s: Forges.usual[s]?.title ?? s.split('://').last},
                  value: _server!,
                  onPick: (s) {
                    _server = s;
                    unawaited(_load());
                  },
                ),
              Choices(
                const {false: 'https', true: 'SSH'},
                value: shell.settings.cloneOverSsh,
                onPick: (v) {
                  shell.settings
                    ..cloneOverSsh = v
                    ..save();
                  setState(() {});
                },
              ),
              Choices(const {false: 'All history', true: 'Only recent'}, value: shell.settings.cloneRecent, onPick: (v) => setState(() => shell.cloneOnlyRecent(v))),
              Text(shell.settings.cloneOverSsh ? 'Clones with your SSH key' : (account.git ? 'Clones with your token' : 'Git may ask who you are'), style: Type.ui(size: 14, color: Ink.dim)),
            ],
          ),
        ),
        if (_trouble case final t?)
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 10, 28, 10),
            child: Semantics(
              liveRegion: true,
              child: Text(
                t.message,
                style: Type.ui(weight: FontWeight.w600, color: Ink.minus),
              ),
            ),
          ),
        if (fitting.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 14, 28, 24),
            child: _all == null
                ? (_trouble == null ? const Reading('Asking for your repositories') : PaperButton('Try again', onTap: _load))
                : Text(_all!.isEmpty ? 'You have no repositories there, or your token isn\'t allowed to see them.' : 'Nothing matches that.', style: Type.ui(color: Ink.dim)),
          )
        else
          Flexible(
            child: ListView.builder(controller: _scroll, shrinkWrap: true, padding: const EdgeInsets.all(8), itemExtent: _tall, itemCount: fitting.length, itemBuilder: (_, i) => _line(fitting[i], i)),
          ),
        Container(height: 1.5, color: Ink.hairline),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (_more) PaperButton(_busy ? 'Asking' : 'Show more', onTap: _busy ? null : () => _load(next: true)),
              Builder(
                builder: (context) => PaperButton('Another account', onTap: () => showPaperMenu(context, [for (final (text, go) in _others) MenuEntry(text, onTap: go)])),
              ),
              QuietButton(
                'Sign out ${account.name}',
                tip: 'Forgets your token',
                onTap: () {
                  forges.signOut(_server!);
                  _server = forges.accounts.keys.firstOrNull;
                  _all = null;
                  if (_server != null) unawaited(_load());
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _line(Listed r, int i) {
    final on = i == _at, about = [if (r.private) 'private', if (r.fork) 'a fork', if (r.changed > 0) ago(r.changed), if (r.about.isNotEmpty) r.about].join(', ');
    return MouseRegion(
      onEnter: (_) => setState(() => _at = i),
      child: ExcludeFocus(
        child: Tap(
          onTap: () => _clone(r),
          color: on ? Ink.soft : null,
          hover: Ink.soft,
          radius: 16,
          height: _tall,
          selected: on,
          label: 'Clone ${r.path}, $about',
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      r.path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
                    ),
                    Text(
                      about,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Type.ui(size: 14, color: Ink.dim),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              Text(
                'Clone',
                style: Type.ui(size: 15, weight: FontWeight.w600, color: on ? Ink.plus : Ink.dim),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
