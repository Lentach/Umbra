/// The account as a module reads it: never written there (owner, 2026-12-16:
/// only the shell writes the user id).
abstract interface class AccountView {
  /// The signed-in account; null before the first sign-in and after a
  /// sign-out.
  int? get userId;

  /// The signed-in account's auth token for REST calls (media upload, the
  /// link preview proxy, a secret note); null until the shell is handed one
  /// and after a sign-out.
  String? get token;

  /// Whether the shell has been disposed: no work may start or write.
  bool get disposed;

  /// Whether work started for account [own] may still write: [own] is still
  /// the signed-in account and the shell has not been disposed.
  bool isLive(int own);
}

/// The account the messaging shell is signed in to.
///
/// Held and written by the shell alone; a module is handed it as an
/// [AccountView]. The shell's `setCurrentUserId` sets [userId], its
/// `clearAll` nulls it — AFTER it destroyed the signed-out account's kept
/// unsent copies, which it names by this id (decision 104) — and its
/// `dispose` calls [dispose]. The shell's `setToken` sets [token], its
/// `clearAll` nulls it. Work started for an account takes [userId]
/// when it starts and asks [isLive] again after every await: no means
/// another account signed in meanwhile or the shell is gone, and the work
/// writes nothing.
final class AccountScope implements AccountView {
  @override
  int? userId;

  @override
  String? token;

  /// True once the shell was disposed ([dispose]); never false again.
  @override
  bool get disposed => _disposed;
  bool _disposed = false;

  /// The shell is gone: no work started for any account may write.
  void dispose() => _disposed = true;

  @override
  bool isLive(int own) => !_disposed && userId == own;
}
