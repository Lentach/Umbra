import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// The name a saved picture of the words carries. Neutral on purpose: the
/// picture and its name hold no username, tag or date.
const String kRecoveryPictureFileName = 'umbra-12-words.png';

const double _kWidth = 1080;
const double _kMargin = 72;
const double _kTitleBlock = 200;
const double _kRowHeight = 150;
const double _kColumnGap = 48;
const int _kColumns = 2;
const double _kWordFontSize = 52;
const double _kTitleFontSize = 72;
const ui.Color _kInk = ui.Color(0xFF111111);

/// One text of the picture, measured: [text] is what is drawn, [cell] is the
/// box reserved for it and [painter] holds its measured size.
class RecoveryPictureItem {
  RecoveryPictureItem(this.text, this.cell, this.painter, this.origin);

  final String text;

  /// The box reserved for this text. No other item's cell overlaps it.
  final ui.Rect cell;

  /// Laid out with unbounded width: [TextPainter.width] is the real width of
  /// [text] in the font the picture is drawn with, so a word is never clipped
  /// or wrapped, whatever fallback font the platform picked.
  final TextPainter painter;

  /// Where the text starts.
  final ui.Offset origin;

  /// The area the text really covers.
  ui.Rect get textRect =>
      ui.Rect.fromLTWH(origin.dx, origin.dy, painter.width, painter.height);
}

/// The measured layout of the picture of the words: the app name and the
/// twelve numbered words, nothing else. The renderer draws exactly
/// [items], so what [texts] lists is the whole content of the picture.
class RecoveryPictureLayout {
  RecoveryPictureLayout._(this.size, this.items, this.wordFontSize);

  final ui.Size size;
  final List<RecoveryPictureItem> items;

  /// The font size the words ended up with (shrunk until the widest fits).
  final double wordFontSize;

  /// Every text the picture shows, in drawing order.
  List<String> get texts => [for (final item in items) item.text];

  void dispose() {
    for (final item in items) {
      item.painter.dispose();
    }
  }
}

TextPainter _measure(String text, TextStyle style) => TextPainter(
  text: TextSpan(text: text, style: style),
  textDirection: TextDirection.ltr,
)..layout();

/// Lays the picture out with MEASURED text. Two columns (three do not fit a
/// two-digit number and an eight-letter word in a 1080 px picture); the font
/// is shrunk, never the text cut, until the widest "12. abstract"-like line
/// fits its cell. Pure: it draws nothing, so a test can assert on the
/// measurements.
@visibleForTesting
RecoveryPictureLayout layoutRecoveryPhrasePicture(
  List<String> words, {
  String appName = 'Umbra',
}) {
  final rows = (words.length / _kColumns).ceil();
  final height = _kTitleBlock + rows * _kRowHeight + _kMargin;
  const cellWidth =
      (_kWidth - 2 * _kMargin - _kColumnGap * (_kColumns - 1)) / _kColumns;

  TextStyle wordStyle(double size) => TextStyle(
    color: _kInk,
    fontSize: size,
    fontFamily: 'monospace',
  );

  final lines = [for (var i = 0; i < words.length; i++) '${i + 1}. ${words[i]}'];
  var size = _kWordFontSize;
  var painters = [for (final line in lines) _measure(line, wordStyle(size))];
  // Shrink until every line fits. Width is linear in the font size, so one or
  // two passes settle it; the cap only guards a font that reports nonsense.
  for (var pass = 0; pass < 8; pass++) {
    final widest = painters.fold<double>(
      0,
      (max, p) => p.width > max ? p.width : max,
    );
    if (widest <= cellWidth) break;
    size = size * (cellWidth / widest) * 0.98;
    for (final p in painters) {
      p.dispose();
    }
    painters = [for (final line in lines) _measure(line, wordStyle(size))];
  }

  final items = <RecoveryPictureItem>[
    RecoveryPictureItem(
      appName,
      const ui.Rect.fromLTWH(
        _kMargin,
        _kMargin,
        _kWidth - 2 * _kMargin,
        _kTitleBlock - _kMargin,
      ),
      _measure(
        appName,
        const TextStyle(
          color: _kInk,
          fontSize: _kTitleFontSize,
          fontWeight: FontWeight.w700,
        ),
      ),
      const ui.Offset(_kMargin, _kMargin),
    ),
  ];
  for (var i = 0; i < words.length; i++) {
    // Reading order: down the left column first, then the right one.
    final column = i ~/ rows;
    final row = i % rows;
    final x = _kMargin + column * (cellWidth + _kColumnGap);
    final y = _kTitleBlock + row * _kRowHeight;
    items.add(
      RecoveryPictureItem(
        lines[i],
        ui.Rect.fromLTWH(x, y, cellWidth, _kRowHeight),
        painters[i],
        ui.Offset(x, y),
      ),
    );
  }
  return RecoveryPictureLayout._(ui.Size(_kWidth, height), items, size);
}

/// Renders the twelve [words] to a PNG, inside the app (a drawing, not a
/// screenshot, so the window's secure flag stays on).
///
/// The picture carries ONLY the app name and the numbered words: the function
/// takes nothing else, so no username, tag or date can reach it by accident,
/// and it draws exactly the items of [layoutRecoveryPhrasePicture].
Future<Uint8List> renderRecoveryPhrasePicture(
  List<String> words, {
  String appName = 'Umbra',
}) async {
  final layout = layoutRecoveryPhrasePicture(words, appName: appName);
  final width = layout.size.width;
  final height = layout.size.height;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder, ui.Rect.fromLTWH(0, 0, width, height))
    ..drawRect(
      ui.Rect.fromLTWH(0, 0, width, height),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF),
    );
  for (final item in layout.items) {
    item.painter.paint(canvas, item.origin);
  }
  layout.dispose();

  final picture = recorder.endRecording();
  final image = await picture.toImage(width.toInt(), height.toInt());
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('png encoding failed');
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    image.dispose();
    picture.dispose();
  }
}
