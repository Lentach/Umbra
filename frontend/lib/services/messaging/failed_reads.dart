import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/message_labels.dart';
import '../../models/message_model.dart';
import '../../utils/decryption_failure_policy.dart';
import '../../utils/e2e_persistent_diag.dart';
import 'arrived_messages.dart';
import 'box_link_slot.dart';
import 'device_lists.dart';
import 'flow_log.dart';
import 'signal_port.dart';

/// What a box frame that could not be decrypted means: finished or offered
/// again, and who is asked to re-key, once.
final class FailedReads {
  /// [emit] is called at the time of each request, never kept by value: the
  /// first failure may come before the shell is handed its socket.
  FailedReads({
    required SignalPort signal,
    required DeviceLists lists,
    required BoxLinkSource box,
    required ArrivedMessages arrived,
    required void Function(String event, dynamic data) emit,
  }) : _signal = signal,
       _lists = lists,
       _box = box,
       _arrived = arrived,
       _emit = emit;

  final SignalPort _signal;
  final DeviceLists _lists;
  final BoxLinkSource _box;
  final ArrivedMessages _arrived;
  final void Function(String event, dynamic data) _emit;

  /// Peers already told to re-key after our identity reset (once per session).
  final Set<int> _toldOfReset = {};

  /// Peers we already sent `requestSessionRebuild` to. Cleared per peer when a
  /// decrypt from them succeeds; cleared wholesale on fresh connect/logout.
  /// Without this, every failed read re-asked the peer to re-key (the
  /// SESSION_RESET loop), forcing rebuild churn on every send.
  final Set<int> _asked = {};

  bool _isDuplicate(Object e) =>
      e.toString().contains('DuplicateMessageException');

  // Bad Mac = message encrypted for a different/old session key.
  // Session itself is valid — treat as terminal like DuplicateMessageException.
  bool _isBadMac(Object e) => e.toString().contains('Bad Mac');

  bool _isNoSession(Object e) => e.toString().contains('NoSessionException');

  /// Classify a raw decrypt exception (string-matched). Precedence:
  /// duplicate → badMac → noSession → unknown. Identity-reset is orthogonal and
  /// applied by [decideDecryptionFailure], not here.
  DecryptionFailureKind classify(Object e) {
    if (_isDuplicate(e)) return DecryptionFailureKind.duplicate;
    if (_isBadMac(e)) return DecryptionFailureKind.badMac;
    if (_isNoSession(e)) return DecryptionFailureKind.noSession;
    return DecryptionFailureKind.unknown;
  }

  /// The server path's failure policy ([decideDecryptionFailure]) applied to
  /// a box delivery: the peer is asked to re-key when the policy says so,
  /// and a message that will never decrypt shows as `[Decryption failed]`
  /// (in RAM — the journal entry is finished with, so it is not re-read).
  /// No session yet also asks the peer to re-key: a box whisper message has
  /// no server history to wait for, so only the peer's next PreKey message
  /// can heal the session. Anything that may heal is offered again.
  bool ofFriend(MessageModel msg, Object e) {
    final kind = classify(e);
    final decision = decideDecryptionFailure(
      kind,
      hadIdentityReset: _signal.hadIdentityReset,
      isHistory: false,
    );
    _log(decision.rule, msg, e);
    e2eFlowLog('BOX_DECRYPT_FAILED', {
      'msgId': msg.id,
      'senderId': msg.senderId,
      'rule': decision.rule.name,
    });
    // A friend made over the box has no server to carry a re-key request
    // (decision 52): this device re-keys that device itself, over the box —
    // once per box session; the device's own refusal of our fresh session
    // re-keys us back, and the pair converges (decision 49).
    final friendLink = _box.friends;
    if (friendLink != null &&
        _lists.isBoxOnly(msg.senderId) &&
        (decision.rule == DecryptionFailureRule.noSession ||
            decision.rule == DecryptionFailureRule.badMac)) {
      unawaited(friendLink.rekeyFriend(msg.senderId, msg.originDeviceId ?? 1));
    }
    _askToRekey(decision, msg.senderId);
    if (decision.rule == DecryptionFailureRule.noSession) {
      _requestRebuild(msg.senderId, trigger: 'boxNoSession');
    }
    if (decision.retryAction != DecryptionRetryAction.none) return false;
    // A duplicate is a ciphertext this device already read another way.
    if (decision.rule != DecryptionFailureRule.duplicate) {
      _arrived.show(msg.copyWith(content: kDecryptionFailedLabel));
    }
    return true;
  }

  /// The box failure policy ([decideDecryptionFailure]) for a sibling: what
  /// may heal is offered again, the rest is finished. No re-key REQUEST:
  /// `requestSessionRebuild` names an ACCOUNT and its receivers mark their
  /// device-1 session for a rebuild — for the own account that is every
  /// sibling's session with device 1, not the pair that failed; the reader
  /// re-keys that sibling itself (`BoxSiblingLink.rekeySibling`).
  DecryptionFailureDecision ofSibling(MessageModel msg, Object e) {
    final decision = decideDecryptionFailure(
      classify(e),
      hadIdentityReset: _signal.hadIdentityReset,
      isHistory: false,
    );
    _log(decision.rule, msg, e);
    e2eFlowLog('BOX_SIBLING_DECRYPT_FAILED', {
      'msgId': msg.id,
      'device': msg.originDeviceId,
      'rule': decision.rule.name,
    });
    return decision;
  }

  /// A frame of friend [sender] was read: a later failure asks them again.
  void readWorked(int sender) => _asked.remove(sender);

  /// A fresh connect or a sign-out: who was asked is forgotten. A reconnect
  /// keeps both: every request forces the peer to re-key on its next send.
  void reset() {
    _toldOfReset.clear();
    _asked.clear();
  }

  /// Emit the same diagnostic the original if-chain did, per fired rule.
  void _log(DecryptionFailureRule rule, MessageModel msg, Object e) {
    switch (rule) {
      case DecryptionFailureRule.duplicate:
        // Ratchet already consumed this key (live-decrypted earlier); session valid.
        e2eFlowLog('DECRYPT_DUPLICATE', {'msgId': msg.id});
        break;
      case DecryptionFailureRule.badMac:
        // MAC mismatch: encrypted for a different/old session key; session valid.
        e2eFlowLog('DECRYPT_BAD_MAC', {'msgId': msg.id});
        break;
      case DecryptionFailureRule.identityReset:
        // Identity regenerated (reinstall / storage loss) — old messages unrecoverable.
        e2eFlowLog('DECRYPT_IDENTITY_RESET', {'msgId': msg.id});
        break;
      case DecryptionFailureRule.noSession:
        e2eFlowLog('DECRYPT_SKIP', {'msgId': msg.id, 'reason': e.toString()});
        break;
      case DecryptionFailureRule.unknown:
        debugPrint('[E2E] Decrypt failed for msg ${msg.id}: $e');
        e2eFlowLog('DECRYPT_FAIL', {'msgId': msg.id, 'error': e.toString()});
        break;
    }
  }

  void _requestRebuild(int peerId, {required String trigger}) {
    // A friendship made over the box (owner decision 52): the server does
    // not know the pair, and `requestSessionRebuild` would name it.
    if (_lists.isBoxOnly(peerId)) {
      e2eFlowLog('SESSION_RESET_SKIPPED', {
        'peerId': peerId,
        'trigger': trigger,
        'reason': 'boxOnly',
      });
      return;
    }
    // Once per peer until a decrypt from them succeeds: every emit forces the
    // peer to re-key on their next send (OTP burn; on pre-fix clients a
    // lossful local delete), so the old per-pass dedupe re-spammed it on
    // every reconnect/history pass — the SESSION_RESET{historyRetry} loop.
    if (!_asked.add(peerId)) {
      e2eFlowLog('SESSION_RESET_SKIPPED', {
        'peerId': peerId,
        'trigger': trigger,
        'reason': 'alreadyRequested',
      });
      return;
    }
    // NOTE: deliberately NO markSessionRebuild here. This request asks the
    // PEER to re-key; our own outbound session stays untouched — it either
    // still works, or the peer sends US sessionRebuildNeeded (the one
    // legitimate setter of the force-rebuild flag). The old mark made our
    // next send rebuild a perfectly valid session, and with the pre-fix
    // delete-on-rebuild that destroyed the archived ratchet states the
    // peer's in-flight messages needed (msg 8489 Bad-MAC class).
    _emit('requestSessionRebuild', {'recipientId': peerId});
    E2ePersistentDiag.record('SESSION_RESET', {
      'peerId': peerId,
      'trigger': trigger,
    });
  }

  /// The peer side of a [DecryptionFailureDecision]: asks [senderId] to re-key
  /// on its next send when the decision says so.
  void _askToRekey(DecryptionFailureDecision decision, int senderId) {
    if (!decision.notifyPeerRebuild) return;
    if (decision.rule == DecryptionFailureRule.identityReset) {
      if (!_lists.isBoxOnly(senderId) && _toldOfReset.add(senderId)) {
        // Identity reset: tell the peer to re-key on their next send. No
        // local state is touched (there is none to protect — the old
        // identity is gone); without this the peer keeps sending
        // undecryptable messages until we happen to reply.
        _emit('requestSessionRebuild', {'recipientId': senderId});
        e2eFlowLog('IDENTITY_RESET_REBUILD_REQUESTED', {'peerId': senderId});
      }
    } else if (decision.rule == DecryptionFailureRule.badMac) {
      // The failed row is unrecoverable, but a Bad MAC on a fresh type-2
      // message is evidence the peer is encrypting from a stale sender
      // ratchet. Ask them to build over their session on the next send.
      _requestRebuild(senderId, trigger: 'badMac');
    }
  }
}
