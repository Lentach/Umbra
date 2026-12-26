import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// `kickSendPumps` is an extension method (static dispatch), so the app's
/// wiring of the box's two start-up kicks cannot be observed through a fake.
/// The wiring is therefore pinned at its source: the end of the labelling
/// (`onAddressesLabelled`) must kick the send pump exactly as the judged
/// journal does (review P2-1: a row refused `unlabelled` would otherwise wait
/// for an unrelated kick).
void main() {
  String read(String path) =>
      File(path).readAsStringSync().replaceAll('\r\n', '\n');
  final app = read('lib/providers/connection_provider.dart');
  final wiring = read('lib/providers/messaging_box_wiring.dart');
  final source = '$app$wiring';

  // A test over a real session takes its wires from there too: one the app
  // added beside it would be missing in every such test, and nobody would see.
  test('what the messaging side is asked and told is wired in one place', () {
    // Every callback a session has, against every assignment of the app.
    final session = [
      read('lib/services/box/box_session.dart'),
      read('lib/services/box/box_session_wiring.dart'),
    ].join();
    final wires = {
      for (final m in RegExp(
        r'Function\([^)]*\)\?\s+(\w+);|\bset (\w+)\(',
      ).allMatches(session))
        m[1] ?? m[2]!,
    };
    expect(wires, containsAll(['consumer', 'onCaughtUp', 'encryptForFriend']));
    final provider = [
      app,
      for (final part in Directory('lib/providers/connection').listSync())
        read(part.path),
    ].join();
    final assigned = {
      for (final m in RegExp(r'\.(\w+)\s*=[^=>]').allMatches(provider)) m[1]!,
    };
    expect(
      wires.intersection(assigned),
      // They need the encryption, the friends and the chats.
      {'friendAnswered', 'onFirstContactsChanged'},
    );
    expect('wireMessagingToBox('.allMatches(app), hasLength(1));
  });

  test('the end of the labelling kicks the send pump in the app wiring', () {
    expect(
      RegExp(r'\.\.onAddressesLabelled\s*=\s*messaging\.kickSendPumps')
          .allMatches(source),
      hasLength(1),
    );
  });

  test('the judged journal kicks it too (the sibling kick)', () {
    expect(
      RegExp(r'\.\.onJournalJudged\s*=\s*messaging\.kickSendPumps')
          .allMatches(source),
      hasLength(1),
    );
  });

  // A wake-up that came before the inbox was read is made good by this one
  // alone (#479): without it the message waits for an unrelated kick.
  test('the inbox read lets the line go', () {
    expect(
      RegExp(r'\.\.onCaughtUp\s*=\s*messaging\.onBoxCaughtUp')
          .allMatches(source),
      hasLength(1),
    );
  });

  // Review 4: with no check wired, `sessionUsable ?? true` counts every
  // session as usable and the one-shot's no-fetch promise is silently gone.
  test('the app wires the held friend list for the quiet handoff', () {
    expect(
      RegExp(r'\.\.cachedFriendLiveDevices\s*=\s*messaging\.cachedFriendLiveDevices')
          .allMatches(source),
      hasLength(1),
    );
  });

  test('the app wires the session-usable check for the quiet handoff', () {
    expect(
      RegExp(r'\.\.friendSessionUsable\s*=\s*messaging\.friendSessionUsable')
          .allMatches(source),
      hasLength(1),
    );
  });

  // Owner reversal 2026-11-27: the red key-change bar never closes the
  // friend write gate and has no pump hook; only the calm hold closes it.
  test('the app wiring gives the friend write gate no red-bar clause', () {
    expect(source, isNot(contains('redHeld')));
    expect(source, isNot(contains('redBarShows')));
  });

  test('the app wiring has no red-bar-ended pump kick', () {
    expect(source, isNot(contains('onRedHoldEnded')));
  });
}
