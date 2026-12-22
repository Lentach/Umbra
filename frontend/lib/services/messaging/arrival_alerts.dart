/// Which reset of the shell reaches the alerts ([ArrivalAlerts.reset]). A
/// same-account reconnect keeps them on purpose: what the box hands over again
/// after it must stay silent.
enum AlertReset {
  /// A fresh connect: every ping may fire again.
  freshConnect,

  /// A sign-out: the same, and a ping still showing is gone.
  signOut,
}

/// What tells the person that something arrived, besides the row itself: the
/// sound, the native app's card and the ping effect. WHEN to tell is the
/// caller's rule (the chat on screen, a muted chat, our own copy).
abstract interface class ArrivalAlerts {
  /// The sound of what reached the chat on screen (owner decision 11).
  void sound();

  /// The native app's card for what reached a hidden app (decision R81);
  /// nothing on the web, where the page posts its own.
  void nativeCard();

  /// A friend's ping [id] reached the chat on screen: the effect shows, once
  /// per id however often the box hands it over.
  void pingArrived(int id);

  /// Our own ping goes out: the effect shows.
  void showPing();

  /// The effect has been played.
  void clearPing();

  /// Whether the ping effect shows now.
  bool get pingShowing;

  /// The shell's reset of [kind].
  void reset(AlertReset kind);

  /// The shell is gone: the sound player goes.
  void dispose();
}
