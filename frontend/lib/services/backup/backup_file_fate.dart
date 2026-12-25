/// What became of a finished backup file, as far as the platform tells.
enum BackupFileFate {
  /// Handed on: an app or a place was chosen in the share window, or the
  /// browser took the download.
  handedOn,

  /// The share window was closed without a choice: there is no file.
  dismissed,

  /// The platform does not say. Never told as saved.
  unknown,
}
