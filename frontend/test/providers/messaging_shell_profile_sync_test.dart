import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/box_send_fakes.dart';
import '../support/contact_seed.dart';
import '../support/messaging_shell.dart';
import '../support/profile_photo_fakes.dart';
import '../support/profile_sync_fakes.dart';

/// The profile sync's reset cells as `MessagingProvider` calls them (PR
/// 2.2-3 of the messaging refactor; plan §2 rule 3): a fresh connect and
/// `clearAll` forget which friend devices took the own photo's frame, a
/// reconnect keeps it; the photo and the messages share one pause; the
/// shell's own seals reach a sibling and the friend. Each test is red under a
/// recorded mutant (`scripts/messaging-mutants.mjs`, ids R-Q1 to R-Q4, Q20,
/// Q21).
///
/// Account 1 owes its new photo to friend 2's devices 4 and 5; device 4
/// took the frame, device 5 refused it, so the debt stays and every pass
/// tries again.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MessagingShell shell;
  late CountingPhotos photos;

  /// The photo frames device [device] was handed.
  int photoFramesTo(int device) => shell.box.delivered
      .where((d) => d.$1.peerDeviceId == device && profileRefOf(d.$2) != null)
      .length;

  setUp(() async {
    shell = await MessagingShell.start()
      ..friend(2, chat: 10, devices: [4, 5]);
    shell.encryption.sessions.addAll({(2, 4), (2, 5)});
    final store = await openContactStore([
      contactRecord(2, 'user2', ContactState.friend),
    ], resetPrefs: false);
    photos = await profilePhotosOver(store, shell.box);
    shell.profilePhotos(photos);
    await photos.setOwn(fakeJpeg(1));
    shell.box.refuse.add(5);
    await shell.syncOwnPhoto();
    await shell.settle();
    expect(photoFramesTo(4), 1);
    expect(photoFramesTo(5), 1);
    shell.box.delivered.clear();
  });

  tearDown(() => shell.dispose());

  test('a reconnect keeps what a friend device took: only the device still '
      'owed is sent the photo', () async {
    shell.reconnect();
    await shell.syncOwnPhoto();
    await shell.settle();

    expect(photoFramesTo(4), 0);
    expect(photoFramesTo(5), 1);
  });

  test(
    'a fresh connect forgets it: the device is sent the photo again',
    () async {
      shell.messaging
        ..onConnect(false)
        ..setCurrentUserId(1);
      await shell.syncOwnPhoto();
      await shell.settle();

      expect(photoFramesTo(4), 1);
    },
  );

  test('clearAll forgets it too', () async {
    shell.messaging.clearAll();
    shell
      ..reconnect()
      ..refreshDeviceLists();
    await shell.syncOwnPhoto();
    await shell.settle();

    expect(photoFramesTo(4), 1);
  });

  test('a friend device a message found full gets no photo frame: the '
      'photo and the messages share one pause', () async {
    shell.box
      ..refuse.remove(5)
      ..full.add(5);
    await shell.openChat(10);
    shell.messaging.sendMessage('hi');
    await shell.settle();
    expect(
      shell.box.delivered.where((d) => d.$1.peerDeviceId == 5),
      isNotEmpty,
      reason: 'the message reached the full queue',
    );
    shell.box.delivered.clear();

    await shell.syncOwnPhoto();
    await shell.settle();

    expect(photoFramesTo(5), 0);
  });

  test("the shell's own seals: our sibling and the friend's devices still "
      'owed get the photo, and the debt clears', () async {
    shell.box.siblings[3] = const ContactOutbound(
      peerDeviceId: 3,
      sid: 'sid-1-3',
      sealPub: 'seal-1-3',
      idk: null,
    );
    shell.encryption
      ..lists[1] = enrolledList([1, 3])
      ..sessions.add((1, 3))
      ..setOwnDeviceId(1);
    shell.box.refuse.clear();

    await shell.syncOwnPhoto();
    await shell.settle();

    expect(photoFramesTo(3), 1);
    expect(photoFramesTo(5), 1);
    expect(photos.ownPending, isFalse);
  });
}
