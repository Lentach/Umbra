import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart'
    show debugPrint, kIsWeb, visibleForTesting;

import '../../models/message_model.dart';
import '../../providers/conversation_helpers.dart' as conv_helpers;
import '../../utils/anti_quantum_note_link.dart';
import '../../utils/e2e_envelope.dart';
import '../../utils/e2e_persistent_diag.dart';
import '../../utils/file_utils_stub.dart'
    if (dart.library.io) '../../utils/file_utils_io.dart'
    as file_utils;
import '../../utils/message_expiry.dart';
import '../../utils/message_ids.dart';
import '../../utils/reply_preview_helper.dart';
import '../api_service.dart';
import '../box/box_envelope.dart';
import '../box/box_media_fetcher.dart';
import '../box/box_media_frame.dart';
import '../box/box_media_url.dart';
import '../box/box_outbox.dart';
import '../box/box_wire.dart';
import '../contacts/contact_record.dart';
import '../encryption/session_cross_context_lock.dart';
import '../encryption_service.dart';
import '../link_preview_service.dart';
import '../link_preview_thumb.dart';
import '../media_crypto_service.dart';
import '../plaintext_record_codec.dart';
import 'account_scope.dart';
import 'box_link_slot.dart';
import 'chat_directory.dart';
import 'flow_log.dart';
import 'frame_sender.dart';
import 'kept_sends.dart';
import 'message_type_wire.dart';
import 'owed_frames.dart';
import 'shell_notice.dart';
import 'signal_port.dart';
import 'signal_sender.dart';
import 'stored_records.dart';
import 'timeline.dart';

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
  /// alone (decision 104): true when it was one, and it is gone ([withdrawn]).
  /// One being sent does not go any more while none of its frames is out; after
  /// that the friend may get it, and nothing of it comes back here.
  bool withdraw(int messageId);

  /// Our message [wire] of [conversationId] was deleted for everyone on another
  /// device: what has not gone out of it here, or is not filed as sent yet, is
  /// gone as with [withdraw].
  Future<void> withdrawWire(int conversationId, WireKey wire);

  /// Told of every own message that is gone here before it went out, in the step
  /// that takes it, whoever asked for it.
  abstract void Function(Withdrawn gone)? withdrawn;

  /// Whether the own message [tempId], unsent when it was looked at, was deleted
  /// since, before it went out or after: its row has another id each time its
  /// chat is opened, and once it is sent.
  bool isGone(String? tempId);

  /// The wire id the message of [tempId] goes under, for a reply to one that has
  /// not gone out.
  String wireIdFor(String tempId);

  /// A peer device confirmed [wireId] while our try for it still runs, or while
  /// an earlier confirmation of it is being filed: held, and offered again at
  /// its end ([confirmedAgain]). False when nothing of it runs.
  bool confirmedWhileRunning(
    int conversationId,
    int own,
    String wireId,
    MessageDeliveryStatus status, {
    Set<int> by = const {},
  });

  /// A state change that may open the gate for [friend]: its pump looks
  /// again. [addressChangedDevice]: that device's address was stored again
  /// under the friend's unchanged identity, so the pump also re-sends to it
  /// what it never confirmed.
  void kick(int friend, {int? addressChangedDevice});

  /// A state change that concerns every friend: each friend with something
  /// waiting is kicked.
  void kickAll();

  /// What the box held for this device is read, on the connection that is up:
  /// a kick that came before that is made good now, and nobody else is kicked.
  void caughtUp();

  /// Our chat with [peer] got the timer [seconds] (null = off) at [at]: the
  /// friend's devices and our own are told. A device whose gate is closed is
  /// owed the timer as it stands once that opens.
  Future<void> sendTimer(int peer, int? seconds, DateTime at);

  /// The chat timer to [friend] of account [own] was refused by the closed
  /// gate: the current one goes once the gate opens.
  @visibleForTesting
  void oweTimer(int own, int friend);

  /// The friendship with [friend] ended: what waited for it becomes an
  /// ordinary failed row; [conversationIds] adds chats already off the list.
  Future<void> endFriend(int friend, Iterable<int> conversationIds);

  /// The shell added the row of attachment send [tempId] in
  /// [conversationId] and starts its own work (reading the bytes, a GIF
  /// download) before [sendMedia]: from now until [sendEnded] the send is
  /// running, so a purge of the chat finds it ([dropKeptOfChats]). It belongs
  /// to the account signed in now: once that one has signed out, [sendMedia]
  /// sends nothing.
  void sendStarted(String tempId, int conversationId);

  /// The shell's attachment send [tempId] ended (see [sendStarted]).
  void sendEnded(String tempId);

  /// Whether something runs or waits that a restart would cut or lose: a send
  /// from its start (reading the file included) to its end, an attachment
  /// that only this process holds, or work under [holding].
  bool get busy;

  /// Runs [work] and counts it for [busy] to its end: an edit, a delete for
  /// everyone, a reaction or a pin of ours until its row is settled in the
  /// store, or the reading of an arrived message.
  Future<T> holding<T>(Future<T> Function() work);

  /// The chats [conversationIds] were purged from this device (clear chat,
  /// unfriend, block, goodbye): the sends kept for them (decision 104) go,
  /// waiting ones included, and so does everything this outbox holds for
  /// those rows. A chat made again later (a box chat's id is fixed per
  /// peer) must not open on a message the person discarded, and a pump
  /// that read such a row before this ran must not send it.
  Future<void> dropKeptOfChats(Set<int> conversationIds);

  /// [dropKeptOfChats] for every chat: all local messages were destroyed.
  Future<void> dropAllKept();

  /// The message [wire] of [conversationId] was deleted: a reply to it that has
  /// not gone out yet goes without its words.
  void quoteGone(int conversationId, WireKey wire);

  /// The unsent row of [tempId] becomes `update(row)` in every chat that shows
  /// it and in what is held here of it (the size of a photo just read).
  void changeRow(String tempId, MessageModel Function(MessageModel) update);

  /// Whether [tempId] waits in this process alone: an attachment that is not on
  /// the box yet. It goes only while the app stays open.
  bool waitsInMemory(String? tempId);

  /// Takes a confirmation that came while its message was being sent, once that
  /// try has ended.
  abstract ConfirmedAgain? confirmedAgain;

  /// A peer device confirmed [wireId] while this device holds it only as a
  /// kept send (F1 of the 0.2.128 baseline): it becomes our sent record at
  /// [status]. [kept] is [conversationId]'s kept sends, [by] the devices of the
  /// friend that confirmed.
  Future<void> promoteConfirmed(
    int conversationId,
    int own,
    String wireId,
    MessageDeliveryStatus status, {
    required Map<String, Map<String, dynamic>> kept,
    Set<int> by = const {},
  });

  /// The kept sends of [conversationId] (decision 104), as the rows they
  /// were: `sending` while this session's attempt runs, red otherwise. With
  /// them the ones only this process holds.
  Future<List<MessageModel>> unsentRows(int conversationId);

  /// The rows of [unsent] still unsent once the chat's stored records are
  /// read: a send whose sent record is stored ([sentWires]) loses its kept
  /// copy, and its unsent row if the chat holds one ([heldTempIds]), unless it
  /// is running.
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

/// At most this many rows go again per address change: the NEWEST that
/// qualify, still sent oldest first. Well under the box's per-device queue
/// cap (128): a re-send must never fill the queue of a device that is not
/// reading yet, or the next real message to it is refused (E93a).
const int kBoxResendCap = 64;

/// How long a waiting message lets another tab of the app go on sending to the
/// same friend (#479): longer than a send takes at most, whose answer is given
/// up on after 15 s. A tab that never lets go is passed then; what goes twice
/// for it, the friend's device drops by its wire id.
const Duration kSendTurnWait = Duration(seconds: 30);

/// `FriendshipNews.sendTimer`, as the outbox is handed it.
typedef ChatTimerSend =
    Future<void> Function(
      int peer,
      int? seconds,
      DateTime at, {
      required void Function() refused,
    });

/// One message waiting to be sent: its record (null for an attachment whose
/// bytes live only in RAM) and its place in the friend's order.
typedef _Waiter = ({
  String tempId,
  int conversationId,
  int order,
  Map<String, dynamic>? record,
});

/// How one waiting message's attempt ended.
enum _WaiterResult {
  /// Went out (or was already stored): the next one goes.
  sent,

  /// Can never go by itself (too long, quote gone, friendship ended, refused
  /// by the box): an ordinary failed row now; the next one goes.
  never,

  /// Failed for a reason that passes (box down, no session, list not
  /// verified, gate closed): it stays waiting and the pump stops, so nothing
  /// overtakes it.
  passing,
}

/// What the last look before the first byte of a message says: it goes, as the
/// first try the friend may get or as a later one; or it does not, because
/// another tab of the app sent it, or it was deleted.
enum _Try { first, again, sent, gone }

/// What another tab of the app did with a message that waits here as well.
enum _Elsewhere { sent, deleted, givenUp }

/// A box attachment encrypted but not yet uploaded (item 3 / media wiring,
/// E17b), with the plaintext `recording` a voice note was read from: the
/// upload that succeeds deletes it, whichever attempt that is.
typedef _BoxMediaBody = ({
  Uint8List ciphertext,
  String key,
  String iv,
  String? recording,
});

/// A box message's quote and timer, read from its row when the send
/// started: an attachment's row may leave the open rows during its upload
/// (the user opens another chat), and its frames must still quote and time
/// it (E18a/E18b).
typedef _BoxRowAtSend = ({ReplyToPreview? replyTo, int? ttl});

/// An unsent message of ours that was deleted here, and the wire id it would
/// have gone under, if it had one yet.
typedef Withdrawn = ({String tempId, int conversationId, WireKey? wire});

/// The taker of a confirmation offered again ([MessageOutbox.confirmedAgain]).
typedef ConfirmedAgain =
    void Function(
      int conversationId,
      int own,
      String wireId,
      MessageDeliveryStatus status,
      Set<int> by,
    );

/// A kept copy as this process knows it: its chat, when its own timer destroys
/// it (ms), and whether it was seen in the storage.
typedef _Kept = ({int chat, int? endsAt, bool seen});

/// A message of ours the friend confirmed although no box answer said so, his
/// devices that did, and his identity then.
typedef _Confirmed = ({MessageModel sent, Set<int> by, String? identity});

/// One own row to send again: its record id, the record as it is now, and
/// the friend devices whose address changed after it was sealed.
typedef _ResendRow = ({int id, Map<String, dynamic> record, Set<int> devices});

/// How one row's re-send ended.
enum _ResendResult {
  /// A device of the friend took the frame.
  sent,

  /// Sealed or delivered and not taken, or it can never be sealed: the pass
  /// stops, the row stays `sent`.
  failed,

  /// Nothing was sealed (the gate or the route is not ready): the pass stops
  /// and the mark stays.
  notNow,
}

/// The own rows of one chat that go again after an address of the friend
/// changed, oldest first, and how many were passed over because they cannot
/// go (a media row whose blob is gone).
///
/// INVARIANT: a row is re-sent only to the identity it was originally sealed
/// for. Its record names that identity ([PlaintextRecordCodec.sealedForKey],
/// written at the send); it goes again only while that is still the
/// friend's pinned identity [sealedFor]. A row with no such stamp, every
/// row written before the friend's identity last changed, and every row
/// when no identity is pinned, never goes again: accepting a new key hands
/// over nothing written before it.
///
/// Beyond that a row qualifies when it is still at `sent` (the record holds
/// no `delivered`/`read` tick), THIS device wrote it ([deviceId] is the
/// writer the record names: a sibling's sent copy and every older record
/// name none), it has no disappearing timer, and it is NEWER than the newest
/// own row the friend's app confirmed (`delivered` or `read`). With no
/// confirmed own row nothing goes: a friend whose app never confirms (an
/// older version) is never re-sent to, so what he deleted for himself
/// cannot come back.
///
/// [since] names, per friend device whose address changed, the send number
/// at that moment: a row numbered above it ([sentSeq]) read that device's
/// new address already, so it does not go to it again.
({List<_ResendRow> rows, int skipped}) _pickBoxResend({
  required Map<int, Map<String, dynamic>> records,
  required int own,
  required int deviceId,
  required String? sealedFor,
  required DateTime now,
  required Map<int, int> since,
  required Map<String, int> sentSeq,
}) {
  if (sealedFor == null) return (rows: const [], skipped: 0);
  int? createdOf(Map<String, dynamic> r) =>
      r[PlaintextRecordCodec.createdAtKey] as int?;

  int? confirmed;
  for (final r in records.values) {
    final created = createdOf(r);
    if (created == null || r['senderId'] != own) continue;
    final tick = r[kBoxTickKey];
    if (tick != 'delivered' && tick != 'read') continue;
    if (confirmed == null || created > confirmed) confirmed = created;
  }
  if (confirmed == null) return (rows: const [], skipped: 0);

  final picked = <_ResendRow>[];
  var skipped = 0;
  for (final MapEntry(key: id, value: r) in records.entries) {
    final created = createdOf(r);
    if (created == null || created <= confirmed) continue;
    if (r[PlaintextRecordCodec.sealedForKey] != sealedFor) continue;
    final wire = r[PlaintextRecordCodec.wireIdKey];
    if (r['senderId'] != own ||
        r[kBoxTickKey] != null ||
        r[PlaintextRecordCodec.writtenHereKey] != deviceId ||
        r[PlaintextRecordCodec.disappearAfterKey] != null ||
        wire is! String ||
        r[PlaintextRecordCodec.wireSenderKey] != own) {
      continue;
    }
    final seq = sentSeq[wire] ?? 0;
    final devices = {
      for (final MapEntry(key: device, value: at) in since.entries)
        if (seq <= at) device,
    };
    if (devices.isEmpty) continue;
    final type = r['messageType'];
    final content = r['content'];
    if (content is! String ||
        (content.isEmpty && r['mediaUrl'] == null && type == null)) {
      continue;
    }
    if (type != null && type != 'TEXT' && type != 'PING') {
      // Frames only: the blob is already on the box, under the url and keys
      // the record holds, for as long as the box keeps it.
      final url = r['mediaUrl'];
      final young =
          now.millisecondsSinceEpoch - created <
          kBoxMediaLifetime.inMilliseconds;
      if (!isBoxMediaUrl(url as String?) ||
          r['mediaKey'] is! String ||
          r['mediaIv'] is! String ||
          !young) {
        skipped++;
        continue;
      }
    }
    picked.add((id: id, record: r, devices: devices));
  }
  // The newest [kBoxResendCap], then oldest first; the id breaks ties.
  picked.sort((a, b) {
    final c = (createdOf(b.record)!).compareTo(createdOf(a.record)!);
    return c != 0 ? c : b.id.compareTo(a.id);
  });
  final newest = picked.take(kBoxResendCap).toList()
    ..sort((a, b) {
      final c = (createdOf(a.record)!).compareTo(createdOf(b.record)!);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
  return (rows: newest, skipped: skipped);
}

/// [MessageOutbox] over the account's box: what it sends goes through the
/// frame sender ([FrameSender]: route, gate, seal, deliver), is stored
/// through [StoredRecords], kept until it goes out in the account's kept
/// copies ([MessageRows], decision 104), and shown in the open chat's rows
/// ([Timeline]), whose changes it tells the shell ([changed]).
///
/// The send pump (invariant slice 3a): a message the friend write gate
/// refused WAITS, persisted (`q` in its `boxunsent` record), and one
/// single-flight pump per friend sends the oldest while the gate is open.
/// It is kicked by STATE CHANGES only (an address stored, a calm hold ended,
/// an anchor move, the journal judged, box / E2E ready, a finished list
/// refresh, conversations loaded, a new waiting message); a missed kick is
/// healed by the next, and one that comes before the inbox of a new connection
/// is read is made good then ([MessageOutbox.caughtUp]). The pump has no timer.
/// One tab of the app sends to a friend at a time ([_inTurn]).
/// All of its state is keyed by (account, friend) so a switch of account
/// never shares it.
///
/// The automatic re-send of unconfirmed own rows (honest ticks, C3): after
/// an address of the friend changed under his UNCHANGED pinned identity,
/// what his app never confirmed is sealed again for the CURRENT address of
/// the device that changed it and sent through the same gate and route as
/// any friend frame. Nothing here looks anything up.
final class BoxMessageOutbox implements MessageOutbox {
  BoxMessageOutbox({
    required AccountView account,
    required SignalPort signal,
    required MessageRows rows,
    required BoxLinkSource box,
    required ChatDirectory chats,
    required Timeline timeline,
    required FrameSender frames,
    required OwedFrames owed,
    required SignalSender signals,
    required ApiService api,
    required StoredRecords records,
    required ChatTimerSend sendTimer,
    required MediaCryptoService mediaCrypto,
    SessionCrossContextLockRunner lock = runSessionCrossContextLocked,
  }) : _account = account,
       _signal = signal,
       _rows = rows,
       _boxLinks = box,
       _chats = chats,
       _timeline = timeline,
       _frames = frames,
       _owed = owed,
       _signalSender = signals,
       _api = api,
       _records = records,
       _sendTimer = sendTimer,
       _mediaCrypto = mediaCrypto,
       _lock = lock;

  final AccountView _account;
  final SignalPort _signal;
  final MessageRows _rows;
  final BoxLinkSource _boxLinks;
  final ChatDirectory _chats;
  final Timeline _timeline;
  final FrameSender _frames;
  final OwedFrames _owed;
  final SignalSender _signalSender;
  final ApiService _api;
  final StoredRecords _records;
  final ChatTimerSend _sendTimer;

  /// Runs a piece of work while no other tab of the app does one of that name.
  final SessionCrossContextLockRunner _lock;

  late final KeptSends _kept = KeptSends(_rows, lock: _lock);

  /// Encrypts an attachment before its upload; replaced in tests.
  MediaCryptoService _mediaCrypto;

  @override
  final ShellNotice changed = ShellNotice();

  /// Single delayed retry for a failed message after a timeout (e.g. the
  /// device-list lookup the box route waits on).
  Timer? _delayedRetryTimer;
  String? _delayedRetryTempId;

  /// tempIds whose send attempt is running or has gone out — a second
  /// attempt for the same optimistic message would advance the ratchet again
  /// and hand the recipient an undecryptable duplicate. Released on send
  /// failure (so user retry works); cleared on connect/logout.
  final Set<String> _emittedSendTempIds = {};

  /// tempIds whose LAST send attempt was refused by the account-anchor gate
  /// (`AccountIdentityMismatch`, amendments (xxxix)/(lv)).
  ///
  /// Per-ROW on purpose. The peer-level `peersRefusedIdentity` answers "is a
  /// ceremony outstanding for this chat", which is NOT the same question as
  /// "is THIS row the one that bounced on it": a timeout, a dropped socket or
  /// an "Image too large" refusal in the same chat would otherwise be
  /// explained to the user as a key change. Rewritten on every attempt for
  /// that tempId, so a retry that fails differently re-labels itself.
  final Set<String> _identityRefusedSendTempIds = {};

  /// Friends whose pump runs now, and whose pump was kicked while it ran.
  final Set<(int, int)> _pumping = {};
  final Set<(int, int)> _pumpAgain = {};

  /// Friends whose pump was kicked before what the box held was read
  /// ([BoxLine.reading]): it looks again once that is ([caughtUp]).
  final Set<(int, int)> _tooEarly = {};

  /// What stood in a friend's line, by tempId, when nothing but the inbox held
  /// it up, with the time its own timer ends (ms). The storage destroys its copy
  /// then; the message goes all the same, for the connection works (C8).
  final Map<String, ({_Waiter waiter, int endsAt})> _heldByInbox = {};

  /// tempIds the pump is sending now: they may not be queued again.
  final Set<String> _pumpOwned = {};

  /// Waiting rows with no record to wait in: an attachment whose bytes live
  /// only in RAM. They wait in this process; after a restart they are gone
  /// like any failed attachment.
  final Map<String, ({int conversationId, int at})> _ramWaiting = {};

  /// The row of every send from its start to its end, and after that of an
  /// attachment only this process holds, waiting or red: the chat it stands in
  /// may be left, and is opened again with it ([unsentRows]).
  final Map<String, MessageModel> _rowsHeld = {};

  /// Per account and friend, what is owed to the other devices since a
  /// confirmation ([_oweOthers]).
  final Map<(int, int), List<_Confirmed>> _confirmed = {};

  /// tempIds whose last attempt failed for a reason that never passes (too
  /// long, quote gone, refused by the box): the pump turns them into ordinary
  /// failed rows.
  final Set<String> _sendNeverGoes = {};

  /// The link preview each unsent text was given, null for a page that has
  /// none ([_previewOf]).
  final Map<String, Map<String, String?>?> _previews = {};

  /// Friends whose chat timer was refused by the closed gate: the CURRENT
  /// timer is sent once when it opens.
  final Set<(int, int)> _timerOwed = {};

  /// tempIds the person deleted in this process (written synchronously by
  /// [withdraw]), or whose chat was purged ([dropKeptOfChats]). The pump
  /// read its record before the delete may have run; [_claimWaiter] refuses
  /// such a row, so it is never sealed or sent.
  final Set<String> _userDeletedTempIds = {};

  /// Friends with a device whose address was stored again under their
  /// UNCHANGED pinned identity (a handoff stored), each device with
  /// [_boxSendSeq] as it stood when it was noted: the pump re-sends the own
  /// rows that device never confirmed, to that device alone, once, when the
  /// gate is open and nothing waits ([_resendUnconfirmed]). RAM only: a
  /// restart has no new address to hand it.
  final Map<int, Map<int, int>> _boxResendDue = {};

  /// Counts own box sends as they START sealing, and the number each wire
  /// id got once a friend device took it. A row whose number is above its
  /// friend's mark was sealed for the addresses held after the change, so
  /// the re-send leaves it alone.
  int _boxSendSeq = 0;
  final Map<String, int> _boxSentSeq = {};

  /// The `sendToken` minted per tempId: the message's wire id (spec §5.4).
  ///
  /// One token per SEND, deliberately REUSED by a retry of the same optimistic
  /// message, so a device already holding the message drops the repeat by wire
  /// id. Cleared on a fresh connect and sign-out; a reconnect keeps the box
  /// sends' (see [_boxTempIds]).
  final Map<String, String> _sendTokenByTempId = {};

  /// Each send running now (text or attachment, a retry or the pump's
  /// included), by tempId, from its start to its end: the account that began it
  /// and its chat. No reset forgets one.
  ///
  /// The account: a send that outlives its sign-out stops ([_abandoned]). The
  /// chat: one purged while the send runs marks it deleted ([dropKeptOfChats])
  /// even when its row is neither shown nor in the chat's warm cache, so it
  /// writes no kept copy when it fails afterwards.
  final Map<String, ({int own, int? chat})> _runningSends = {};

  /// TempIds a box send has handed at least one frame to (PR3.1 slice (c)).
  /// Their wire id survives a same-user reconnect: the box may already have
  /// delivered the message to some devices, and only the box reader drops a
  /// copy by wire id.
  final Set<String> _boxTempIds = {};

  /// TempIds whose box send is running now: nothing else may fail or resend
  /// them until the box has answered.
  final Set<String> _boxInFlight = {};

  /// TempIds this device keeps as box messages that did not go out
  /// (decision 104): kept by this session's send or restored with their
  /// chat.
  final Map<String, _Kept> _keptIn = {};

  /// Messages deleted in this session, for everyone or here: a reply that has
  /// not gone out yet carries no words of them.
  final Set<WireKey> _goneQuotes = {};

  /// Confirmations that came while their message was being sent, by tempId: its
  /// own answer decides first, then they are offered again ([_tryEnded]).
  final Map<
    String,
    ({
      int chat,
      int own,
      String wire,
      MessageDeliveryStatus status,
      Set<int> by,
    })
  >
  _confirmedMeanwhile = {};

  /// Kept sends a confirmation turns into sent ones right now, each with its
  /// chat.
  final Map<String, int> _promoting = {};

  @override
  void Function(Withdrawn gone)? withdrawn;

  @override
  ConfirmedAgain? confirmedAgain;

  /// Box attachments encrypted but not yet uploaded, by tempId (E17b): a
  /// retry uploads the SAME ciphertext, key and IV — `MediaCryptoService`
  /// takes no caller key, so re-encrypting would mint new ones. Held from a
  /// failed route lookup on, too, so that send retries like any other. Gone
  /// with a successful upload; a restart loses them, and the row stays
  /// failed for the user to send again.
  final Map<String, _BoxMediaBody> _boxMediaBodies = {};

  // ---------- MessageOutbox ----------

  @override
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
  }) => _encryptAndSend(
    recipientId: recipientId,
    content: content,
    tempId: tempId,
    effectiveExpiresIn: effectiveExpiresIn,
    effectiveReplyToId: effectiveReplyToId,
    messageType: messageType,
    mediaUrl: mediaUrl,
    mediaDuration: mediaDuration,
    mediaKey: mediaKey,
    mediaIv: mediaIv,
    mediaWidth: mediaWidth,
    mediaHeight: mediaHeight,
    mediaThumbHash: mediaThumbHash,
  );

  @override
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
  }) {
    assert(
      _runningSends.containsKey(tempId),
      'sendStarted comes before the first wait of a send, or nobody knows '
      'whose it is',
    );
    return _sendMediaOverBox(
      recipientId: recipientId,
      tempId: tempId,
      messageType: messageType,
      bytes: bytes,
      recording: recording,
      content: content,
      effectiveExpiresIn: effectiveExpiresIn,
      effectiveReplyToId: effectiveReplyToId,
      mediaDuration: mediaDuration,
      mediaWidth: mediaWidth,
      mediaHeight: mediaHeight,
      mediaThumbHash: mediaThumbHash,
    );
  }

  @override
  void fail(String tempId, String reason) => _markMessageFailed(tempId, reason);

  @override
  Future<void> retry(String tempId) => _retryFailed(tempId);

  @override
  bool withdraw(int messageId) {
    final row = _timeline.rowWhere(
      (m) => m.id == messageId && m.id < 0 && m.tempId != null,
    );
    if (row == null || _account.userId == null) return false;
    _withdraw(row.tempId!, row.conversationId);
    return true;
  }

  @override
  Future<void> withdrawWire(int conversationId, WireKey wire) =>
      _withdrawWire(conversationId, wire);

  @override
  bool isGone(String? tempId) {
    if (_userDeletedTempIds.contains(tempId)) return true;
    final own = _account.userId;
    final wire = _sendTokenByTempId[tempId];
    return own != null &&
        wire != null &&
        _goneQuotes.contains((senderId: own, wireId: wire));
  }

  @override
  String wireIdFor(String tempId) {
    // A reply names it now: a reconnect must not give it another one.
    _boxTempIds.add(tempId);
    return _sendTokenFor(tempId);
  }

  @override
  bool confirmedWhileRunning(
    int conversationId,
    int own,
    String wireId,
    MessageDeliveryStatus status, {
    Set<int> by = const {},
  }) {
    for (final tempId in {
      ..._promoting.keys,
      ..._boxInFlight,
      ..._pumpOwned,
      ..._runningSends.keys,
    }) {
      if (_sendTokenByTempId[tempId] != wireId) continue;
      final held = _confirmedMeanwhile[tempId];
      _confirmedMeanwhile[tempId] = (
        chat: conversationId,
        own: own,
        wire: wireId,
        status: held != null && held.status.index > status.index
            ? held.status
            : status,
        by: {...?held?.by, ...by},
      );
      return true;
    }
    return false;
  }

  @override
  void kick(int friend, {int? addressChangedDevice}) =>
      _kickSendPump(friend, addressChangedDevice: addressChangedDevice);

  @override
  void kickAll() => unawaited(_kickAllPumps());

  @override
  void caughtUp() {
    final due = [..._tooEarly];
    _tooEarly.clear();
    for (final (own, friend) in due) {
      if (_account.isLive(own)) _startPump(own, friend);
    }
  }

  @override
  Future<void> sendTimer(int peer, int? seconds, DateTime at) => _sendTimer(
    peer,
    seconds,
    at,
    refused: () {
      final own = _account.userId;
      if (own != null) oweTimer(own, peer);
    },
  );

  @override
  void oweTimer(int own, int friend) => _timerOwed.add((own, friend));

  @override
  Future<void> endFriend(int friend, Iterable<int> conversationIds) =>
      _endWaitingOfFriend(friend, conversationIds);

  @override
  void sendStarted(String tempId, int conversationId) =>
      _noteRunningSend(tempId, conversationId);

  @override
  void sendEnded(String tempId) {
    _runningSends.remove(tempId);
    _tryEnded(tempId);
  }

  @override
  bool get busy =>
      _held > 0 || _runningSends.isNotEmpty || _ramWaiting.isNotEmpty;

  /// What runs under [holding].
  int _held = 0;

  @override
  Future<T> holding<T>(Future<T> Function() work) async {
    _held++;
    try {
      return await work();
    } finally {
      _held--;
    }
  }

  @override
  Future<void> dropKeptOfChats(Set<int> conversationIds) =>
      _dropKeptOfChats(conversationIds);

  @override
  Future<void> dropAllKept() => _dropKeptOfChats({
    _timeline.openConversationId,
    for (final c in _chats.all) c.id,
    for (final s in _runningSends.values) ?s.chat,
    for (final w in _ramWaiting.values) w.conversationId,
    for (final m in _rowsHeld.values) m.conversationId,
  });

  @override
  void quoteGone(int conversationId, WireKey wire) =>
      _quoteGone(conversationId, wire);

  @override
  void changeRow(String tempId, MessageModel Function(MessageModel) update) {
    if (_change(tempId, update)) changed.raise();
  }

  @override
  bool waitsInMemory(String? tempId) => _ramWaiting.containsKey(tempId);

  @override
  Future<void> promoteConfirmed(
    int conversationId,
    int own,
    String wireId,
    MessageDeliveryStatus status, {
    required Map<String, Map<String, dynamic>> kept,
    Set<int> by = const {},
  }) => _promoteConfirmedUnsent(
    conversationId,
    own,
    wireId,
    status,
    kept: kept,
    by: by,
  );

  @override
  Future<List<MessageModel>> unsentRows(int conversationId) =>
      _unsentBoxRows(conversationId);

  @override
  List<MessageModel> settleUnsent(
    List<MessageModel> unsent, {
    required Set<String> sentWires,
    required Set<String> heldTempIds,
  }) => _settleUnsent(
    unsent,
    sentWires: sentWires,
    heldTempIds: heldTempIds,
  );

  @override
  bool refusedForIdentity(String? tempId) =>
      tempId != null && _identityRefusedSendTempIds.contains(tempId);

  @override
  void reset(OutboxReset kind) {
    switch (kind) {
      case OutboxReset.freshConnect:
        _emittedSendTempIds.clear();
        _identityRefusedSendTempIds.clear();
        // The rows and the held attachment bytes are gone with this clear; a
        // pump running for the same account goes on (it reads the records).
        _ramWaiting.clear();
        _sendNeverGoes.clear();
        _sendTokenByTempId.clear();
        _boxTempIds.clear();
        _keptIn.clear();
        _boxMediaBodies.clear();
        _confirmedMeanwhile.clear();
        _rowsHeld.clear();
        _heldByInbox.clear();
        _previews.clear();
        _cancelDelayedRetryIfAny();
      case OutboxReset.reconnect:
        // One whose send still runs keeps its latch, or a second try would
        // seal the message again.
        _emittedSendTempIds.removeWhere((tempId) => !_isRunning(tempId));
        _identityRefusedSendTempIds.clear();
        // A box send's retry must reuse its wire id, or a device the failed
        // attempt reached shows the message twice. A kept one goes under the
        // id its copy says: a reply may be named after it.
        _sendTokenByTempId.removeWhere(
          (tempId, _) =>
              !_boxTempIds.contains(tempId) && !_keptIn.containsKey(tempId),
        );
        _cancelDelayedRetryIfAny();
      case OutboxReset.disconnect:
        _cancelDelayedRetryIfAny();
      case OutboxReset.signOut:
        _emittedSendTempIds.clear();
        _identityRefusedSendTempIds.clear();
        _pumping.clear();
        _pumpAgain.clear();
        _tooEarly.clear();
        _heldByInbox.clear();
        _pumpOwned.clear();
        _ramWaiting.clear();
        _sendNeverGoes.clear();
        _previews.clear();
        _userDeletedTempIds.clear();
        _timerOwed.clear();
        _boxResendDue.clear();
        _boxSentSeq.clear();
        _sendTokenByTempId.clear();
        _boxTempIds.clear();
        _keptIn.clear();
        _goneQuotes.clear();
        _confirmedMeanwhile.clear();
        _confirmed.clear();
        _rowsHeld.clear();
        // A message nobody sent must not wait on this device for the next
        // sign-in (decision 104).
        final signedOut = _account.userId;
        if (signedOut != null) {
          _kept.clear(signedOut).ignore();
        }
        _boxMediaBodies.clear();
        _cancelDelayedRetryIfAny();
    }
  }

  @override
  MediaCryptoService get mediaCrypto => _mediaCrypto;

  @override
  set mediaCrypto(MediaCryptoService crypto) => _mediaCrypto = crypto;

  @override
  void markRefusedForIdentityForTest(String tempId) =>
      _identityRefusedSendTempIds.add(tempId);

  @override
  void retryInPlaceForTest(String tempId) => _retrySendInPlace(tempId);

  @override
  Map<String, Object?> stateForTest() => {
    'emitted': {..._emittedSendTempIds},
    'refused': {..._identityRefusedSendTempIds},
    'pumping': {..._pumping},
    'pumpAgain': {..._pumpAgain},
    'pumpOwned': {..._pumpOwned},
    'ramWaiting': {..._ramWaiting.keys},
    'neverGoes': {..._sendNeverGoes},
    'timerOwed': {..._timerOwed},
    'userDeleted': {..._userDeletedTempIds},
    'resendDue': {..._boxResendDue.keys},
    'sendSeq': _boxSendSeq,
    'sentSeq': {..._boxSentSeq.keys},
    'wireIds': {..._sendTokenByTempId.keys},
    'boxTempIds': {..._boxTempIds},
    'inFlight': {..._boxInFlight},
    'running': {..._runningSends.keys},
    'kept': {..._keptIn.keys},
    'goneQuotes': {..._goneQuotes},
    'confirmedMeanwhile': {..._confirmedMeanwhile.keys},
    'confirmed': {..._confirmed.keys},
    'rowsHeld': {..._rowsHeld.keys},
    'promoting': {..._promoting.keys},
    'tooEarly': {..._tooEarly},
    'heldByInbox': {..._heldByInbox.keys},
    'previews': {..._previews.keys},
    'mediaBodies': {..._boxMediaBodies.keys},
    'retrySlot': _delayedRetryTempId,
  };

  @override
  void fillForTest({
    required int own,
    required int friend,
    required String tempId,
  }) {
    final unboxed = '$tempId-unboxed';
    _emittedSendTempIds.addAll([tempId, unboxed]);
    _identityRefusedSendTempIds.add(tempId);
    _pumping.add((own, friend));
    _pumpAgain.add((own, friend));
    _tooEarly.add((own, friend));
    _heldByInbox[tempId] = (
      waiter: (tempId: tempId, conversationId: 0, order: 0, record: null),
      endsAt: 0,
    );
    _previews[tempId] = null;
    _pumpOwned.add(tempId);
    _ramWaiting[tempId] = (conversationId: 0, at: 0);
    _sendNeverGoes.add(tempId);
    _timerOwed.add((own, friend));
    _userDeletedTempIds.add(tempId);
    // Friend device 4, never this device's id (1): the two ids must differ
    // (traps.md, the equal-ids trap).
    _boxResendDue[friend] = {4: 0};
    _boxSendSeq = 7;
    _boxSentSeq['wire-$tempId'] = 7;
    _sendTokenByTempId[tempId] = 'wire-$tempId';
    _sendTokenByTempId[unboxed] = 'wire-$unboxed';
    _boxTempIds.add(tempId);
    _boxInFlight.add(tempId);
    _runningSends[tempId] = (own: own, chat: 0);
    _rowsHeld[tempId] = MessageModel(
      id: -1,
      content: '',
      senderId: own,
      senderUsername: '',
      conversationId: 0,
      createdAt: DateTime.now(),
      tempId: tempId,
    );
    _confirmed[(own, friend)] = [];
    _promoting[tempId] = 10;
    _keptIn[tempId] = (chat: 0, endsAt: null, seen: true);
    _goneQuotes.add((senderId: friend, wireId: 'wire-$tempId'));
    _confirmedMeanwhile[tempId] = (
      chat: 0,
      own: own,
      wire: 'wire-$tempId',
      status: MessageDeliveryStatus.delivered,
      by: {4},
    );
    _boxMediaBodies[tempId] = (
      ciphertext: Uint8List(0),
      key: 'key',
      iv: 'iv',
      recording: null,
    );
    _scheduleDelayedRetry(tempId);
  }

  /// The warm cache of [conversationId] takes its open rows, when it is warm.
  void _updateCacheIfWarm(int conversationId) =>
      _timeline.refreshCacheIfWarm(conversationId, DateTime.now());

  // ---------- Retry ----------

  Future<void> _retryFailed(String tempId) async {
    _cancelDelayedRetry(tempId);
    final message = _timeline.rowWhere((m) => m.tempId == tempId);
    if (message == null) return;
    if (message.deliveryStatus != MessageDeliveryStatus.failed) return;
    final conv = _chats.chat(message.conversationId);
    if (conv == null) return;
    final friend = conv_helpers.getOtherUserId(conv, _account.userId);
    final joined = _retryJoinsLine(message, friend);
    if (joined != null) {
      await joined;
      return;
    }
    await _retryNow(tempId);
  }

  /// Sends failed row [tempId] again, from its row, in one synchronous step
  /// from the status check to the flip to `sending`. True when a peer
  /// device's box took it.
  Future<bool> _retryNow(String tempId) async {
    final message = _rowOf(tempId);
    if (message == null) return false;
    if (message.deliveryStatus != MessageDeliveryStatus.failed) return false;

    final conversations = _chats.all;
    final conv = conversations
        .where((c) => c.id == message.conversationId)
        .firstOrNull;
    if (conv == null) return false;
    final recipientId = conv_helpers.getOtherUserId(conv, _account.userId);

    // A box attachment whose upload never succeeded (item 3 / media wiring,
    // E17b): the SAME held ciphertext, key and IV go up again, under the
    // row's own timer and quote. One uploaded already (`box:<id>` + keys)
    // re-sends the frames only, below.
    if (message.messageType != MessageType.text &&
        message.messageType != MessageType.ping &&
        !isBoxMediaUrl(message.mediaUrl) &&
        _boxMediaBodies.containsKey(tempId)) {
      _showSending(tempId);
      return _sendMediaOverBox(
        recipientId: recipientId,
        tempId: tempId,
        messageType: message.messageType.name.toUpperCase(),
        content: message.content,
        effectiveExpiresIn: message.disappearAfterSeconds,
        effectiveReplyToId: message.replyToMessageId,
        mediaDuration: message.mediaDuration,
        mediaWidth: message.mediaWidth,
        mediaHeight: message.mediaHeight,
        mediaThumbHash: message.mediaThumbHash,
      );
    }

    if (message.messageType == MessageType.ping) {
      _showSending(tempId);
      return _encryptAndSend(
        recipientId: recipientId,
        content: '',
        tempId: tempId,
        messageType: 'PING',
      );
    }

    if (message.messageType != MessageType.text) {
      final url = message.mediaUrl;
      final key = message.mediaKey;
      final iv = message.mediaIv;
      // Uploaded to the box already: the blob URL and keys live on the model,
      // so only the frames go again (geometry + ThumbHash ride along, or a
      // clip that failed once reaches the peer as a square legacy bubble).
      if (isBoxMediaUrl(url) && key != null && iv != null) {
        _showSending(tempId);
        return _encryptAndSend(
          recipientId: recipientId,
          content: message.content,
          tempId: tempId,
          effectiveExpiresIn: conv.disappearingTimer,
          effectiveReplyToId: message.replyToMessageId,
          messageType: message.messageType.name.toUpperCase(),
          mediaUrl: url,
          mediaDuration: message.mediaDuration,
          mediaKey: key,
          mediaIv: iv,
          mediaWidth: message.mediaWidth,
          mediaHeight: message.mediaHeight,
          mediaThumbHash: message.mediaThumbHash,
        );
      }
      // A voice note that failed before its file was read: the recording is
      // still on the device, so it is sent again from there.
      if (message.messageType == MessageType.voice &&
          url != null &&
          url.isNotEmpty &&
          !isBoxMediaUrl(url)) {
        _showSending(tempId);
        // The SAME row goes again: its tempId, quote and timer as it was
        // sent, never the composer's current reply, and never a second row.
        final noted = _noteRunningSend(tempId, message.conversationId);
        try {
          final rawBytes = await file_utils.readFileBytes(url);
          if (rawBytes.length > MediaCryptoService.maxBytes) {
            throw Exception('Voice file too large');
          }
          return await _sendMediaOverBox(
            recipientId: recipientId,
            tempId: tempId,
            messageType: 'VOICE',
            bytes: Uint8List.fromList(rawBytes),
            recording: url,
            effectiveExpiresIn: message.disappearAfterSeconds,
            effectiveReplyToId: message.replyToMessageId,
            mediaDuration: message.mediaDuration,
          );
        } on Object catch (e) {
          debugPrint('[MessagingProvider] Voice retry failed: $e');
          _markMessageFailed(tempId, 'Failed to send voice message');
          return false;
        } finally {
          if (noted) _runningSends.remove(tempId);
          _tryEnded(tempId);
        }
      }
      return false;
    }

    final content = message.content;
    if (content.isEmpty) return false;
    // Retry in place against the message's OWN conversation, re-sending to
    // recipientId (sendMessage() would target the active conversation).
    _showSending(tempId);
    return _encryptAndSend(
      recipientId: recipientId,
      content: content,
      tempId: tempId,
      effectiveExpiresIn: conv.disappearingTimer,
      effectiveReplyToId: message.replyToMessageId,
      messageType: 'TEXT',
    );
  }

  // ---------- The send ----------

  /// The `sendToken` for [tempId], minted once and reused by every retry of
  /// that same optimistic message (spec §5.4).
  ///
  /// Reuse is the point: the server enforces per-sender uniqueness, so a retry
  /// carrying the same token re-acks the row it already committed rather than
  /// creating a second message the sender cannot tell apart. Uniqueness comes
  /// from the tempId (`temp_<millis>_<n>_<userId>`) plus a random suffix, keeping
  /// it inside the DTO's 8..64 character bound.
  String _sendTokenFor(String tempId) => _sendTokenByTempId.putIfAbsent(
    tempId,
    () {
      final suffix = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
      final raw = '$tempId-$suffix'.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '-');
      // DTO bound is 8..64; a tempId is `temp_<millis>_<n>_<userId>`, always
      // well over 8, so only the upper bound can bite.
      return raw.length <= 64 ? raw : raw.substring(raw.length - 64);
    },
  );

  /// Sends one message over the box — the only path (decision 15) — and
  /// returns whether a peer device's box took it. With no route (no box
  /// address for the peer, a route that names no usable device, a reply
  /// whose quote cannot be named) the row FAILS for the user's 'Ponów':
  /// kept on the device (decision 104), nothing emitted, nothing uploaded.
  Future<bool> _encryptAndSend({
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
    _BoxRowAtSend? boxRowAtSend,
    Map<String, dynamic>? waitingRecord,
  }) async {
    // A caller that waited (an attachment's upload, the deletion of its
    // recording) may come after a sign-out: whoever is signed in below is the
    // account that began this send.
    if (_abandoned(tempId)) return false;
    // The account this send belongs to, read before the first await: a
    // sign-out or account switch while it runs must not see its kept copy
    // (decision 104) written into the next session.
    final sendOwner = _account.userId;
    final e2eReady = _signal.isE2EReady;
    e2eFlowLog('SEND_START', {
      'recipientId': recipientId,
      'e2eInitialized': e2eReady,
      'messageType': messageType,
      'tempId': tempId,
    });
    // Read before the first await: the optimistic row leaves the open rows once
    // the user opens another chat. A box send quotes and times the message
    // from its row, a retry included (E18a/E18b): a retry reuses the wire
    // id, so a device already holding the message drops the copy, and a
    // timer changed since would differ between devices. A box attachment
    // read its row before its upload ([boxRowAtSend]).
    final row = _rowOf(tempId);
    final (:replyTo, ttl: boxTtl) =
        boxRowAtSend ??
        (
          replyTo: row?.replyTo,
          ttl: row == null ? effectiveExpiresIn : row.disappearAfterSeconds,
        );
    final onBox = isBoxMediaUrl(mediaUrl);
    // Decision 42: the chat's setting, taken into E2E per message at its
    // send; one outside the timer sheet's range is no timer (E18b).
    final ttl =
        boxTtl != null &&
            boxTtl >= kDisappearingMinSeconds &&
            boxTtl <= kDisappearingMaxSeconds
        ? boxTtl
        : null;
    // Decision 104: a send is kept on the device from before anything can
    // fail or hang until it goes out, so a failed one — or one a reload cut
    // off mid-send — is still shown red with its wire id. Returns the chat.
    Future<int?> keep() async {
      final conversationId =
          row?.conversationId ??
          _chats.all
              .where(
                (c) =>
                    conv_helpers.getOtherUserId(c, _account.userId) ==
                    recipientId,
              )
              .firstOrNull
              ?.id;
      if (conversationId != null && waitingRecord == null) {
        await _keepBoxUnsent(
          tempId,
          owner: sendOwner,
          conversationId: conversationId,
          createdAt: row?.createdAt ?? DateTime.now(),
          triedAt: row?.triedAt,
          content: content,
          messageType: messageType,
          ttl: ttl,
          replyToId: effectiveReplyToId,
          replyTo: replyTo,
          mediaUrl: onBox ? mediaUrl : null,
          mediaKey: onBox ? mediaKey : null,
          mediaIv: onBox ? mediaIv : null,
          mediaDuration: onBox ? mediaDuration : null,
          mediaWidth: onBox ? mediaWidth : null,
          mediaHeight: onBox ? mediaHeight : null,
          mediaThumbHash: onBox ? mediaThumbHash : null,
        );
      }
      return conversationId;
    }

    if (!e2eReady) {
      // An app started with no network never initialises E2E (that waits
      // for `socketReady`): this send fails red, and is kept like every
      // other failure, or the next start loses it (F3 of release 1).
      await keep();
      _markMessageFailed(
        tempId,
        'Encryption not ready. Please wait and try again.',
      );
      return false;
    }

    // Exactly-once per tempId: a second attempt for the same optimistic
    // message must not even ENCRYPT (each encrypt advances the Double Ratchet
    // and hands the recipient a duplicate they may fail on). Latched for the
    // whole attempt; released by _markMessageFailed so a deliberate user
    // retry of a FAILED message still goes through.
    if (!_emittedSendTempIds.add(tempId)) {
      e2eFlowLog('SEND_DUPLICATE_BLOCKED', {
        'recipientId': recipientId,
        'tempId': tempId,
      });
      return false;
    }
    // This attempt has not been refused yet: drop any verdict the PREVIOUS
    // attempt for this row left behind, so a retry that fails for a different
    // reason (or succeeds) stops claiming the peer's keys changed.
    _identityRefusedSendTempIds.remove(tempId);

    final noted = _noteRunningSend(
      tempId,
      row?.conversationId ??
          _chats.all
              .where(
                (c) =>
                    conv_helpers.getOtherUserId(c, _account.userId) ==
                    recipientId,
              )
              .firstOrNull
              ?.id,
    );
    try {
      // 1. The link preview, before encrypting. Nobody waits for a page while
      // this tab has the turn.
      final linkPreview = await _previewOf(tempId, messageType, content);
      final conversationId = await keep();
      // A send to a friend that has a line of waiting messages, or a pump
      // running, joins the END of it (no overtaking): the pump sends it.
      if (conversationId != null &&
          sendOwner != null &&
          !_pumpOwned.contains(tempId) &&
          await _friendQueueBusy(sendOwner, recipientId, conversationId)) {
        await _holdForGate(recipientId, tempId);
        return false;
      }

      // 2. The box. A text or a ping (decision 43) — a reply and a
      // disappearing one included — goes there when every live device on
      // both sides has a box address, as does an attachment already uploaded
      // to the box (`box:<id>`, item 3 / media wiring).
      Future<bool> overBox() async {
        switch (waitingRecord == null ? null : await _elsewhere(tempId)) {
          case null:
            break;
          case _Elsewhere.sent:
            return true;
          case _Elsewhere.deleted:
            return false;
          case _Elsewhere.givenUp:
            _sendNeverGoes.add(tempId);
            _markMessageFailed(tempId, 'Could not send. Try again.');
            return false;
        }
        // The route starts no lookup, but it spends the one try a full device
        // gets.
        if (_abandoned(tempId)) return false;
        final outbox = _boxLinks.outbox;
        // Numbered BEFORE the addresses are read: a handoff stored later than
        // this number may not have reached this send's route, so the re-send
        // keeps it (`_boxResendDue`); a number taken after the read could
        // exclude a row that was sealed for the old address.
        final sendNumber = ++_boxSendSeq;
        final addresses = outbox?.addressesFor(recipientId) ?? const {};

        // A reply whose quote the row cannot name would be sent without it:
        // the box would name nothing, so it fails instead. So does a row
        // naming an attachment that is not on the box: the envelope would drop
        // it silently.
        if (outbox != null &&
            addresses.isNotEmpty &&
            (mediaUrl == null || onBox) &&
            (effectiveReplyToId == null || _boxQuoteOf(replyTo) != null)) {
          final route = await _frames.route(recipientId, outbox, addresses);
          if (route != null) {
            return _sendOverBox(
              route,
              recipientId: recipientId,
              content: content,
              tempId: tempId,
              sendToken: _sendTokenFor(tempId),
              linkPreview: linkPreview,
              messageType: messageType,
              ttl: ttl,
              replyTo: replyTo,
              mediaUrl: onBox ? mediaUrl : null,
              mediaKey: onBox ? mediaKey : null,
              mediaIv: onBox ? mediaIv : null,
              mediaDuration: onBox ? mediaDuration : null,
              mediaWidth: onBox ? mediaWidth : null,
              mediaHeight: onBox ? mediaHeight : null,
              mediaThumbHash: onBox ? mediaThumbHash : null,
              seq: sendNumber,
            );
          }
        }
        // No box route: the row stays failed, kept on the device, and nothing
        // goes to the server (decisions 15, 25, 104). A retry whose route is
        // back re-seals under the same wire id.
        if (effectiveReplyToId != null && _boxQuoteOf(replyTo) == null) {
          _sendNeverGoes.add(tempId);
        }
        e2eFlowLog('BOX_RETRY_NO_ROUTE', {'tempId': tempId});
        _markMessageFailed(tempId, 'Could not send. Try again.');
        return false;
      }

      // Awaited: a throw must reach this try's failure handling.
      return await (sendOwner != null && _pumpOwned.contains(tempId)
          ? _inTurn(sendOwner, recipientId, overBox)
          : overBox());
    } catch (e) {
      // A sign-out fails what the send waited for. The log is kept over a
      // sign-out, and must not name this account's friend after it.
      if (_abandoned(tempId)) return false;
      _signal.clearPendingPreKeyFetch(recipientId);
      debugPrint('[E2E] Encryption failed: $e');
      E2ePersistentDiag.record('SEND_FAIL', {
        'recipientId': recipientId,
        'error': e.toString(),
      });
      // Per-ROW verdict for the failed bubble: only a row that actually
      // bounced on the account anchor may tell the user their peer's keys
      // changed. Classified from the THROWN error, not from the peer's
      // standing alarm, so a timeout in a chat awaiting a ceremony keeps
      // saying "Retry" — which is the correct remedy there.
      if (e is AccountIdentityMismatch ||
          e.toString().contains('AccountIdentityMismatch')) {
        _identityRefusedSendTempIds.add(tempId);
      }
      _markMessageFailed(tempId, 'Cannot send encrypted message.');
      if (_isTimeoutError(e)) _scheduleDelayedRetry(tempId);
      return false;
    } finally {
      if (noted) _runningSends.remove(tempId);
      _tryEnded(tempId);
    }
  }

  /// The link preview of unsent text [tempId], null when it has no link or the
  /// page gives none. It is asked for once, whatever comes: every try of a
  /// message that waits would tell our server the same address again, and hold
  /// up the ones behind it.
  Future<Map<String, String?>?> _previewOf(
    String tempId,
    String messageType,
    String content,
  ) async {
    final firstUrl = messageType == 'TEXT'
        ? LinkPreviewService.extractFirstUrl(content)
        : null;
    // Anti-Quantum Note links skip previews entirely: the chat renders a
    // dedicated banner card instead, so fetching our own landing page is a
    // wasted round trip on both platforms.
    if (firstUrl == null || isAntiQuantumNoteUrl(firstUrl)) return null;
    if (_previews.containsKey(tempId)) return _previews[tempId];
    Map<String, String?>? preview;
    try {
      if (kIsWeb && _account.token != null) {
        // Web goes through the backend proxy (CORS). E2E hygiene: send it
        // ONLY the fragment-stripped first URL, never the message text —
        // plaintext must not reach the server, and URL fragments can hold
        // secrets (Anti-Quantum Note keys ride in `#<key>`).
        preview = await _api.fetchLinkPreview(
          _account.token!,
          LinkPreviewService.stripFragment(firstUrl),
        );
        // Preview is for the link as written: restore the full URL so
        // the preview-card tap keeps the fragment (note key).
        if (preview != null) preview['url'] = firstUrl;
        if (preview != null) {
          preview = await LinkPreviewThumb.fromBackend(preview);
        }
      } else {
        preview = await LinkPreviewService.fetchPreview(content);
      }
    } catch (e) {
      debugPrint('[E2E] Link preview fetch failed (non-fatal): $e');
    }
    // Nothing, from a send at the tap that had no connection to ask over, says
    // nothing about the page: its Retry asks again.
    final asked = _pumpOwned.contains(tempId) || _line != BoxLine.down;
    if (!_abandoned(tempId) && (preview != null || asked)) {
      _previews[tempId] = preview;
    }
    return preview;
  }

  /// Where the connection stands for what waits.
  BoxLine get _line => switch (_boxLinks.outbox) {
    null => BoxLine.down,
    BoxLineOutbox(:final line) => line,
    _ => BoxLine.open,
  };

  /// Runs [send] while no other tab of the app sends to [friend], or once one
  /// that does not let go was waited for [kSendTurnWait]: the turn does nothing
  /// when it comes after that.
  Future<bool> _inTurn(int own, int friend, Future<bool> Function() send) {
    final sent = Completer<bool>();
    var begun = false;
    Future<void> begin() async {
      if (begun) return;
      begun = true;
      try {
        sent.complete(await send());
      } on Object catch (e, trace) {
        sent.completeError(e, trace);
      }
    }

    final wait = Timer(kSendTurnWait, begin);
    _lock('fireplace-send-line-$own-$friend', () {
      wait.cancel();
      return begin();
    }).ignore();
    return sent.future;
  }

  /// Notes [tempId]'s send as running in [conversationId] for the account
  /// signed in now, unless an outer attempt (the shell's [sendStarted], an
  /// attachment's upload around its frames) noted it already.
  /// True when this call noted it: it forgets it at its end.
  bool _noteRunningSend(String tempId, int? conversationId) {
    final own = _account.userId;
    if (own == null || _runningSends.containsKey(tempId)) return false;
    _runningSends[tempId] = (own: own, chat: conversationId);
    if (_rowOf(tempId) case final row?) _rowsHeld[tempId] = row;
    return true;
  }

  /// Whether the running send [tempId] was begun by an account that is no
  /// longer the one signed in. It then stops where it is: all it could still
  /// seal, upload, hold or log would be under the account signed in now, whose
  /// friend may be the same person. It says nothing, because its row went with
  /// the sign-out, and what was not sent goes with it (decision 104).
  ///
  /// The same account signed in again goes on: stopping would lose the message
  /// unseen. One that had its route already is lost all the same, because the
  /// box it was routed over closed with the sign-out and takes nothing.
  ///
  /// Or whether the person deleted it, or its chat: none of its frames goes
  /// then, and nothing of it is kept.
  ///
  /// Asked after a send's waits up to the seal, and before it leaves anything
  /// behind for a later attempt.
  bool _abandoned(String tempId) {
    if (_userDeletedTempIds.contains(tempId)) return true;
    final begun = _runningSends[tempId];
    return begun != null && !_account.isLive(begun.own);
  }

  void _markMessageFailed(String tempId, String errorMsg) {
    // Failed = eligible for retry; release the exactly-once send latch.
    _emittedSendTempIds.remove(tempId);
    // One the pump tried goes on waiting, and says so at once: it is no
    // failure, unless it can never go.
    final told = _setRow(
      tempId,
      status: MessageDeliveryStatus.failed,
      waiting:
          _pumpOwned.contains(tempId) && !_sendNeverGoes.contains(tempId),
    );
    if (!told) changed.raise();
  }

  bool _isTimeoutError(Object e) {
    final s = e.toString();
    return s.contains('timed out') ||
        s.contains('Timeout') ||
        e is TimeoutException;
  }

  void _cancelDelayedRetry(String? tempId) {
    if (tempId != null && _delayedRetryTempId == tempId) {
      _delayedRetryTimer?.cancel();
      _delayedRetryTimer = null;
      _delayedRetryTempId = null;
    }
  }

  void _cancelDelayedRetryIfAny() {
    _delayedRetryTimer?.cancel();
    _delayedRetryTimer = null;
    _delayedRetryTempId = null;
  }

  void _scheduleDelayedRetry(String tempId) {
    _delayedRetryTimer?.cancel();
    _delayedRetryTempId = tempId;
    _delayedRetryTimer = Timer(const Duration(seconds: 4), () {
      _delayedRetryTimer = null;
      final tid = _delayedRetryTempId;
      _delayedRetryTempId = null;
      if (tid != null) _retrySendInPlace(tid);
      changed.raise();
    });
  }

  void _retrySendInPlace(String tempId) {
    final message = _timeline.rowWhere((m) => m.tempId == tempId);
    if (message == null) return;
    if (message.deliveryStatus != MessageDeliveryStatus.failed) {
      return;
    }
    // A waiting row belongs to the release pump (its record carries `q`): a
    // second send path here would re-keep the record without it and leave a
    // row that looks waiting with nothing waiting.
    if (message.waitingToSend) {
      kickAll();
      return;
    }
    // Only auto-retry text and ping
    if (message.messageType != MessageType.text &&
        message.messageType != MessageType.ping) {
      return;
    }
    if (message.messageType == MessageType.text && message.content.isEmpty) {
      return;
    }
    final conversations = _chats.all;
    final convList = conversations
        .where((c) => c.id == message.conversationId)
        .toList();
    if (convList.isEmpty) return;
    final conv = convList.first;
    final recipientId = conv_helpers.getOtherUserId(conv, _account.userId);
    int? effectiveExpiresIn;
    if (message.disappearAfterSeconds != null) {
      effectiveExpiresIn = message.disappearAfterSeconds;
    } else if (message.expiresAt != null) {
      final secs = message.expiresAt!.difference(DateTime.now()).inSeconds;
      effectiveExpiresIn = secs.clamp(1, kDisappearingMaxSeconds);
    } else {
      effectiveExpiresIn = conv.disappearingTimer;
    }
    _showSending(tempId);
    _encryptAndSend(
      recipientId: recipientId,
      content: message.content,
      tempId: tempId,
      effectiveExpiresIn: effectiveExpiresIn,
      effectiveReplyToId: message.replyToMessageId,
      messageType: message.messageType.name.toUpperCase(),
    );
  }

  // ---------- The box send ----------

  /// The quote a box reply carries (E18a), from the reply's preview: the
  /// quoted message's wire id and sender, its type, and — for a text — the
  /// preview's words as the snippet (`E2eEnvelope.build` cuts it to 256
  /// bytes). No words of a message that itself disappears: the reply would
  /// keep them for its own lifetime. Null when there is no preview, or it
  /// names no sender (a server snapshot's): the box could not name what it
  /// quotes.
  E2eReplyQuote? _boxQuoteOf(ReplyToPreview? replyTo) {
    final senderId = replyTo?.senderId;
    if (replyTo == null || senderId == null) return null;
    final words =
        replyTo.messageType == MessageType.text &&
        !replyTo.quotedDisappears &&
        !isEncryptedPreviewContent(
          replyTo.content,
          encryptedMessageLabel: kReplyPreviewLabels.encryptedMessageLabel,
        );
    return (
      wireId: replyTo.wireId,
      senderId: senderId,
      type: replyTo.messageType.name.toUpperCase(),
      snippet: words ? replyTo.content : '',
    );
  }

  /// Sends [content] along [route]: one Signal message per peer device, each
  /// sealed into that device's queue, and a SENT COPY — the same message
  /// naming the peer inside E2E (E5) — per sibling, sealed into its
  /// self-queue. Both carry the message's type, its own timer [ttl] and the
  /// quote of a reply's [replyTo] (item 3). The row is SENT once at least
  /// one PEER device's box took its frame (decision 93, E93a): our sent
  /// copies never decide it, and neither does a friend device that refused
  /// while another took it. A device whose answer was no answer or another
  /// transient refusal is owed the same frames by the in-RAM retry (E19l's,
  /// [OwedFrames.owe]); a device whose queue is full is paused instead
  /// (`BoxDevicePause`) and misses this one. No peer device taking it fails
  /// the row for a retry (decision 19), which re-seals under the same wire
  /// id, so a device that already holds the message drops the copy
  /// (`wireHeldByOther`). Every frame is built before the first goes out, so
  /// a seal that fails sends nothing at all. A device with no usable session
  /// fails the row before anything is encrypted, and nothing here fetches a
  /// pre-key bundle: a fetch timed by the send would name the sender at the
  /// moment of the box frame (decision 38, E38b); the refresh's next pass
  /// builds it.
  ///
  /// While it runs, the tempId is in [_boxInFlight]: an account-socket error
  /// cannot fail the row under it and a retry cannot start a second attempt
  /// (each would take its own local id and store a second copy). It joins
  /// [_boxTempIds] only just before the first frame goes out — the first
  /// moment a device may hold the message.
  ///
  /// An attachment (item 3 / media wiring) is already uploaded: [mediaUrl]
  /// is its `box:<id>`, and the frames carry the id with its key and
  /// metadata — the SAME id in the peer frames and every sent copy
  /// (decision 44).
  Future<bool> _sendOverBox(
    BoxRoute route, {
    required int recipientId,
    required String content,
    required String tempId,
    required String sendToken,
    required int seq,
    Map<String, String?>? linkPreview,
    String messageType = 'TEXT',
    int? ttl,
    ReplyToPreview? replyTo,
    String? mediaUrl,
    String? mediaKey,
    String? mediaIv,
    int? mediaDuration,
    int? mediaWidth,
    int? mediaHeight,
    String? mediaThumbHash,
  }) async {
    // After the last wait before the seal, the route's: the account signed in
    // at that moment is the one that seals.
    if (_abandoned(tempId)) return false;
    // One from the line waited for a page and for its turn: the connection may
    // be a new one by now, or gone.
    if (_pumpOwned.contains(tempId) &&
        !_lineOpenFor(_account.userId!, recipientId)) {
      _markMessageFailed(tempId, 'Could not send. Try again.');
      return false;
    }
    _boxInFlight.add(tempId);
    try {
      if (_peersAllPaused(route, recipientId, tempId)) return false;
      final quoted = _quotesGone(replyTo) ? replyTo!.withoutWords : replyTo;
      // Whole ms: the envelope's `ts` and the stored `createdAt` must agree.
      final sentAt = DateTime.fromMillisecondsSinceEpoch(
        DateTime.now().millisecondsSinceEpoch,
        isUtc: true,
      );
      final quote = _boxQuoteOf(quoted);
      final envelope = boxEnvelope(
        content,
        linkPreview: linkPreview,
        messageType: messageType,
        ttl: ttl,
        replyQuote: quote,
        senderListInfo: route.senderListInfo.toJson(),
        msgId: sendToken,
        sentAt: sentAt,
        sentTo: recipientId,
        boxMedia: mediaUrl?.substring(kBoxMediaUrlPrefix.length),
        mediaKey: mediaKey,
        mediaIv: mediaIv,
        mediaDuration: mediaDuration,
        mediaWidth: mediaWidth,
        mediaHeight: mediaHeight,
        mediaThumbHash: mediaThumbHash,
      );
      final ownUserId = _account.userId!;
      final sealed = await _frames.seal(
        route,
        peer: recipientId,
        json: envelope.json,
        copyJson: envelope.copyJson,
      );
      switch (sealed.failure) {
        case SealFailure.noSession:
          e2eFlowLog('BOX_SEND_NO_SESSION', {
            'tempId': tempId,
            ...sealed.detail,
          });
          _markMessageFailed(tempId, 'Could not send. Try again.');
          return false;
        case SealFailure.calmHeld:
          await _holdForGate(recipientId, tempId);
          return false;
        case SealFailure.tooLong:
          _sendNeverGoes.add(tempId);
          e2eFlowLog('BOX_SEND_TOO_LONG', {
            'tempId': tempId,
            ...sealed.detail,
          });
          _markMessageFailed(tempId, 'Message is too long to send.');
          return false;
        case null:
          break;
      }
      final frames = sealed.frames;
      // The identity this message is sealed for: the one the permit stood
      // under (the session's, on a first pin), read now, before any await.
      final sealedFor =
          sealed.permit?.identity ?? _signal.accountAnchorSync(recipientId);
      final localId = await route.outbox.nextLocalId();
      if (localId == null) {
        e2eFlowLog('BOX_SEND_NO_LOCAL_ID', {'tempId': tempId});
        _markMessageFailed(tempId, 'Could not send. Try again.');
        return false;
      }
      final begun = await _beginTry(tempId, sendToken, sentAt);
      if (begun == _Try.sent || begun == _Try.gone) return begun == _Try.sent;
      _boxTempIds.add(tempId);
      final peerFrames = route.targets.length;
      final answers = await _frames.deliver(
        route.outbox,
        recipientId,
        frames,
        peerFrames: peerFrames,
        message: true,
        permit: sealed.permit,
      );
      final owedPeers = <int>{};
      final owedSiblings = <int>{};
      var peerTaken = 0;
      for (var i = 0; i < answers.length; i++) {
        final peerFrame = i < peerFrames;
        if (answers[i] == BoxSendOutcome.taken && peerFrame) peerTaken++;
        if (answers[i].takenOrFull) continue;
        (peerFrame ? owedPeers : owedSiblings).add(frames[i].$1.peerDeviceId);
      }
      e2eFlowLog('BOX_SEND', {
        'tempId': tempId,
        'frames': frames.length,
        'accepted': answers.where((a) => a == BoxSendOutcome.taken).length,
        'peerTaken': peerTaken,
        'full': answers.where((a) => a == BoxSendOutcome.full).length,
      });
      if (peerTaken == 0) {
        final theirs = answers.take(peerFrames);
        if (begun == _Try.first && !theirs.contains(BoxSendOutcome.unknown)) {
          // Nobody can have it: this try leaves no trace.
          _change(tempId, (m) => m.copyWith(clearTriedAt: true));
          _changeKept(tempId, (e) => {...e}..remove(KeptSends.triedAt));
        }
        // Refused for every device of his: there is nothing to wait for.
        if (theirs.every(
          (a) => a == BoxSendOutcome.failed || a == BoxSendOutcome.full,
        )) {
          _sendNeverGoes.add(tempId);
        }
        _markMessageFailed(tempId, 'Could not send. Try again.');
        return false;
      }
      // Signed out, or switched to another account, while the frames were in
      // flight: local ids restart at the same base per account, so nothing of
      // this send may land in the next session's rows, cache or retries.
      if (_account.userId != ownUserId) return true;
      _boxSentSeq[sendToken] = seq;
      // The confirmations owed to this friend ride in the same moment
      // (honest ticks): one burst from this device to him, not two.
      unawaited(
        _signalSender.flushOwed(onlyPeer: recipientId, includeWaiting: true),
      );
      // Deleted, or its chat cleared, while the answer was on its way: the
      // friend has it, here nothing of it comes back.
      if (_userDeletedTempIds.contains(tempId)) return true;
      if (owedPeers.isNotEmpty || owedSiblings.isNotEmpty) {
        _owed.owe(
          'msg|${route.conversationId}|$sendToken',
          seq: _owed.nextSeq(),
          peer: recipientId,
          message: true,
          json: envelope.json,
          copyJson: envelope.copyJson,
          peerDevices: owedPeers,
          siblings: owedSiblings,
        );
      }
      final preview = envelope.linkPreview;
      // Status is the model's default, `sent`: a peer device took it.
      final sent = MessageModel(
        id: localId,
        content: content,
        senderId: ownUserId,
        senderUsername: '',
        conversationId: route.conversationId,
        createdAt: sentAt,
        messageType: messageTypeOfWire(messageType) ?? MessageType.text,
        mediaUrl: mediaUrl,
        mediaKey: mediaKey,
        mediaIv: mediaIv,
        mediaDuration: mediaDuration,
        mediaWidth: mediaWidth,
        mediaHeight: mediaHeight,
        mediaThumbHash: mediaThumbHash,
        // Decision 41: the sender's copy counts from the send.
        disappearAfterSeconds: ttl,
        expiresAt: ttl == null ? null : sentAt.add(Duration(seconds: ttl)),
        tempId: tempId,
        wireId: sendToken,
        // The quote the wire carried (E18a): no words of a message that
        // itself disappears, in RAM or in the record.
        replyTo: quoted != null && quoted.quotedDisappears
            ? ReplyToPreview(
                id: quoted.id,
                content: '',
                senderUsername: quoted.senderUsername,
                messageType: quoted.messageType,
                wireId: quoted.wireId,
                senderId: quoted.senderId,
                quotedDisappears: true,
              )
            : quoted,
        linkPreviewUrl: preview?['url'],
        linkPreviewTitle: preview?['title'],
        linkPreviewImage: preview?['img'],
      );
      final stored = await _storeSent(sent, sealedFor: sealedFor);
      if (await _rows.recordExists(localId) == true) {
        // A peer device took it and our copy is stored: no longer a message
        // that did not go out (decision 104).
        _keptIn.remove(tempId);
        await _kept.drop(ownUserId, tempId);
      } else {
        // Shown from RAM this session. The kept copy stays, so after a
        // restart it comes back red; its retry reuses the wire id and the
        // peer drops the repeat (decision 104). It waits no more: no tab of the
        // app may send it again.
        E2ePersistentDiag.record('BOX_SENT_STORE_UNPROVEN', {'msgId': localId});
        await _kept.setWaiting(ownUserId, tempId, waiting: false);
      }
      // Another account signed in while the record was being stored.
      if (_account.userId != ownUserId) return true;
      if (await _deletedWhileStored(tempId, localId)) return true;
      _showSent(_quotedAsLeft(stored));
      return true;
    } finally {
      _boxInFlight.remove(tempId);
    }
  }

  /// Stores our own message [sent], and answers it as it is stored: without the
  /// words of a quoted message deleted before that or meanwhile.
  Future<MessageModel> _storeSent(MessageModel sent, {String? sealedFor}) async {
    var row = sent;
    while (true) {
      row = _quotedAsLeft(row);
      _rows.cacheDecryption(row.id, row);
      await _records.persist(row, writtenHere: true, sealedFor: sealedFor);
      final quote = row.replyTo;
      if (!_quotesGone(quote) || quote!.content.isEmpty) return row;
    }
  }

  /// [row] without the words of the message it quotes, once that was deleted.
  MessageModel _quotedAsLeft(MessageModel row) => _quotesGone(row.replyTo)
      ? row.copyWith(replyTo: row.replyTo!.withoutWords)
      : row;

  /// Whether [tempId] was deleted while its record [localId] was being stored:
  /// the record goes again.
  Future<bool> _deletedWhileStored(String tempId, int localId) async {
    if (!_userDeletedTempIds.contains(tempId)) return false;
    _timeline.markDeleted(localId);
    await _rows.purgeLocalPlaintext([localId]);
    return true;
  }

  /// Our own message [sent], which a peer device took, takes the place of
  /// its optimistic row, and is the chat's last message (debt until PR 2.5:
  /// the shell's other rows are shown by its own code).
  void _showSent(MessageModel sent) {
    _rowsHeld.remove(sent.tempId);
    _previews.remove(sent.tempId);
    // The active id may lag the opened chat briefly.
    final viewing = _chats.activeConversationId ?? _timeline.openConversationId;
    _timeline.putRow(sent, viewing: viewing, ownUserId: _account.userId);
    _chats.updateLastMessage(sent.conversationId, sent);
    // Our own message shown leaves the friend's typing dots.
    _signalSender.messageShown(sent.conversationId);
    changed.raise();
    // As a received message does: a warm cache of the chat on screen takes
    // the sent row, or a resume (`loadCachedMessages`) would drop the bubble
    // until the records are read again, and close the fullscreen player of a
    // clip just sent.
    if (sent.conversationId == viewing) {
      _updateCacheIfWarm(sent.conversationId);
    }
  }

  /// Our message [sent] takes the place of its unsent row [tempId], standing
  /// where its time belongs: it went out, and no answer of the box said so here.
  void _standsSent(String tempId, MessageModel sent) {
    final shown = _quotedAsLeft(sent);
    _rowsHeld.remove(tempId);
    _previews.remove(tempId);
    _timeline.promote(tempId, shown);
    final last = _chats.lastMessage(shown.conversationId);
    if (last == null || !last.createdAt.isAfter(shown.createdAt)) {
      _chats.updateLastMessage(shown.conversationId, shown);
    }
    changed.raise();
  }

  /// Whether [route] names no device of [peer]: every one is paused with
  /// its probe not yet due (E93a). Then [tempId] fails for a retry with
  /// nothing sealed — the box would refuse it, and the seal alone moves each
  /// device's chain — and never takes the old path (decision 15). A retry
  /// once a probe is due goes to that device.
  bool _peersAllPaused(BoxRoute route, int peer, String tempId) {
    if (route.targets.isNotEmpty) return false;
    _sendNeverGoes.add(tempId);
    e2eFlowLog('BOX_SEND_PEERS_FULL', {'tempId': tempId, 'peer': peer});
    _markMessageFailed(tempId, 'Could not send. Try again.');
    return true;
  }

  // ---------- An attachment ----------

  /// Sends attachment [tempId] to a peer over the box (item 3 / media
  /// wiring, E17a) — the only path an attachment has: the route is decided
  /// BEFORE anything is uploaded, then the file is encrypted whole, padded
  /// to a ladder rung, uploaded ONCE and sent as frames carrying its id
  /// ([_uploadBoxMediaAndSend]).
  ///
  /// A peer with no route, a list that cannot be verified, a refused upload
  /// or no answer fails the row ('Ponów', decisions 19, 31) — never an
  /// upload to the server. So does a reply whose quote cannot be named: it
  /// is never sent without it. Each of those holds the encrypted file for
  /// its retry (E17b); a route that is simply absent holds it too, so the
  /// retry uploads once the peer has one. [bytes] is the plaintext of a first
  /// send; without it this is a retry of an upload that never succeeded: it
  /// uploads the SAME held ciphertext, key and IV. [recording] is a voice
  /// note's plaintext file, deleted once the upload succeeds.
  Future<bool> _sendMediaOverBox({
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
  }) async {
    // The row is not failed under an upload in flight.
    _boxInFlight.add(tempId);
    var noted = false;
    // A retry's is held with its ciphertext, which a sign-out forgets.
    final plainVoice = recording ?? _boxMediaBodies[tempId]?.recording;
    try {
      // Before the first await: the row leaves the open rows once the user
      // opens another chat, and the frames still quote and time it.
      final row = _rowOf(tempId);
      final atSend = (
        replyTo: row?.replyTo,
        ttl: row == null ? effectiveExpiresIn : row.disappearAfterSeconds,
      );
      final outbox = _boxLinks.outbox;
      final addresses = outbox?.addressesFor(recipientId) ?? const {};
      // A send to a friend that has a line of waiting messages, or a pump
      // running, joins the END of it (no overtaking); the held bytes wait in
      // this process.
      final owner = _account.userId;
      final conversationId =
          row?.conversationId ??
          _chats.all
              .where(
                (c) => conv_helpers.getOtherUserId(c, owner) == recipientId,
              )
              .firstOrNull
              ?.id;
      noted = _noteRunningSend(tempId, conversationId);
      if (owner != null &&
          conversationId != null &&
          !_pumpOwned.contains(tempId) &&
          await _friendQueueBusy(owner, recipientId, conversationId)) {
        if (bytes != null) await _holdBoxMedia(tempId, bytes, recording);
        await _holdForGate(recipientId, tempId);
        return false;
      }
      // The route spends the one try a full device gets.
      if (_abandoned(tempId)) return false;
      if (outbox == null || addresses.isEmpty) {
        if (bytes != null) await _holdBoxMedia(tempId, bytes, recording);
        e2eFlowLog('BOX_RETRY_NO_ROUTE', {'tempId': tempId});
        _markMessageFailed(tempId, 'Could not send. Try again.');
        return false;
      }
      final BoxRoute? route;
      try {
        route = await _frames.route(recipientId, outbox, addresses);
      } on Object {
        // The row fails for a retry, which uploads what is held here.
        if (bytes != null) await _holdBoxMedia(tempId, bytes, recording);
        rethrow;
      }
      if (route == null) {
        if (bytes != null) await _holdBoxMedia(tempId, bytes, recording);
        e2eFlowLog('BOX_RETRY_NO_ROUTE', {'tempId': tempId});
        _markMessageFailed(tempId, 'Could not send. Try again.');
        return false;
      }
      final body = bytes != null
          ? await _holdBoxMedia(tempId, bytes, recording)
          : _boxMediaBodies[tempId];
      if (body == null) throw StateError('no held attachment');
      if (_abandoned(tempId)) return false;
      // After the hold: the retry uploads what is held here.
      if (_peersAllPaused(route, recipientId, tempId)) return false;
      // Before the upload: a closed gate (a calm hold, a stale address) takes
      // no file for the old key either.
      if (_frames.permitFor(recipientId, to: route.targets) == null) {
        await _holdForGate(recipientId, tempId);
        return false;
      }
      if (effectiveReplyToId != null && _boxQuoteOf(atSend.replyTo) == null) {
        _sendNeverGoes.add(tempId);
        e2eFlowLog('BOX_MEDIA_NO_QUOTE', {'tempId': tempId});
        _markMessageFailed(tempId, 'Could not send. Try again.');
        return false;
      }
      return await _uploadBoxMediaAndSend(
        route,
        body,
        atSend,
        recipientId: recipientId,
        tempId: tempId,
        messageType: messageType,
        content: content,
        effectiveExpiresIn: effectiveExpiresIn,
        effectiveReplyToId: effectiveReplyToId,
        mediaDuration: mediaDuration,
        mediaWidth: mediaWidth,
        mediaHeight: mediaHeight,
        mediaThumbHash: mediaThumbHash,
      );
    } on Object catch (e) {
      e2eFlowLog('BOX_MEDIA_SEND_FAILED', {
        'tempId': tempId,
        'error': e.runtimeType.toString(),
      });
      _markMessageFailed(tempId, 'Could not send. Try again.');
      return false;
    } finally {
      _boxInFlight.remove(tempId);
      // Nobody will try this one again: its plaintext does not stay.
      if (_abandoned(tempId)) await _deleteRecording(tempId, plainVoice);
      if (noted) _runningSends.remove(tempId);
      _tryEnded(tempId);
    }
  }

  /// Deletes the plaintext [recording] of voice note [tempId], if it is one.
  Future<void> _deleteRecording(String tempId, String? recording) async {
    if (kIsWeb || recording == null) return;
    try {
      await file_utils.deleteFileIfExists(recording);
    } on Object catch (e) {
      // Left behind; the next launch sweeps it (`sweepStalePlaintextTempFiles`).
      e2eFlowLog('BOX_RECORDING_NOT_DELETED', {
        'tempId': tempId,
        'error': e.runtimeType.toString(),
      });
    }
  }

  /// Encrypts [bytes] once for the box and holds them under [tempId] for
  /// every attempt to come (E17b), with the voice note's [recording]; a send
  /// that outlived its sign-out has none, and is not held.
  Future<_BoxMediaBody> _holdBoxMedia(
    String tempId,
    Uint8List bytes,
    String? recording,
  ) async {
    final encrypted = await _mediaCrypto.encrypt(bytes);
    final body = (
      ciphertext: encrypted.ciphertext,
      key: encrypted.keyBase64,
      iv: encrypted.ivBase64,
      recording: recording,
    );
    if (!_abandoned(tempId)) _boxMediaBodies[tempId] = body;
    return body;
  }

  /// Uploads [body] ONCE, padded to a ladder rung, against the FIRST live
  /// peer device's queue, whose daily budget pays (decision 44), then sends
  /// the frames — the same id to every peer device and sibling, quoting and
  /// timed by [atSend] — through the box path of [_encryptAndSend]. The row
  /// names the id before anything else can fail, so a retry re-sends frames
  /// and never uploads again (E17b); the sender keeps its own copy
  /// (decision 40), which replaces a voice note's plaintext recording.
  Future<bool> _uploadBoxMediaAndSend(
    BoxRoute route,
    _BoxMediaBody body,
    _BoxRowAtSend atSend, {
    required int recipientId,
    required String tempId,
    required String messageType,
    required String content,
    int? effectiveExpiresIn,
    int? effectiveReplyToId,
    int? mediaDuration,
    int? mediaWidth,
    int? mediaHeight,
    String? mediaThumbHash,
  }) async {
    // The upload is a write to the friend's queue (its budget pays): it takes
    // its own permit, in the step before it.
    final permit = _frames.permitFor(recipientId, to: [route.targets.first]);
    if (permit == null) {
      await _holdForGate(recipientId, tempId);
      return false;
    }
    final outbox = route.outbox;
    final framed = frameMediaToRung(body.ciphertext);
    final answer = switch (outbox) {
      final BoxFriendGateOutbox gate => await gate.uploadMediaFriend(
        route.targets.first,
        framed,
        permit: permit,
      ),
      _ => await outbox.uploadMedia(route.targets.first, framed),
    };
    // The copy of the file below is filed under the account signed in now.
    if (_abandoned(tempId)) return false;
    final Uint8List id;
    final Uint8List? secret;
    switch (answer) {
      case BoxOk(:final value):
        id = value.id;
        secret = value.deleteSecret;
      case BoxRefused(:final code):
        // quota_exceeded / rate_limited included: 'Ponów' (decision 31).
        e2eFlowLog('BOX_MEDIA_UPLOAD_REFUSED', {
          'tempId': tempId,
          'code': code.wire,
        });
        _markMessageFailed(tempId, 'Could not send. Try again.');
        return false;
      case BoxUnknown(:final reason):
        e2eFlowLog('BOX_MEDIA_UPLOAD_UNKNOWN', {
          'tempId': tempId,
          'reason': reason.name,
        });
        _markMessageFailed(tempId, 'Could not send. Try again.');
        return false;
    }
    _boxMediaBodies.remove(tempId);
    final url = boxMediaUrl(boxB64(id));
    final user = _account.userId;
    // A copy that fails to write is downloaded like anyone's at a restore.
    if (user != null) _boxLinks.media?.keep(user, id, body.ciphertext).ignore();
    // Plan D3: the secret stays on this device, beside the copy; it is not
    // in the record and never in an envelope.
    if (user != null && secret != null) {
      _boxLinks.media?.keepDeleteSecret(user, id, secret).ignore();
    }
    if (_change(
      tempId,
      (m) => m.copyWith(
        mediaUrl: url,
        mediaKey: body.key,
        mediaIv: body.iv,
        mediaDuration: mediaDuration,
        mediaWidth: mediaWidth,
        mediaHeight: mediaHeight,
        mediaThumbHash: mediaThumbHash,
      ),
    )) {
      changed.raise();
    }
    await _deleteRecording(tempId, body.recording);
    return _encryptAndSend(
      recipientId: recipientId,
      content: content,
      tempId: tempId,
      effectiveExpiresIn: effectiveExpiresIn,
      effectiveReplyToId: effectiveReplyToId,
      messageType: messageType,
      mediaUrl: url,
      mediaDuration: mediaDuration,
      mediaKey: body.key,
      mediaIv: body.iv,
      mediaWidth: mediaWidth,
      mediaHeight: mediaHeight,
      mediaThumbHash: mediaThumbHash,
      boxRowAtSend: atSend,
    );
  }

  // ---------- Kicks ----------

  /// A state change that may open the gate for [friend]: its pump looks
  /// again. Synchronous and cheap; a kick while the pump runs makes it look
  /// once more when it is done. [addressChangedDevice]: that device of the
  /// friend had an address stored again under his UNCHANGED pinned identity
  /// (a handoff stored): the pump then also re-sends to that device what it
  /// never confirmed, once ([_resendUnconfirmed]); no other kick does.
  void _kickSendPump(int friend, {int? addressChangedDevice}) {
    final own = _account.userId;
    if (own == null || _account.disposed) return;
    if (addressChangedDevice != null) {
      _markBoxResend(friend, {addressChangedDevice: _boxSendSeq});
    }
    // The gate may have opened for a confirmation owed to this friend too.
    _signalSender.retryOwed(peer: friend);
    _startPump(own, friend);
  }

  void _startPump(int own, int friend) {
    final key = (own, friend);
    if (!_pumping.add(key)) {
      _pumpAgain.add(key);
      return;
    }
    unawaited(_runPump(own, friend));
  }

  /// A state change that concerns every friend (E2E ready, the journal
  /// judged, conversations loaded, a finished list refresh): kicks each
  /// friend that has a waiting message or an owed timer.
  Future<void> _kickAllPumps() async {
    final own = _account.userId;
    if (own == null || !_rows.isWired || _account.disposed) return;
    final waiting = await _kept.waiting(own);
    if (!_account.isLive(own)) return;
    // One kick per friend that has something waiting or an owed timer.
    <int>{
      for (final e in waiting.values) ?_chats.peerOf(e['c'] as int, own: own),
      for (final w in _ramWaiting.values)
        ?_chats.peerOf(w.conversationId, own: own),
      for (final (o, f) in [..._timerOwed, ..._confirmed.keys])
        if (o == own) f,
      // A re-send whose gate or route was not ready waits for such a kick.
      ..._boxResendDue.keys,
    }.forEach(kick);
  }

  // ---------- The pump ----------

  Future<void> _runPump(int own, int friend) async {
    final key = (own, friend);
    try {
      do {
        _pumpAgain.remove(key);
        await _pumpOnce(own, friend);
      } while (_pumpAgain.contains(key) && _account.isLive(own));
    } on Object catch (e) {
      e2eFlowLog('BOX_PUMP_ERROR', {
        'peer': friend,
        'error': e.runtimeType.toString(),
      });
    } finally {
      _pumping.remove(key);
      _pumpAgain.remove(key);
    }
  }

  /// Whether the gate is open for [friend] now: a permit for the addresses a
  /// send would write to, the LIVE devices' (a calm hold, the journal and a
  /// stale address of a live device close it; a stale address of a device
  /// that is not live is no target and must not hold the line). Without a
  /// held list every stored address counts. Null: nothing shuts it, and there
  /// is no address to open it for.
  bool? _gateFor(int friend) {
    final addresses = _boxLinks.outbox?.addressesFor(friend) ?? const {};
    final list = _signal.isWired ? _signal.cachedDeviceList(friend) : null;
    final targets = [
      for (final MapEntry(:key, :value) in addresses.entries)
        if (list == null || list.isLiveDevice(key)) value,
    ];
    if (_frames.permitFor(friend, to: targets) == null) return false;
    return targets.isEmpty ? null : true;
  }

  /// Whether anything can be sent to [friend]. False only when it is known that
  /// nothing can: the contact store is open and holds no address of his, or the
  /// lists of this connect are read and leave no way to him. A message is red
  /// then, and the person sends it again (decision 25; no other place says so
  /// for the line). Null while that can not be known, the gate is shut, or the
  /// address of his new key is still to come: what ends each kicks.
  Future<bool?> _wayTo(int friend, BoxOutbox outbox) async {
    final addresses = outbox.addressesFor(friend);
    if (addresses.isEmpty) {
      // Nobody looks his list up either. Not even a record of him: the store
      // is closed.
      return _boxLinks.friends?.contactOf(friend) == null ? null : false;
    }
    try {
      final way = await _frames.route(friend, outbox, addresses, look: true);
      if (way == null) {
        return _awaitsNewAddress(friend, addresses.values) ? null : false;
      }
    } on Object {
      return null;
    }
    // The state may have moved during the look.
    return (_gateFor(friend) ?? false) ? true : null;
  }

  /// Whether [friend] has a new key whose address did not come yet: all that is
  /// [held] of his is no live device's, and was learned under the key he left.
  bool _awaitsNewAddress(int friend, Iterable<ContactOutbound> held) =>
      _gateFor(friend) == null && _frames.permitFor(friend, to: held) == null;

  /// Whether what waits for [friend] may go over the connection as it is now:
  /// nothing without one, and nothing before what the box held when it came up
  /// is read (C1). His new key may lie there, and what goes under the old one
  /// is lost under one tick; or his receipt for what would go twice. A look
  /// that comes too early is made good then ([caughtUp]).
  bool _lineOpenFor(int own, int friend) {
    switch (_line) {
      case BoxLine.down:
        return false;
      case BoxLine.reading:
        _tooEarly.add((own, friend));
        return false;
      case BoxLine.open:
        return true;
    }
  }

  /// `while the gate is open for the friend and a waiting message exists:
  /// send the oldest`, re-checking the account after every await. Each once in
  /// a pass: a storage that does not take the end of its waiting shows it again.
  Future<void> _pumpOnce(int own, int friend) async {
    final had = <String>{};
    while (_account.isLive(own)) {
      final outbox = _boxLinks.outbox;
      if (!_signal.isE2EReady || outbox == null) return;
      final gate = _gateFor(friend);
      if (!_lineOpenFor(own, friend)) {
        if (_line == BoxLine.reading && gate != false) {
          await _holdByInbox(own, friend);
        }
        return;
      }
      if (gate == false) return;
      if (gate ?? false) {
        await _sendOwedTimer(own, friend);
        await _oweOthers(own, friend);
        if (!_account.isLive(own)) return;
      }
      final line = await _lineOf(own, friend);
      if (!_account.isLive(own)) return;
      await _learnFromOtherTabs(own, friend, {for (final w in line) w.tempId});
      if (!_account.isLive(own)) return;
      final next = line.where((w) => !had.contains(w.tempId)).firstOrNull;
      if (next == null) {
        // Nothing waits, so nothing can be overtaken: the rows the friend
        // never confirmed go again, once per address change.
        final since = (gate ?? false) ? _boxResendDue.remove(friend) : null;
        if (since != null) {
          await _resendUnconfirmed(own, friend, since: since);
        }
        return;
      }
      final way = await _wayTo(friend, outbox);
      if (!_account.isLive(own) || way == null) return;
      had.add(next.tempId);
      if (!way) {
        await _endWaiting(own, next);
        continue;
      }
      switch (await _sendWaiter(own, friend, next)) {
        case _WaiterResult.sent:
          _heldByInbox.remove(next.tempId);
        case _WaiterResult.never:
          await _endWaiting(own, next);
        case _WaiterResult.passing:
          return;
      }
    }
  }

  /// The chat timer a closed gate refused is sent once, now, as it stands.
  Future<void> _sendOwedTimer(int own, int friend) async {
    if (!_timerOwed.remove((own, friend))) return;
    final conv = _chats.all
        .where((c) => conv_helpers.getOtherUserId(c, own) == friend)
        .firstOrNull;
    if (conv == null) return;
    await sendTimer(friend, conv.disappearingTimer, DateTime.now());
  }

  /// Nothing but the inbox holds up [friend]'s line now: what has a timer is
  /// remembered, before the storage destroys its copy.
  Future<void> _holdByInbox(int own, int friend) async {
    final line = await _lineOf(own, friend);
    if (!_account.isLive(own)) return;
    for (final w in line) {
      final record = w.record;
      if (record == null) continue;
      final endsAt = _keptOf(w.conversationId, record, seen: true).endsAt;
      if (endsAt != null) _heldByInbox[w.tempId] = (waiter: w, endsAt: endsAt);
    }
  }

  /// The friend's waiting messages, oldest first: the record's `at` (or the
  /// place it was given when it joined the end), then its tempId. One that the
  /// inbox alone held up when its timer ran out is still among them, as long as
  /// an inbox may take ([kBoxCatchUpLimit]).
  Future<List<_Waiter>> _lineOf(int own, int friend) async {
    if (!_rows.isWired) return const [];
    final records = await _kept.waiting(own);
    final now = clock.now().millisecondsSinceEpoch;
    _heldByInbox.removeWhere(
      (_, held) => held.endsAt + kBoxCatchUpLimit.inMilliseconds < now,
    );
    return [
      for (final MapEntry(:key, :value) in records.entries)
        if (_chats.peerOf(value['c'] as int, own: own) == friend)
          (
            tempId: key,
            conversationId: value['c'] as int,
            order: (value['qa'] as int?) ?? (value['at'] as int),
            record: value,
          ),
      for (final MapEntry(:key, :value) in _ramWaiting.entries)
        if (_chats.peerOf(value.conversationId, own: own) == friend)
          (
            tempId: key,
            conversationId: value.conversationId,
            order: value.at,
            record: null,
          ),
      for (final (:waiter, :endsAt) in _heldByInbox.values)
        if (endsAt <= now &&
            !records.containsKey(waiter.tempId) &&
            _chats.peerOf(waiter.conversationId, own: own) == friend)
          waiter,
    ]..sort(_byWaitingOrder);
  }

  static int _byWaitingOrder(_Waiter a, _Waiter b) {
    final c = a.order.compareTo(b.order);
    return c != 0 ? c : compareTempIds(a.tempId, b.tempId);
  }

  Future<_WaiterResult> _sendWaiter(int own, int friend, _Waiter w) async {
    final tempId = w.tempId;
    final contact = _boxLinks.friends?.contactOf(friend);
    if (contact != null && contact.state != ContactState.friend) {
      return _WaiterResult.never;
    }
    if (_pumpOwned.contains(tempId) ||
        _boxInFlight.contains(tempId) ||
        _emittedSendTempIds.contains(tempId)) {
      return _WaiterResult.passing;
    }
    final rec = w.record;
    if (rec == null) return _sendRamWaiter(own, friend, w);
    final wire = rec['w'];
    final type = rec['type'];
    final content = rec['content'];
    if (wire is! String || type is! String || content is! String) {
      return _WaiterResult.never;
    }
    // Stored already (the app died between the store and the drop, or another
    // tab is at it): the record goes, the message is not sent again.
    if (await _wentAlready(own, tempId, w.conversationId, wire)) {
      return _WaiterResult.sent;
    }
    if (!_account.isLive(own)) return _WaiterResult.passing;
    // The one synchronous flip a Retry shares: from here on nobody else may
    // seal this row.
    if (!_claimWaiter(tempId)) {
      if (!_userDeletedTempIds.contains(tempId)) return _WaiterResult.passing;
      // The person deleted it after the pump read its record: the record
      // goes (again, harmless) and the line goes on without it.
      await _kept.drop(own, tempId);
      return _WaiterResult.sent;
    }
    try {
      _sendNeverGoes.remove(tempId);
      _sendTokenByTempId[tempId] = wire;
      _boxTempIds.add(tempId);
      final ttl = rec['ttl'] is int ? rec['ttl'] as int : null;
      _keptIn[tempId] = _keptOf(w.conversationId, rec, seen: true);
      final reply = rec['reply'];
      final ok = await _encryptAndSend(
        recipientId: friend,
        content: content,
        tempId: tempId,
        effectiveExpiresIn: ttl,
        effectiveReplyToId: rec['replyId'] is int
            ? rec['replyId'] as int
            : null,
        messageType: type,
        mediaUrl: rec['mediaUrl'] as String?,
        mediaDuration: rec['mediaDuration'] as int?,
        mediaKey: rec['mediaKey'] as String?,
        mediaIv: rec['mediaIv'] as String?,
        mediaWidth: rec['mediaWidth'] as int?,
        mediaHeight: rec['mediaHeight'] as int?,
        mediaThumbHash: rec['mediaThumbHash'] as String?,
        boxRowAtSend: (
          replyTo: reply is Map<String, dynamic>
              ? ReplyToPreview.fromJson(reply)
              : null,
          ttl: ttl,
        ),
        waitingRecord: rec,
      );
      if (!_account.isLive(own)) return _WaiterResult.passing;
      if (ok) return _WaiterResult.sent;
      // Deleted while it was being sent: the line goes on without it.
      if (_userDeletedTempIds.contains(tempId)) return _WaiterResult.sent;
      if (_sendNeverGoes.remove(tempId)) return _WaiterResult.never;
      _setRowWaiting(tempId, waiting: true);
      return _WaiterResult.passing;
    } finally {
      _pumpOwned.remove(tempId);
      _boxInFlight.remove(tempId);
      _tryEnded(tempId);
    }
  }

  /// An attachment whose bytes live only in RAM goes through the row's own
  /// retry path. It needs its row and either its held bytes (not uploaded
  /// yet) or the `box:` url and keys the upload gave it (uploaded: only the
  /// frames go, and the row's record names the same url); with neither it can
  /// never go.
  Future<_WaiterResult> _sendRamWaiter(int own, int friend, _Waiter w) async {
    final tempId = w.tempId;
    final row = _rowOf(tempId);
    if (row == null) return _WaiterResult.never;
    final uploaded =
        isBoxMediaUrl(row.mediaUrl) &&
        row.mediaKey != null &&
        row.mediaIv != null;
    if (!uploaded && !_boxMediaBodies.containsKey(tempId)) {
      return _WaiterResult.never;
    }
    _pumpOwned.add(tempId);
    try {
      _sendNeverGoes.remove(tempId);
      final ok = await _retryNow(tempId);
      if (!_account.isLive(own)) return _WaiterResult.passing;
      if (ok) {
        _ramWaiting.remove(tempId);
        return _WaiterResult.sent;
      }
      if (_userDeletedTempIds.contains(tempId)) return _WaiterResult.sent;
      if (_sendNeverGoes.remove(tempId)) return _WaiterResult.never;
      if (_keptIn[tempId]?.seen ?? false) {
        // Its file is up and it has a kept copy: it waits like a text from now
        // on, at the place it has.
        _ramWaiting.remove(tempId);
        await _kept.setWaiting(own, tempId, waiting: true, queuedAt: w.order);
      }
      _setRowWaiting(tempId, waiting: true);
      return _WaiterResult.passing;
    } finally {
      _pumpOwned.remove(tempId);
      _tryEnded(tempId);
    }
  }

  /// Takes [tempId] for the pump in ONE synchronous step: the row flips to
  /// `sending`, so a Retry (which needs a failed row) and a second pump
  /// attempt both stand aside.
  bool _claimWaiter(String tempId) {
    if (_userDeletedTempIds.contains(tempId) ||
        _boxInFlight.contains(tempId) ||
        _emittedSendTempIds.contains(tempId)) {
      return false;
    }
    _pumpOwned.add(tempId);
    _boxInFlight.add(tempId);
    _setRow(
      tempId,
      status: MessageDeliveryStatus.sending,
      waiting: false,
    );
    return true;
  }

  /// Whether unsent [tempId] ([wire]) went out after all: its record is stored,
  /// by another tab of the app or before this one was closed. It stands here as
  /// sent from then on, and nothing keeps it any more.
  Future<bool> _wentAlready(
    int own,
    String tempId,
    int conversationId,
    String wire,
  ) async {
    final sent = (await _records.rowsOf(conversationId))
        .where((r) => r.senderId == own && r.wireId == wire)
        .firstOrNull;
    if (sent == null || !_account.isLive(own)) return false;
    await _kept.drop(own, tempId);
    if (!_account.isLive(own) || _userDeletedTempIds.contains(tempId)) {
      return false;
    }
    _keptIn.remove(tempId);
    _standsSent(tempId, sent);
    return true;
  }

  // ---------- Two tabs of the app ----------

  /// What another tab of the app did with [tempId], which waits here: null when
  /// nothing, as far as this one can tell. One it sent stands here as sent from
  /// now on, and one deleted there leaves here.
  Future<_Elsewhere?> _elsewhere(String tempId) async {
    final own = _account.userId;
    final kept = _keptIn[tempId];
    final wire = _sendTokenByTempId[tempId];
    if (own == null || kept == null || !kept.seen || wire == null) return null;
    final entry = await _kept.entry(own, kept.chat, tempId);
    if (!_account.isLive(own) || _userDeletedTempIds.contains(tempId)) {
      return null;
    }
    if (entry != null) {
      return EncryptionService.boxUnsentWaits(entry)
          ? null
          : _Elsewhere.givenUp;
    }
    if (await _wentAlready(own, tempId, kept.chat, wire)) {
      return _Elsewhere.sent;
    }
    // No delete is one whose own timer ran out, and one that can not be read
    // now.
    final endsAt = kept.endsAt;
    if (endsAt != null && endsAt <= DateTime.now().millisecondsSinceEpoch ||
        !await _kept.works(own) ||
        await _kept.entry(own, kept.chat, tempId) != null ||
        !_account.isLive(own) ||
        _userDeletedTempIds.contains(tempId)) {
      return null;
    }
    _withdraw(tempId, kept.chat, wireId: wire);
    return _Elsewhere.deleted;
  }

  /// What this tab shows as waiting for [friend] and the storage does not
  /// ([inLine]: what it does) was sent, given up or deleted in another tab of
  /// the app: nothing else tells this one.
  Future<void> _learnFromOtherTabs(
    int own,
    int friend,
    Set<String> inLine,
  ) async {
    final kept = {
      for (final MapEntry(key: tempId, value: copy) in _keptIn.entries)
        if (copy.seen &&
            !inLine.contains(tempId) &&
            !_isRunning(tempId) &&
            _chats.peerOf(copy.chat, own: own) == friend)
          tempId: copy.chat,
    };
    if (kept.isEmpty) return;
    final shown = {
      for (final m in [
        ..._timeline.rows,
        for (final chat in kept.values.toSet()) ..._timeline.cached(chat),
      ])
        if (m.waitingToSend && kept.containsKey(m.tempId)) m.tempId!,
    };
    for (final tempId in shown) {
      if (await _elsewhere(tempId) == _Elsewhere.givenUp) {
        _setRowWaiting(tempId, waiting: false);
      }
      if (!_account.isLive(own)) return;
    }
  }

  // ---------- Joining the waiting list ----------

  /// Whether [friend]'s chat has a waiting message or a running pump: a send
  /// then joins the END of the line instead of overtaking.
  Future<bool> _friendQueueBusy(int own, int friend, int conversationId) async {
    if (_pumping.contains((own, friend))) return true;
    if (_ramWaiting.values.any((w) => w.conversationId == conversationId) ||
        _heldByInbox.values.any(
          (held) => held.waiter.conversationId == conversationId,
        )) {
      return true;
    }
    final waiting = await _kept.waiting(own);
    return waiting.values.any((e) => e['c'] == conversationId);
  }

  /// [tempId] to [friend] waits: nothing was sealed or uploaded for it. The
  /// row fails (so delete works), says it waits, and the pump sends it when
  /// the gate opens. [toEnd] gives it a new place at the end of the line (a
  /// Retry on an ordinary failed row while the gate is closed). The line is
  /// that of the account signed in now: a send that outlived its own joins
  /// none.
  Future<void> _holdForGate(
    int friend,
    String tempId, {
    bool toEnd = false,
  }) async {
    if (_abandoned(tempId)) return;
    final own = _account.userId;
    e2eFlowLog('BOX_SEND_WAITS', {'tempId': tempId, 'peer': friend});
    _emittedSendTempIds.remove(tempId);
    // A Retry gave it a new place already; the line and the chat agree on it.
    final place = toEnd ? DateTime.now() : _rowOf(tempId)?.standsAt;
    // One change: a row that waits was never red.
    if (_change(
      tempId,
      (m) => m.copyWith(
        deliveryStatus: MessageDeliveryStatus.failed,
        waitingToSend: true,
        standsAt: place,
      ),
    )) {
      changed.raise();
    }
    if (own == null) return;
    if (_keptIn.containsKey(tempId)) {
      _ramWaiting.remove(tempId);
      await _kept.setWaiting(
        own,
        tempId,
        waiting: true,
        queuedAt: place?.millisecondsSinceEpoch,
      );
    } else {
      final row = _rowOf(tempId);
      final conversationId =
          row?.conversationId ??
          _chats.all
              .where((c) => conv_helpers.getOtherUserId(c, own) == friend)
              .firstOrNull
              ?.id;
      if (conversationId != null) {
        _ramWaiting[tempId] = (
          conversationId: conversationId,
          at: (place ?? row?.createdAt ?? DateTime.now())
              .millisecondsSinceEpoch,
        );
      }
    }
    // The pump's own refusal does not kick itself: that would spin.
    if (_account.userId == own && !_pumpOwned.contains(tempId)) {
      kick(friend);
    }
  }

  /// Retry on a failed row, decided SYNCHRONOUSLY (the status flip of an
  /// ordinary retry must stay in the same step): a waiting row only kicks the
  /// pump; an ordinary one joins the end of the line while the gate is closed
  /// or a line exists (a pump running, a waiting row of the chat on screen).
  /// Null when the retry is an ordinary one; else the work taken over.
  Future<void>? _retryJoinsLine(MessageModel row, int friend) {
    final own = _account.userId;
    if (own == null) return null;
    if (row.waitingToSend) {
      kick(friend);
      return Future<void>.value();
    }
    final addresses = _boxLinks.outbox?.addressesFor(friend) ?? const {};
    final closed = _frames.permitFor(friend, to: addresses.values) == null;
    final busy =
        _pumping.contains((own, friend)) ||
        _ramWaiting.values.any((w) => w.conversationId == row.conversationId) ||
        _timeline.rows.any(
          (m) => m.waitingToSend && m.conversationId == row.conversationId,
        );
    if ((closed || busy) && !_pumpOwned.contains(row.tempId)) {
      return _holdForGate(friend, row.tempId!, toEnd: true);
    }
    return null;
  }

  // ---------- Rows ----------

  void _setRowWaiting(String tempId, {required bool waiting}) => _setRow(
    tempId,
    status: MessageDeliveryStatus.failed,
    waiting: waiting,
  );

  /// False when no chat holds the row: nothing was announced then.
  bool _setRow(
    String tempId, {
    required MessageDeliveryStatus status,
    required bool waiting,
  }) {
    final red = status == MessageDeliveryStatus.failed && !waiting;
    final now = DateTime.now();
    // The row of a chat that was left is not here to say what it was.
    var turnsRed = red;
    final held = _change(tempId, (m) {
      turnsRed = red && m.isOnItsWay;
      return m.copyWith(
        deliveryStatus: status,
        waitingToSend: waiting,
        standsAt: turnsRed ? now : null,
      );
    });
    if (turnsRed) {
      _changeKept(
        tempId,
        (e) => {...e, KeptSends.redAt: now.millisecondsSinceEpoch},
      );
    }
    if (held) changed.raise();
    return held;
  }

  /// The row of [tempId]: the open chat's, or the one held here for a send
  /// whose chat was left.
  MessageModel? _rowOf(String tempId) =>
      _timeline.rowWhere((m) => m.tempId == tempId) ?? _rowsHeld[tempId];

  /// The one way to an unsent row: every chat that shows it, and what is held
  /// here of it. False when no chat holds it.
  bool _change(String tempId, MessageModel Function(MessageModel) update) {
    if (_rowsHeld[tempId] case final row?) _rowsHeld[tempId] = update(row);
    return _timeline.changeUnsent(tempId, update);
  }

  /// [tempId] is being sent again. A waiting one keeps its place; any other
  /// joins the end.
  void _showSending(String tempId) {
    final now = DateTime.now();
    _change(
      tempId,
      (m) => m.copyWith(
        deliveryStatus: MessageDeliveryStatus.sending,
        waitingToSend: false,
        standsAt: m.waitingToSend ? null : now,
      ),
    );
    changed.raise();
  }

  /// The kept copy of [tempId] becomes `change(entry)`, if there is one.
  void _changeKept(
    String tempId,
    Map<String, dynamic>? Function(Map<String, dynamic> entry) change,
  ) {
    final own = _account.userId;
    final kept = _keptIn[tempId];
    if (own == null || kept == null) return;
    _kept.change(own, kept.chat, tempId, change).ignore();
  }

  /// [w] stops waiting and stays an ordinary failed row, which stands at this
  /// time, also in a chat that was not opened yet.
  Future<void> _endWaiting(int own, _Waiter w) async {
    final tempId = w.tempId;
    if (w.record case final record?) {
      _keptIn[tempId] ??= _keptOf(w.conversationId, record, seen: true);
    }
    _ramWaiting.remove(tempId);
    _heldByInbox.remove(tempId);
    _setRowWaiting(tempId, waiting: false);
    await _kept.setWaiting(own, tempId, waiting: false);
  }

  /// The friendship with [friend] ended: everything that waited for it (the
  /// loaded rows, RAM-only attachments and the stored records of its chats,
  /// [conversationIds] adding chats already taken off the list) becomes an
  /// ordinary failed row, the person's to delete or retry. What is owed to
  /// the friend (arrival confirmations, a re-send mark) goes too: a later
  /// friendship, perhaps under a new identity, must not be sent it.
  Future<void> _endWaitingOfFriend(
    int friend,
    Iterable<int> conversationIds,
  ) async {
    final own = _account.userId;
    if (own == null) return;
    _boxResendDue.remove(friend);
    _confirmed.remove((own, friend));
    _signalSender.forgetPeer(friend);
    final owedDropped = _rows.dropBoxOwedOfPeer(own, friend);
    if (owedDropped != null) unawaited(owedDropped);
    final ids = <int>{
      ...conversationIds,
      for (final c in [..._chats.all])
        if (conv_helpers.getOtherUserId(c, own) == friend) c.id,
    };
    _heldByInbox.removeWhere(
      (_, held) => ids.contains(held.waiter.conversationId),
    );
    final ended = <String>{};
    for (final MapEntry(:key, :value) in _ramWaiting.entries.toList()) {
      if (ids.contains(value.conversationId)) {
        _ramWaiting.remove(key);
        ended.add(key);
      }
    }
    for (final m in _timeline.rows) {
      if (m.waitingToSend && ids.contains(m.conversationId)) {
        ended.add(m.tempId!);
      }
    }
    for (final t in ended) {
      _setRowWaiting(t, waiting: false);
    }
    if (!_rows.isWired || ids.isEmpty) return;
    final stored = <String>[];
    final waiting = await _kept.waiting(own);
    for (final MapEntry(:key, :value) in waiting.entries) {
      if (!ids.contains(value['c'])) continue;
      stored.add(key);
      _keptIn[key] ??= _keptOf(value['c'] as int, value, seen: true);
      await _kept.setWaiting(own, key, waiting: false);
    }
    if (_account.userId == own) {
      for (final t in stored) {
        _setRowWaiting(t, waiting: false);
      }
    }
  }

  /// The kept sends of [conversationIds] go, with the state that names
  /// them. Every unsent row of those chats (shown, in their warm cache, or
  /// held nowhere but by a send still running) is marked deleted like a row
  /// the person deleted: a pump that read the record before this ran is
  /// refused by [_claimWaiter], and a send still running (a link preview,
  /// an upload) writes no kept copy when it fails later ([_keepBoxUnsent]).
  Future<void> _dropKeptOfChats(Set<int> conversationIds) async {
    final own = _account.userId;
    if (own == null || conversationIds.isEmpty) return;
    final gone = <String>{};
    for (final MapEntry(:key, :value) in _ramWaiting.entries.toList()) {
      if (conversationIds.contains(value.conversationId)) gone.add(key);
    }
    for (final MapEntry(:key, :value) in _runningSends.entries) {
      if (conversationIds.contains(value.chat)) gone.add(key);
    }
    for (final MapEntry(:key, :value) in _promoting.entries) {
      if (conversationIds.contains(value)) gone.add(key);
    }
    for (final MapEntry(:key, :value) in _rowsHeld.entries) {
      if (conversationIds.contains(value.conversationId)) gone.add(key);
    }
    for (final m in [
      ..._timeline.rows,
      for (final c in conversationIds) ..._timeline.cached(c),
    ]) {
      final tempId = m.tempId;
      if (tempId != null && conversationIds.contains(m.conversationId)) {
        gone.add(tempId);
      }
    }
    // The copy of one may still be on its way into the storage read below.
    final unsent = [
      for (final tempId in gone)
        if (_keptIn.containsKey(tempId) || _isRunning(tempId)) tempId,
    ];
    _forgetKept(gone);
    if (!_rows.isWired) return;
    for (final conversationId in conversationIds) {
      final entries = await _kept.of(own, conversationId);
      if (own != _account.userId) continue;
      _forgetKept(entries.keys);
      for (final tempId in entries.keys) {
        await _kept.drop(own, tempId);
      }
    }
    for (final tempId in unsent) {
      await _kept.drop(own, tempId);
    }
  }

  /// [tempIds] are kept sends of a purged chat: nothing may send, retry or
  /// show them again.
  void _forgetKept(Iterable<String> tempIds) {
    for (final tempId in tempIds) {
      _userDeletedTempIds.add(tempId);
      _cancelDelayedRetry(tempId);
      _ramWaiting.remove(tempId);
      _heldByInbox.remove(tempId);
      _sendNeverGoes.remove(tempId);
      _identityRefusedSendTempIds.remove(tempId);
      _keptIn.remove(tempId);
      _boxTempIds.remove(tempId);
      _sendTokenByTempId.remove(tempId);
      _boxMediaBodies.remove(tempId);
      _confirmedMeanwhile.remove(tempId);
      _rowsHeld.remove(tempId);
      _previews.remove(tempId);
    }
  }

  // ---------- The re-send of unconfirmed rows ----------

  /// The [devices] of [friend] (device id to send number) changed their
  /// address: the pump re-sends to them, once, the rows numbered up to that
  /// number (those above it read the new address themselves). A later mark
  /// of the same device stands: its address changed again.
  void _markBoxResend(int friend, Map<int, int> devices) {
    final due = _boxResendDue[friend] ??= {};
    for (final MapEntry(key: device, value: seq) in devices.entries) {
      due.update(
        device,
        (held) => held > seq ? held : seq,
        ifAbsent: () => seq,
      );
    }
  }

  /// Sends [friend]'s unconfirmed rows again, oldest first, from the pump
  /// (its gate is open and nothing waits), each to the devices of [since]
  /// alone. Same wire id, same send time, content as the record holds it
  /// now (an edit included, though the envelope has no field to say
  /// "edited"), no new sent copy for our siblings. A row's status, place
  /// and look never change: it stays `sent` until a receipt moves it. A
  /// failure stops the pass and changes nothing; the next address change
  /// tries again. A refusal of the gate, or a route that is not ready,
  /// keeps the mark so the next kick that may open it tries again.
  Future<void> _resendUnconfirmed(
    int own,
    int friend, {
    required Map<int, int> since,
  }) async {
    final outbox = _boxLinks.outbox;
    if (!_signal.isWired || outbox == null) return;
    final conversationId = _chats.all
        .where((c) => conv_helpers.getOtherUserId(c, own) == friend)
        .firstOrNull
        ?.id;
    if (conversationId == null) return;
    final records = await _rows.localMessageRecords(conversationId) ?? const {};
    if (!_account.isLive(own)) return;
    final pick = _pickBoxResend(
      records: records,
      own: own,
      deviceId: _signal.ownDeviceId,
      sealedFor: _signal.accountAnchorSync(friend),
      now: DateTime.now(),
      since: since,
      sentSeq: _boxSentSeq,
    );
    var sent = 0;
    var failed = 0;
    try {
      for (final (:id, :record, :devices) in pick.rows) {
        if (!_account.isLive(own)) return;
        if (_timeline.isDeleted(id)) continue;
        switch (await _resendOne(outbox, friend, record, devices)) {
          case _ResendResult.sent:
            sent++;
          case _ResendResult.failed:
            failed++;
          case _ResendResult.notNow:
            // Nothing was sealed: the gate or the route may open later.
            _markBoxResend(friend, since);
            failed++;
        }
        if (failed > 0) break;
      }
    } on Object catch (e) {
      failed++;
      _markBoxResend(friend, since);
      e2eFlowLog('BOX_RESEND_ERROR', {'error': e.runtimeType.toString()});
    }
    if (pick.rows.isNotEmpty || pick.skipped > 0) {
      e2eFlowLog('BOX_RESEND', {
        'rows': pick.rows.length,
        'sent': sent,
        'failed': failed,
        'skipped': pick.skipped,
      });
    }
  }

  Future<_ResendResult> _resendOne(
    BoxOutbox outbox,
    int friend,
    Map<String, dynamic> record,
    Set<int> devices,
  ) async {
    final addresses = outbox.addressesFor(friend);
    if (!_signal.isWired || addresses.isEmpty) return _ResendResult.notNow;
    // Peer devices only: the sent copies our siblings hold are theirs.
    final whole = await _frames.route(
      friend,
      outbox,
      addresses,
      peerOnly: true,
    );
    if (whole == null) return _ResendResult.notNow;
    // Only the devices whose address changed: every other one holds the
    // row, or has it waiting in its queue, and a copy would only fill it.
    final route = (
      outbox: whole.outbox,
      targets: [
        for (final t in whole.targets)
          if (devices.contains(t.peerDeviceId)) t,
      ],
      siblings: whole.siblings,
      conversationId: whole.conversationId,
      senderListInfo: whole.senderListInfo,
      addressed: whole.addressed,
    );
    if (route.targets.isEmpty) return _ResendResult.notNow;
    // The identity moved since the rows were picked: nothing of them goes.
    final sealedFor = record[PlaintextRecordCodec.sealedForKey];
    if (_signal.accountAnchorSync(friend) != sealedFor) {
      return _ResendResult.failed;
    }
    final wire = record[PlaintextRecordCodec.wireIdKey]! as String;
    final createdMs = record[PlaintextRecordCodec.createdAtKey]! as int;
    final type = record['messageType'] as String? ?? 'TEXT';
    final mediaUrl = record['mediaUrl'] as String?;
    final reply = record['replyTo'];
    final previewUrl = record['linkPreviewUrl'] as String?;
    final previewImage = record['linkPreviewImage'] as String?;
    final envelope = boxEnvelope(
      record['content']! as String,
      linkPreview: previewUrl == null
          ? null
          : {
              'url': previewUrl,
              'title': record['linkPreviewTitle'] as String?,
              'img': ?previewImage,
            },
      messageType: type,
      replyQuote: reply is Map<String, dynamic>
          ? _boxQuoteOf(ReplyToPreview.fromJson(reply))
          : null,
      senderListInfo: route.senderListInfo.toJson(),
      msgId: wire,
      sentAt: DateTime.fromMillisecondsSinceEpoch(createdMs, isUtc: true),
      sentTo: friend,
      boxMedia: mediaUrl?.substring(kBoxMediaUrlPrefix.length),
      mediaKey: record['mediaKey'] as String?,
      mediaIv: record['mediaIv'] as String?,
      mediaDuration: record['mediaDuration'] as int?,
      mediaWidth: record['mediaWidth'] as int?,
      mediaHeight: record['mediaHeight'] as int?,
      mediaThumbHash: record['mediaThumbHash'] as String?,
    );
    final sealed = await _frames.seal(
      route,
      peer: friend,
      json: envelope.json,
      copyJson: envelope.copyJson,
    );
    switch (sealed.failure) {
      case SealFailure.calmHeld:
        return _ResendResult.notNow;
      case SealFailure.noSession || SealFailure.tooLong:
        return _ResendResult.failed;
      case null:
        break;
    }
    final answers = await _frames.deliver(
      route.outbox,
      friend,
      sealed.frames,
      peerFrames: route.targets.length,
      message: true,
      permit: sealed.permit,
    );
    return answers.contains(BoxSendOutcome.taken)
        ? _ResendResult.sent
        : _ResendResult.failed;
  }

  // ---------- The kept copies (decision 104) ----------

  /// The rows of [unsent] still unsent once the chat's stored records are
  /// read: a send whose sent record is stored ([sentWires]) loses its kept
  /// copy, and its unsent row if the chat holds one ([heldTempIds]), unless it
  /// is running.
  List<MessageModel> _settleUnsent(
    List<MessageModel> unsent, {
    required Set<String> sentWires,
    required Set<String> heldTempIds,
  }) {
    final user = _account.userId;
    bool went(String tempId) =>
        !_boxInFlight.contains(tempId) &&
        sentWires.contains(_sendTokenByTempId[tempId]);
    final gone = [
      for (final row in unsent)
        if (went(row.tempId!)) row.tempId!,
    ];
    var changes = false;
    for (final tempId in {...gone, ...heldTempIds.where(went)}) {
      changes |= _timeline.removeUnsent(tempId);
    }
    for (final tempId in gone) {
      _keptIn.remove(tempId);
      _boxTempIds.remove(tempId);
      _sendTokenByTempId.remove(tempId);
      if (user != null) _kept.drop(user, tempId).ignore();
    }
    if (changes) changed.raise();
    return [
      for (final row in unsent)
        if (!gone.contains(row.tempId)) row,
    ];
  }

  /// Keeps box send [tempId] of account [owner] on the device until it goes
  /// out or the user deletes it (decision 104): its row's words, time,
  /// timer, quote and an uploaded attachment, with the wire id every retry
  /// re-seals under. Never the words of a quoted message that itself
  /// disappears (E18a). Nothing once [owner] is no longer the signed-in
  /// account: sign-out destroyed that family, and a send still running
  /// then must not write its words back, nor into the next account's.
  Future<void> _keepBoxUnsent(
    String tempId, {
    required int? owner,
    required int conversationId,
    required DateTime createdAt,
    required DateTime? triedAt,
    required String content,
    required String messageType,
    required int? ttl,
    required int? replyToId,
    required ReplyToPreview? replyTo,
    String? mediaUrl,
    String? mediaKey,
    String? mediaIv,
    int? mediaDuration,
    int? mediaWidth,
    int? mediaHeight,
    String? mediaThumbHash,
  }) async {
    // A send that outlived its sign-out writes nothing: its words must not
    // come back after the sweep, nor land in the next account's session.
    // Nor one the person deleted, or whose chat was purged while it ran
    // (#380): the chat made again must not open on it.
    if (owner == null ||
        owner != _account.userId ||
        _userDeletedTempIds.contains(tempId)) {
      return;
    }
    final entry = <String, Object?>{
      'c': conversationId,
      'at': createdAt.millisecondsSinceEpoch,
      'ttl': ?ttl,
      KeptSends.triedAt: ?triedAt?.millisecondsSinceEpoch,
    };
    _keptIn[tempId] = _keptOf(conversationId, entry, seen: false);
    final quoted = _quotesGone(replyTo) ? replyTo!.withoutWords : replyTo;
    final quote = quoted == null
        ? null
        : (quoted.quotedDisappears
                  ? ReplyToPreview(
                      id: quoted.id,
                      content: '',
                      senderUsername: quoted.senderUsername,
                      messageType: quoted.messageType,
                      wireId: quoted.wireId,
                      senderId: quoted.senderId,
                      quotedDisappears: true,
                    )
                  : quoted)
              .toJson();
    final stored = await _kept.save(owner, tempId, {
      ...entry,
      'w': _sendTokenFor(tempId),
      'type': messageType,
      'content': content,
      'replyId': ?replyToId,
      'reply': ?quote,
      'mediaUrl': ?mediaUrl,
      'mediaKey': ?mediaKey,
      'mediaIv': ?mediaIv,
      'mediaDuration': ?mediaDuration,
      'mediaWidth': ?mediaWidth,
      'mediaHeight': ?mediaHeight,
      'mediaThumbHash': ?mediaThumbHash,
    });
    if (stored && _keptIn.containsKey(tempId)) {
      _keptIn[tempId] = _keptOf(conversationId, entry, seen: true);
    }
  }

  static _Kept _keptOf(
    int conversationId,
    Map<String, Object?> entry, {
    required bool seen,
  }) {
    final ttl = entry['ttl'];
    return (
      chat: conversationId,
      endsAt: ttl is int ? (entry['at']! as int) + ttl * 1000 : null,
      seen: seen,
    );
  }

  /// The last look before the first byte of [tempId] ([wire]) goes: whether it
  /// was deleted meanwhile, here or in another tab of the app, or that tab has
  /// sent it. Its kept copy says from now on that the friend may have
  /// it, with [sentAt] as its time: a try whose answer is lost is known by it.
  /// [_Try.first]: this try wrote that; an earlier one's mark stands.
  Future<_Try> _beginTry(
    String tempId,
    String wire,
    DateTime sentAt,
  ) async {
    if (_abandoned(tempId)) return _Try.gone;
    final own = _account.userId;
    if (own != null &&
        await _deletedForEveryone(tempId, (senderId: own, wireId: wire))) {
      return _Try.gone;
    }
    if (_abandoned(tempId)) return _Try.gone;
    final kept = _keptIn[tempId];
    // The row says it from now on too: its bytes may be out while it is deleted.
    var marked = _rowOf(tempId)?.triedAt == null;
    _change(tempId, (m) => m.copyWith(triedAt: m.triedAt ?? sentAt));
    // Of a chat that is not known here nothing is kept.
    if (own == null || kept == null) return marked ? _Try.first : _Try.again;
    Future<bool> mark() => _kept.change(own, kept.chat, tempId, (e) {
      final earlier = e[KeptSends.triedAt];
      if (earlier is! int) {
        return {...e, KeptSends.triedAt: sentAt.millisecondsSinceEpoch};
      }
      // An earlier try, perhaps of another tab: this one is not the first.
      marked = false;
      _change(
        tempId,
        (m) => m.copyWith(
          triedAt: DateTime.fromMillisecondsSinceEpoch(earlier),
        ),
      );
      return null;
    });
    var there = await mark();
    final endsAt = kept.endsAt;
    // No delete is a copy the storage never took (a full one takes the short
    // probe, not the message), one whose own timer ran out on the way, and one
    // that can not be read now: that is asked for again once reading works.
    final couldBeGone =
        kept.seen &&
        (endsAt == null || endsAt > DateTime.now().millisecondsSinceEpoch);
    if (!there && couldBeGone) {
      final works = await _kept.works(own);
      there = !works || await mark();
    }
    if (_abandoned(tempId)) return _Try.gone;
    if (there || !couldBeGone) return marked ? _Try.first : _Try.again;
    if (await _wentAlready(own, tempId, kept.chat, wire)) return _Try.sent;
    if (!_abandoned(tempId)) _withdraw(tempId, kept.chat, wireId: wire);
    return _Try.gone;
  }

  /// Whether [wire], our unsent message [tempId], was deleted for everyone on
  /// another device: it is withdrawn here then.
  Future<bool> _deletedForEveryone(String tempId, WireKey wire) async {
    if (await _rows.boxTombstoned(wire) != true) return false;
    final chat = _keptIn[tempId]?.chat ?? _rowOf(tempId)?.conversationId;
    if (_account.isLive(wire.senderId) && chat != null) _withdraw(tempId, chat);
    return true;
  }

  /// An attempt for [tempId] is over: a confirmation that came meanwhile is
  /// offered again. Nothing while an outer one still runs.
  void _tryEnded(String tempId) {
    if (_isRunning(tempId) || _promoting.containsKey(tempId)) return;
    // Its kept copy shows it from now on. What has none is held on: an
    // attachment that is not on the box, a text the storage did not take.
    if (_keptIn[tempId]?.seen ?? false) _rowsHeld.remove(tempId);
    final held = _confirmedMeanwhile.remove(tempId);
    if (held == null || !_account.isLive(held.own)) return;
    confirmedAgain?.call(
      held.chat,
      held.own,
      held.wire,
      held.status,
      held.by,
    );
  }

  bool _isRunning(String tempId) =>
      _boxInFlight.contains(tempId) ||
      _pumpOwned.contains(tempId) ||
      _runningSends.containsKey(tempId);

  /// Whether the message [quote] names was deleted in this session.
  bool _quotesGone(ReplyToPreview? quote) {
    final sender = quote?.senderId;
    final wire = quote?.wireId;
    return sender != null &&
        wire != null &&
        _goneQuotes.contains((senderId: sender, wireId: wire));
  }

  void _quoteGone(int conversationId, WireKey wire) {
    _goneQuotes.add(wire);
    for (final tempId in [..._rowsHeld.keys]) {
      _rowsHeld[tempId] = _quotedAsLeft(_rowsHeld[tempId]!);
    }
    final own = _account.userId;
    if (own == null || !_rows.isWired) return;
    unawaited(
      _kept.changeEach(own, conversationId, (e) {
        final reply = e['reply'];
        if (reply is! Map<String, dynamic>) return null;
        final quote = ReplyToPreview.fromJson(reply);
        return _quotesGone(quote) && quote.content.isNotEmpty
            ? {...e, 'reply': quote.withoutWords.toJson()}
            : null;
      }),
    );
  }

  /// The box sends of [conversationId] that did not go out (decision 104),
  /// as the red rows they were — `sending` while this session's attempt is
  /// still running — each with its wire id restored and pinned to the box,
  /// so a retry re-seals under it and never takes the old path: a device
  /// may already hold it, and only the box reader drops a repeated wire id.
  Future<List<MessageModel>> _unsentBoxRows(int conversationId) async {
    final own = _account.userId;
    if (own == null) return const [];
    final entries = await _kept.of(own, conversationId);
    final tombstoned = entries.isEmpty
        ? null
        : await _rows.boxTombstoneSnapshot();
    if (own != _account.userId) return const [];
    for (final MapEntry(key: tempId, value: entry) in entries.entries) {
      final wire = entry['w'];
      if (wire is String &&
          (tombstoned?.call((senderId: own, wireId: wire)) ?? false)) {
        _withdraw(tempId, conversationId, wireId: wire);
      }
    }
    return [
      for (final MapEntry(key: tempId, value: entry) in entries.entries)
        if (!_userDeletedTempIds.contains(tempId))
          ?_unsentRow(own, conversationId, tempId, entry),
      // Held by this process alone: an attachment that is not on the box yet.
      for (final MapEntry(key: tempId, value: row) in _rowsHeld.entries)
        if (row.conversationId == conversationId &&
            !entries.containsKey(tempId) &&
            !_abandoned(tempId))
          row,
    ];
  }

  MessageModel? _unsentRow(
    int own,
    int conversationId,
    String tempId,
    Map<String, dynamic> e,
  ) {
    if (e case {
      'at': int(),
      'w': final String wire,
      'content': String(),
      'type': final String type,
    }) {
      if (messageTypeOfWire(type) == null) return null;
      _sendTokenByTempId[tempId] = wire;
      _boxTempIds.add(tempId);
      _keptIn[tempId] = _keptOf(conversationId, e, seen: true);
      return _keptSendModel(
        own,
        conversationId,
        tempId,
        e,
        id: _timeline.nextRowId(),
        status: _isRunning(tempId)
            ? MessageDeliveryStatus.sending
            : MessageDeliveryStatus.failed,
        waiting: EncryptionService.boxUnsentWaits(e) && !_isRunning(tempId),
      );
    }
    return null;
  }

  /// The row a kept send [e] (decision 104) stands for, under [id] and at
  /// [status]; [wireId] only once it is known to have gone out. Null when
  /// [e] is not a readable kept send.
  MessageModel? _keptSendModel(
    int own,
    int conversationId,
    String tempId,
    Map<String, dynamic> e, {
    required int id,
    required MessageDeliveryStatus status,
    bool waiting = false,
    String? wireId,
  }) {
    if (e case {
      'at': final int at,
      'content': final String content,
      'type': final String type,
    }) {
      final messageType = messageTypeOfWire(type);
      if (messageType == null) return null;
      DateTime? time(String key) => switch (e[key]) {
        final int ms => DateTime.fromMillisecondsSinceEpoch(ms),
        _ => null,
      };
      final triedAt = time(KeptSends.triedAt);
      // Gone out: as the friend has it, at the time of the try, not of the tap.
      final createdAt = wireId != null && triedAt != null
          ? triedAt
          : DateTime.fromMillisecondsSinceEpoch(at);
      final ttl = e['ttl'] is int ? e['ttl'] as int : null;
      final reply = e['reply'];
      return MessageModel(
        id: id,
        content: content,
        senderId: own,
        senderUsername: '',
        conversationId: conversationId,
        createdAt: createdAt,
        deliveryStatus: status,
        waitingToSend: waiting,
        standsAt: wireId != null
            ? null
            : waiting
            ? time(EncryptionService.boxUnsentQueuedAtKey)
            : time(KeptSends.redAt),
        triedAt: wireId != null ? null : triedAt,
        wireId: wireId,
        messageType: messageType,
        disappearAfterSeconds: ttl,
        expiresAt: ttl == null ? null : createdAt.add(Duration(seconds: ttl)),
        tempId: tempId,
        replyToMessageId: e['replyId'] is int ? e['replyId'] as int : null,
        replyTo: reply is Map<String, dynamic>
            ? ReplyToPreview.fromJson(reply)
            : null,
        mediaUrl: e['mediaUrl'] as String?,
        mediaKey: e['mediaKey'] as String?,
        mediaIv: e['mediaIv'] as String?,
        mediaDuration: e['mediaDuration'] as int?,
        mediaWidth: e['mediaWidth'] as int?,
        mediaHeight: e['mediaHeight'] as int?,
        mediaThumbHash: e['mediaThumbHash'] as String?,
      );
    }
    return null;
  }

  /// A peer device confirmed [wireId] ([status]: its arrival or read
  /// receipt) while this device holds it only as a send kept as not gone
  /// out (decision 104). Its box answer was lost, yet the frame reached him:
  /// a transport the network dropped flushes what it held once the network
  /// is back, after the send had already timed out (F1 of the 0.2.128
  /// baseline). The peer holds it, so it went out: it becomes our sent
  /// record at [status], the kept copy goes, and its red row is replaced.
  /// It takes the time of the try the friend has, and what no other device
  /// of him and of ours confirmed is owed to them under the same wire id. One
  /// that is being sent now waits for its own answer first ([_tryEnded]).
  /// Never one waiting in line that was never tried, or one the user deleted.
  /// No [PlaintextRecordCodec.sealedForKey] is written: the identity it was
  /// sealed for is not known here, so it is never re-sent automatically.
  /// [kept] is [conversationId]'s kept sends, read once per receipt.
  Future<void> _promoteConfirmedUnsent(
    int conversationId,
    int own,
    String wireId,
    MessageDeliveryStatus status, {
    required Map<String, Map<String, dynamic>> kept,
    required Set<int> by,
  }) async {
    final outbox = _boxLinks.outbox;
    if (!_rows.isWired || outbox == null || own != _account.userId) return;
    final match = kept.entries.where((k) => k.value['w'] == wireId).firstOrNull;
    if (match == null) return;
    final tempId = match.key;
    if (_userDeletedTempIds.contains(tempId)) return;
    _sendTokenByTempId[tempId] = wireId;
    if (confirmedWhileRunning(conversationId, own, wireId, status, by: by)) {
      return;
    }
    if (_emittedSendTempIds.contains(tempId) ||
        (EncryptionService.boxUnsentWaits(match.value) &&
            match.value[KeptSends.triedAt] is! int)) {
      return;
    }
    // The send latch, taken in the step of the checks: while this runs a Retry
    // and the pump stand aside.
    _emittedSendTempIds.add(tempId);
    _promoting[tempId] = conversationId;
    var promoted = false;
    try {
      if (await _deletedForEveryone(tempId, (senderId: own, wireId: wireId))) {
        return;
      }
      final localId = await outbox.nextLocalId();
      if (localId == null ||
          own != _account.userId ||
          _userDeletedTempIds.contains(tempId)) {
        return;
      }
      final sent = _keptSendModel(
        own,
        conversationId,
        tempId,
        match.value,
        id: localId,
        status: status,
        wireId: wireId,
      );
      if (sent == null) return;
      final stored = await _storeSent(sent);
      // Not proven stored: the kept copy stays, and so does the unsent row.
      if (await _rows.recordExists(localId) != true || own != _account.userId) {
        return;
      }
      _keptIn.remove(tempId);
      _ramWaiting.remove(tempId);
      _heldByInbox.remove(tempId);
      _rowsHeld.remove(tempId);
      await _kept.drop(own, tempId);
      if (own != _account.userId || await _deletedWhileStored(tempId, localId)) {
        return;
      }
      promoted = true;
      _boxTempIds.add(tempId);
      e2eFlowLog('BOX_UNSENT_CONFIRMED', {
        'tempId': tempId,
        'to': status.name,
      });
      _standsSent(tempId, stored);
      final friend = _chats.peerOf(conversationId, own: own);
      if (friend != null) {
        (_confirmed[(own, friend)] ??= []).add((
          sent: stored,
          by: by,
          identity: _signal.accountAnchorSync(friend),
        ));
      }
    } finally {
      _promoting.remove(tempId);
      if (own == _account.userId) {
        if (!promoted) {
          _emittedSendTempIds.remove(tempId);
          // A Retry tapped meanwhile showed the clock and was turned away.
          if (!_isRunning(tempId) &&
              _rowOf(tempId)?.deliveryStatus == MessageDeliveryStatus.sending) {
            _markMessageFailed(tempId, 'Could not send. Try again.');
          }
        }
        // The line may have stood still behind it, and what is owed to the
        // other devices goes from there.
        final friend = _chats.peerOf(conversationId, own: own);
        if (friend != null) kick(friend);
      }
      _tryEnded(tempId);
    }
  }

  /// Messages of ours that one device of [friend] confirmed although no box
  /// answer said so: every other device, his and ours, is owed them. One that
  /// has a message drops the repeat by its wire id. Without a route now they
  /// wait for the next look of the pump, in this process.
  Future<void> _oweOthers(int own, int friend) async {
    final outbox = _boxLinks.outbox;
    final due = _confirmed.remove((own, friend));
    if (due == null || outbox == null) return;
    BoxRoute? route;
    try {
      route = await _frames.route(
        friend,
        outbox,
        outbox.addressesFor(friend),
      );
    } on Object catch (e) {
      e2eFlowLog('BOX_CONFIRMED_NO_ROUTE', {
        'peer': friend,
        'error': e.runtimeType.toString(),
      });
    }
    if (!_account.isLive(own)) return;
    if (route == null) {
      (_confirmed[(own, friend)] ??= []).insertAll(0, due);
      return;
    }
    final identity = _signal.accountAnchorSync(friend);
    for (final (:sent, :by, identity: confirmedBy) in due) {
      // His new key gets nothing written before it ([_pickBoxResend]'s rule).
      if (confirmedBy != identity) continue;
      final peers = {for (final t in route.targets) t.peerDeviceId}
        ..removeAll(by);
      final siblings = {for (final s in route.siblings) s.peerDeviceId};
      if (peers.isEmpty && siblings.isEmpty) continue;
      final quote = sent.replyTo;
      final envelope = boxEnvelope(
        sent.content,
        messageType: sent.messageType.name.toUpperCase(),
        ttl: sent.disappearAfterSeconds,
        replyQuote: _boxQuoteOf(
          _quotesGone(quote) ? quote!.withoutWords : quote,
        ),
        senderListInfo: route.senderListInfo.toJson(),
        msgId: sent.wireId!,
        sentAt: sent.createdAt,
        sentTo: friend,
        boxMedia: isBoxMediaUrl(sent.mediaUrl)
            ? sent.mediaUrl!.substring(kBoxMediaUrlPrefix.length)
            : null,
        mediaKey: sent.mediaKey,
        mediaIv: sent.mediaIv,
        mediaDuration: sent.mediaDuration,
        mediaWidth: sent.mediaWidth,
        mediaHeight: sent.mediaHeight,
        mediaThumbHash: sent.mediaThumbHash,
      );
      _owed.owe(
        'msg|${sent.conversationId}|${sent.wireId}',
        seq: _owed.nextSeq(),
        peer: friend,
        message: true,
        json: envelope.json,
        copyJson: envelope.copyJson,
        peerDevices: peers,
        siblings: siblings,
      );
    }
  }

  /// A message of ours that has not gone out (decision 104) has no record:
  /// deleting it drops what this device holds of it, nothing else. One being
  /// sent is marked first, so none of its frames goes any more, or, when they
  /// are out, nothing of it is stored. No reply is written to it any more
  /// ([isGone]).
  void _withdraw(String tempId, int conversationId, {String? wireId}) {
    final own = _account.userId!;
    final wire = _sendTokenByTempId[tempId] ?? wireId;
    final recording = _boxMediaBodies[tempId]?.recording;
    // A running send deletes its own recording when it stops.
    if (!_isRunning(tempId)) _deleteRecording(tempId, recording).ignore();
    _forgetKept([tempId]);
    _timeline.removeUnsent(tempId);
    _kept.drop(own, tempId).ignore();
    withdrawn?.call((
      tempId: tempId,
      conversationId: conversationId,
      wire: wire == null ? null : (senderId: own, wireId: wire),
    ));
    changed.raise();
  }

  Future<void> _withdrawWire(int conversationId, WireKey wire) async {
    final own = _account.userId;
    if (own == null || wire.senderId != own) return;
    final kept = _rows.isWired
        ? await _kept.of(own, conversationId)
        : const <String, Map<String, dynamic>>{};
    if (own != _account.userId) return;
    final gone = {
      // Also one whose frames are out and whose answer is awaited, and one that
      // is being filed as sent.
      for (final MapEntry(key: tempId, value: token)
          in _sendTokenByTempId.entries)
        if (token == wire.wireId &&
            (_keptIn.containsKey(tempId) ||
                _rowsHeld.containsKey(tempId) ||
                _promoting.containsKey(tempId) ||
                _isRunning(tempId)))
          tempId,
      for (final MapEntry(key: tempId, value: entry) in kept.entries)
        if (entry['w'] == wire.wireId) tempId,
    };
    for (final tempId in gone) {
      _withdraw(tempId, conversationId, wireId: wire.wireId);
    }
  }
}
