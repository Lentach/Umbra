import 'dart:convert' show utf8;
import 'dart:io'
    show Directory, File, FileSystemException, PathExistsException;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, visibleForTesting;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// Every file the user saves from a chat ("Save image", "Download") lives in
/// this ONE subfolder of the app documents directory (A3-MSG-A-04), so the
/// logout and the local-data wipes can delete exactly these decrypted copies
/// and never anything else the app owns (`audio_cache`, ...).
const String _savedDirName = 'saved_downloads';

/// The gallery's name for a saved image before the subfolder existed:
/// `image_<messageId>.<ext>` (`media_gallery.dart`), written straight into the
/// documents directory. Nothing else in the app writes such a name there, so
/// [deleteSavedDownloads] can take it. A document saved by the old code kept
/// the sender's file name and cannot be told apart from app data: it stays.
final RegExp _legacyImageName = RegExp(r'^image_-?\d+\.(png|gif|webp|jpg)$');

/// Save raw [bytes] as a user-visible download. True when it was saved; false
/// when the person decided against it.
///
/// Android: app documents. A name already taken in the folder gets
/// "name (2).ext", "(3)", ... — an earlier save is never overwritten (UI-03).
/// iPhone: the share sheet, because nobody can open the app's documents there
/// and iCloud backs them up.
Future<bool> saveBytesAsDownload(List<int> bytes, String filename) async {
  final safe = _sanitizeFilename(filename);
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    return _offerInShareSheet(bytes, safe);
  }
  final dir = await _savedDir();
  await dir.create(recursive: true);
  final file = await _claimFreeFile(dir, safe);
  await file.writeAsBytes(bytes);
  return true;
}

/// True for "Save Image" and "Save to Files": sending it to somebody, or
/// closing the sheet, is not saving it.
///
/// The sheet takes a file. It lies in the system temp folder, which the next
/// launch empties if this process is killed (`plaintext_temp_sweep_io.dart`).
Future<bool> _offerInShareSheet(List<int> bytes, String name) async {
  final dir = await Directory.systemTemp.createTemp('save_');
  try {
    final file = File('${dir.path}/$name');
    await file.writeAsBytes(bytes, flush: true);
    final result = await SharePlus.instance.share(
      ShareParams(files: [XFile(file.path)]),
    );
    return result.raw.contains('SaveTo');
  } finally {
    await dir.delete(recursive: true);
  }
}

/// Creates (empty, exclusively) the first free file for [name] in [dir]: the
/// exclusive create is the claim, so two saves of one name started together
/// never pick the same file.
Future<File> _claimFreeFile(Directory dir, String name) async {
  for (var n = 1; ; n++) {
    final candidate = File('${dir.path}/${suffixedFileName(name, n)}');
    try {
      await candidate.create(exclusive: true);
      return candidate;
    } on PathExistsException {
      continue;
    }
  }
}

/// The longest file name the file systems this app writes to accept, in
/// UTF-8 bytes.
const int _maxNameBytes = 255;

/// [name] for the [n]th try: `name` itself for 1, else `stem (n)ext`, with
/// the STEM cut so the whole name stays within [_maxNameBytes] (counted in
/// UTF-8 bytes, never cutting inside a code point) and the extension kept. An
/// extension that alone leaves no room is folded into the stem and cut with it.
@visibleForTesting
String suffixedFileName(String name, int n) {
  if (n == 1) return name;
  // A leading dot is a dotfile's name, not an extension separator.
  final dot = name.lastIndexOf('.');
  var stem = dot > 0 ? name.substring(0, dot) : name;
  var ext = dot > 0 ? name.substring(dot) : '';
  final suffix = ' ($n)';
  final suffixBytes = utf8.encode(suffix).length;
  if (_maxNameBytes - suffixBytes - utf8.encode(ext).length < 1) {
    stem = name;
    ext = '';
  }
  final budget = _maxNameBytes - suffixBytes - utf8.encode(ext).length;
  return '${_cutToBytes(stem, budget)}$suffix$ext';
}

/// The longest prefix of [s] that fits in [maxBytes] of UTF-8.
String _cutToBytes(String s, int maxBytes) {
  var bytes = 0;
  final out = StringBuffer();
  for (final rune in s.runes) {
    final char = String.fromCharCode(rune);
    final size = utf8.encode(char).length;
    if (bytes + size > maxBytes) break;
    bytes += size;
    out.write(char);
  }
  return out.toString();
}

/// Deletes every saved copy: the subfolder, and the legacy top-level images.
/// True once nothing of them is left; a failure is reported, never thrown,
/// because it runs inside the sign-out and the wipes.
Future<bool> deleteSavedDownloads() async {
  try {
    final docs = await getApplicationDocumentsDirectory();
    var clean = true;
    final saved = Directory('${docs.path}/$_savedDirName');
    if (saved.existsSync()) await saved.delete(recursive: true);
    if (saved.existsSync()) clean = false;
    await for (final entity in docs.list()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (!_legacyImageName.hasMatch(name)) continue;
      try {
        await entity.delete();
      } on FileSystemException {
        clean = false;
      }
    }
    return clean;
  } on Object {
    return false;
  }
}

Future<Directory> _savedDir() async {
  final docs = await getApplicationDocumentsDirectory();
  return Directory('${docs.path}/$_savedDirName');
}

String _sanitizeFilename(String name) {
  if (name.isEmpty) return 'document';
  final segments = name.replaceAll(RegExp(r'[/\\]'), ' ').split(RegExp(r'\s+'));
  String s = segments.last;
  if (s.isEmpty) s = 'document';
  return s.replaceAll(RegExp(r'[^\w\s.\-]'), '_');
}
