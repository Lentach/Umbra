import 'package:flutter/foundation.dart' show visibleForTesting;

import '../box_hidden_notifier.dart';
import '../incoming_message_sound_service.dart';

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

  /// Nothing is unread any more: the [nativeCard] goes.
  void closeNativeCard();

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

  /// Posts the [nativeCard]; replaced in tests.
  BoxHiddenNotifier get hiddenNotifier;
  set hiddenNotifier(BoxHiddenNotifier notifier);

  /// Whether [sound] is heard: a test has no audio plugin.
  @visibleForTesting
  void enableSoundForTest({required bool on});

  /// How many times [sound] was asked for, heard or not.
  @visibleForTesting
  int get soundRequestsForTest;
}

/// [ArrivalAlerts] of this device: its sound player and its native card.
final class DeviceArrivalAlerts implements ArrivalAlerts {
  DeviceArrivalAlerts({
    required IncomingMessageSoundService sound,
    required this.hiddenNotifier,
  }) : _sound = sound;

  final IncomingMessageSoundService _sound;

  @override
  BoxHiddenNotifier hiddenNotifier;

  @override
  bool get pingShowing => _pingShowing;
  bool _pingShowing = false;

  /// The pings whose effect was shown already, by message id. RAM only: it
  /// silences what the box hands over again, not a ping of an earlier run.
  final Set<int> _pingsShown = {};

  @override
  void sound() => _sound.play().ignore();

  @override
  void nativeCard() => hiddenNotifier.notifyIfHidden().ignore();

  @override
  void closeNativeCard() => hiddenNotifier.closeCard().ignore();

  @override
  void pingArrived(int id) {
    if (_pingsShown.add(id)) _pingShowing = true;
  }

  @override
  void showPing() => _pingShowing = true;

  @override
  void clearPing() => _pingShowing = false;

  @override
  void reset(AlertReset kind) {
    switch (kind) {
      case AlertReset.freshConnect:
        break;
      case AlertReset.signOut:
        _pingShowing = false;
    }
    _pingsShown.clear();
  }

  @override
  void dispose() => _sound.dispose();

  @override
  void enableSoundForTest({required bool on}) => _sound.setEnabledForTest(on);

  @override
  int get soundRequestsForTest => _sound.requests;
}
