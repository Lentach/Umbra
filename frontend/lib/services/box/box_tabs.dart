import 'package:flutter/foundation.dart';

import '../lock_signal.dart';
import '../lock_signal_stub.dart'
    if (dart.library.html) '../lock_signal_web.dart';

/// The tabs of one browser share an account, and the box serves a queue to
/// the tab that subscribed last. When that page goes away the others hear
/// nothing of it: they would go on waiting for messages that nobody gets. So
/// the page says that it leaves, and the tab in front asks for the queues
/// again. The word carries nothing. [web-only: retire with §7]
class BoxTabs {
  BoxTabs({
    required bool Function() mayTake,
    required void Function() take,
    @visibleForTesting LockSignalOpener? open,
  }) : _mayTake = mayTake,
       _take = take {
    _signal = (open ?? openBoxLeftSignal)(() {
      _left = true;
      takeOwed();
    });
  }

  /// This tab is in front and open: a hidden or a locked one leaves the
  /// queues to the push, which tells of a new message while no tab is seen.
  final bool Function() _mayTake;
  final void Function() _take;
  late final LockSignal _signal;

  /// Another page has left, and this tab has not asked for the queues since.
  bool _left = false;

  /// This page goes away, and its subscriptions with it.
  void leave() => _signal.announce();

  /// Asks for the queues another page has left, once this tab may: called
  /// again when it comes to the front and when the code has opened it.
  void takeOwed() {
    if (!_left || !_mayTake()) return;
    _left = false;
    _take();
  }

  void close() => _signal.close();
}
