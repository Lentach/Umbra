/// The account the messaging shell is signed in to.
///
/// Read by the shell and by the modules it is handed to; written by the shell
/// alone: its `setCurrentUserId` sets it, its `clearAll` nulls it —
/// AFTER it destroyed the signed-out account's kept unsent copies, which it
/// names by this id (decision 104). Work started for an account takes
/// [userId] when it starts and compares it again after every await: a
/// different answer means another account signed in meanwhile, and the work
/// writes nothing.
final class AccountScope {
  /// The signed-in account; null before the first sign-in and after a
  /// sign-out.
  int? userId;
}
