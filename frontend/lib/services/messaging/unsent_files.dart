import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'unsent_files_io.dart'
    if (dart.library.js_interop) 'unsent_files_web.dart'
    as impl;

/// The encrypted file of each attachment of ours that is not on the box yet,
/// so that it outlives the app (#455). Its key lies in the entry of its
/// message (`KeptSends`): once that is gone, the file cannot be opened any
/// more.
abstract interface class UnsentFiles {
  /// This platform's: files on the phones; the web, a test version, keeps
  /// none.
  factory UnsentFiles.device() => debugUnsentFiles ?? impl.deviceUnsentFiles();

  /// True once [ciphertext] lies on the device under [tempId]. False, never a
  /// throw, when it does not: a full phone, [kUnsentFilesLimit] reached, the
  /// web. From [ends] on the sweep may take it.
  Future<bool> put(
    int own,
    String tempId,
    Uint8List ciphertext, {
    required DateTime ends,
  });

  /// Null ONLY when there is none. One that is there and cannot be read now
  /// throws: that is a failed try, not a lost file.
  Future<Uint8List?> get(int own, String tempId);

  /// Neither this nor [clear] ever throws: they are awaited after a TEXT was
  /// sent and stored too, and a throw there would turn a sent message red.
  Future<void> drop(int own, String tempId);

  /// Every file of the account [own].
  Future<void> clear(int own);
}

/// What the files of one account may take together.
const int kUnsentFilesLimit = 200 * 1024 * 1024;

/// How long the file of a message without a timer lies at most: twice the 30
/// days its entry has, because one that waits outlives them.
const Duration kUnsentFileLife = Duration(days: 60);

@visibleForTesting
UnsentFiles? debugUnsentFiles;
