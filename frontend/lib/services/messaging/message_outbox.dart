import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../models/message_model.dart';
import '../media_crypto_service.dart';
import 'shell_notice.dart';

/// What a reset of the shell forgets of the outbox ([MessageOutbox.reset]).
/// A dispose runs the [disconnect] arm (the shell's `dispose` calls its
/// `onDisconnect`).
enum OutboxReset {
  /// A fresh connect or a switch of account: the send latch, the key-change
  /// verdicts, the RAM-only waiting rows, the never-goes marks, the wire ids,
  /// the box marks, the kept marks and the held attachment bytes go, and the
  /// 4 s retry is cancelled. A pump running for the same account goes on
  /// (it reads the records).
  freshConnect,

  /// A same-account reconnect: the send latch and the key-change verdicts
  /// go, a wire id only when no box send was handed it, and the 4 s retry is
  /// cancelled.
  reconnect,

  /// The socket dropped (and a dispose): only the 4 s retry is cancelled.
  disconnect,

  /// Sign-out, account deletion and a new device life (`clearAll`):
  /// everything [freshConnect] forgets, the pump's state, the owed timers,
  /// the re-send marks and the sent numbers, and the signed-out account's
  /// kept copies on the device (decision 104). The send counter and the
  /// in-flight set stay.
  signOut,
}

/// Every message this device sends, from its first attempt to the box
/// answer (plan §3 step 2.3, release-3 design §3): the send itself, the
/// attachment upload, the failed row and its Retry, the 4 s automatic
/// retry, the line of waiting messages and its pump, the re-send of
/// unconfirmed rows, the kept copies of sends that did not go out
/// (decision 104) and the rows they stand for.
abstract interface class MessageOutbox {
  /// The shell must notify now: a row this outbox owns changed (plan §2
  /// rule 4).
  ShellNotice get changed;

  /// Sends one message over the box, the only path (decision 15); true when
  /// a peer device's box took it. With no route the row fails, kept on the
  /// device (decision 104).
  Future<bool> send({
    required int recipientId,
    required String content,
    required String tempId,
    int? effectiveExpiresIn,
    int? effectiveReplyToId,
    String messageType = 'TEXT',
    String? mediaUrl,
    int? mediaDuration,
    String? mediaKey,
    String? mediaIv,
    int? mediaWidth,
    int? mediaHeight,
    String? mediaThumbHash,
  });

  /// Sends attachment [tempId] over the box: encrypted once, held, uploaded
  /// once, then its frames (E17a, E17b). [bytes] is the plaintext of a first
  /// send; without it this uploads the held ciphertext again.
  Future<bool> sendMedia({
    required int recipientId,
    required String tempId,
    required String messageType,
    Uint8List? bytes,
    String? recording,
    String content = '',
    int? effectiveExpiresIn,
    int? effectiveReplyToId,
    int? mediaDuration,
    int? mediaWidth,
    int? mediaHeight,
    String? mediaThumbHash,
  });

  /// The row of [tempId] failed (eligible for a Retry): its send latch is
  /// released and the shell notified, whether the row is still shown or not.
  /// [reason] is never shown.
  void fail(String tempId, String reason);

  /// The person tapped Retry on the failed row of [tempId].
  Future<void> retry(String tempId);

  /// Deletes the unsent row [messageId] of the open chat on this device
  /// alone (decision 104): true when it was one, and it is gone.
  bool withdraw(int messageId);

  /// A state change that may open the gate for [friend]: its pump looks
  /// again. [addressChangedDevice]: that device's address was stored again
  /// under the friend's unchanged identity, so the pump also re-sends to it
  /// what it never confirmed.
  void kick(int friend, {int? addressChangedDevice});

  /// A state change that concerns every friend: each friend with something
  /// waiting is kicked.
  void kickAll();

  /// The chat timer to [friend] of account [own] was refused by the closed
  /// gate: the current one goes once the gate opens.
  void oweTimer(int own, int friend);

  /// The friendship with [friend] ended: what waited for it becomes an
  /// ordinary failed row; [conversationIds] adds chats already off the list.
  Future<void> endFriend(int friend, Iterable<int> conversationIds);

  /// A peer device confirmed [wireId] while this device holds it only as a
  /// kept send (F1 of the 0.2.128 baseline): it becomes our sent record at
  /// [status]. [kept] is [conversationId]'s kept sends.
  Future<void> promoteConfirmed(
    int conversationId,
    int own,
    String wireId,
    MessageDeliveryStatus status, {
    required Map<String, Map<String, dynamic>> kept,
  });

  /// The kept sends of [conversationId] (decision 104), as the rows they
  /// were: `sending` while this session's attempt runs, red otherwise.
  Future<List<MessageModel>> unsentRows(int conversationId);

  /// The rows of [unsent] still unsent once the chat's stored records are
  /// read: a send whose sent record is stored ([sentWires]) loses its kept
  /// copy, unless the chat holds its row ([heldTempIds]) or it is running.
  List<MessageModel> settleUnsent(
    List<MessageModel> unsent, {
    required Set<String> sentWires,
    required Set<String> heldTempIds,
  });

  /// Whether the last attempt of [tempId] was refused by the account-anchor
  /// gate (`AccountIdentityMismatch`).
  bool refusedForIdentity(String? tempId);

  /// What [kind] forgets (see [OutboxReset]).
  void reset(OutboxReset kind);

  /// Encrypts an attachment before its upload; replaced in tests.
  MediaCryptoService get mediaCrypto;
  set mediaCrypto(MediaCryptoService crypto);

  /// Records the per-row verdict a refusal by the account-anchor gate writes,
  /// for a screen test that cannot reach that throw (the shell's
  /// `markSendRefusedForIdentityForTest`).
  @visibleForTesting
  void markRefusedForIdentityForTest(String tempId);

  /// The 4 s automatic retry's body, run now (the shell's
  /// `retrySendInPlaceForTest`).
  @visibleForTesting
  void retryInPlaceForTest(String tempId);

  /// Every piece of state the outbox holds, by name: a reset test reads it
  /// (release-3 design §4). Sets and maps come as the keys they hold; the
  /// send counter as its number; the 4 s retry as the tempId it is armed
  /// for (null when none).
  @visibleForTesting
  Map<String, Object?> stateForTest();

  /// One entry in every piece of state [stateForTest] names, for account
  /// [own] and [friend]: [tempId] in every tempId-keyed one, the 4 s retry
  /// armed for it, the send counter at 7. The wire ids hold a second entry,
  /// `'$tempId-unboxed'`, a send that never reached the box: the one a
  /// reconnect forgets while it keeps [tempId]'s.
  @visibleForTesting
  void fillForTest({
    required int own,
    required int friend,
    required String tempId,
  });
}
