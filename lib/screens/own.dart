import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Ink, Step;

import '../look/field.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/own.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';
import 'told.dart';

/// The menu entries of your own commands for a branch, a commit, a file or the repository, set apart from others.
List<MenuEntry> ownEntries(Shell shell, Spot spot, {String? branch, String? commit, String? file}) => [
  for (final (i, c) in shell.settings.own.where((c) => c.spot == spot).indexed)
    MenuEntry(
      c.name,
      note: c.command,
      starts: i == 0,
      onTap: () => shell.runOwn(c, branch: branch, commit: commit, file: file),
    ),
];

/// Lists your own commands, and lets you change them.
Future<void> showOwn(BuildContext context, Shell shell) => showPaper(context, label: 'Your own commands', width: 760, builder: (_) => _Own(shell));

class _Own extends StatefulWidget {
  const _Own(this.shell);
  final Shell shell;

  @override
  State<_Own> createState() => _OwnState();
}

class _OwnState extends State<_Own> {
  final _name = TextEditingController(), _command = TextEditingController();
  final _next = FocusNode();
  late bool _writing = _all.isEmpty;

  /// The one that is being changed, or nothing for a new one.
  OwnCommand? _old;
  Spot _spot = Spot.commit;
  bool _asks = false;
  String? _wrong;

  List<OwnCommand> get _all => widget.shell.settings.own;

  @override
  void dispose() {
    _name.dispose();
    _command.dispose();
    _next.dispose();
    super.dispose();
  }

  void _write(OwnCommand? c) => setState(() {
    _old = c;
    _name.text = c?.name ?? '';
    _command.text = c?.command ?? '';
    _spot = c?.spot ?? Spot.commit;
    _asks = c?.asks ?? false;
    _wrong = null;
    _writing = true;
  });

  void _keep() {
    final c = OwnCommand(name: _name.text.trim(), command: _command.text.trim(), spot: _spot, asks: _asks);
    if (c.trouble case final wrong?) return setState(() => _wrong = wrong);
    final at = _old == null ? -1 : _all.indexOf(_old!);
    at < 0 ? _all.add(c) : _all[at] = c;
    widget.shell.settings.save();
    setState(() => _writing = false);
  }

  void _remove(OwnCommand c) {
    final at = _all.indexOf(c);
    _all.removeAt(at);
    widget.shell.settings.save();
    setState(() {});
    widget.shell.say(
      Message(
        'Removed ${c.name}',
        action: 'Undo',
        onAction: () {
          _all.insert(at.clamp(0, _all.length), c);
          widget.shell.settings.save();
          if (mounted) setState(() {});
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
        Text(_writing ? (_old == null ? 'New command' : 'Change ${_old!.name}') : 'Your own commands', style: Type.display(28, color: Ink.ink)),
        const SizedBox(height: 6),
        ...(_writing ? _form() : _list()),
      ],
    ),
  );

  List<Widget> _list() => [
    Text('They are in the menus next to what Merganser can do, and in Ctrl+K.', style: Type.ui(color: Ink.dim)),
    const SizedBox(height: 14),
    for (final c in _all)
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
                    c.name,
                    style: Type.ui(size: 17, weight: FontWeight.w600, color: Ink.ink),
                  ),
                  Text(
                    c.command,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Type.mono(14, height: 1.5, color: Ink.dim),
                  ),
                  Text('For ${c.spot.many}${c.asks ? ', asks first' : ''}', style: Type.ui(size: 14, color: Ink.dim)),
                ],
              ),
            ),
            PaperButton('Change', onTap: () => _write(c)),
            PaperButton('Remove', onTap: () => _remove(c)),
          ],
        ),
      ),
    const SizedBox(height: 10),
    Align(
      alignment: Alignment.centerLeft,
      child: PaperButton('Add a command', solid: true, onTap: () => _write(null)),
    ),
  ];

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 6),
    child: Text(
      text,
      style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
    ),
  );

  List<Widget> _form() => [
    _label('Name in the menu'),
    FieldFrame(
      child: Field(
        controller: _name,
        label: 'Name in the menu',
        hint: 'Run the tests',
        autofocus: true,
        style: Type.ui(size: 17, color: Ink.ink),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        onSubmitted: (_) => _next.requestFocus(),
      ),
    ),
    _label('It is about'),
    Align(
      alignment: Alignment.centerLeft,
      child: Choices({for (final s in Spot.values) s: s.title}, value: _spot, onPick: (s) => setState(() => _spot = s), padding: 14),
    ),
    _label('Command'),
    FieldFrame(
      child: Field(
        controller: _command,
        focus: _next,
        label: 'Command',
        hint: switch (_spot) {
          Spot.commit => r'./tools/check.sh $COMMIT',
          Spot.branch => r'./deploy.sh $BRANCH',
          Spot.file => r'npx prettier --write $FILE',
          Spot.repository => 'npm test',
        },
        style: Type.mono(15, color: Ink.ink),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        onSubmitted: (_) => _keep(),
      ),
    ),
    const SizedBox(height: 10),
    Text(switch (_spot) {
      Spot.commit => r'Write $COMMIT for the hash of the commit, and $BRANCH for the branch you are on.',
      Spot.branch => r'Write $BRANCH for the name of the branch, and $COMMIT for the hash of its last commit.',
      Spot.file => r'Write $FILE for the file. $BRANCH and $COMMIT are where you are.',
      Spot.repository => r'$BRANCH and $COMMIT are where you are.',
    }, style: Type.ui(size: 15, color: Ink.dim)),
    const SizedBox(height: 4),
    Text('It runs on this computer, in the folder of the repository. For several commands in a row, write sh -c \'one && two\', or use a script.', style: Type.ui(size: 15, color: Ink.dim)),
    const SizedBox(height: 10),
    Tap(
      onTap: () => setState(() => _asks = !_asks),
      selected: _asks,
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          TickBox(on: _asks, onPaper: true),
          const SizedBox(width: 12),
          Expanded(
            child: Text('Ask before it runs', style: Type.ui(color: Ink.ink)),
          ),
        ],
      ),
    ),
    if (_wrong case final wrong?)
      Padding(
        padding: const EdgeInsets.only(top: 10),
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

/// Shows what a command prints, while it runs and afterwards. It goes on when this is closed.
Future<void> showRun(BuildContext context, Shell shell, OwnRun run) async {
  run.watched = true;
  await showPaper(context, label: run.name, width: 900, builder: (_) => _Run(shell, run));
  run.watched = false;
}

class _Run extends StatefulWidget {
  const _Run(this.shell, this.run);
  final Shell shell;
  final OwnRun run;

  @override
  State<_Run> createState() => _RunState();
}

class _RunState extends State<_Run> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    widget.run.addListener(_news);
    _follow();
  }

  @override
  void dispose() {
    widget.run.removeListener(_news);
    _scroll.dispose();
    super.dispose();
  }

  void _news() {
    // whoever scrolled up to read something stays there
    final end = !_scroll.hasClients || _scroll.position.extentAfter < 40;
    setState(() {});
    if (end) _follow();
  }

  void _follow() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && _scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
  });

  @override
  Widget build(BuildContext context) {
    final run = widget.run, text = run.text.trimRight(), took = lasting(run.took.inMilliseconds);
    final how = run.trouble != null
        ? run.trouble!.message
        : run.running
        ? (run.stopping ? 'Stopping' : 'Running for $took')
        : run.well
        ? 'Done in $took'
        : run.stopping
        ? 'Stopped after $took'
        : 'Failed after $took, with the code ${run.code}';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 24, 28, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(run.name, style: Type.display(28, color: Ink.ink)),
              const SizedBox(height: 4),
              Text(
                run.words.join(' '),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: Type.mono(14, height: 1.5, color: Ink.dim),
              ),
              const SizedBox(height: 14),
              Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: Semantics(
                      liveRegion: !run.running,
                      child: Text(
                        how,
                        style: Type.ui(
                          weight: FontWeight.w600,
                          color: run.running
                              ? Ink.ink
                              : run.well
                              ? Ink.plus
                              : Ink.minus,
                        ),
                      ),
                    ),
                  ),
                  if (text.isNotEmpty) PaperButton('Copy all', onTap: () => Clipboard.setData(ClipboardData(text: text))),
                  if (run.running) PaperButton(run.stopping ? 'Force it to stop' : 'Stop', onTap: run.stop),
                ],
              ),
            ],
          ),
        ),
        Container(height: 1.5, color: Ink.hairline),
        Flexible(
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(28, 18, 28, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (run.cut)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text('That was a lot, so this is only the last part.', style: Type.ui(size: 15, color: Ink.dim)),
                  ),
                if (text.isNotEmpty)
                  SelectableText(text, style: Type.mono(14, height: 1.5, color: Ink.ink))
                else if (run.trouble case final p?)
                  Text('${p.detail}\nIf it is installed, write its whole path, such as /usr/local/bin/${baseName(run.words.first)}.', style: Type.ui(color: Ink.dim))
                else if (run.running)
                  const Align(alignment: Alignment.topLeft, child: Reading('Nothing printed yet'))
                else
                  Text('It printed nothing.', style: Type.ui(color: Ink.dim)),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
