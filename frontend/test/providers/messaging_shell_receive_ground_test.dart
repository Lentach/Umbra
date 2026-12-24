import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/services/backup/history_backup_service.dart';
import 'package:fireplace/services/box/box_catch_up.dart';
import 'package:fireplace/services/box/box_media_frame.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/device_list/device_list_cache.dart';
import 'package:fireplace/services/encryption/prekey_identity.dart';
import 'package:fireplace/services/media_crypto_service.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:fireplace/services/plaintext_record_codec.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/contact_seed.dart';
import '../support/messaging_shell.dart';

/// Seals nothing: the body as it is, and an empty tag.
class _OpenBlobs extends MediaCryptoService {
  @override
  Future<EncryptedMedia> encryptFilled(Uint8List filled) async =>
      EncryptedMedia(
        ciphertext: Uint8List(filled.length + 16)..setAll(0, filled),
        keyBase64: base64Encode(Uint8List(32)),
        ivBase64: base64Encode(Uint8List(12)),
      );

  @override
  Future<Uint8List> decrypt(
    Uint8List ciphertext,
    String keyB64,
    String ivB64,
  ) async => ciphertext.sublist(0, ciphertext.length - 16);
}

/// Shell safety tests added by PR 2.4-3 of the messaging refactor: what the
/// modules under the reader (the alerts, the held frames, the read chains)
/// cannot show by themselves, because the shell asks them, resets them or draws
/// what they changed. Seen only through the provider's fixed entry points
/// (`test/support/messaging_shell.dart`).
///
/// Same rule as the 2.0 shell tests: this file stays byte-identical while
/// `MessagingProvider` is taken apart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const chat = 10;

  late MessagingShell shell;

  setUp(() async {
    shell = await MessagingShell.start(user: 7)
      ..friend(bob, chat: chat)
      ..linkSibling();
    await shell.openChat(chat);
  });

  tearDown(() => shell.dispose());

  test('our own ping plays its effect', () async {
    shell.messaging.sendPing(bob);

    expect(shell.pingShown, isTrue);
    await shell.settle();
  });

  group('a fresh connect', () {
    test('leaves a ping still playing', () async {
      shell.messaging.sendPing(bob);

      shell.messaging.onConnect(false);

      expect(shell.pingShown, isTrue);
      await shell.settle();
    });

    test("leaves a friend's next message waiting for the read still "
        'running', () async {
      final first = shell.inbound('first', from: bob);
      final running = Completer<void>();
      shell.encryption.decryptHold[first.localId] = running;
      unawaited(shell.offer(first));
      await shell.settle();

      shell.messaging.onConnect(false);
      final next = shell.offer(shell.inbound('next', from: bob));
      await shell.settle();
      expect(shell.encryption.decryptStarted, [first.localId]);

      running.complete();
      await next;
      expect(shell.encryption.decryptStarted, hasLength(2));
    });
  });

  group('catch-up between our own devices', () {
    setUp(() => shell.siblingReachable());

    group('after an hour away asks a sibling', () {
      setUp(() async {
        final then = DateTime.now().toUtc().subtract(const Duration(hours: 1));
        await BoxCatchUp().save(7, (at: then, owed: null));
      });

      test('when the device lists are looked up', () async {
        shell.refreshDeviceLists();
        await shell.settle();

        expect(shell.syncFrames(E2eEnvelope.typeSyncRequest), 1);
      });

      test('when this device gets on the box', () async {
        shell.boxReady();
        await shell.settle();

        expect(shell.syncFrames(E2eEnvelope.typeSyncRequest), 1);
      });
    });

    test('plays no sound for what a sibling hands over, though its chat is on '
        'screen', () async {
      final crypto = _OpenBlobs();
      shell.catchUpCrypto(crypto);
      final sentAt = DateTime.now().toUtc().subtract(const Duration(hours: 1));
      final sealed = await BoxCatchUp(crypto: crypto).seal(
        encodeCatchUpPayload(7, {
          '${HistoryBackupService.recordPrefix(7)}${kFirstLocalMessageId + 1}':
              jsonEncode({
                'content': 'missed',
                'senderId': bob,
                PlaintextRecordCodec.conversationIdKey: chat,
                PlaintextRecordCodec.createdAtKey:
                    sentAt.millisecondsSinceEpoch,
                PlaintextRecordCodec.wireIdKey: 'wire-missed',
                PlaintextRecordCodec.wireSenderKey: bob,
              }),
        }),
      );
      final media = boxB64(Uint8List(kBoxMediaIdBytes)..[0] = 1);
      shell.box.media[media] = frameMediaToRung(sealed.ciphertext);
      final store = await openContactStore([], selfId: 7, resetPrefs: false);
      shell.conversations.contactStore = store;

      await shell.offer(
        shell.inboundOf(
          BoxCatchUpEnvelope.response(
            media: media,
            key: sealed.keyBase64,
            iv: sealed.ivBase64,
            since: sentAt,
            count: 1,
          ),
          from: 7,
        ),
      );
      await shell.settle();

      expect([for (final m in shell.messaging.messages) m.content], ['missed']);
      expect(shell.soundsAsked, 0);
    });
  });

  group("a frame of Bob's new install that waits for the person's tap", () {
    late BoxInboxEntry frame;

    /// How many times the UI was told to draw, and Bob's line at the first.
    final drawn = <CalmHoldState?>[];

    setUp(() async {
      // Bob has one device by construction, and it minted a new key.
      shell.encryption
        ..lists[bob] = const VerifiedDeviceList.notEnrolled()
        ..mayWaitCalmly = true
        ..frameIdentity = FriendFrameIdentity.foreign
        ..frameFromNewIdentity = true;
      frame = shell.inboundHandoff(from: bob);
      drawn.clear();
      void draw() => drawn.add(shell.calmLine(bob));
      shell.messaging.addListener(draw);
      expect(await shell.offer(frame), isFalse, reason: 'held');
      shell.messaging.removeListener(draw);
    });

    test('has its line drawn', () {
      expect(drawn, [CalmHoldState.waiting]);
    });

    test('loses its line once that key is accepted another way, though it is '
        'still the first of a new install', () async {
      shell.encryption.frameIdentity = FriendFrameIdentity.matches;

      await shell.offer(frame);

      expect(shell.calmLine(bob), isNull);
    });
  });
}
