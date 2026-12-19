/// A module's "the shell must notify now" (plan §2 rule 4): the one place a
/// module that holds state the UI reads tells the messaging shell, whose
/// `notifyListeners` is the [listen]er. [raise] calls it at once, in the
/// same stack, with no `try` and no event loop turn: the shell notifies
/// exactly where and how it did while the code lived in the shell.
final class ShellNotice {
  void Function()? _listener;

  /// [listener] is called on every [raise]; one listener only (the shell).
  void listen(void Function() listener) {
    assert(_listener == null, 'a ShellNotice has one listener: the shell');
    _listener = listener;
  }

  /// The state behind the notice changed: the listener runs now.
  void raise() => _listener?.call();
}
