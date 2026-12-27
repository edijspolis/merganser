import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../engine/api/types.dart';
import '../look/ink.dart';
import '../look/working.dart';

/// A changed picture: how it was and how it is now, next to each other and at the same scale.
class PictureDiff extends StatefulWidget {
  const PictureDiff({super.key, required this.diff, required this.load});
  final DiffInfo diff;

  /// Reads the files.
  final Future<Pictures> Function() load;

  @override
  State<PictureDiff> createState() => _PictureDiffState();
}

/// A picture ready to draw.
class _Shot {
  _Shot(this.image, this.size, this.bytes);
  final ui.Image image;

  /// How large it is in the file, which can be more than what is kept in memory.
  final Size size;
  final int bytes;
}

class _PictureDiffState extends State<PictureDiff> {
  /// More than this in one direction isn't kept in memory.
  static const _most = 2048;
  _Shot? _old, _new;
  bool _ready = false, _same = false;

  /// Counts what was asked for, because only the last answer matters.
  int _asked = 0;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(PictureDiff before) {
    super.didUpdateWidget(before);
    if (before.diff.path != widget.diff.path || before.diff.stamp != widget.diff.stamp) _read();
  }

  @override
  void dispose() {
    _old?.image.dispose();
    _new?.image.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    final asked = ++_asked;
    _Shot? old, now;
    var same = false;
    try {
      final files = await widget.load();
      same = files.old != null && files.new_ != null && _equal(files.old!, files.new_!);
      if (mounted && asked == _asked) {
        old = await _decode(files.old);
        now = await _decode(files.new_);
      }
    } on Problem catch (_) {
      // the note says what there is to say
    }
    if (!mounted || asked != _asked) {
      old?.image.dispose();
      now?.image.dispose();
      return;
    }
    final gone = [_old, _new];
    setState(() {
      _old = old;
      _new = now;
      _ready = true;
      _same = same;
    });
    for (final g in gone) {
      g?.image.dispose();
    }
  }

  static bool _equal(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Nothing comes back for a file that is broken.
  static Future<_Shot?> _decode(Uint8List? bytes) async {
    if (bytes == null) return null;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? about;
    ui.Codec? codec;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      about = await ui.ImageDescriptor.encoded(buffer);
      final size = Size(about.width.toDouble(), about.height.toDouble()), shrink = _most / size.longestSide;
      codec = await about.instantiateCodec(targetWidth: shrink < 1 ? max(1, (size.width * shrink).round()) : null, targetHeight: shrink < 1 ? max(1, (size.height * shrink).round()) : null);
      return _Shot((await codec.getNextFrame()).image, size, bytes.length);
    } on Object catch (_) {
      return null;
    } finally {
      codec?.dispose();
      about?.dispose();
      buffer?.dispose();
    }
  }

  static String _weight(int bytes) => bytes < 1024 ? '$bytes bytes' : (bytes < 1048576 ? '${(bytes / 1024).ceil()} KB' : '${(bytes / 1048576).toStringAsFixed(1)} MB');

  @override
  Widget build(BuildContext context) {
    final d = widget.diff, note = Text(d.note ?? '', style: Type.ui(color: Ink.dim));
    if (!_ready) {
      return const SizedBox(height: 200, child: Center(child: Reading('Reading the picture')));
    }
    final shots = [if (_old case final s? when !_same) ('Before', s), if (_new case final s?) (_same ? 'The file moved. The picture is the same' : (d.state == FileState.new_ ? 'New' : 'After'), s)];
    if (shots.isEmpty) return note;
    // one of the two can't be drawn, so the words are still needed
    final broken = d.state != FileState.new_ && d.state != FileState.deleted && !_same && shots.length < 2;
    return LayoutBuilder(
      builder: (_, box) {
        final beside = shots.length > 1 && box.maxWidth >= 520, room = beside ? (box.maxWidth - 24) / 2 : box.maxWidth;
        final widest = shots.map((s) => s.$2.size.width).reduce(max), tallest = shots.map((s) => s.$2.size.height).reduce(max);
        var scale = min(1.0, min((room - 2) / widest, 520 / tallest));
        // icons grow by whole steps, so that their pixels stay sharp
        if (max(widest, tallest) <= 64) scale = max(1, min(4, ((room - 2) / widest).floor())).toDouble();
        final cards = [for (final (word, s) in shots) _card(d.state == FileState.deleted ? 'Deleted' : word, s, scale)];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (broken) ...[note, const SizedBox(height: 16)],
            if (beside)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: cards[0]),
                  const SizedBox(width: 24),
                  Expanded(child: cards[1]),
                ],
              )
            else
              for (final (i, c) in cards.indexed)
                Padding(
                  padding: EdgeInsets.only(top: i == 0 ? 0 : 24),
                  child: c,
                ),
          ],
        );
      },
    );
  }

  Widget _card(String word, _Shot s, double scale) {
    final about = '${s.size.width.round()} × ${s.size.height.round()}, ${_weight(s.bytes)}';
    return Semantics(
      image: true,
      label: '$word, $about',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            word,
            style: Type.ui(weight: FontWeight.w600, color: Ink.ink),
          ),
          Text(about, style: Type.ui(size: 14, color: Ink.dim)),
          const SizedBox(height: 10),
          DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(border: Border.all(color: Ink.outline)),
            child: CustomPaint(
              painter: const _Checks(),
              child: RawImage(
                image: s.image,
                width: max(1, s.size.width * scale),
                height: max(1, s.size.height * scale),
                fit: BoxFit.fill,
                filterQuality: scale > 1 ? FilterQuality.none : FilterQuality.medium,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The squares behind a picture, which show where it is see-through.
class _Checks extends CustomPainter {
  const _Checks();
  static const _side = 8.0;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xffffffff));
    final path = Path();
    for (var y = 0; y * _side < size.height; y++) {
      for (var x = y % 2; x * _side < size.width; x += 2) {
        path.addRect(Rect.fromLTWH(x * _side, y * _side, _side, _side));
      }
    }
    canvas.drawPath(path, Paint()..color = Ink.hairline);
  }

  @override
  bool shouldRepaint(_Checks old) => false;
}
