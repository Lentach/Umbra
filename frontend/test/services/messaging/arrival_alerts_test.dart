import 'package:fireplace/services/box_hidden_notifier.dart';
import 'package:fireplace/services/incoming_message_sound_service.dart';
import 'package:fireplace/services/messaging/arrival_alerts.dart';
import 'package:flutter_test/flutter_test.dart';

/// The alerts' own rules (PR 2.4-3 of the messaging refactor, release-4 design
/// §3): how long a ping effect shows and what makes a ping fire again. WHEN the
/// sound and the card are asked for is the reader's rule, watched by the
/// provider's box tests. Each test is red under a recorded mutant
/// (`scripts/messaging-mutants.mjs`, ids AA).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ArrivalAlerts alerts;

  setUp(() {
    alerts = DeviceArrivalAlerts(
      sound: IncomingMessageSoundService(),
      hiddenNotifier: BoxHiddenNotifier(),
    );
    addTearDown(alerts.dispose);
  });

  test("a friend's ping shows until it is played, once however often the box "
      'hands it over', () {
    alerts.pingArrived(7);
    expect(alerts.pingShowing, isTrue);
    alerts.clearPing();
    expect(alerts.pingShowing, isFalse);

    alerts.pingArrived(7);
    expect(alerts.pingShowing, isFalse, reason: 'the same ping again');
    alerts.pingArrived(8);
    expect(alerts.pingShowing, isTrue, reason: 'another ping');
  });

  test('our own ping shows every time', () {
    for (var i = 0; i < 2; i++) {
      alerts.showPing();
      expect(alerts.pingShowing, isTrue);
      alerts.clearPing();
    }
  });

  test('a fresh connect leaves a ping that shows alone, a sign-out ends it; '
      'after either a ping may fire again', () {
    for (final (kind, showing) in [
      (AlertReset.freshConnect, isTrue),
      (AlertReset.signOut, isFalse),
    ]) {
      alerts
        ..pingArrived(7)
        ..reset(kind);
      expect(alerts.pingShowing, showing, reason: kind.name);

      alerts
        ..clearPing()
        ..pingArrived(7);
      expect(alerts.pingShowing, isTrue, reason: '${kind.name}: fires again');
      alerts
        ..clearPing()
        ..reset(AlertReset.signOut);
    }
  });
}
