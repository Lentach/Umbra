import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import '../../utils/e2e_persistent_diag.dart';
import 'unsent_files.dart';

UnsentFiles deviceUnsentFiles() => IoUnsentFiles();

const String _tmp = '.tmp';

/// `<app support>/box_media/<account>/unsent/<tempId>.<its end, in ms>`: below
/// the copies of what was sent (`IoBoxMediaStore`), so that whatever erases
/// those of an account, or of all, takes these along.
class IoUnsentFiles implements UnsentFiles {
  IoUnsentFiles({
    Future<Directory> Function()? root,
    this.limit = kUnsentFilesLimit,
  }) : _root = root ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _root;
  final int limit;

  Future<Directory> _folder(int own) async =>
      Directory('${(await _root()).path}/box_media/$own/unsent');

  @override
  Future<bool> put(
    int own,
    String tempId,
    Uint8List ciphertext, {
    required DateTime ends,
  }) async {
    File? half;
    try {
      final folder = await _folder(own);
      await folder.create(recursive: true);
      // Else dead files would count until the next start of the app.
      await _takeEnded(folder, DateTime.now());
      final before = <File>[];
      var size = ciphertext.length;
      for (final file in await _entries(folder)) {
        if (_isOf(tempId, file)) {
          before.add(file);
        } else {
          size += file.statSync().size;
        }
      }
      if (size > limit) {
        E2ePersistentDiag.record('UNSENT_FILE_OVER_LIMIT', {'size': size});
        return false;
      }
      final name = '$tempId.${ends.millisecondsSinceEpoch}';
      // Written aside, then renamed: what stands under its name is whole.
      half = File('${folder.path}/$name$_tmp');
      await half.writeAsBytes(ciphertext, flush: true);
      final whole = await half.rename('${folder.path}/$name');
      // Its new name to the disk as well, before the entry that relies on it:
      // a phone that loses its power would keep that one alone.
      await whole.writeAsBytes(const [], mode: FileMode.append, flush: true);
      for (final file in before) {
        if (_name(file) != name) await _delete(file);
      }
      return true;
    } on Object catch (e) {
      _note('UNSENT_FILE_NOT_KEPT', e);
      if (half != null) await _delete(half);
      return false;
    }
  }

  @override
  Future<Uint8List?> get(int own, String tempId) async {
    for (final file in await _entries(await _folder(own))) {
      if (!_isOf(tempId, file) || _name(file).endsWith(_tmp)) continue;
      try {
        return await file.readAsBytes();
      } on PathNotFoundException {
        return null;
      }
    }
    return null;
  }

  @override
  Future<void> drop(int own, String tempId) => _quietly(() async {
    for (final file in await _entries(await _folder(own))) {
      if (_isOf(tempId, file)) await _delete(file);
    }
  });

  @override
  Future<void> clear(int own) => _quietly(
    () async => (await _folder(own)).delete(recursive: true),
  );
}

/// At each start of the app, for every account: takes the files past their
/// end and what a killed app left half written. It asks no other store
/// whether a message still names a file: one that cannot be opened looks like
/// an empty one. It never throws.
Future<void> sweepUnsentFiles({
  Future<Directory> Function()? root,
  DateTime? now,
}) => _quietly(() async {
  final start = now ?? DateTime.now();
  final dir = await (root ?? getApplicationSupportDirectory)();
  for (final account in await _entries(Directory('${dir.path}/box_media'))) {
    final folder = Directory('${account.path}/unsent');
    await _takeEnded(folder, start);
    for (final file in await _entries(folder)) {
      if (_name(file).endsWith(_tmp) &&
          file.statSync().modified.isBefore(start)) {
        await _delete(file);
      }
    }
  }
});

Future<void> _takeEnded(Directory folder, DateTime now) async {
  for (final file in await _entries(folder)) {
    final ends = int.tryParse(_name(file).split('.').last);
    if (ends != null && ends < now.millisecondsSinceEpoch) await _delete(file);
  }
}

/// Everything in [folder], by its path; nothing when it was never made.
Future<List<File>> _entries(Directory folder) async => folder.existsSync()
    ? [await for (final entry in folder.list()) File(entry.path)]
    : const [];

String _name(File file) => file.uri.pathSegments.last;

/// `temp_1_1_5.` and not `temp_1_1_5`: that begins `temp_1_1_55` as well.
bool _isOf(String tempId, File file) => _name(file).startsWith('$tempId.');

Future<void> _delete(File file) => _quietly(file.delete);

/// Runs [body]; what goes wrong is noted and goes no further.
Future<void> _quietly(Future<void> Function() body) async {
  try {
    await body();
  } on PathNotFoundException {
    // Gone already, or never there.
  } on Object catch (e) {
    _note('UNSENT_FILE_NOT_DROPPED', e);
  }
}

void _note(String what, Object error) => E2ePersistentDiag.record(what, {
  'errorType': error.runtimeType.toString(),
});
