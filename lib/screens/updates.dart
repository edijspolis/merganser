import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Ink;

import '../look/ink.dart';
import '../look/menu.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/shell.dart';
import '../model/updates.dart';
import '../model/words.dart';
import 'commit_sheet.dart';

/// Says at the edge of the window that there is a new version, or that one is installed and waits for a restart. It
/// stays until you do something about it.
class UpdateNews extends StatelessWidget {
  const UpdateNews(this.text, {super.key, required this.button, required this.onTap, required this.onClose});
  final String text, button;
  final VoidCallback onTap, onClose;

  /// What there is to say now, if anything.
  static Widget? of(BuildContext context, Shell shell) {
    final u = shell.updates;
    if (u.due) {
      return UpdateNews('Merganser ${u.installed} is installed', key: const ValueKey('restart'), button: 'Restart to use it', onTap: shell.restart, onClose: u.notYet);
    }
    if (u.news case final n? when u.installed == null) {
      return UpdateNews('Merganser ${n.version} is out', key: const ValueKey('news'), button: 'What\'s new', onTap: () => showUpdate(context, shell), onClose: u.later);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    container: true,
    child: Container(
      padding: const EdgeInsets.fromLTRB(22, 8, 8, 8),
      decoration: BoxDecoration(
        color: Ink.night,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Ink.fieldLine, width: 1.5),
        boxShadow: const [BoxShadow(color: Color(0x59000000), blurRadius: 44, offset: Offset(0, 16))],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            style: Type.ui(weight: FontWeight.w600, color: Ink.foam),
          ),
          const SizedBox(width: 14),
          Tap(
            onTap: onTap,
            color: Ink.accent,
            height: 44,
            center: true,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(
              button,
              style: Type.ui(weight: FontWeight.w700, color: Ink.onAccent),
            ),
          ),
          Tap(
            onTap: onClose,
            label: 'Not now',
            tip: 'Not now',
            height: 44,
            child: const SizedBox(
              width: 44,
              child: Center(child: MarkIcon(Mark.close, size: 14, color: Ink.calm)),
            ),
          ),
        ],
      ),
    ),
  );
}

/// What is new in the version that was found, and a way to get it.
Future<void> showUpdate(BuildContext context, Shell shell) => showPaper(context, label: 'A new version', width: 600, builder: (_) => _About(shell, shell.updates.found!));

class _About extends StatelessWidget {
  const _About(this.shell, this.update);
  final Shell shell;
  final Update update;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: shell,
    builder: (context, _) {
      final u = shell.updates, dim = Type.ui(color: Ink.dim);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 24, 28, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Merganser ${update.version}', style: Type.display(28, color: Ink.ink)),
                Text('You have ${u.version}.', style: dim),
              ],
            ),
          ),
          Container(height: 1.5, color: Ink.hairline),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(28, 18, 28, 18),
              child: SelectableText(update.notes.isEmpty ? 'Nobody wrote down what is new.' : update.notes, style: Type.ui(color: Ink.ink)),
            ),
          ),
          Container(height: 1.5, color: Ink.hairline),
          Padding(padding: const EdgeInsets.fromLTRB(28, 16, 28, 22), child: _steps(context, u)),
        ],
      );
    },
  );

  Widget _steps(BuildContext context, Updates u) {
    final dim = Type.ui(size: 15, color: Ink.dim);
    if (u.installed != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Text('Merganser ${u.installed} is installed. This window is still the old one.', style: Type.ui(color: Ink.ink)),
          PaperButton(
            'Restart to use it',
            accent: true,
            onTap: () {
              Navigator.of(context).pop();
              shell.restart();
            },
          ),
        ],
      );
    }
    if ((u.state, u.steps) case (UpdateState.got, final steps?)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Text('It is in ${folderName(u.file!)}${u.clicks ? ', and opens now' : ''}. $steps', style: Type.ui(color: Ink.ink)),
          PaperButton(u.clicks ? 'Open it again' : 'Open it', onTap: u.open),
        ],
      );
    }
    if (u.state == UpdateState.got) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Text(
            u.clicks
                ? 'Your system\'s installer opens it now. Merganser asks to restart when that is done. From a terminal it is:'
                : 'It is in ${folderName(u.file!)}. Install it from a terminal. Merganser asks to restart when that is done:',
            style: Type.ui(color: Ink.ink),
          ),
          SelectableText(u.command, style: Type.mono(14, color: Ink.ink)),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (u.clicks) PaperButton('Open it again', onTap: u.open),
              PaperButton('Copy the command', onTap: () => Clipboard.setData(ClipboardData(text: u.command))),
            ],
          ),
        ],
      );
    }
    if (u.state == UpdateState.getting) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          Reading('Downloading, ${(u.part * 100).floor()} %'),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: Container(
              height: 8,
              color: Ink.soft,
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: u.part.clamp(0, 1),
                heightFactor: 1,
                child: ColoredBox(color: Ink.plus),
              ),
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [
        if (u.trouble case final t?) Text(t, style: Type.ui(color: Ink.minus)),
        Text('It is ${weight(update.size)}, goes into your downloads, and is only installed when you say so.', style: dim),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            PaperButton(u.trouble == null ? 'Get it' : 'Try again', accent: true, onTap: u.get),
            PaperButton(
              'Skip this version',
              onTap: () {
                Navigator.of(context).pop();
                u.skip();
              },
            ),
          ],
        ),
      ],
    );
  }
}
