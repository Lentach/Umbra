import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// The name a saved picture of the words carries. Neutral on purpose: the
/// picture and its name hold no username, tag or date.
const String kRecoveryPictureFileName = 'umbra-12-words.png';

/// Renders the twelve [words] to a PNG, inside the app (a drawing, not a
/// screenshot, so the window's secure flag stays on).
///
/// The picture carries ONLY the app name and the numbered words: the function
/// takes nothing else, so no username, tag or date can reach it by accident.
Future<Uint8List> renderRecoveryPhrasePicture(
  List<String> words, {
  String appName = 'Umbra',
}) async {
  const columns = 3;
  const width = 1080.0;
  const margin = 72.0;
  const titleBlock = 200.0;
  const rowHeight = 150.0;
  final rows = (words.length / columns).ceil();
  final height = titleBlock + rows * rowHeight + margin;

  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder, ui.Rect.fromLTWH(0, 0, width, height))
    ..drawRect(
      ui.Rect.fromLTWH(0, 0, width, height),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF),
    );

  void paintText(String text, double x, double y, TextStyle style) {
    TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
      )
      ..layout(maxWidth: width - 2 * margin)
      ..paint(canvas, ui.Offset(x, y))
      ..dispose();
  }

  paintText(
    appName,
    margin,
    margin,
    const TextStyle(
      color: ui.Color(0xFF111111),
      fontSize: 72,
      fontWeight: FontWeight.w700,
    ),
  );
  const columnWidth = (width - 2 * margin) / columns;
  for (var i = 0; i < words.length; i++) {
    final column = i % columns;
    final row = i ~/ columns;
    paintText(
      '${i + 1}. ${words[i]}',
      margin + column * columnWidth,
      titleBlock + row * rowHeight,
      const TextStyle(
        color: ui.Color(0xFF111111),
        fontSize: 52,
        fontFamily: 'monospace',
      ),
    );
  }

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
