import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:fireplace/services/backup/history_backup_service.dart';
import 'package:fireplace/services/box/box_catch_up.dart';
import 'package:fireplace/services/box/box_media_frame.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/media_crypto_service.dart';
import 'package:fireplace/services/plaintext_record_codec.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/contact_seed.dart';
import '../support/messaging_shell.dart';
import '../support/stamp_aside.dart';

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

/// Shell safety tests added by PR 2.5-1 of the messaging refactor: what
/// catch-up between our own devices (`SiblingCatchUp`) cannot show by itself,
/// because the shell starts its tick, resets it and plays the sounds. Each
/// test fails when its one call is deleted or changed (mutants `CU43`-`CU46`,
/// `CU52`, `CU66`, `RC19`, `RC26`, `SM10`). Seen only through the provider's
/// fixed entry points (`test/support/messaging_shell.dart`).
///
/// Same rule as the 2.0 shell tests: this file stays byte-identical while
/// `MessagingProvider` is taken apart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const chat = 10;

  group('catch-up between our own devices', () {
    late MessagingShell shell;

    setUp(() async {
      shell = await MessagingShell.start(user: 7)
        ..friend(bob, chat: chat)
        ..linkSibling();
      await shell.openChat(chat);
      shell.siblingReachable();
    });

    tearDown(() => shell.dispose());

    group('after an hour away asks a sibling', () {
      setUp(() async {
        final then = DateTime.now().toUtc().subtract(const Duration(hours: 1));
        await BoxCatchUp().save(shell.stamps, 7, (at: then, owed: null));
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

    test('after an hour away asks a sibling from the stamp in the store the '
        'encryption layer opens', () async {
      final rows = StampAside(await shell.stamps());
      shell.encryption.store.debugSetContentKv(rows);
      final then = DateTime.now().toUtc().subtract(const Duration(hours: 1));
      await BoxCatchUp().save(shell.stamps, 7, (at: then, owed: null));

      shell.refreshDeviceLists();
      await shell.settle();

      expect(shell.syncFrames(E2eEnvelope.typeSyncRequest), 1);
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

  group('the heartbeat of catch-up', () {
    /// [body] with a signed-in shell, Bob a friend and his chat open, all built
    /// in fake time (a future made in the real zone never completes inside
    /// `fakeAsync`). [body] ends the shell itself.
    void inFakeTime(
      void Function(FakeAsync clock, MessagingShell shell) body,
    ) => fakeAsync((clock) {
      MessagingShell? built;
      unawaited(
        MessagingShell.start().then((shell) async {
          shell
            ..receiptsAndTyping(on: true)
            ..friend(bob, chat: chat);
          await shell.openChat(chat);
          built = shell;
        }),
      );
      clock.elapse(const Duration(seconds: 1));
      body(clock, built!);
    });

    void turns(FakeAsync clock) =>
        clock.elapse(const Duration(milliseconds: 10));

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
        unawaited(BoxCatchUp().save(shell.stamps, 1, (at: then, owed: null)));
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
}
