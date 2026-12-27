import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Ink;

import '../look/field.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/code.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/forge.dart';
import '../model/forges.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'checks.dart';
import 'commit_sheet.dart';

/// Shows the pull requests or the issues of the open repository.
Future<void> showRequests(BuildContext context, Shell shell, {bool issues = false}) =>
    showPaper(context, label: issues ? 'Issues' : 'Pull requests', width: 860, builder: (_) => _Requests(shell, issues));

/// "pull request" → "Pull requests"
String requestsTitle(ForgeKind k) => '${k.request[0].toUpperCase()}${k.request.substring(1)}s';

class _Requests extends StatefulWidget {
  const _Requests(this.shell, this.issues);
  final Shell shell;
  final bool issues;

  @override
  State<_Requests> createState() => _RequestsState();
}

class _RequestsState extends State<_Requests> {
  static const _tall = 66.0;
  final _text = TextEditingController(), _scroll = ScrollController(), _focus = FocusNode();
  late bool _issues = widget.issues;
  bool _open = true, _more = false, _busy = false, _hasIssues = true;
  int _at = 0, _page = 0;

  /// Counts what was asked for, so that a late answer doesn't end up in another list.
  int _turn = 0;
  Project? _place;
  List<Topic>? _all;
  ForgeTrouble? _trouble;
  Topic? _shown;

  Shell get shell => widget.shell;
  Forges get forges => shell.forges;

  @override
  void initState() {
    super.initState();
    _place = forges.home;
    unawaited(_begin());
  }

  @override
  void dispose() {
    _turn++;
    _text.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Finds out first whether this is a fork, because then the project it came from is the one to look at.
  Future<void> _begin() async {
    final p = _place;
    if (p == null) return;
    final turn = ++_turn;
    setState(() {
      _busy = true;
      _trouble = null;
      _all = null;
    });
    try {
      final it = await forges.about(p);
      if (!mounted || turn != _turn) return;
      _hasIssues = it.issues;
      if (it.parent != null && forges.home != null && !forges.home!.same(p) && p.remote != 'upstream') {
        _place = forges.home;
        _hasIssues = (await forges.about(_place!)).issues;
        if (!mounted || turn != _turn) return;
      }
    } on ForgeTrouble catch (t) {
      if (!mounted || turn != _turn) return;
      return setState(() {
        _trouble = t;
        _busy = false;
      });
    }
    await _load();
  }

  Future<void> _load({bool next = false}) async {
    final p = _place;
    if (p == null) return;
    final turn = ++_turn, page = next ? _page + 1 : 1;
    setState(() {
      _busy = true;
      _trouble = null;
      if (!next) {
        _all = null;
        _more = false;
        _at = 0;
      }
    });
    try {
      final got = await topics(forges.to(p), p, issues: _issues, open: _open, page: page);
      if (!mounted || turn != _turn) return;
      setState(() {
        _page = page;
        _more = got.more;
        final known = {for (final t in _all ?? const <Topic>[]) t.number};
        _all = [...?_all, ...got.all.where((t) => !known.contains(t.number))];
      });
      if (!next) unawaited(_readChecks(turn));
    } on ForgeTrouble catch (t) {
      if (mounted && turn == _turn) setState(() => _trouble = t);
    } finally {
      if (mounted && turn == _turn) setState(() => _busy = false);
    }
  }

  /// Asks for the checks of those on top. That is a question for each, which the servers only like from people they know.
  Future<void> _readChecks(int turn) async {
    if (_issues || !_open || !forges.accounts.containsKey(_place!.server)) return;
    for (final t in _all!.take(12)) {
      if (!mounted || turn != _turn) return;
      try {
        await forges.read(t.request!.head);
      } on ForgeTrouble catch (_) {
        return;
      }
    }
  }

  void _show(Topic? t) => setState(() => _shown = t);

  void _close(VoidCallback then) {
    Navigator.of(context).pop();
    then();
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

  KeyEventResult _key(List<Topic> all, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    if (_shown != null) {
      if (e.logicalKey != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
      _show(null);
      return KeyEventResult.handled;
    }
    switch (e.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        _step(1, all.length);
      case LogicalKeyboardKey.arrowUp:
        _step(-1, all.length);
      // on a button, Enter presses that button
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when _focus.hasFocus:
        if (_at < all.length) _show(all[_at]);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: shell,
    builder: (context, _) {
      final p = _place;
      if (shell.desk == null) return const SizedBox();
      if (p == null) return _nowhere();
      final words = _text.text.toLowerCase().split(' ').where((w) => w.isNotEmpty);
      final fitting = [
        for (final t in _all ?? const <Topic>[])
          if (words.every('${t.name} ${t.title} ${t.who} ${t.request?.from ?? ''} ${t.labels.join(' ')}'.toLowerCase().contains)) t,
      ];
      if (_at >= fitting.length) _at = 0;
      return Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, e) => _key(fitting, e),
        child: _shown == null ? _list(p, fitting) : _One(shell: shell, topic: _shown!, onBack: () => _show(null), close: _close),
      );
    },
  );

  Widget _list(Project p, List<Topic> fitting) {
    final requests = requestsTitle(p.kind), account = forges.accounts[p.server], what = _issues ? 'issue' : p.kind.request;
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
              label: 'Find one',
              hint: 'Which $what?',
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
              if (_hasIssues || _issues)
                Choices(
                  {false: requests, true: 'Issues'},
                  value: _issues,
                  onPick: (v) {
                    if (v == _issues) return;
                    _issues = v;
                    unawaited(_load());
                  },
                ),
              Choices(
                const {true: 'Open', false: 'Closed'},
                value: _open,
                onPick: (v) {
                  if (v == _open) return;
                  _open = v;
                  unawaited(_load());
                },
              ),
              forges.places.length > 1
                  ? Builder(
                      builder: (context) => QuietButton(
                        p.path,
                        tip: 'Look at another project',
                        onTap: () => showPaperMenu(context, [
                          for (final o in forges.places)
                            MenuEntry(
                              o.path,
                              note: o.remote == null ? 'What yours was forked from' : 'Your remote ${o.remote}',
                              onTap: () {
                                setState(() => _place = o);
                                unawaited(_load());
                              },
                            ),
                        ]),
                      ),
                    )
                  : Text(p.path, style: Type.ui(size: 14, color: Ink.dim)),
            ],
          ),
        ),
        if (_trouble case final t?)
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 12, 28, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 14,
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(
                    t.message,
                    style: Type.ui(weight: FontWeight.w600, color: Ink.minus),
                  ),
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    if (account == null && t.kind != ForgeProblem.offline || t.kind == ForgeProblem.signIn) PaperButton('Sign in', solid: true, onTap: _signIn),
                    PaperButton('Try again', onTap: _begin),
                  ],
                ),
              ],
            ),
          )
        else if (fitting.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 14, 28, 24),
            child: _all == null
                ? Reading('Asking ${p.kind.title}')
                : Text(
                    _all!.isEmpty ? 'There are no ${_open ? 'open' : 'closed'} ${what}s.' : 'Nothing matches that${_more ? ' among the newest ${grouped(_all!.length)}' : ''}.',
                    style: Type.ui(color: Ink.dim),
                  ),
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
              if (_issues) PaperButton('New issue', onTap: () => shell.askIssue(p, then: _load)) else PaperButton('New ${p.kind.request}', onTap: () => _close(shell.askPropose)),
              if (_more) PaperButton(_busy ? 'Asking' : 'Show more', onTap: _busy ? null : () => _load(next: true)),
              PaperButton('Open on ${p.kind.title}', onTap: () => shell.browse('${p.web}/${_page_(p)}')),
              if (account != null)
                QuietButton('Sign out ${account.name}', tip: 'Forgets your token', onTap: () => forges.signOut(p.server))
              else if (_trouble == null)
                PaperButton('Sign in', onTap: _signIn),
            ],
          ),
        ),
      ],
    );
  }

  String _page_(Project p) => p.kind == ForgeKind.gitHub ? (_issues ? 'issues' : 'pulls') : '-/${_issues ? 'issues' : 'merge_requests'}';

  void _signIn() => shell.askToken(
    _place!.kind,
    server: _place!.server,
    then: () {
      if (mounted) unawaited(_begin());
    },
  );

  Widget _nowhere() {
    final it = forges.unknown;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Pull requests and issues', style: Type.display(28, color: Ink.ink)),
          const SizedBox(height: 12),
          Text(
            it == null ? 'This repository isn\'t on GitHub or GitLab. Once it has a remote there, they show up here.' : 'This repository is on ${it.server.split('://').last}. What runs there?',
            style: Type.ui(color: Ink.dim),
          ),
          if (it != null) ...[
            const SizedBox(height: 18),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (k, text) in const [(ForgeKind.gitLab, 'GitLab'), (ForgeKind.gitHub, 'GitHub Enterprise')])
                  PaperButton(
                    text,
                    onTap: () {
                      forges.name(it.server, k);
                      setState(() => _place = Project(k, it.server, it.path));
                      unawaited(_begin());
                    },
                  ),
                PaperButton('Something else', onTap: () => Navigator.of(context).pop()),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _line(Topic t, int i) {
    final on = i == _at, checks = t.request == null ? null : forges.checks(t.request!.head), here = _isHere(shell.desk!, t);
    final about = [if (here) 'You are on it', t.name, 'by ${t.who}', ago(t.changed), if (t.request case final r?) '${r.from} into ${r.into}', ...t.labels.take(3)].join(', ');
    return MouseRegion(
      onEnter: (_) => setState(() => _at = i),
      child: ExcludeFocus(
        child: Tap(
          onTap: () => _show(t),
          color: on ? Ink.soft : null,
          hover: Ink.soft,
          radius: 16,
          height: _tall,
          selected: on,
          label: '${t.title}, $about${checks?.state == null ? '' : ', ${checks!.words}'}',
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              TopicMark(t),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t.title,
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
              if (t.state == TopicState.draft) Text('draft', style: Type.ui(size: 14, color: Ink.dim)),
              if ((t.comments ?? 0) > 0) Text(plural(t.comments!, 'comment'), style: Type.ui(size: 14, color: Ink.dim)),
              if (checks?.state case final s?) ...[const SizedBox(width: 12), CheckMark(s, onPaper: true, size: 18)],
            ],
          ),
        ),
      ),
    );
  }
}

bool _isHere(Desk desk, Topic t) => t.request != null && desk.state.head == t.request!.head;

/// Whether it is open, a draft, merged or closed.
class TopicMark extends StatelessWidget {
  const TopicMark(this.topic, {super.key});
  final Topic topic;

  @override
  Widget build(BuildContext context) => MarkIcon(
    topic.request != null
        ? Mark.proposal
        : topic.state == TopicState.closed
        ? Mark.circleTick
        : Mark.circleDot,
    size: 18,
    width: 1.7,
    color: switch (topic.state) {
      TopicState.open => Ink.plus,
      TopicState.draft => Ink.dim,
      TopicState.merged => const Color(0xff6a3fc0),
      TopicState.closed => topic.request == null ? const Color(0xff6a3fc0) : Ink.minus,
    },
  );
}

/// One pull request or issue, with everything people wrote about it.
class _One extends StatefulWidget {
  const _One({required this.shell, required this.topic, required this.onBack, required this.close});
  final Shell shell;
  final Topic topic;
  final VoidCallback onBack;

  /// Closes the dialog, then does something.
  final void Function(VoidCallback then) close;

  @override
  State<_One> createState() => _OneState();
}

class _OneState extends State<_One> {
  List<Remark>? _remarks;
  String? _trouble;
  bool _allChecks = false;

  Shell get shell => widget.shell;
  Topic get t => widget.topic;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
    if (t.request case final r?) unawaited(shell.forges.read(r.head).then((_) {}, onError: (_) {}));
  }

  Future<void> _read() async {
    try {
      final all = await remarks(shell.forges.to(t.place), t);
      if (mounted) setState(() => _remarks = all);
    } on ForgeTrouble catch (e) {
      if (mounted) setState(() => _trouble = e.message);
    }
  }

  static String _state(TopicState s) => switch (s) {
    TopicState.open => 'Open',
    TopicState.draft => 'Draft',
    TopicState.merged => 'Merged',
    TopicState.closed => 'Closed',
  };

  @override
  Widget build(BuildContext context) {
    final r = t.request, desk = shell.desk!, checks = r == null ? null : shell.forges.checks(r.head), here = _isHere(desk, t);
    final dim = Type.ui(size: 15, color: Ink.dim);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 28, 0),
          child: Row(
            children: [
              Tap(
                onTap: widget.onBack,
                label: 'Back to the list',
                autofocus: true,
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                center: true,
                child: const MarkIcon(Mark.back, color: Ink.ink),
              ),
              const SizedBox(width: 4),
              TopicMark(t),
              const SizedBox(width: 8),
              Text('${_state(t.state)}, ${t.name}', style: dim),
            ],
          ),
        ),
        Flexible(
          child: SelectionArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(28, 8, 28, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(t.title, style: Type.display(28, height: 1.15, color: Ink.ink)),
                  const SizedBox(height: 8),
                  Text('${t.who}, ${ago(t.made)}', style: dim),
                  if (r != null) Text('Wants to merge ${r.home != null && r.home != t.place.path ? '${r.home}:' : ''}${r.from} into ${r.into}', style: dim),
                  if (t.labels.isNotEmpty) Text(t.labels.join(', '), style: dim),
                  if (checks?.state != null)
                    SelectionOff(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Tap(
                              onTap: () => setState(() => _allChecks = !_allChecks),
                              color: checks!.state == CheckState.failed ? Ink.removed : Ink.soft,
                              radius: 10,
                              height: 32,
                              padding: const EdgeInsets.only(left: 9, right: 12),
                              center: true,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                spacing: 7,
                                children: [
                                  CheckMark(checks.state!, onPaper: true),
                                  Text(
                                    checks.words,
                                    style: Type.ui(size: 14, weight: FontWeight.w600, color: Ink.ink),
                                  ),
                                ],
                              ),
                            ),
                            if (_allChecks) CheckLines(shell: shell, checks: checks),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 18),
                  Text(readable(t.body).isEmpty ? 'Without a description.' : readable(t.body), style: Type.ui(height: 1.5, color: readable(t.body).isEmpty ? Ink.dim : Ink.ink)),
                  if (_remarks == null && _trouble == null) const Padding(padding: EdgeInsets.only(top: 22), child: Reading('Asking for the comments')),
                  if (_trouble != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 22),
                      child: Text('The comments aren\'t here. $_trouble', style: dim),
                    ),
                  for (final c in _remarks ?? const <Remark>[]) _remark(c),
                ],
              ),
            ),
          ),
        ),
        Container(height: 1.5, color: Ink.hairline),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (r != null) PaperButton(here ? 'You are on it' : 'Switch to it', solid: !here, onTap: here || desk.busy != null ? null : () => widget.close(() => shell.checkOut(t))),
              PaperButton('Open on ${t.place.kind.title}', onTap: () => shell.browse(t.url)),
              PaperButton(
                'Copy the address',
                onTap: () {
                  Clipboard.setData(ClipboardData(text: t.url));
                  shell.say(const Message('Copied the address'));
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _remark(Remark c) => Padding(
    padding: const EdgeInsets.only(top: 22),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(height: 1.5, color: Ink.hairline),
        const SizedBox(height: 14),
        Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: c.who,
                style: Type.ui(size: 15, weight: FontWeight.w600, color: Ink.ink),
              ),
              TextSpan(text: '${c.verdict.isEmpty ? '' : ' ${c.verdict}'}, ${ago(c.time)}'),
            ],
          ),
          style: Type.ui(size: 15, color: Ink.dim),
        ),
        if (readable(c.text).isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(readable(c.text), style: Type.ui(height: 1.5, color: Ink.ink)),
          ),
      ],
    ),
  );
}

/// What people wrote, without the notes that forms leave in it for whoever fills them in.
String readable(String text) => text.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
