import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';

/// Shows the servers this repository knows.
Future<void> showRemotes(BuildContext context, Shell shell) => showPaper(context, label: 'Remotes', width: 640, builder: (_) => _Remotes(shell));

class _Remotes extends StatefulWidget {
  const _Remotes(this.shell);
  final Shell shell;

  @override
  State<_Remotes> createState() => _RemotesState();
}

class _RemotesState extends State<_Remotes> {
  List<RemoteInfo>? _all;
  String? _trouble;

  /// What the list was read for.
  RepoState? _readFor;

  Shell get shell => widget.shell;

  @override
  void initState() {
    super.initState();
    shell.addListener(_read);
    _read();
  }

  @override
  void dispose() {
    shell.removeListener(_read);
    super.dispose();
  }

  /// Reads the list, and again whenever the repository has changed.
  Future<void> _read() async {
    final desk = shell.desk, state = desk?.state;
    if (state == null || identical(state, _readFor)) return;
    _readFor = state;
    try {
      final all = await desk!.session.remotes();
      if (mounted && identical(state, _readFor)) setState(() => _all = all);
    } on Problem catch (p) {
      if (mounted) setState(() => _trouble = p.message);
    }
  }

  void _close(VoidCallback then) {
    Navigator.of(context).pop();
    then();
  }

  void _menu(BuildContext context, RemoteInfo r, {Offset? at}) {
    final d = shell.desk!, up = d.here?.upstream, name = r.name;
    final note = up == null
        ? 'From then on, ${d.hereName} follows $name/${d.hereName}'
        : r.followers.contains(d.state.branch)
        ? 'To $up'
        : 'Just this once. It goes on following $up.';
    showPaperMenu(context, at: at, [
      MenuEntry('Fetch from $name', note: 'Finds out what is new there', onTap: () => _close(() => d.fetchRemote(name))),
      if (d.state.branch != null && d.state.head != null) MenuEntry('Push ${d.hereName} to $name', note: note, onTap: () => _close(() => d.pushTo(name))),
      if (r.branches > 0) MenuEntry('Forget deleted branches', note: 'Fetches, and drops the ones $name no longer has. You can undo this.', onTap: () => _close(() => d.pruneRemote(name))),
      MenuEntry('Rename or change the address', onTap: () => _close(() => shell.askEditRemote(r))),
      if (r.url.isNotEmpty)
        MenuEntry(
          'Copy the address',
          note: r.secret ? 'Without the password in it' : '',
          onTap: () => _close(() {
            Clipboard.setData(ClipboardData(text: r.url));
            shell.say(const Message('Copied the address'));
          }),
        ),
      MenuEntry('Remove $name', note: 'Only from this list. Nothing changes on the server.', onTap: () => _close(() => shell.askRemoveRemote(r))),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final all = _all;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 24, 28, 14),
          child: Text('Remotes', style: Type.display(28, color: Ink.ink)),
        ),
        if (all == null || all.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 0, 28, 24),
            child: all == null && _trouble == null
                ? const Reading('Reading the remotes')
                : Text(
                    all == null ? _trouble! : 'This repository is only on this computer. Add the address of an empty repository on a server, such as GitHub, to push it there.',
                    style: Type.ui(color: _trouble == null ? Ink.dim : Ink.minus),
                  ),
          )
        else
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [for (final r in all) _line(r)]),
            ),
          ),
        Container(height: 1.5, color: Ink.hairline),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              PaperButton('Add a remote', onTap: () => _close(shell.askAddRemote)),
              if (all != null && all.length > 1) PaperButton('Fetch from all', onTap: () => _close(shell.desk!.fetch)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _line(RemoteInfo r) {
    final follow = switch (r.followers) {
      [] => null,
      [final a] => '$a follows it',
      [final a, final b] => '$a and $b follow it',
      final l => '${plural(l.length, 'branch')} of yours follow it',
    };
    final about = [r.branches == 0 ? 'no branches yet' : plural(r.branches, 'branch'), ?follow].join(', ');
    final push = r.pushUrl;
    Widget small(String text, TextStyle style) => Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
    return Builder(
      builder: (context) => Tap(
        onTap: () => _menu(context, r),
        onRightTap: (at) => _menu(context, r, at: at),
        label: [r.name, r.url, if (push != null) 'pushes to $push', about].join(', '),
        hover: Ink.soft,
        radius: 16,
        inset: true,
        padding: const EdgeInsets.fromLTRB(20, 11, 22, 11),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  small(r.name, Type.ui(size: 17, weight: FontWeight.w600, color: Ink.ink)),
                  const SizedBox(height: 2),
                  small(r.url.isEmpty ? 'no address' : r.url, Type.mono(13, height: 1.5, color: Ink.dim)),
                  if (push != null) small('pushes to $push', Type.mono(13, height: 1.5, color: Ink.dim)),
                  const SizedBox(height: 2),
                  small(about, Type.ui(size: 14, color: Ink.dim)),
                ],
              ),
            ),
            const SizedBox(width: 16),
            const MarkIcon(Mark.chevron, size: 14, color: Ink.dim),
          ],
        ),
      ),
    );
  }
}
