import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Ink;

import '../engine/api/types.dart';
import '../look/code.dart';
import '../look/field.dart';
import '../look/ink.dart';
import '../look/menu.dart';
import '../look/svg.dart';
import '../look/tap.dart';
import '../look/working.dart';
import '../model/desk.dart';
import '../model/shell.dart';
import '../model/words.dart';
import 'commit_sheet.dart';
import 'file_sheet.dart';
import 'parts.dart';
import 'pictures.dart';
import 'walk.dart';

/// Shows all files as they were at a commit, beginning with [open] or the outermost folder.
Future<void> showShelf(BuildContext context, Shell shell, String id, String title, {String? open}) =>
    showPaper(context, label: 'The files at ${id.substring(0, 7)}', width: 1240, builder: (_) => _Shelf(shell, shell.desk!, id, title, open));

class _Shelf extends StatefulWidget {
  const _Shelf(this.shell, this.desk, this.id, this.title, this.open);
  final Shell shell;
  final Desk desk;
  final String id, title;
  final String? open;

  @override
  State<_Shelf> createState() => _ShelfState();
}

class _ShelfState extends State<_Shelf> {
  /// More files than this aren't listed for a word.
  static const _many = 200;
  final _text = TextEditingController();
  final _keys = FocusNode(), _list = GlobalKey<WalkState>();
  final _scroll = ScrollController(), _sideways = Sideways();

  late String _folder = folderName(widget.open ?? '');
  List<FolderItem>? _items;

  /// The files whose path fits what you typed, if you did.
  List<String>? _hits;
  String? _trouble;
  int _at = -1;

  String? _path;
  int _size = -1;
  DiffInfo? _file;
  String? _fileTrouble;

  /// What became of saving a file.
  String? _said;
  bool _failed = false;

  /// Count what was asked for, because only the last answers matter.
  int _asked = 0, _opened = 0;

  Desk get desk => widget.desk;
  String _full(FolderItem i) => _folder.isEmpty ? i.name : '$_folder/${i.name}';

  @override
  void initState() {
    super.initState();
    _enter(_folder, find: widget.open == null ? null : baseName(widget.open!));
  }

  @override
  void dispose() {
    for (final c in [_text, _keys, _scroll, _sideways]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Goes into a folder. What is called [find] in it opens, too.
  Future<void> _enter(String folder, {String? find}) async {
    final n = ++_asked;
    _text.clear();
    setState(() {
      _hits = null;
      _trouble = null;
    });
    try {
      final items = await desk.session.folderAt(id: widget.id, path: folder);
      if (!mounted || n != _asked) return;
      setState(() {
        _folder = folder;
        _items = items;
        _at = find == null ? -1 : items.indexWhere((i) => i.name == find);
      });
      if (_at < 0) return _list.currentState?.toTop();
      _go(_at);
      WidgetsBinding.instance.addPostFrameCallback((_) => _list.currentState?.show(_at));
    } on Problem catch (p) {
      if (mounted && n == _asked) setState(() => _trouble = p.message);
    }
  }

  void _up() {
    if (_folder.isNotEmpty) _enter(folderName(_folder), find: baseName(_folder));
  }

  Future<void> _type(String text) async {
    final n = ++_asked;
    if (text.trim().isEmpty) {
      return setState(() {
        _hits = null;
        _at = _items?.indexWhere((i) => _full(i) == _path) ?? -1;
      });
    }
    try {
      final hits = await desk.session.findFilesAt(id: widget.id, text: text.trim(), most: _many + 1);
      if (!mounted || n != _asked) return;
      setState(() {
        _hits = hits;
        _at = -1;
      });
      _list.currentState?.toTop();
    } on Problem catch (p) {
      if (mounted && n == _asked) setState(() => _trouble = p.message);
    }
  }

  int get _count => _hits == null ? _items?.length ?? 0 : min(_many, _hits!.length);

  /// Walks to a line. A file opens right away, a folder waits for a click or Enter.
  void _go(int i) {
    setState(() => _at = i);
    if (_hits case final hits?) return unawaited(_open(hits[i], -1));
    final item = _items![i];
    if (item.kind != ItemKind.folder) unawaited(_open(_full(item), item.size));
  }

  void _into(FolderItem item) {
    _keys.requestFocus();
    _enter(_full(item));
  }

  Future<void> _open(String path, int size, {bool all = false}) async {
    final n = ++_opened;
    setState(() {
      if (path != _path) {
        _file = null;
        _said = null;
      }
      _path = path;
      _size = size;
      _fileTrouble = null;
    });
    try {
      final file = await desk.session.fileAt(id: widget.id, path: path, all: all);
      if (!mounted || n != _opened) return;
      if (!all) {
        _sideways.to(0);
        if (_scroll.hasClients) _scroll.jumpTo(0);
      }
      setState(() => _file = file);
    } on Problem catch (p) {
      if (mounted && n == _opened) setState(() => _fileTrouble = p.message);
    }
  }

  void _save(String path) => widget.shell.saveOld(desk, widget.id, path, (text, {trouble = false}) {
    if (!mounted || path != _path) return;
    setState(() {
      _said = text;
      _failed = trouble;
    });
  });

  KeyEventResult _key(KeyEvent e) {
    if (_list.currentState?.key(e) ?? false) return KeyEventResult.handled;
    if (e is KeyUpEvent || _hits != null || !_keys.hasPrimaryFocus) return KeyEventResult.ignored;
    final item = _at < 0 || _at >= _count ? null : _items![_at];
    switch (e.logicalKey) {
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter || LogicalKeyboardKey.arrowRight when item?.kind == ItemKind.folder:
        _into(item!);
      case LogicalKeyboardKey.backspace || LogicalKeyboardKey.arrowLeft:
        _up();
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, e) => _key(e),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 22, 20, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('All files at ${widget.id.substring(0, 7)}', style: Type.display(28, color: Ink.ink)),
              Text(
                'As they were after "${widget.title}"',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.ui(size: 14, color: Ink.dim),
              ),
            ],
          ),
        ),
        Container(height: 1.5, color: Ink.hairline),
        Expanded(
          child: LayoutBuilder(
            builder: (_, box) {
              final list = box.maxWidth < 1000 ? 290.0 : 370.0;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: list, child: _left()),
                  Container(width: 1.5, color: Ink.hairline),
                  Expanded(child: _right(box.maxWidth - list - 2)),
                ],
              );
            },
          ),
        ),
      ],
    ),
  );

  Widget _says(String text) => Align(
    alignment: Alignment.topLeft,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(28, 18, 28, 18),
      child: Text(text, style: Type.ui(color: Ink.dim)),
    ),
  );

  Widget _reads(String text) => Align(
    alignment: Alignment.topLeft,
    child: Padding(padding: const EdgeInsets.fromLTRB(28, 18, 28, 18), child: Reading(text)),
  );

  Widget _left() {
    final hits = _hits, items = _items;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: FieldFrame(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                MarkIcon(Mark.search, width: 2, color: Ink.dim),
                const SizedBox(width: 8),
                Expanded(
                  child: Field(
                    controller: _text,
                    label: 'Find a file',
                    hint: 'Find a file',
                    style: Type.ui(color: Ink.ink),
                    onChanged: _type,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (hits == null) _trail(),
        Expanded(
          child: Focus(
            focusNode: _keys,
            autofocus: true,
            child: _trouble != null
                ? _says(_trouble!)
                : hits != null && hits.isEmpty
                ? _says('No file here has that in its path.')
                : items == null
                ? _reads('Reading the folder')
                : Walk(
                    key: _list,
                    count: _count,
                    at: _at,
                    tall: hits == null ? 44 : 60,
                    onGo: _go,
                    line: hits == null ? _item : (i) => WalkLine(baseName(hits[i]), folderName(hits[i]).isEmpty ? 'outermost folder' : folderName(hits[i]), tip: hits[i]),
                    last: hits != null && hits.length > _many ? _says('There are more. Type another word to find the right one.') : null,
                  ),
          ),
        ),
      ],
    );
  }

  WalkLine _item(int i) {
    final item = _items![i], folder = item.kind == ItemKind.folder;
    return WalkLine(
      item.name,
      switch (item.kind) {
        ItemKind.file => weight(item.size),
        ItemKind.link => 'link',
        ItemKind.part_ => 'submodule',
        ItemKind.folder => '',
      },
      icon: SizedBox(width: 18, child: folder ? MarkIcon(Mark.folder, size: 18, color: Ink.plus) : null),
      onTap: folder ? () => _into(item) : null,
    );
  }

  /// The folders you are in, each a way back.
  Widget _trail() {
    final names = _folder.isEmpty ? const <String>[] : _folder.split('/');
    Widget step(String name, String path, {required bool last}) => Tap(
      onTap: last ? null : () => _enter(path, find: names[path.isEmpty ? 0 : path.split('/').length]),
      hover: Ink.soft,
      radius: 10,
      height: 32,
      center: true,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Text(
        name,
        style: Type.ui(size: 15, weight: FontWeight.w600, color: last ? Ink.ink : Ink.plus),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Align(
        alignment: Alignment.centerLeft,
        heightFactor: 1,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          // the innermost folder matters most
          reverse: true,
          child: Row(
            children: [
              step(desk.name, '', last: names.isEmpty),
              for (final (i, name) in names.indexed) ...[Text('/', style: Type.ui(size: 15, color: Ink.dim)), step(name, names.take(i + 1).join('/'), last: i == names.length - 1)],
            ],
          ),
        ),
      ),
    );
  }

  Widget _right(double width) {
    final path = _path, file = _file;
    if (path == null) return _says('Pick a file to look at it or to save it.');
    final folder = folderName(path), part = file?.moved != null || (file?.note ?? '').startsWith('Another repository');
    final item = _items?.where((i) => _full(i) == path).firstOrNull, plain = !part && item?.kind != ItemKind.link;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 18, 28, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                baseName(path),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.display(22, color: Ink.ink),
              ),
              Text(
                [folder.isEmpty ? 'outermost folder' : folder, if (_size >= 0 && plain) weight(_size)].join(', '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.ui(size: 15, color: Ink.dim),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (plain) PaperButton('Save a copy', solid: true, onTap: () => _save(path)),
                  PaperButton('History', onTap: () => showFile(context, widget.shell, path, at: widget.id)),
                  if (file != null && file.note == null) PaperButton('Blame', onTap: () => showFile(context, widget.shell, path, at: widget.id, blame: true)),
                ],
              ),
              if (_said case final said?)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      said,
                      style: Type.ui(size: 15, weight: FontWeight.w600, color: _failed ? Ink.minus : Ink.plus),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Container(height: 1.5, color: Ink.hairline),
        Expanded(child: _content(file, width)),
      ],
    );
  }

  Widget _content(DiffInfo? file, double width) {
    if (_fileTrouble case final text?) return _says(text);
    if (file == null) return _reads('Reading the file');
    if (file.note != null) {
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(28, 18, 28, 28),
        child: file.picture
            ? PictureDiff(
                diff: file,
                word: 'As it was',
                load: () => desk.session.pictureAt(id: widget.id, path: file.path),
              )
            : Align(alignment: Alignment.topLeft, child: DiffNote(file)),
      );
    }
    final digits = '${file.lines.length + file.hidden}'.length, numbers = max(44.0, 20 + digits * 14 * codeWidth);
    _sideways.room(file.widest * 14 * codeWidth + 14, width - numbers - 16);
    return SelectionArea(
      child: SidewaysArea(
        sideways: _sideways,
        child: CustomScrollView(
          controller: _scroll,
          slivers: [
            const SliverPadding(padding: EdgeInsets.only(bottom: 6)),
            SliverFixedExtentList.builder(
              itemExtent: PlainDiffLine.height,
              itemCount: file.lines.length,
              itemBuilder: (_, i) => _PageLine(file.lines[i], numbers: numbers, sideways: _sideways),
            ),
            if (file.hidden > 0) SliverToBoxAdapter(child: RestButton(file.hidden, () => _open(file.path, _size, all: true))),
            const SliverPadding(padding: EdgeInsets.only(bottom: 32)),
          ],
        ),
      ),
    );
  }
}

/// A line of a file with its number.
class _PageLine extends StatelessWidget {
  const _PageLine(this.line, {required this.numbers, required this.sideways});
  final DiffLine line;
  final double numbers;
  final Sideways sideways;

  @override
  Widget build(BuildContext context) {
    final style = Type.mono(14, height: PlainDiffLine.height / 14);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SelectionOff(
          child: SizedBox(
            width: numbers,
            child: Text(
              '${line.newNo}',
              textAlign: TextAlign.right,
              style: style.copyWith(color: Ink.number),
            ),
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: SidewaysLine(
            sideways: sideways,
            child: Text.rich(codeSpan(line, style), softWrap: false, maxLines: 1, textScaler: TextScaler.noScaling),
          ),
        ),
        // see PlainDiffLine
        SizedBox(width: 0, child: Text('\n', style: style, softWrap: false, maxLines: 1)),
      ],
    );
  }
}
