import 'dart:async';

import 'package:flutter/widgets.dart';

import '../look/ink.dart';
import '../look/menu.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/forge.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';

/// How it went, as a small sign: a tick, a cross, a ring while it is running, or a dash.
class CheckMark extends StatelessWidget {
  const CheckMark(this.state, {super.key, required this.onPaper, this.size = 16, this.color});
  final CheckState state;
  final bool onPaper;
  final double size;

  /// In place of the usual one, on a ground where that wouldn't show.
  final Color? color;

  @override
  Widget build(BuildContext context) => MarkIcon(
    switch (state) {
      CheckState.passed => Mark.circleTick,
      CheckState.failed => Mark.circleCross,
      CheckState.running => Mark.circleDot,
      CheckState.skipped => Mark.circleDash,
    },
    size: size,
    width: 1.7,
    color:
        color ??
        switch (state) {
          CheckState.passed => onPaper ? Ink.plus : Ink.plusOnWater,
          CheckState.failed => onPaper ? Ink.minus : Ink.minusOnWater,
          _ => onPaper ? Ink.dim : Ink.haze,
        },
  );
}

/// How the checks of a commit went, in words. A click shows all of them.
class ChecksPill extends StatelessWidget {
  const ChecksPill({super.key, required this.shell, required this.commit, required this.checks});
  final Shell shell;
  final String commit;
  final Checks checks;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: () => showChecks(context, shell, commit),
    label: checks.words,
    tip: 'Show the checks',
    color: checks.state == CheckState.failed ? Ink.removed : Ink.soft,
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
  );
}

/// Shows everything a server tried with a commit.
Future<void> showChecks(BuildContext context, Shell shell, String commit) => showPaper(context, label: 'Checks', width: 620, builder: (_) => _All(shell, commit));

class _All extends StatefulWidget {
  const _All(this.shell, this.commit);
  final Shell shell;
  final String commit;

  @override
  State<_All> createState() => _AllState();
}

class _AllState extends State<_All> {
  String? _trouble;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  Future<void> _read() async {
    setState(() {
      _busy = true;
      _trouble = null;
    });
    try {
      await widget.shell.forges.read(widget.commit);
    } on ForgeTrouble catch (t) {
      _trouble = t.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.shell,
    builder: (context, _) {
      final checks = widget.shell.forges.checks(widget.commit);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 24, 28, 14),
            child: Text(checks?.words ?? 'Checks', style: Type.display(28, color: Ink.ink)),
          ),
          if (checks == null && _trouble == null) const Padding(padding: EdgeInsets.fromLTRB(28, 0, 28, 20), child: Reading('Asking for the checks')),
          if (_trouble case final text?)
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 0, 28, 16),
              child: Text(
                text,
                style: Type.ui(weight: FontWeight.w600, color: Ink.minus),
              ),
            ),
          if (checks != null)
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                child: CheckLines(shell: widget.shell, checks: checks),
              ),
            ),
          Container(height: 1.5, color: Ink.hairline),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
            child: Wrap(spacing: 8, runSpacing: 8, children: [PaperButton(_busy ? 'Asking' : 'Ask again', onTap: _busy ? null : _read)]),
          ),
        ],
      );
    },
  );
}

/// Checks below each other, the failed ones first. A click opens the page about one.
class CheckLines extends StatelessWidget {
  const CheckLines({super.key, required this.shell, required this.checks});
  final Shell shell;
  final Checks checks;

  static const _words = {CheckState.passed: 'passed', CheckState.failed: 'failed', CheckState.running: 'running', CheckState.skipped: 'skipped'};

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (checks.all.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Text('Nothing was tried with this commit, or not yet.', style: Type.ui(color: Ink.dim)),
        ),
      for (final c in checks.all)
        Tap(
          onTap: c.url == null ? null : () => shell.browse(c.url!),
          tip: c.url == null ? null : 'Open its page in the browser',
          label: '${c.name}, ${_words[c.state]}',
          hover: Ink.soft,
          radius: 12,
          inset: true,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          child: Row(
            spacing: 12,
            children: [
              CheckMark(c.state, onPaper: true, size: 18),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: c.name,
                        style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
                      ),
                      if (c.about.isNotEmpty) TextSpan(text: '  ${c.about}'),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(size: 14, color: Ink.dim),
                ),
              ),
              Text(_words[c.state]!, style: Type.ui(size: 14, color: c.state == CheckState.failed ? Ink.minus : Ink.dim)),
            ],
          ),
        ),
      if (checks.more > 0)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
          child: Text('Only the newest are here. The server has ${grouped(checks.more)} older ones.', style: Type.ui(size: 14, color: Ink.dim)),
        ),
    ],
  );
}
