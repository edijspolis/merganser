import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/duck.dart';
import '../look/field.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/paper_tab.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';
import 'partners.dart';
import 'parts.dart';
import 'patch.dart';
import 'file_sheet.dart';
import 'stashes.dart';

/// How large the headings on water are.
double titleSize(BuildContext context) => MediaQuery.sizeOf(context).height <= 820 ? 29 : 36;

/// The files you changed, and what to say about them.
class ChangesScreen extends StatelessWidget {
  const ChangesScreen({super.key, required this.shell, required this.desk});
  final Shell shell;
  final Desk desk;

  @override
  Widget build(BuildContext context) {
    final changes = desk.changes;
    if (changes == null) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Align(alignment: Alignment.topLeft, child: Reading('Looking for changed files')),
      );
    }
    if (changes.isEmpty && desk.clashes.isEmpty && desk.amending == null) return _Nothing(shell, desk);
    final ticked = desk.ticked;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
          child: Row(
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text('${plural(changes.length, 'file')} changed', style: Type.display(titleSize(context))),
                ),
              ),
              if (changes.length > 1)
                Tap(
                  onTap: () => desk.tickAll(ticked < changes.length),
                  radius: 12,
                  height: 36,
                  center: true,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text(
                    ticked < changes.length ? 'Tick all' : 'Untick all',
                    style: Type.ui(size: 15, weight: FontWeight.w600, color: Ink.calm),
                  ),
                ),
              _More(shell, desk),
            ],
          ),
        ),
        Expanded(
          child: CustomScrollView(
            slivers: [
              if (desk.clashes.isNotEmpty)
                SliverToBoxAdapter(
                  child: _Clashes(shell: shell, desk: desk),
                ),
              SliverFixedExtentList.builder(
                itemExtent: 68,
                itemCount: changes.length,
                itemBuilder: (_, i) => _FileRow(shell: shell, desk: desk, change: changes[i]),
              ),
              const SliverPadding(padding: EdgeInsets.only(bottom: 30)),
            ],
          ),
        ),
        _Panel(shell, desk),
      ],
    );
  }
}

/// What else can be done with the changes, and with those of others.
class _More extends StatelessWidget {
  const _More(this.shell, this.desk);
  final Shell shell;
  final Desk desk;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: () {
      final free = desk.busy == null && !desk.merging, n = desk.ticked;
      showPaperMenu(context, width: 320, [
        if (free && n > 0 && desk.choosy) MenuEntry('Stash what is ticked', note: 'The rest stays here', onTap: desk.stashTicked),
        if (n > 0)
          MenuEntry(
            'Save what is ticked as a patch',
            note: 'A file to send to someone',
            onTap: () => shell.savePatch(desk, name: '${desk.name} changes'),
          ),
        MenuEntry('Apply a patch', note: 'From a file that someone sent you', onTap: () => choosePatch(context, shell)),
        if (free) MenuEntry('Add a submodule', note: 'Another repository inside this one', onTap: shell.askAddPart),
      ]);
    },
    label: 'More',
    tip: 'Patches, stashing a part, submodules',
    radius: 12,
    height: 36,
    child: const SizedBox(
      width: 40,
      child: Center(child: MarkIcon(Mark.more, size: 16, color: Ink.calm)),
    ),
  );
}

/// Files with conflicts can't be committed yet; this leads to where they are settled.
class _Clashes extends StatelessWidget {
  const _Clashes({required this.shell, required this.desk});
  final Shell shell;
  final Desk desk;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
    child: Tap(
      onTap: () => shell.goTo(Place.merge),
      color: Ink.card,
      radius: 18,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(desk.clashes.length == 1 ? '${baseName(desk.clashes.first)} needs a decision' : '${desk.clashes.length} files need a decision', style: Type.ui(size: 17, weight: FontWeight.w600)),
          Text('Two sides changed the same lines. Pick what stays.', style: Type.ui(size: 14, color: Ink.mist)),
        ],
      ),
    ),
  );
}

String _kind(FileInfo f) => switch (f.state) {
  FileState.new_ => 'new',
  FileState.edited => 'edited',
  FileState.deleted => 'deleted',
  FileState.renamed => f.oldPath == null ? 'renamed' : 'was ${folderName(f.oldPath!) == folderName(f.path) ? baseName(f.oldPath!) : f.oldPath}',
  FileState.submodule => 'submodule',
  FileState.conflict => 'conflict',
};

/// Whether changes to it can be taken back here. A repository inside this one looks after itself.
bool canDiscard(FileInfo f) => f.state != FileState.submodule;

/// What taking back all changes to a file means.
String discardWord(FileInfo f) => switch (f.state) {
  FileState.new_ => 'Delete this new file',
  FileState.deleted => 'Bring the file back',
  _ => 'Throw these changes away',
};

/// Asks which files git should ignore, going by a new one.
void _askIgnore(BuildContext context, Desk desk, ChangeInfo c, Offset at) {
  final path = c.file.path, folder = folderName(path), ending = endingOf(path);
  showPaperMenu(context, at: at, width: 300, [
    MenuEntry('Only ${baseName(path)}', onTap: () => desk.ignore(c, IgnoreScope.file)),
    if (ending != null) MenuEntry('All $ending files', note: 'In every folder', onTap: () => desk.ignore(c, IgnoreScope.ending)),
    if (folder.isNotEmpty) MenuEntry('Everything in $folder', onTap: () => desk.ignore(c, IgnoreScope.folder)),
    MenuEntry('Only ${baseName(path)}, and just for you', note: 'Others who work on this won\'t know', onTap: () => desk.ignore(c, IgnoreScope.file, onlyHere: true)),
  ]);
}

class _FileRow extends StatelessWidget {
  const _FileRow({required this.shell, required this.desk, required this.change});
  final Shell shell;
  final Desk desk;
  final ChangeInfo change;

  @override
  Widget build(BuildContext context) {
    final f = change.file, on = f.path == desk.openChange, ticks = desk.ticksOf(change), folder = folderName(f.path);
    void menu(Offset at) => showPaperMenu(context, at: at, width: 280, [
      if (hasStory(f)) ...[
        MenuEntry('History', note: 'The commits that changed this file', onTap: () => showChanged(context, shell, f)),
        if (f.state != FileState.submodule) MenuEntry('Blame', note: 'Who last changed each line', onTap: () => showChanged(context, shell, f, blame: true)),
      ],
      if (f.state == FileState.new_ && f.binary && endingOf(f.path) != null)
        MenuEntry('Keep ${endingOf(f.path)} files in LFS', note: 'For big files that change often', onTap: () => shell.askBigKind(endingOf(f.path)!)),
      if (f.state == FileState.submodule) MenuEntry('Open it', note: 'As a repository of its own', onTap: () => openPart(shell, f.path)),
      if (f.state == FileState.new_) MenuEntry('Ignore', note: 'Keep it out of sight, and out of commits', onTap: () => _askIgnore(context, desk, change, at)),
      if (f.state != FileState.deleted && f.state != FileState.submodule) ...[
        MenuEntry('Open in your editor', onTap: () => shell.edit(f.path)),
        MenuEntry('Show its folder', note: 'In the file manager', onTap: () => shell.showFolder(f.path)),
      ],
      if (canDiscard(f)) MenuEntry(discardWord(f), note: 'You can undo this', onTap: () => desk.discard([change])),
      MenuEntry(
        'Save as a patch',
        note: 'A file to send to someone',
        onTap: () => shell.savePatch(desk, files: [desk.pick(f.path, ticks.on ? ticks : Ticks())], name: baseName(f.path)),
      ),
      MenuEntry(
        'Copy the path',
        onTap: () {
          Clipboard.setData(ClipboardData(text: f.path));
          shell.say(Message('Copied ${f.path}'));
        },
      ),
    ]);
    return Padding(
      padding: const EdgeInsets.only(left: 20, bottom: 4),
      child: CustomPaint(
        painter: on ? const PaperTab() : null,
        child: Ground(
          paper: on,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Tap(
                onTap: () => desk.tick(change, !ticks.on),
                onRightTap: menu,
                label: 'Include ${f.path} in the commit',
                selected: ticks.on,
                inset: true,
                radius: 18,
                child: SizedBox(
                  width: 56,
                  child: Center(
                    child: TickBox(on: ticks.on, partly: ticks.partly, onPaper: on),
                  ),
                ),
              ),
              Expanded(
                child: Tap(
                  onTap: () => desk.showChange(f.path),
                  onRightTap: menu,
                  selected: on,
                  inset: true,
                  hover: on ? null : const Color(0x1a96d7c6),
                  shape: const BorderRadius.horizontal(left: Radius.circular(14)),
                  padding: const EdgeInsets.only(right: 20),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              baseName(f.path),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Type.ui(size: 17, weight: FontWeight.w600, color: on ? Ink.ink : Ink.foam),
                            ),
                            Text(
                              '${folder.isEmpty ? '' : '$folder, '}${change.older ? 'older than what belongs here' : _kind(f)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Type.ui(size: 14, color: on ? Ink.dim : Ink.mist),
                            ),
                          ],
                        ),
                      ),
                      ...counts(f, size: 14, onWater: !on, weight: FontWeight.w600).expand((w) => [const SizedBox(width: 12), w]),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The message and the button that commits.
class _Panel extends StatelessWidget {
  const _Panel(this.shell, this.desk);
  final Shell shell;
  final Desk desk;

  @override
  Widget build(BuildContext context) {
    final amending = desk.amending != null;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        // the list fades out as it goes under
        Positioned(
          top: -26,
          left: 0,
          right: 0,
          height: 27,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Ink.depth.withValues(alpha: 0), Ink.depth]),
              ),
            ),
          ),
        ),
        Container(
          color: Ink.depth,
          padding: const EdgeInsets.fromLTRB(20, 2, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(
                builder: (context, box) {
                  final narrow = box.maxWidth < 340;
                  return Row(
                    children: [
                      Expanded(
                        child: Text(
                          desk.amendingOlder ? 'Message of ${desk.amending!.substring(0, 7)}' : (amending ? 'Last message' : 'Message'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Type.ui(weight: FontWeight.w600),
                        ),
                      ),
                      if (!desk.merging)
                        Tap(
                          onTap: () => showPartners(context, shell),
                          tip: 'Someone wrote this with you',
                          radius: 12,
                          height: 36,
                          center: true,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Text(
                            'Co-author',
                            style: Type.ui(size: 15, weight: FontWeight.w600, color: Ink.calm),
                          ),
                        ),
                      if (desk.state.head != null && !desk.merging)
                        Tap(
                          onTap: desk.busy != null ? null : (amending ? desk.stopAmending : desk.startAmending),
                          radius: 12,
                          height: 36,
                          center: true,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Text(
                            narrow ? (amending ? 'Stop' : 'Amend') : (amending ? 'Stop amending' : 'Amend last commit'),
                            style: Type.ui(size: 15, weight: FontWeight.w600, color: Ink.calm),
                          ),
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 4),
              if (amending && desk.published)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text('${desk.here!.upstream} has this commit already, so you\'ll have to force push after this.', style: Type.ui(size: 15, color: Ink.mist)),
                ),
              if (desk.amendingOlder)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text('What is ticked goes into that older commit.', style: Type.ui(size: 15, color: Ink.mist)),
                ),
              FieldFrame(
                child: Field(
                  controller: desk.message,
                  label: 'Message',
                  hint: 'What did you change?',
                  lines: 3,
                  style: Type.ui(size: 17),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                ),
              ),
              if (desk.partners.isNotEmpty) ...[const SizedBox(height: 8), PartnerChips(desk)],
              const SizedBox(height: 10),
              ListenableBuilder(
                listenable: desk.message,
                builder: (_, _) {
                  final blocked = desk.blocked;
                  final files = plural(desk.ticked, 'file');
                  final does = !amending ? 'Commit $files to ${desk.hereName}' : (desk.ticked == 0 ? 'Amend the message' : 'Amend, adding $files');
                  final now = desk.busy;
                  if (now == 'Committing' || now == 'Amending') return MainButton(now!, onTap: null);
                  return MainButton(blocked ?? does, onTap: blocked != null || desk.busy != null ? null : desk.commit);
                },
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(child: _Quiet('Stash everything for later', desk.busy != null || desk.merging || (desk.changes?.isEmpty ?? true) ? null : desk.stash)),
                  if (desk.state.stashes case final all when all.isNotEmpty) Expanded(child: _Quiet(plural(all.length, 'stash'), () => showStashes(context, shell))),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Quiet extends StatelessWidget {
  const _Quiet(this.text, this.onTap);
  final String text;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    hover: const Color(0x1496d7c6),
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Center(
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: Type.ui(
            weight: FontWeight.w600,
            color: Ink.calm.withValues(alpha: onTap == null ? .5 : 1),
          ),
        ),
      ),
    ),
  );
}

class _Nothing extends StatelessWidget {
  const _Nothing(this.shell, this.desk);
  final Shell shell;
  final Desk desk;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(20, 14, 20, 40),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text('Nothing to commit', style: Type.display(titleSize(context))),
              ),
            ),
            _More(shell, desk),
          ],
        ),
        const SizedBox(height: 20),
        const Duck(168),
        const SizedBox(height: 18),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 290),
          child: Text(desk.state.head == null ? 'There are no files here yet.' : 'Your files match the last commit on ${desk.hereName}.', style: Type.ui(size: 18)),
        ),
        if (desk.state.stashes case [final s, ...final more]) ...[
          const SizedBox(height: 18),
          MainButton('Bring back the stash', height: 48, onTap: desk.busy != null ? null : () => desk.unstash(s)),
          const SizedBox(height: 10),
          Text(
            '"${s.name}", ${ago(s.time)}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Type.ui(size: 15, color: Ink.mist),
          ),
          const SizedBox(height: 6),
          Transform.translate(
            offset: const Offset(-12, 0),
            child: Tap(
              onTap: () => showStashes(context, shell),
              hover: const Color(0x1496d7c6),
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Center(
                widthFactor: 1,
                child: Text(
                  more.isEmpty ? 'Look inside' : 'Look at all ${more.length + 1} stashes',
                  style: Type.ui(weight: FontWeight.w600, color: Ink.calm),
                ),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}
