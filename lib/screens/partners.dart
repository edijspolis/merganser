import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/field.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import 'commit_sheet.dart';

/// Lets you say who wrote this commit with you.
Future<void> showPartners(BuildContext context, Shell shell) => showPaper(context, label: 'Co-authors', width: 560, builder: (_) => _Partners(shell));

class _Partners extends StatefulWidget {
  const _Partners(this.shell);
  final Shell shell;

  @override
  State<_Partners> createState() => _PartnersState();
}

class _PartnersState extends State<_Partners> {
  final _text = TextEditingController();
  List<Person>? _all;
  String? _trouble;

  Shell get shell => widget.shell;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
    _read();
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    try {
      final all = await shell.desk!.session.people();
      if (mounted) setState(() => _all = all);
    } on Problem catch (p) {
      if (mounted) setState(() => _trouble = p.message);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: shell,
    builder: (context, _) {
      final desk = shell.desk, all = _all;
      if (desk == null) return const SizedBox();
      final words = _text.text.toLowerCase().split(' ').where((w) => w.isNotEmpty);
      final known = {for (final p in all ?? const <Person>[]) p.email.toLowerCase()};
      final shown = [
        for (final p in desk.partners)
          if (!known.contains(p.email.toLowerCase())) p,
        ...?all,
      ].where((p) => words.every('${p.name} ${p.email}'.toLowerCase().contains)).toList();
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 24, 28, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Who wrote this with you?', style: Type.display(28, color: Ink.ink)),
                const SizedBox(height: 6),
                Text('Their names go under the message, and GitHub and GitLab show them next to yours.', style: Type.ui(color: Ink.dim)),
                const SizedBox(height: 14),
                FieldFrame(
                  height: 48,
                  radius: 99,
                  fill: null,
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Center(
                    child: Field(controller: _text, label: 'Find someone', hint: 'Find someone', autofocus: true),
                  ),
                ),
              ],
            ),
          ),
          if (all == null)
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 0, 28, 24),
              child: _trouble == null ? const Reading('Looking for people') : Text(_trouble!, style: Type.ui(color: Ink.minus)),
            )
          else if (shown.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 0, 28, 24),
              child: Text(all.isEmpty ? 'Nobody else has written commits here yet.' : 'Nobody here is called that.', style: Type.ui(color: Ink.dim)),
            )
          else
            Flexible(
              child: ListView.builder(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(8, 0, 8, 10), itemExtent: 58, itemCount: shown.length, itemBuilder: (_, i) => _line(desk, shown[i])),
            ),
          Container(height: 1.5, color: Ink.hairline),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                PaperButton('Done', solid: true, onTap: () => Navigator.of(context).pop()),
                PaperButton(
                  'Someone else',
                  onTap: () {
                    Navigator.of(context).pop();
                    shell.askPartner();
                  },
                ),
              ],
            ),
          ),
        ],
      );
    },
  );

  Widget _line(Desk desk, Person p) {
    final on = desk.partners.contains(p);
    return Tap(
      onTap: () => desk.setPartner(p, !on),
      label: '${p.name}, ${p.email}',
      selected: on,
      hover: Ink.soft,
      radius: 16,
      inset: true,
      height: 58,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          TickBox(on: on, partly: false, onPaper: true),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  p.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
                ),
                Text(
                  p.email,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(size: 14, color: Ink.dim),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The people who are added to the next commit, under its message.
class PartnerChips extends StatelessWidget {
  const PartnerChips(this.desk, {super.key});
  final Desk desk;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 6,
    runSpacing: 6,
    children: [
      for (final p in desk.partners)
        Tap(
          onTap: () => desk.setPartner(p, false),
          label: 'Without ${p.name}',
          tip: 'Click to leave out ${p.email}',
          color: Ink.tile,
          radius: 10,
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              Flexible(
                child: Text(
                  'With ${p.name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.ui(size: 14, weight: FontWeight.w600),
                ),
              ),
              const MarkIcon(Mark.close, size: 10, color: Ink.mist),
            ],
          ),
        ),
    ],
  );
}
