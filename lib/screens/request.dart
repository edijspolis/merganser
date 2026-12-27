import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Ink;

import '../engine/api/types.dart';
import '../look/code.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/forge.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'checks.dart';
import 'commit_sheet.dart';
import 'inside.dart';

bool isHere(Desk desk, Topic t) => t.request != null && desk.state.head == t.request!.head;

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

/// One pull request or issue, with everything people wrote about it and what it changes.
class OneRequest extends StatefulWidget {
  const OneRequest({super.key, required this.shell, required this.topic, required this.onBack, required this.onChanged, required this.close});
  final Shell shell;
  final Topic topic;
  final VoidCallback onBack;

  /// It isn't what the list says any more.
  final VoidCallback onChanged;

  /// Closes the dialog, then does something.
  final void Function(VoidCallback then) close;

  @override
  State<OneRequest> createState() => _OneRequestState();
}

class _OneRequestState extends State<OneRequest> {
  List<Talk>? _talks;
  String? _trouble;
  bool _allChecks = false;

  /// Where it stands, for those who may do something about it.
  Standing? _now;
  String? _unknown;
  Future<void>? _asking;

  /// Its changes are on screen, beginning with this file.
  bool _changes = false;
  String? _first;
  Ends? _ends;
  Problem? _snag;

  Shell get shell => widget.shell;
  Topic get t => _now?.topic ?? widget.topic;
  bool get _signed => shell.forges.accounts.containsKey(widget.topic.place.server);

  @override
  void initState() {
    super.initState();
    unawaited(_readTalks());
    unawaited(_asking = _readStanding());
    if (t.request case final r?) unawaited(shell.forges.read(r.head).then((_) {}, onError: (_) {}));
  }

  Future<void> _readTalks() async {
    try {
      final all = await talks(shell.forges.to(t.place), t);
      if (mounted) {
        setState(() {
          _talks = all;
          _trouble = null;
        });
      }
    } on ForgeTrouble catch (e) {
      if (mounted) setState(() => _trouble = e.message);
    }
  }

  Future<void> _readStanding() async {
    final it = widget.topic;
    // GitHub allows strangers little, and there is nothing they could do
    if (it.request == null || (!_signed && it.place.kind == ForgeKind.gitHub)) return;
    try {
      final now = await standing(shell.forges.to(it.place), it, shell.forges.accounts[it.place.server]?.name ?? '');
      if (!mounted) return;
      setState(() {
        // new commits came in, so what is on screen is about older ones
        if (_ends != null && _ends!.to != now.topic.request!.head) _ends = null;
        _now = now;
        _unknown = null;
      });
      if (_changes && _ends == null) unawaited(_peek());
    } on ForgeTrouble catch (e) {
      if (mounted) setState(() => _unknown = e.message);
    }
  }

  /// Reads everything again, after something was done or someone signed in.
  void _again() {
    if (!mounted) return;
    unawaited(_readTalks());
    unawaited(_asking = _readStanding());
  }

  void _changed() {
    _again();
    widget.onChanged();
  }

  void _show([String? path]) {
    setState(() {
      _changes = true;
      _first = path;
    });
    if (_ends == null) unawaited(_peek());
  }

  Future<void> _peek() async {
    setState(() => _snag = null);
    try {
      // GitLab only says there where a merged one began
      await _asking;
      if (!mounted) return;
      final ends = await shell.peek(t);
      if (mounted) setState(() => _ends = ends);
    } on Problem catch (p) {
      if (mounted) setState(() => _snag = p);
    }
  }

  static String _state(TopicState s) => switch (s) {
    TopicState.open => 'Open',
    TopicState.draft => 'Draft',
    TopicState.merged => 'Merged',
    TopicState.closed => 'Closed',
  };

  // ---- what can be done ----

  Widget _commentButton() => PaperButton('Comment', onTap: () => shell.askComment(t, then: _again));

  /// Approving, asking for changes and merging, as far as they are up to you.
  List<Widget> _deeds() {
    final now = _now;
    if (now == null) return const [];
    void ask(bool approve) => shell.askReview(t, approve: approve, then: _again);
    return [
      if (now.mayApprove)
        t.place.kind == ForgeKind.gitLab
            ? PaperButton('Approve', onTap: () => ask(true))
            : Builder(
                builder: (context) => PaperButton(
                  'Review',
                  onTap: () => showPaperMenu(context, [
                    MenuEntry('Approve', note: 'It can go in the way it is', onTap: () => ask(true)),
                    MenuEntry('Ask for changes', note: 'Something has to be different first', onTap: () => ask(false)),
                  ]),
                ),
              ),
      if (now.mayMerge && now.ways.isNotEmpty)
        Builder(
          builder: (context) => PaperButton(
            'Merge',
            onTap: !now.ready
                ? null
                : now.ways.length == 1
                ? () => shell.askMerge(now, now.ways.single, then: _changed)
                : () => showPaperMenu(context, [
                    for (final w in now.ways)
                      MenuEntry(
                        w.title,
                        note: w.about,
                        onTap: () => shell.askMerge(now, w, then: _changed),
                      ),
                  ]),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => _changes ? _inside() : _whole();

  // ---- its changes ----

  Widget _inside() {
    final ends = _ends,
        snag = _snag,
        desk = shell.desk!,
        r = t.request!,
        talks = [
          for (final c in _talks ?? const <Talk>[])
            if (c.spot != null) c,
        ];
    return Inside(
      key: ValueKey((ends?.from, ends?.to, snag)),
      shell: shell,
      back: t.name,
      onBack: () => setState(() => _changes = false),
      title: t.title,
      about: snag != null ? '' : 'What ${r.from} changes in ${r.into}. ${talks.isEmpty ? '' : '${plural(talks.length, 'thread')} on lines. '}Click the number of a line to write about it.',
      first: _first,
      buttons: snag != null
          ? [if (snag.ask case final who? when snag.kind == ProblemKind.signIn) PaperButton('Sign in', solid: true, onTap: () => shell.askSignIn(who, _peek)), PaperButton('Try again', onTap: _peek)]
          : [_commentButton(), ..._deeds()],
      nothing: snag?.message ?? 'It changes no files.',
      files: snag != null ? () async => const [] : (ends == null ? null : () => desk.session.filesBetween(from: ends.from, to: ends.to)),
      diff: (path, {required all, required loose}) => desk.session.diffBetween(from: ends!.from, to: ends.to, path: path, all: all, loose: loose),
      pictures: (path) => desk.session.picturesBetween(from: ends!.from, to: ends.to, path: path),
      notes: (diff) => LineNotes(
        [
          for (final c in talks)
            if (c.spot!.path == diff.path || (c.spot!.old && c.spot!.path == diff.oldPath)) (line: c.spot!.line, old: c.spot!.old, outdated: c.outdated, child: _under(c)),
        ],
        onLine: (l) => shell.askComment(
          t,
          on: Line(path: diff.path, oldPath: diff.oldPath ?? diff.path, oldNo: l.oldNo, newNo: l.newNo),
          head: ends!.to,
          now: _now,
          then: _again,
        ),
      ),
    );
  }

  /// A thread under the line it is about.
  Widget _under(Talk c) => Container(
    decoration: const BoxDecoration(
      color: Ink.paper,
      border: Border.symmetric(horizontal: BorderSide(color: Ink.hairline, width: 1.5)),
    ),
    padding: const EdgeInsets.fromLTRB(40, 12, 40, 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (c.outdated || c.spot!.line == 0)
          Text(c.outdated ? 'On an earlier version, ${c.spot!.old ? 'old ' : ''}line ${c.spot!.line}' : 'On the whole file', style: Type.ui(size: 14, color: Ink.dim)),
        ..._remarks(c),
        _answers(c),
      ],
    ),
  );

  Widget _answers(Talk c) => Transform.translate(
    offset: const Offset(-12, 0),
    child: SelectionOff(
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (c.id != null)
            QuietButton(
              'Answer',
              onTap: () => shell.askComment(t, to: c, then: _again),
            ),
          if (c.resolved != null && c.id != null && _signed) QuietButton(c.resolved! ? 'Open it again' : 'Resolve', tip: c.resolved! ? null : 'It is settled', onTap: () => unawaited(_resolve(c))),
        ],
      ),
    ),
  );

  Future<void> _resolve(Talk c) async {
    try {
      await resolve(shell.forges.to(t.place), t, c, !c.resolved!);
    } on ForgeTrouble catch (e) {
      return shell.say(Message(e.message, trouble: true));
    }
    _again();
  }

  // ---- what people say ----

  Widget _whole() {
    final r = t.request, desk = shell.desk!, checks = r == null ? null : shell.forges.checks(r.head), here = isHere(desk, t), now = _now;
    final dim = Type.ui(size: 15, color: Ink.dim), said = _talks ?? const <Talk>[];
    final open = t.state == TopicState.open || t.state == TopicState.draft;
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
                  if (r != null) Text('${open ? 'Wants to merge' : 'From'} ${r.home != null && r.home != t.place.path ? '${r.home}:' : ''}${r.from} into ${r.into}', style: dim),
                  if (t.labels.isNotEmpty) Text(t.labels.join(', '), style: dim),
                  if (now != null && now.approved.isNotEmpty) Text('Approved by ${now.approved.join(', ')}', style: dim.copyWith(color: Ink.plus)),
                  if (now != null && now.against.isNotEmpty) Text('Changes wanted by ${now.against.join(', ')}', style: dim.copyWith(color: Ink.minus)),
                  if (now != null && now.hint.isNotEmpty) Text(now.hint, style: dim),
                  if (_unknown case final why?) Text('It isn\'t known whether it can be merged. $why', style: dim),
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
                  if (_talks == null && _trouble == null) const Padding(padding: EdgeInsets.only(top: 22), child: Reading('Asking for the comments')),
                  if (_trouble != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 22),
                      child: Text('The comments aren\'t here. $_trouble', style: dim),
                    ),
                  for (final c in said) _talk(c),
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
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (r != null) PaperButton('See the changes', solid: true, onTap: _show),
              _commentButton(),
              ..._deeds(),
              if (r != null) PaperButton(here ? 'You are on it' : 'Switch to it', onTap: here || desk.busy != null ? null : () => widget.close(() => shell.checkOut(t))),
              if (!_signed && (r != null || _trouble != null))
                PaperButton(
                  r == null ? 'Sign in' : 'Sign in to review it',
                  onTap: () => shell.askToken(t.place.kind, server: t.place.server, then: _again),
                ),
              Builder(
                builder: (context) => QuietButton(
                  'More',
                  height: 44,
                  onTap: () => showPaperMenu(context, [
                    MenuEntry('Open on ${t.place.kind.title}', note: 'In your browser', onTap: () => shell.browse(t.url)),
                    MenuEntry(
                      'Copy the address',
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: t.url));
                        shell.say(const Message('Copied the address'));
                      },
                    ),
                  ]),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _talk(Talk c) => Padding(
    padding: const EdgeInsets.only(top: 22),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(height: 1.5, color: Ink.hairline),
        const SizedBox(height: 10),
        if (c.spot case final s?)
          SelectionOff(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Transform.translate(
                offset: const Offset(-12, 0),
                child: QuietButton('${s.words}${c.outdated ? ' of an earlier version' : ''}', tip: 'Show it among the changes', onTap: () => _show(s.path)),
              ),
            ),
          ),
        ..._remarks(c),
        if (c.id != null) _answers(c),
      ],
    ),
  );

  List<Widget> _remarks(Talk c) => [
    for (final (i, r) in c.remarks.indexed)
      Padding(
        padding: EdgeInsets.only(top: 6, left: i == 0 ? 0 : 20, bottom: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: r.who,
                    style: Type.ui(size: 15, weight: FontWeight.w600, color: Ink.ink),
                  ),
                  TextSpan(text: '${r.verdict.isEmpty ? '' : ' ${r.verdict}'}, ${ago(r.time)}${i == 0 && c.resolved == true ? ', resolved' : ''}'),
                ],
              ),
              style: Type.ui(size: 15, color: Ink.dim),
            ),
            if (readable(r.text).isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(readable(r.text), style: Type.ui(height: 1.5, color: Ink.ink)),
              ),
          ],
        ),
      ),
  ];
}

/// What people wrote, without the notes that forms leave in it for whoever fills them in.
String readable(String text) => text.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
