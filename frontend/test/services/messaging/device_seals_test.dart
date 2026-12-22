import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/box/box_friend_gate.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/messaging/device_seals.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/box_links.dart';
import '../../support/box_send_fakes.dart';
import '../../support/device_module_fakes.dart';

/// The seals that may build a session (PR 2.4-1 of the messaging refactor,
/// release-4 design §3): a queue handoff, its ack, a sibling's copy, the
/// frames of first contact. Each test is red under a recorded mutant
/// (`scripts/messaging-mutants.mjs`, ids DS01 to DS14).
///
/// This device is device 1 of account 1, with a live sibling, device 3.
/// Bob (2), a friend, has the live devices 4 and 5; both accounts revoked a
/// device 6.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const own = 1;
  const sibling = 3;
  const bob = 2;
  const revoked = 6;

  late DeviceEncryption encryption;
  late DeviceBox box;
  late DeviceFriendLink link;
  late DeviceSeals seals;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final service = EncryptionService();
    await service.initialize(
      own,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    encryption = DeviceEncryption(service)
      ..lists[own] = deviceList(3, [1, sibling], revoked: [revoked])
      ..lists[bob] = deviceList(3, [4, 5], revoked: [revoked]);
    box = DeviceBox();
    link = DeviceFriendLink();
    final shell = MessagingProvider()
      ..setEncryptionProvider(encryption)
      ..setConversationsProvider(ConversationsProvider()..setCurrentUserId(own))
      ..setCurrentUserId(own)
      ..boxLinks.wire(outbox: box, friends: link);
    addTearDown(shell.dispose);
    seals = shell.deviceSealsForTest;
  });

  FriendPermit permit() => FriendPermit.ungated(bob);

  test('a frame for a friend needs a permit taken by the caller: without one '
      'nothing is sealed', () async {
    expect(await seals.friend(bob, 4, '{}'), isNull);
    expect(encryption.encryptCalls, isEmpty);

    expect(await seals.friend(bob, 4, '{}', permit: permit()), isNotNull);
  });

  test('a device its verified list does not name live is given no frame, and '
      'neither is this device', () async {
    expect(await seals.friend(bob, revoked, '{}', permit: permit()), isNull);
    expect(await seals.own(revoked, '{}'), isNull);
    expect(await seals.own(1, '{}'), isNull);
    expect(encryption.encryptCalls, isEmpty);

    expect(await seals.own(sibling, '{}'), isNotNull);
  });

  test('a closed gate seals nothing, so no ratchet moves; an open one is '
      'asked for that device, and only the account-delete goodbye is exempt '
      'from the journal clause', () async {
    box.gateClosed = true;
    final closed = await seals.friendAt(bob, 4, boxAddress(4), '{}');
    expect(closed.frame, isNull);
    expect(closed.permit, isNull);
    expect(encryption.encryptCalls, isEmpty);

    box.gateClosed = false;
    final open = await seals.friendAt(bob, 4, boxAddress(4), '{}');
    expect(open.frame, isNotNull);
    expect(open.permit, isNotNull);
    await seals.friendAt(
      bob,
      5,
      boxAddress(5),
      '{}',
      exemptJournal: true,
    );
    expect(box.permits.skip(1).map((p) => p.$2), [
      [4],
      [5],
    ]);
    expect(box.permits.map((p) => p.$3), [false, false, true]);
  });

  test('a frame is sealed only on a session of the identity its permit was '
      'taken for', () async {
    encryption
      ..sessions.addAll({(bob, 4), (bob, 5)})
      ..sessionIdentities.addAll({(bob, 4): 'pinned', (bob, 5): 'other'});

    Future<Object?> at(int device) => seals.friend(
      bob,
      device,
      '{}',
      permit: FriendPermit.forTest(bob, identity: 'pinned'),
    );
    expect(await at(4), isNotNull);
    expect(await at(5), isNull);
  });

  test('a re-key rebuilds the session first, though one is held', () async {
    encryption.sessions.addAll({(bob, 4), (own, sibling)});

    await seals.friend(bob, 4, '{}', permit: permit());
    await seals.own(sibling, '{}');
    expect(encryption.bundleFetches, isEmpty);

    await seals.friend(bob, 4, '{}', fresh: true, permit: permit());
    await seals.own(sibling, '{}', fresh: true);
    expect(encryption.bundleFetches, [(bob, 4), (own, sibling)]);
  });

  test('a session this device started, new or by a re-key, is noted, so the '
      "friend device's own first message may replace it; one that was held is "
      'not', () async {
    encryption.sessions.add((bob, 4));

    await seals.friend(bob, 4, '{}', permit: permit());
    expect(link.started, isEmpty);

    await seals.friend(bob, 5, '{}', permit: permit());
    await seals.friend(bob, 4, '{}', fresh: true, permit: permit());
    expect(link.started, [(bob, 5), (bob, 4)]);
  });

  test('a seal that fails, or a layer that is not ready, gives no frame and '
      'throws nothing: the handoff is tried again', () async {
    encryption.encryptError = StateError('no session');
    expect(await seals.friend(bob, 4, '{}', permit: permit()), isNull);
    expect(await seals.own(sibling, '{}'), isNull);

    encryption
      ..encryptError = null
      ..ready = false;
    expect(await seals.friend(bob, 4, '{}', permit: permit()), isNull);
    expect(await seals.own(sibling, '{}'), isNull);
  });
}
