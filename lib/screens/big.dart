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
import 'parts.dart';

/// How big a file is, in the unit that fits.
String sizeWord(int bytes) => switch (bytes) {
  < 1024 => '$bytes bytes',
  < 1048576 => '${(bytes / 1024).ceil()} KB',
  < 1073741824 => '${(bytes / 1048576).toStringAsFixed(1)} MB',
  _ => '${(bytes / 1073741824).toStringAsFixed(1)} GB',
};

/// Shows the files that are kept in LFS.
Future<void> showBig(BuildContext context, Shell shell) => showPaper(context, label: 'Big files', width: 760, builder: (_) => _BigFiles(shell));

class _BigFiles extends StatefulWidget {
  const _BigFiles(this.shell);
  final Shell shell;

  @override
  State<_BigFiles> createState() => _BigFilesState();
}

class _BigFilesState extends State<_BigFiles> {
  BigInfo? _all;
  String? _trouble;
  RepoState? _readFor;

  /// Who has what locked, once someone asked for it.
  List<BigLock>? _locks;
  bool _asking = false;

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

  Future<void> _read() async {
    final desk = shell.desk, state = desk?.state;
    if (state == null || identical(state, _readFor)) return;
    _readFor = state;
    try {
      final all = await desk!.session.big();
      if (mounted && identical(state, _readFor)) setState(() => _all = all);
    } on Problem catch (p) {
      if (mounted) setState(() => _trouble = p.message);
    }
  }

  Future<void> _readLocks() async {
    setState(() => _asking = true);
    final locks = await shell.desk?.bigLocks();
    if (mounted) {
      setState(() {
        _asking = false;
        _locks = locks ?? _locks;
      });
    }
  }

  void _close(VoidCallback then) {
    Navigator.of(context).pop();
    then();
  }

  BigLock? _lockOf(String path) => _locks?.where((l) => l.path == path).firstOrNull;

  void _menu(BuildContext context, Desk desk, BigFile f, {Offset? at}) {
    final lock = _lockOf(f.path);
    showPaperMenu(context, at: at, [
      if (!f.here) MenuEntry('Download it', note: sizeWord(f.size), onTap: () => _close(() => desk.downloadBig([f.path]))),
      if (lock == null)
        MenuEntry(
          'Lock it',
          note: 'Tells everyone that you are changing it',
          onTap: () async {
            if (await desk.lockBig(f.path) && mounted) await _readLocks();
          },
        )
      else
        MenuEntry(
          lock.yours ? 'Unlock it' : 'Take the lock of ${lock.owner} away',
          note: lock.yours ? 'Others can change it again' : 'They may be changing it right now. The server may not let you.',
          onTap: () async {
            if (await desk.unlockBig(lock) && mounted) await _readLocks();
          },
        ),
      MenuEntry(
        'Copy the path',
        onTap: () {
          Clipboard.setData(ClipboardData(text: f.path));
          shell.say(Message('Copied ${f.path}'));
        },
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: shell,
    builder: (context, _) {
      final all = _all, desk = shell.desk;
      if (desk == null) return const SizedBox();
      final able = desk.busy == null && (all?.installed ?? false), missing = all?.files.where((f) => !f.here).toList() ?? const <BigFile>[];
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 24, 28, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Big files', style: Type.display(28, color: Ink.ink)),
                const SizedBox(height: 6),
                Text('Pictures, sounds and the like can stay on the server until you need them, so that cloning stays quick. Git calls this LFS.', style: Type.ui(color: Ink.dim)),
                if (all != null && !all.installed) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Git LFS isn\'t installed ${desk.server == null ? 'on this computer' : 'on ${desk.server}'}. Install the package git-lfs there to use it.',
                    style: Type.ui(weight: FontWeight.w600, color: Ink.minus),
                  ),
                ],
              ],
            ),
          ),
          if (all == null)
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 0, 28, 24),
              child: _trouble == null ? const Reading('Looking for big files') : Text(_trouble!, style: Type.ui(color: Ink.minus)),
            )
          else ...[
            if (all.kinds.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(28, 0, 28, 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final k in all.kinds)
                      Builder(
                        builder: (context) => Tap(
                          onTap: () => showPaperMenu(context, [
                            MenuEntry(
                              'Keep ${k.pattern} in the commits again',
                              note: 'New versions go there. What was committed before stays in LFS.',
                              onTap: () => _close(() => desk.untrackBig(k.pattern)),
                            ),
                          ]),
                          label: 'File type ${k.pattern}',
                          color: Ink.soft,
                          radius: 12,
                          height: 36,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          center: true,
                          child: Text(k.pattern, style: Type.mono(14, color: Ink.ink)),
                        ),
                      ),
                  ],
                ),
              ),
            if (all.files.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(28, 0, 28, 24),
                child: Text(all.kinds.isEmpty ? 'Nothing here is kept in LFS yet. Add a type of files, such as *.psd.' : 'No file of these types was committed yet.', style: Type.ui(color: Ink.dim)),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
                  itemExtent: 60,
                  itemCount: all.files.length,
                  itemBuilder: (_, i) => _line(desk, all.files[i]),
                ),
              ),
          ],
          Container(height: 1.5, color: Ink.hairline),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (missing.isNotEmpty)
                  PaperButton(
                    'Download ${plural(missing.length, 'file')}, ${sizeWord(missing.fold(0, (n, f) => n + f.size))}',
                    solid: true,
                    onTap: able ? () => _close(() => desk.downloadBig(const [])) : null,
                  ),
                PaperButton('Add a file type', onTap: able ? () => _close(shell.askBigKind) : null),
                if (all != null && all.files.isNotEmpty) ...[
                  PaperButton(_asking ? 'Asking the server' : 'Who has locked what', onTap: able && !_asking ? _readLocks : null),
                  PaperButton('Clear old copies', onTap: able ? () => _close(shell.askClearBig) : null),
                ],
                PaperButton('Close', onTap: () => Navigator.of(context).pop()),
              ],
            ),
          ),
        ],
      );
    },
  );

  Widget _line(Desk desk, BigFile f) {
    final lock = _lockOf(f.path), folder = folderName(f.path);
    final note = [sizeWord(f.size), if (!f.here) 'not downloaded', if (lock != null) lock.yours ? 'locked by you' : 'locked by ${lock.owner}' else if (_locks != null) 'not locked'].join(', ');
    Widget small(String text, TextStyle style) => Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
    return Builder(
      builder: (context) => Tap(
        onTap: () => _menu(context, desk, f),
        onRightTap: (at) => _menu(context, desk, f, at: at),
        label: '${f.path}, $note',
        hover: Ink.soft,
        radius: 16,
        inset: true,
        height: 60,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  small(baseName(f.path), Type.ui(weight: FontWeight.w600, color: Ink.ink)),
                  if (folder.isNotEmpty) small(folder, Type.ui(size: 14, color: Ink.dim)),
                ],
              ),
            ),
            const SizedBox(width: 16),
            Text(note, style: Type.ui(size: 14, color: f.here ? Ink.dim : Ink.ink)),
            const SizedBox(width: 16),
            const MarkIcon(Mark.chevron, size: 14, color: Ink.dim),
          ],
        ),
      ),
    );
  }
}

/// Says that some big files are missing, with a way to get them.
class BigBar extends StatelessWidget {
  const BigBar({super.key, required this.shell, required this.desk});
  final Shell shell;
  final Desk desk;

  @override
  Widget build(BuildContext context) {
    final due = desk.bigDue, one = due.length == 1;
    return OfferBar('${one ? baseName(due.single.path) : '${grouped(due.length)} big files'} ${one ? 'isn\'t' : 'aren\'t'} downloaded', [
      ('Download ${sizeWord(due.fold(0, (n, f) => n + f.size))}', desk.busy == null ? () => desk.downloadBig(const []) : null),
      ('Look', () => showBig(context, shell)),
      ('Not now', desk.leaveBig),
    ]);
  }
}
