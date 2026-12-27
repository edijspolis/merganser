import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Ink;

import '../engine/api/types.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';

/// Lists the git commands that ran in the open repository.
Future<void> showTold(BuildContext context, Shell shell) => showPaper(context, label: 'Git commands', width: 900, builder: (_) => _Told(shell.desk!));

/// `240 ms`, `3.1 s` or `2 min 5 s`.
String lasting(int ms) => ms < 1000 ? '$ms ms' : (ms < 60000 ? '${(ms / 1000).toStringAsFixed(1)} s' : '${ms ~/ 60000} min ${ms % 60000 ~/ 1000} s');

class _Told extends StatefulWidget {
  const _Told(this.desk);
  final Desk desk;

  @override
  State<_Told> createState() => _ToldState();
}

class _ToldState extends State<_Told> {
  static const _most = 300;
  bool _changes = true, _asking = false;
  List<GitCommand>? _all;
  String? _trouble;
  Timer? _clock;

  /// The command whose whole text is shown, by when it began and what it says.
  (int, String)? _open;

  @override
  void initState() {
    super.initState();
    _read();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) => _read());
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  Future<void> _read() async {
    if (_asking) return;
    _asking = true;
    final changes = _changes;
    try {
      final all = await widget.desk.session.commands(changesOnly: changes, most: _most);
      if (!mounted || changes != _changes) return;
      setState(() {
        _all = all;
        _trouble = null;
      });
    } on Problem catch (p) {
      if (mounted) setState(() => _trouble = p.message);
    } finally {
      _asking = false;
      if (mounted && changes != _changes) unawaited(_read());
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = _all, server = widget.desk.server;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 24, 28, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Git commands', style: Type.display(28, color: Ink.ink)),
              const SizedBox(height: 4),
              Text(
                'What Merganser ran in ${widget.desk.name}${server == null ? '' : ', on $server'}, since it started. Most of what it only reads, it reads without git.',
                style: Type.ui(size: 15, color: Ink.dim),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Choices(
                    const {true: 'What can change something', false: 'Everything'},
                    value: _changes,
                    onPick: (v) {
                      setState(() {
                        if (v != _changes) _all = null;
                        _changes = v;
                      });
                      _read();
                    },
                  ),
                  const Spacer(),
                  if (all != null && all.isNotEmpty) PaperButton('Copy all', onTap: () => Clipboard.setData(ClipboardData(text: all.reversed.map((c) => c.text).join('\n')))),
                ],
              ),
            ],
          ),
        ),
        Container(height: 1.5, color: Ink.hairline),
        Flexible(
          child: _trouble != null || all == null || all.isEmpty
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(28, 22, 28, 28),
                  child: _trouble != null
                      ? Text(_trouble!, style: Type.ui(color: Ink.minus))
                      : all == null
                      ? const Align(alignment: Alignment.topLeft, heightFactor: 1, child: Reading('Reading the list'))
                      : Text('Nothing yet.', style: Type.ui(color: Ink.dim)),
                )
              : ListView.builder(padding: const EdgeInsets.fromLTRB(16, 10, 16, 18), itemCount: all.length, itemBuilder: (_, i) => _line(all[i])),
        ),
      ],
    );
  }

  Widget _line(GitCommand c) {
    final open = _open == (c.time, c.text), wrong = c.took != null && c.code != 0;
    final how = c.took == null ? 'running' : (wrong ? 'failed after ${lasting(c.took!)}' : lasting(c.took!));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Tap(
          onTap: () => setState(() => _open = open ? null : (c.time, c.text)),
          selected: open,
          hover: Ink.soft,
          radius: 10,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  open ? c.text : c.text.replaceAll('\n', ' '),
                  maxLines: open ? null : 1,
                  overflow: open ? null : TextOverflow.ellipsis,
                  style: Type.mono(14, height: 1.5, color: Ink.ink),
                ),
              ),
              const SizedBox(width: 16),
              Text('$how, ${ago(c.time)}', style: Type.ui(size: 14, color: wrong ? Ink.minus : Ink.dim)),
            ],
          ),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 10,
              children: [
                if (c.said.isNotEmpty) SelectableText(c.said, style: Type.mono(13, height: 1.5, color: Ink.minus)),
                PaperButton('Copy', onTap: () => Clipboard.setData(ClipboardData(text: c.text))),
              ],
            ),
          ),
      ],
    );
  }
}
