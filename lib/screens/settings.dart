import 'package:flutter/widgets.dart';

import '../engine/api/library.dart';
import '../engine/api/types.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/motion.dart';
import '../look/tap.dart';
import '../model/opener.dart';
import '../model/settings.dart';
import '../model/shell.dart';
import '../model/updates.dart';
import '../model/words.dart';
import 'commit_sheet.dart';
import 'updates.dart';
import 'keys.dart';
import 'names.dart';
import 'own.dart';

/// Shows what can be set, all on one page. Every choice counts at once.
Future<void> showSettings(BuildContext context, Shell shell) => showPaper(context, label: 'Settings', width: 780, builder: (_) => _Settings(shell));

class _Settings extends StatefulWidget {
  const _Settings(this.shell);
  final Shell shell;

  @override
  State<_Settings> createState() => _SettingsState();
}

class _SettingsState extends State<_Settings> {
  /// Who commits usually, and in the open repository.
  Identity? _you, _here;
  String? _trouble;

  Shell get shell => widget.shell;

  /// The server that is being asked.
  String? _asking;

  Future<void> _runOn(String host, bool there) async {
    if (_asking != null || there == (shell.settings.servers[host] ?? false)) return;
    setState(() {
      _asking = host;
      _refused.remove(host);
    });
    final trouble = await shell.runOn(host, there);
    if (!mounted) return;
    setState(() {
      _asking = null;
      if (trouble != null) _refused[host] = trouble;
    });
  }

  /// Servers where git can't run, and why.
  final _refused = <String, String>{};

  String _about(String host) {
    final name = Shell.hostName(host);
    if (_asking == host) return 'Talking to $name…';
    if (_refused[host] case final why?) return why;
    return shell.settings.servers[host] ?? false
        ? 'Git runs there, in a small program. Going back deletes that.'
        : 'Git runs here and reads every file over the network. There, it is much faster. That puts a small program into .cache/merganser on the server.';
  }

  @override
  void initState() {
    super.initState();
    _read();
    shell.opener.lookAgain();
    _lookAround();
    shell.claude.look().then((_) => mounted ? setState(() {}) : null);
  }

  String? _claudeTrouble;

  Future<void> _claude(bool on) async {
    final trouble = await shell.claude.set(on);
    if (mounted) setState(() => _claudeTrouble = trouble);
  }

  List<Program> _editors = const [], _terminals = const [], _mergers = const [];
  Program? _editor, _terminal, _merger;
  bool _looked = false;

  Future<void> _lookAround() async {
    final o = shell.opener;
    final (editors, terminals, mergers, editor, terminal, merger) = await (o.editors(), o.terminals(), o.mergers(), o.editor(), o.terminal(), o.merger()).wait;
    if (!mounted) return;
    setState(() {
      _editors = editors;
      _terminals = terminals;
      _mergers = mergers;
      _merger = merger;
      _editor = editor;
      _terminal = terminal;
      _looked = true;
    });
  }

  Widget _program(String kind, Program? now, List<Program> all, String? set, void Function(String?) keep) {
    void use(String? text) {
      keep(text);
      shell.settings.save();
      _lookAround();
    }

    return Builder(
      builder: (context) => PaperButton(
        now?.name ?? (_looked ? 'Choose one' : 'Looking'),
        onTap: () => showPaperMenu(context, [
          for (final p in all) MenuEntry(p.name, note: p.text, onTap: () => use(p.text)),
          MenuEntry('Something else', note: 'Any command', onTap: () => shell.askProgram(kind, set, use)),
        ]),
      ),
    );
  }

  Future<void> _read() async {
    try {
      final you = await gitIdentity(), path = shell.desk?.path, here = path == null ? null : await gitIdentity(path: path);
      if (!mounted) return;
      setState(() {
        _you = you;
        _here = here;
        _trouble = null;
      });
    } on Problem catch (p) {
      if (mounted) setState(() => _trouble = p.message);
    }
  }

  static String _name(Identity who) => [who.name.isEmpty ? 'no name' : who.name, who.email.isEmpty ? 'no email address' : who.email].join(', ');

  String _who(Identity? you, Identity? here) => [
    if (you != null) you.name.isEmpty && you.email.isEmpty ? 'Git doesn\'t know your name and email address yet.' : _name(you),
    if (here != null && (here.name, here.email) != (you?.name, you?.email)) 'In ${shell.desk?.name}: ${_name(here)}',
  ].join('\n');

  Widget _updates() {
    final u = shell.updates, set = shell.settings, looking = u.state == UpdateState.looking;
    final last = set.checkedAt == 0 ? '' : ' Last looked ${ago(set.checkedAt)}.';
    final about = u.found != null ? 'Version ${u.found!.version} is out.' : (set.checkedAt == 0 ? 'Nobody has looked for a newer one yet.' : 'This is the newest version.');
    return _Line(
      'Merganser ${u.version}',
      looking ? 'Asking GitHub.' : (u.trouble ?? '$about$last'),
      u.found != null ? PaperButton('What\'s new', onTap: () => showUpdate(context, shell)) : PaperButton('Look now', onTap: looking ? null : u.look),
    );
  }

  String _fetching() {
    final d = shell.desk;
    if (d == null) return 'Finds out what is new on the servers of the open repository.';
    if (d.state.remotes.isEmpty) return '${d.name} has no server to ask.';
    final last = d.fetchedAt, when = last == null ? null : ago(last.millisecondsSinceEpoch ~/ 1000);
    if (shell.settings.fetchEvery == 0) return 'What is new on a server shows up when you press Fetch.';
    if (d.fetchTrouble case final p?) return '${p.message}${d.fetchWaits ? ' Fetch ${d.name} yourself once, then it goes on by itself.' : ''}';
    return when == null ? 'Finds out what is new on the servers of ${d.name}.' : 'Last asked the servers of ${d.name} $when.';
  }

  @override
  Widget build(BuildContext context) {
    final motion = MotionScope.of(context);
    return ListenableBuilder(
      listenable: shell,
      builder: (context, _) {
        final set = shell.settings, you = _you, here = _here;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 24, 28, 14),
              child: Row(
                children: [
                  Expanded(
                    child: Text('Settings', style: Type.display(28, color: Ink.ink)),
                  ),
                  PaperButton('All keys', onTap: () => showKeys(context)),
                ],
              ),
            ),
            Container(height: 1.5, color: Ink.hairline),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(28, 0, 28, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _Section('Look', [
                      _Line(
                        'Colours',
                        'For the side with the details. The water is dark either way.',
                        Choices(const {Light.day: 'Light', Light.night: 'Dark', Light.system: 'Like the system'}, value: set.light, onPick: shell.setLight),
                      ),
                      _Line(
                        'Text size',
                        'Everything grows with it, as far as there is room.',
                        Choices({for (final n in Settings.textSizes) n: '$n%'}, value: set.textSize, onPick: shell.showTextSize, padding: 12),
                      ),
                      _Line(
                        'Changes',
                        'Old and new lines below each other, or in two columns.',
                        Choices(
                          const {false: 'Unified', true: 'Side by side'},
                          value: set.sideBySide,
                          onPick: (v) => shell.showDiffs(sideBySide: v),
                        ),
                      ),
                      _Line(
                        'Changed files',
                        'On two lines each, on one, or in folders that you can fold and tick as a whole. Commits and reviews have the folders, too.',
                        Choices(const {FileRows.roomy: 'Roomy', FileRows.compact: 'Compact', FileRows.folders: 'Folders'}, value: set.rows, onPick: shell.showRows),
                      ),
                      _Line(
                        'Changed spaces',
                        'Ignoring them hides lines that only moved to the side.',
                        Choices(
                          const {false: 'Show', true: 'Ignore'},
                          value: set.ignoreSpaces,
                          onPick: (v) => shell.showDiffs(ignoreSpaces: v),
                        ),
                      ),
                      _Line(
                        'Water',
                        'It rests by itself when you do nothing for a while.',
                        Choices(
                          const {false: 'Flowing', true: 'Still'},
                          value: motion.still,
                          onPick: (v) {
                            set
                              ..stillWater = motion.still = v
                              ..save();
                            setState(() {});
                          },
                        ),
                      ),
                    ]),
                    _Section('Servers', [
                      _Line(
                        'Fetch by itself',
                        _fetching(),
                        Choices({for (final n in Settings.fetchChoices) n: n == 0 ? 'Never' : (n == 60 ? '1 hour' : '$n min')}, value: set.fetchEvery, onPick: shell.setFetchEvery, padding: 13),
                      ),
                      for (final host in {?shell.host, ...set.servers.keys})
                        _Line(
                          'Git for folders on ${Shell.hostName(host)}',
                          _about(host),
                          Choices(const {false: 'Here', true: 'On the server'}, value: set.servers[host] ?? false, onPick: (v) => _runOn(host, v)),
                        ),
                    ]),
                    _Section('Other programs', [
                      _Line('Editor', 'Opens files from a commit or from your changes.', _program('editor', _editor, _editors, set.editor, (v) => set.editor = v)),
                      _Line('Terminal', 'Opens in the folder of the repository, from Ctrl+K.', _program('terminal', _terminal, _terminals, set.terminal, (v) => set.terminal = v)),
                      _Line('Merge tool', 'Settles a file with conflicts, from the merge screen.', _program('merge tool', _merger, _mergers, set.merger, (v) => set.merger = v)),
                      _Line(
                        'Your own commands',
                        set.own.isEmpty ? 'Puts commands that you write into the menus of commits, branches and files.' : set.own.map((c) => c.name).join(', '),
                        PaperButton(set.own.isEmpty ? 'Add one' : 'Change', onTap: () => showOwn(context, shell).then((_) => mounted ? setState(() {}) : null)),
                      ),
                      if (shell.claude.able)
                        _Line(
                          'Requests to Claude Code',
                          _claudeTrouble ??
                              'Remembers how your files look before and after each, so that you can see what one changed and undo just that. This adds two entries to the settings of Claude Code.',
                          Choices(const {true: 'On', false: 'Off'}, value: shell.claude.on, onPick: _claude),
                        ),
                    ]),
                    if (shell.updates.able)
                      _Section('New versions', [
                        _updates(),
                        _Line(
                          'Look by itself',
                          'Asks GitHub at the start and once a day which version is the newest, and says nothing about you or your repositories.',
                          Choices(const {true: 'On', false: 'Off'}, value: set.checkUpdates, onPick: shell.updates.setCheck),
                        ),
                      ]),
                    _Section('You and your folders', [
                      _Line('Name and email', _trouble ?? _who(you, here), PaperButton('Change', onTap: you == null ? null : () => shell.askIdentity(you, _read))),
                      _Line(
                        'Other names',
                        set.people.isEmpty
                            ? 'Another name and email for some repositories, such as your work address for those of your company.'
                            : set.people.map((p) => p.places.isEmpty ? p.email : '${p.email} for ${p.places.join(', ')}').join('\n'),
                        PaperButton(set.people.isEmpty ? 'Add one' : 'Change', onTap: () => showNames(context, shell).then((_) => _read())),
                      ),
                      _Line('Clones go into', shell.cloneInto, PaperButton('Choose a folder', onTap: shell.chooseCloneInto)),
                    ]),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Settings that belong together, under a heading.
class _Section extends StatelessWidget {
  const _Section(this.title, this.lines);
  final String title;
  final List<Widget> lines;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 22, bottom: 6),
        child: Semantics(
          header: true,
          child: Text(title, style: Type.display(20, color: Ink.plus)),
        ),
      ),
      Container(height: 1.5, color: Ink.hairline),
      ...lines,
    ],
  );
}

/// One thing to set: what it is, a word about it, and the choices.
class _Line extends StatelessWidget {
  const _Line(this.title, this.note, this.choice);
  final String title, note;
  final Widget choice;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final about = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: Type.ui(size: 17, weight: FontWeight.w600, color: Ink.ink),
          ),
          if (note.isNotEmpty) Text(note, style: Type.ui(size: 14, color: Ink.dim)),
        ],
      );
      // not enough room for both next to each other
      final narrow = box.maxWidth < 620;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: narrow
            ? Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 8, children: [about, choice])
            : Row(
                children: [
                  Expanded(child: about),
                  const SizedBox(width: 28),
                  choice,
                ],
              ),
      );
    },
  );
}
