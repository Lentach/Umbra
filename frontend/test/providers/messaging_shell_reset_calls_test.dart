import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:fireplace/services/box/box_catch_up.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Shell safety tests added by the reset-call-site PR of the messaging
/// refactor (program §2.1 item 32): the four calls the shell makes from
/// `onDisconnect` and `dispose` into the signal sender, the retry ladder and
/// the action sender. Each test fails when its one call is deleted (mutants
/// `X01`-`X04`): a reset row the shell never calls is a cell nobody clears.
/// Seen only through the provider's fixed entry points and the fakes below it.
///
/// Same rule as the 2.0 shell tests: this file stays byte-identical while
/// `MessagingProvider` is taken apart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const chat = 10;

  /// [body] with a signed-in shell, Bob a friend (devices [devices]) and his
  /// chat open, all built in fake time (a future made in the real zone never
  /// completes inside `fakeAsync`). [body] ends the shell itself.
  void inFakeTime(
    void Function(FakeAsync clock, MessagingShell shell) body, {
    List<int> devices = const [1],
  }) => fakeAsync((clock) {
    MessagingShell? built;
    unawaited(
      MessagingShell.start().then((shell) async {
        shell
          ..receiptsAndTyping(on: true)
          ..friend(bob, chat: chat, devices: devices);
        await shell.openChat(chat);
        built = shell;
      }),
    );
    clock.elapse(const Duration(seconds: 1));
    body(clock, built!);
  });

  void turns(FakeAsync clock) => clock.elapse(const Duration(milliseconds: 10));

  /// Bob's typing [kind] frame, on, taken by the shell.
  void peerShows(FakeAsync clock, MessagingShell shell, E2eTypingKind kind) {
    unawaited(shell.offer(shell.inboundTyping(kind, on: true, from: bob)));
    turns(clock);
  }

  group('a disconnect', () {
    test("stops the peer's typing expiry: the dots stay until a connect, as "
        'they always did', () {
      inFakeTime((clock, shell) {
        peerShows(clock, shell, E2eTypingKind.text);
        expect(shell.peerTyping(chat), isTrue);

        shell.messaging.onDisconnect();
        clock.elapse(const Duration(seconds: 30));

        expect(shell.peerTyping(chat), isTrue);
        shell.dispose();
      });
    });

    test("stops the peer's voice expiry: the recording indicator stays until "
        'a connect, as it always did', () {
      inFakeTime((clock, shell) {
        peerShows(clock, shell, E2eTypingKind.voice);
        expect(shell.peerRecordingVoice(chat), isTrue);

        shell.messaging.onDisconnect();
        clock.elapse(const Duration(seconds: 30));

        expect(shell.peerRecordingVoice(chat), isTrue);
        shell.dispose();
      });
    });
  });

  group('a dispose', () {
    test('leaves no confirmation timer pending: the owed batch of a drain '
        'does not wait on a shell that is gone', () {
      inFakeTime((clock, shell) {
        unawaited(shell.offer(shell.inbound('hello', from: bob)));
        turns(clock);
        final before = clock.nonPeriodicTimerCount;
        shell.readsIdle();
        expect(
          clock.nonPeriodicTimerCount,
          before + 1,
          reason: "the drain's confirmations wait for their moment",
        );

        shell.dispose();

        expect(clock.nonPeriodicTimerCount, before);
      });
    });

    test('leaves no retry timer pending: a message a device of the friend '
        'did not take is not owed to it by a shell that is gone', () {
      inFakeTime(devices: [1, 2], (clock, shell) {
        final before = clock.nonPeriodicTimerCount;
        shell.box.refuse.add(2);
        shell.messaging.sendMessage('one');
        turns(clock);
        expect(
          clock.nonPeriodicTimerCount,
          before + 1,
          reason: 'refused once: the retry waits for its moment',
        );

        shell.dispose();

        expect(clock.nonPeriodicTimerCount, before);
      });
    });
  });

  group('the heartbeat of catch-up', () {
    /// [body] with a sibling this device can write to and one tick behind it;
    /// `beats` is how many heartbeats run.
    void withHeartbeat(
      void Function(FakeAsync clock, MessagingShell shell, int Function() beats)
      body,
    ) => inFakeTime((clock, shell) {
      final before = clock.periodicTimerCount;
      int beats() => clock.periodicTimerCount - before;
      shell
        ..siblingReachable()
        ..refreshDeviceLists();
      turns(clock);
      expect(beats(), 1);
      body(clock, shell, beats);
    });

    test('asks a sibling whose queue came after the device lists were looked '
        'up, with nothing else happening', () {
      inFakeTime((clock, shell) {
        final then = DateTime.now().toUtc().subtract(const Duration(hours: 1));
        unawaited(BoxCatchUp().save(1, (at: then, owed: null)));
        shell.siblingReachable();
        final queues = {...shell.box.siblings};
        shell.box.siblings.clear();
        shell.refreshDeviceLists();
        turns(clock);
        expect(shell.syncFrames(E2eEnvelope.typeSyncRequest), 0);

        shell.box.siblings.addAll(queues);
        clock.elapse(kCatchUpHeartbeat);

        expect(shell.syncFrames(E2eEnvelope.typeSyncRequest), 1);
        shell.dispose();
      });
    });

    test('stops at a sign-out', () {
      withHeartbeat((clock, shell, beats) {
        shell.signOut();

        expect(beats(), 0);
        shell.dispose();
      });
    });

    test('runs on over a same-account reconnect', () {
      withHeartbeat((clock, shell, beats) {
        shell.reconnect();

        expect(beats(), 1);
        shell.dispose();
      });
    });

    test('stops at a dispose', () {
      withHeartbeat((clock, shell, beats) {
        shell.dispose();

        expect(beats(), 0);
      });
    });

    test('never starts for a provider made and disposed at once', () {
      fakeAsync((clock) {
        MessagingShell.madeAndGone();

        expect(clock.pendingTimers, isEmpty);
      });
    });
  });

  test(
    'a dispose ends the failure stream the chat screen listens to',
    () async {
      final shell = await MessagingShell.start();
      var ended = false;
      shell.actionFailures.listen((_) {}, onDone: () => ended = true);
      await shell.settle();
      expect(ended, isFalse);

      shell.dispose();
      await shell.settle();

      expect(ended, isTrue);
    },
  );
}
