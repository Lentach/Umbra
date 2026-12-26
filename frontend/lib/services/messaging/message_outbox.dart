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
  /// verdicts, the line as far as the storage has it, the never-goes marks, the
  /// wire ids, the box marks and the kept marks go. What this process alone has
  /// of the account signed in stays in the line. A pump running for the same
  /// account goes on (it reads the records).
  freshConnect,

  /// A same-account reconnect: the send latch and the key-change verdicts
  /// go, a wire id only when no message in the line or on the box has it.
  reconnect,

  /// The shell goes: no timer of the line outlives it.
  dispose,

  /// Sign-out, account deletion and a new device life (`clearAll`):
  /// everything [freshConnect] forgets, the pump's state, the owed timers,
  /// the re-send marks and the sent numbers, and the signed-out account's
  /// kept copies on the device (decision 104). The send counter and the
  /// in-flight set stay.
  signOut,
}

/// Every message this device sends, from its first attempt to the box
/// answer (plan §3 step 2.3, release-3 design §3): the line every message
/// takes its place in and its pump, the send itself, the attachment upload,
/// the failed row and its Retry, the re-send of unconfirmed rows, the kept
/// copies of sends that did not go out (decision 104) and the rows they stand
/// for.
abstract interface class MessageOutbox {
  /// The shell must notify now: a row this outbox owns changed (plan §2
  /// rule 4).
  ShellNotice get changed;

  /// The message takes its place in the line to [recipientId] in this step, and
  /// is kept on the device as waiting (decision 104, #479): the line alone
  /// sends, one at a time and in order, by itself when the connection is back
  /// and after a restart. The answer: true once a device of the friend took it,
  /// false when it is red or gone, null as soon as it has to wait for more than
  /// its turn. [behind]: the picture these words were written under. They go
  /// after it, and never without it.
  Future<bool?> send({
    required int recipientId,
    required String content,
    required String tempId,
    int? effectiveExpiresIn,
    int? effectiveReplyToId,
    String messageType = 'TEXT',
    String? behind,
  });

  /// The file of attachment [tempId], whose place [sendStarted] took. It goes up
  /// first: encrypted once, held, uploaded once, then its frames (E17a, E17b).
  /// Until it is up it waits in this process alone, and is gone with the app.
  /// The answer is that of [send].
  Future<bool?> sendMedia({
    required int recipientId,
    required String tempId,
    required String messageType,
    required Uint8List bytes,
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

  /// Whether a message of ours to [friend] stands in the line.
  bool inLine(int friend);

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

  /// Every piece of state the outbox holds, by name: a reset test reads it
  /// (release-3 design §4). Sets and maps come as the keys they hold; the
  /// send counter as its number.
  @visibleForTesting
  Map<String, Object?> stateForTest();

  /// One entry in every piece of state [stateForTest] names, for account
  /// [own] and [friend]: [tempId] in every tempId-keyed one, the send counter
  /// at 7. The wire ids hold a second entry,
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
/// up on after 2 minutes. A tab that never lets go is passed then; what goes
/// twice for it, the friend's device drops by its wire id.
const Duration kSendTurnWait = Duration(seconds: 150);

/// The longest the line stands still behind what a message needs first: the
/// page of its link (it goes without then), or its file (the ones behind it
/// pass, but not the words written under it).
const Duration kLineWaits = Duration(seconds: 8);

/// The network takes an upload and the connection away together, and chance says
/// which is told first: as long the other may take.
const Duration kBreakToldLate = Duration(seconds: 3);

/// After so many tries without an answer a message is red.
const int kTriesWithoutAnswer = 3;

/// A box that takes none now over a connection that stands (its limits, a fault
/// of its own) is asked again after this, then after twice as long each time.
/// After [kTriesAtBusyBox], some 20 minutes and more than its limits last, the
/// message is red.
const Duration kBoxBusyWait = Duration(seconds: 30);
const int kTriesAtBusyBox = 8;

/// `FriendshipNews.sendTimer`, as the outbox is handed it.
typedef ChatTimerSend =
    Future<void> Function(
      int peer,
      int? seconds,
      DateTime at, {
      required void Function() refused,
    });

/// A message's place in its friend's line, from the tap until it is out, red or
/// deleted: what was written in this process, and what a look at the storage
/// brought (written before the app was closed, or in another tab).
final class _Place {
  _Place({
    required this.tempId,
    required this.own,
    required this.friend,
    required this.chat,
    required this.order,
    this.record,
    this.file,
    this.behind,
    this.tapped,
    this.stored = false,
    this.waits = false,
  });

  final String tempId;
  final int own;
  final int friend;

  /// Its chat. Null when that is not known here: nothing is kept of it then.
  final int? chat;

  /// The time it was written, or of its last tap on Retry.
  final int order;

  /// What its kept copy holds, whether the storage took it or not. Null while
  /// its file is not on the box.
  Map<String, dynamic>? record;

  /// The file that has to go up first; null once it is there.
  _File? file;

  /// The picture these words were written under: they go behind it.
  final String? behind;

  /// Runs while it says that it waits: its own timer ends it then.
  Timer? ends;

  /// The box connection it was tapped on ([BoxLineOutbox.connection]). What
  /// stands in the line when a connection comes up waits for its inbox.
  final int? tapped;

  /// A look at the storage brought it: what became of it before is not known.
  final bool stored;

  /// Whether its row says that it waits. One that shows the clock instead goes
  /// although its own timer ran out behind another one.
  bool waits;

  /// When its own timer runs out (ms), which counts from the writing, for a
  /// file as for a text. Null without one.
  int? get endsAt => switch ((file, record)) {
    (_File(:final at, :final ttl?), _) =>
      at.millisecondsSinceEpoch + ttl * 1000,
    (null, {'at': final int at, 'ttl': final int ttl}) => at + ttl * 1000,
    _ => null,
  };

  bool get timeIsUp {
    final endsAt = this.endsAt;
    return endsAt != null && endsAt <= clock.now().millisecondsSinceEpoch;
  }

  /// Whether the ones behind it wait for it alone: for its file or its page, or
  /// for its next try at the box. Nothing else wakes them when it leaves.
  bool get holdsUp => upload != null || holds != null || again != null;

  /// Whether it was tapped on "Retry" when its own time was over already.
  bool get tappedLate {
    final endsAt = this.endsAt;
    return endsAt != null && endsAt <= order;
  }

  /// Its copy is written, or the storage did not take it.
  Future<void> kept = Future<void>.value();

  /// Its copy is being written: whether the storage takes it is not known yet.
  bool keeping = false;

  /// Its file is going up; this never fails.
  Future<void>? upload;

  /// The ones behind it wait for its file as long as this runs ([kLineWaits]).
  Timer? holds;

  /// They have waited for it long enough.
  bool late = false;

  /// Nothing but the inbox held it up at the last look: the connection works,
  /// and its own timer does not end it (C8).
  bool heldByInbox = false;

  /// Its file is being read or goes up: the end of that makes the pump look.
  bool get onItsWay => upload != null || record == null && file == null;

  /// Tries whose answer never came, and tries the box did not take although the
  /// connection stood; [again] runs until the next one of these.
  int silent = 0;
  int busy = 0;
  Timer? again;

  /// No timer of it runs any more.
  void stop() {
    holds?.cancel();
    ends?.cancel();
    again?.cancel();
  }

  final Completer<bool?> _answer = Completer<bool?>();

  /// True once a device of the friend took it, false when it is red or gone,
  /// null as soon as it has to wait for more than its turn.
  Future<bool?> get answer => _answer.future;

  void answered({required bool? taken}) {
    if (!_answer.isCompleted) _answer.complete(taken);
  }
}

/// An attachment that is not on the box yet: all its message will say. The
/// chat it stands in may be left meanwhile.
final class _File {
  _File({
    required this.type,
    required this.content,
    required this.at,
    this.bytes,
    this.recording,
    this.ttl,
    this.replyToId,
    this.replyTo,
    this.triedAt,
    this.duration,
    this.width,
    this.height,
    this.thumbHash,
  });

  final String type;
  final String content;
  final DateTime at;

  /// The plaintext of a first send, until it is encrypted ([_boxMediaBodies]).
  Uint8List? bytes;

  /// A voice note's plaintext on this device: read when there are no [bytes],
  /// gone once the upload succeeded.
  final String? recording;
  final int? ttl;
  final int? replyToId;
  final ReplyToPreview? replyTo;
  final DateTime? triedAt;
  final int? duration;
  final int? width;
  final int? height;
  final String? thumbHash;
}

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
typedef _Kept = ({int chat, int? endsAt, bool seen, String? under});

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

  /// Nobody got it now, and it may go later (the gate or the route is not
  /// ready, there is no connection): the pass stops and the mark stays.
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
/// is read is made good then ([MessageOutbox.caughtUp]). Only a box that takes
/// none now is asked again by a timer ([kBoxBusyWait]).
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

  /// Friends whose pump runs now; whose pump was kicked while it ran, so it
  /// tries again; and whose line got something new meanwhile, which it looks at.
  final Set<(int, int)> _pumping = {};
  final Set<(int, int)> _pumpAgain = {};
  final Set<(int, int)> _joined = {};

  /// Messages that left the line here, sent or red: a storage that does not
  /// take that shows them as waiting for ever, and they are not taken from it
  /// again.
  final Set<String> _leftHere = {};

  /// Friends whose pump was kicked before what the box held was read
  /// ([BoxLine.reading]): it looks again once that is ([caughtUp]).
  final Set<(int, int)> _tooEarly = {};

  /// tempIds the pump is sending now: they may not be queued again.
  final Set<String> _pumpOwned = {};

  /// The line: every message of ours that is to go to a friend, by tempId. What
  /// the storage did not take, and an attachment whose file is not up, waits
  /// here alone and is gone with the app; its row says so ([waitsInMemory]).
  final Map<String, _Place> _places = {};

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
  Future<bool?> send({
    required int recipientId,
    required String content,
    required String tempId,
    int? effectiveExpiresIn,
    int? effectiveReplyToId,
    String messageType = 'TEXT',
    String? behind,
  }) {
    final own = _account.userId;
    if (own == null || _abandoned(tempId)) return Future.value(false);
    final row = _rowOf(tempId);
    final place = _newPlace(tempId, own, recipientId, behind: behind);
    return _join(
      place
        ..record = _recordOf(
          tempId,
          chat: place.chat,
          at: DateTime.fromMillisecondsSinceEpoch(place.order),
          type: messageType,
          content: content,
          ttl: row == null ? effectiveExpiresIn : row.disappearAfterSeconds,
          triedAt: row?.triedAt,
          replyToId: effectiveReplyToId,
          replyTo: row?.replyTo,
          behind: behind,
        ),
    );
  }

  /// The place of a message written now.
  _Place _newPlace(
    String tempId,
    int own,
    int friend, {
    int? chat,
    String? behind,
  }) {
    final row = _rowOf(tempId);
    return _Place(
      tempId: tempId,
      own: own,
      friend: friend,
      chat: row?.conversationId ?? chat ?? _chatWith(friend, own),
      order: (row?.createdAt ?? DateTime.now()).millisecondsSinceEpoch,
      behind: behind,
      tapped: _tappedOn(own, friend),
    );
  }

  @override
  Future<bool?> sendMedia({
    required int recipientId,
    required String tempId,
    required String messageType,
    required Uint8List bytes,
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
    final own = _account.userId;
    if (own == null || _abandoned(tempId)) {
      _deleteRecording(tempId, recording).ignore();
      return Future.value(false);
    }
    final row = _rowOf(tempId);
    final place = _places[tempId] ?? _newPlace(tempId, own, recipientId);
    return _join(
      place
        ..file = _File(
          type: messageType,
          content: content,
          at: DateTime.fromMillisecondsSinceEpoch(place.order),
          bytes: bytes,
          recording: recording,
          ttl: row == null ? effectiveExpiresIn : row.disappearAfterSeconds,
          replyToId: effectiveReplyToId,
          replyTo: row?.replyTo,
          triedAt: row?.triedAt,
          duration: mediaDuration,
          width: mediaWidth,
          height: mediaHeight,
          thumbHash: mediaThumbHash,
        ),
    );
  }

  @override
  void fail(String tempId, String reason) {
    _markMessageFailed(tempId, reason);
    final place = _places[tempId];
    if (place == null) return;
    _endWaiting(place).ignore();
    _look(place.own, place.friend);
  }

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
  void sendStarted(String tempId, int conversationId) {
    final own = _account.userId;
    if (own == null || !_noteRunningSend(tempId, conversationId)) return;
    final friend = _chats.peerOf(conversationId, own: own);
    if (friend == null) return;
    final place = _newPlace(tempId, own, friend, chat: conversationId);
    _places[tempId] = place;
    _hold(place);
  }

  @override
  void sendEnded(String tempId) {
    _runningSends.remove(tempId);
    _tryEnded(tempId);
  }

  @override
  bool inLine(int friend) => _places.values.any((p) => p.friend == friend);

  @override
  bool get busy =>
      _held > 0 ||
      _runningSends.isNotEmpty ||
      _places.keys.any(_onlyHere);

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
    for (final place in _places.values) ?place.chat,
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
  bool waitsInMemory(String? tempId) =>
      _onlyHere(tempId) && !(_places[tempId]?.keeping ?? false);

  /// Whether this process alone has the message [tempId], also while its copy is
  /// being written.
  bool _onlyHere(String? tempId) =>
      _places.containsKey(tempId) && !(_keptIn[tempId]?.seen ?? false);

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
        // The rows are gone with this clear, and the line is read again from
        // the storage; a pump running for the same account goes on.
        _leaveLine();
        _leftHere.clear();
        _sendNeverGoes.clear();
        // What only this process has stays in the line, with its row and its
        // wire id: the first connection comes after a start without one.
        bool gone(String tempId) => !_places.containsKey(tempId);
        _sendTokenByTempId.removeWhere((tempId, _) => gone(tempId));
        _boxTempIds.removeWhere(gone);
        _keptIn.removeWhere((tempId, _) => gone(tempId));
        _boxMediaBodies.removeWhere((tempId, _) => gone(tempId));
        _confirmedMeanwhile.clear();
        _rowsHeld.removeWhere((tempId, _) => gone(tempId));
        _previews.clear();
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
              !_boxTempIds.contains(tempId) &&
              !_keptIn.containsKey(tempId) &&
              !_places.containsKey(tempId),
        );
      case OutboxReset.dispose:
        for (final place in _places.values) {
          place.stop();
        }
      case OutboxReset.signOut:
        _emittedSendTempIds.clear();
        _identityRefusedSendTempIds.clear();
        _pumping.clear();
        _pumpAgain.clear();
        _joined.clear();
        _tooEarly.clear();
        _pumpOwned.clear();
        _leaveLine(all: true);
        _leftHere.clear();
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
    }
  }

  /// Nobody stands in the line any more, and who asked is answered. Unless
  /// [all] go, what only this process has of the account signed in stays.
  void _leaveLine({bool all = false}) {
    for (final place in [..._places.values]) {
      if (!all && _account.isLive(place.own) && _onlyHere(place.tempId)) {
        continue;
      }
      _gone(place);
    }
  }

  /// [place] is out of the line: [taken] by the box, or red, gone, ended.
  void _leave(_Place place, {required bool taken}) {
    place.stop();
    // Not one that took its place since: it was tapped on Retry.
    if (identical(_places[place.tempId], place)) {
      _places.remove(place.tempId);
      _leftHere.add(place.tempId);
    }
    place.answered(taken: taken);
  }

  /// The words written under the picture [tempId], as long as they are in line.
  List<_Place> _wordsUnder(String tempId) => [
    for (final place in _places.values)
      if (place.behind == tempId) place,
  ];

  /// Nobody sends [place] any more: the recording it was made of does not stay.
  /// One that goes up deletes its own at its end.
  void _gone(_Place place) {
    _leave(place, taken: false);
    if (place.upload != null) return;
    _deleteRecording(place.tempId, place.file?.recording).ignore();
  }

  @override
  MediaCryptoService get mediaCrypto => _mediaCrypto;

  @override
  set mediaCrypto(MediaCryptoService crypto) => _mediaCrypto = crypto;

  @override
  void markRefusedForIdentityForTest(String tempId) =>
      _identityRefusedSendTempIds.add(tempId);

  @override
  Map<String, Object?> stateForTest() => {
    'emitted': {..._emittedSendTempIds},
    'refused': {..._identityRefusedSendTempIds},
    'pumping': {..._pumping},
    'pumpAgain': {..._pumpAgain},
    'joined': {..._joined},
    'leftHere': {..._leftHere},
    'pumpOwned': {..._pumpOwned},
    'places': {..._places.keys},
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
    'previews': {..._previews.keys},
    'mediaBodies': {..._boxMediaBodies.keys},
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
    _joined.add((own, friend));
    _leftHere.add(tempId);
    _tooEarly.add((own, friend));
    _previews[tempId] = null;
    _pumpOwned.add(tempId);
    _places[tempId] = _Place(
      tempId: tempId,
      own: own,
      friend: friend,
      chat: 0,
      order: 0,
    );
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
    _keptIn[tempId] = (chat: 0, endsAt: null, seen: true, under: null);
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
  }

  /// The warm cache of [conversationId] takes its open rows, when it is warm.
  void _updateCacheIfWarm(int conversationId) =>
      _timeline.refreshCacheIfWarm(conversationId, DateTime.now());

  // ---------- Retry ----------

  /// A tap on Retry: the message goes to the end of the line, from its row. One
  /// that waits keeps its place, and the pump looks.
  Future<void> _retryFailed(String tempId) async {
    final own = _account.userId;
    final row = _timeline.rowWhere((m) => m.tempId == tempId);
    if (own == null || row?.deliveryStatus != MessageDeliveryStatus.failed) {
      return;
    }
    final friend = _chats.peerOf(row!.conversationId, own: own);
    if (friend == null) return;
    if (row.waitingToSend) {
      kick(friend);
      return;
    }
    final now = DateTime.now();
    // Words tapped again after their picture still go behind it, not past it.
    final under = _keptIn[tempId]?.under;
    final behind = _places.containsKey(under) ? under : null;
    final (record, file) = _sentAgain(row, tempId, now, behind: behind);
    if (record == null && file == null) return;
    _showSending(tempId);
    await _join(
      _Place(
        tempId: tempId,
        own: own,
        friend: friend,
        chat: row.conversationId,
        order: now.millisecondsSinceEpoch,
        behind: behind,
        tapped: _tappedOn(own, friend),
        record: record,
        file: file,
      ),
    );
  }

  /// What goes of red [row] when it is sent again [now]: its record, or the file
  /// that has to go up first. Neither when it says nothing any more, or its file
  /// is gone with the app that held it.
  (Map<String, dynamic>?, _File?) _sentAgain(
    MessageModel row,
    String tempId,
    DateTime now, {
    String? behind,
  }) {
    final type = row.messageType.name.toUpperCase();
    final url = row.mediaUrl;
    final uploaded = isBoxMediaUrl(url);
    final words = switch (row.messageType) {
      MessageType.text => row.content.isNotEmpty,
      MessageType.ping => true,
      // Its file is on the box: only the frames go, with all they say of it.
      _ => uploaded && row.mediaKey != null && row.mediaIv != null,
    };
    if (words) {
      return (
        {
          ..._recordOf(
            tempId,
            chat: row.conversationId,
            at: row.createdAt,
            type: type,
            content: row.content,
            ttl: row.disappearAfterSeconds,
            triedAt: row.triedAt,
            replyToId: row.replyToMessageId,
            replyTo: row.replyTo,
            behind: behind,
            media: uploaded
                ? {
                    'mediaUrl': url,
                    'mediaKey': row.mediaKey,
                    'mediaIv': row.mediaIv,
                    'mediaDuration': ?row.mediaDuration,
                    'mediaWidth': ?row.mediaWidth,
                    'mediaHeight': ?row.mediaHeight,
                    'mediaThumbHash': ?row.mediaThumbHash,
                  }
                : const {},
          ),
          EncryptionService.boxUnsentQueuedAtKey: now.millisecondsSinceEpoch,
        },
        null,
      );
    }
    // Encrypted already (E17b): the same ciphertext, key and IV go up again. A
    // voice note that failed before its file was read is read from there.
    final recording =
        row.messageType == MessageType.voice &&
            url != null &&
            url.isNotEmpty &&
            !uploaded
        ? url
        : null;
    if (uploaded ||
        row.messageType == MessageType.text ||
        (recording == null && !_boxMediaBodies.containsKey(tempId))) {
      return (null, null);
    }
    return (
      null,
      _File(
        type: type,
        content: row.content,
        at: row.createdAt,
        recording: recording,
        ttl: row.disappearAfterSeconds,
        replyToId: row.replyToMessageId,
        replyTo: row.replyTo,
        triedAt: row.triedAt,
        duration: row.mediaDuration,
        width: row.mediaWidth,
        height: row.mediaHeight,
        thumbHash: row.mediaThumbHash,
      ),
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

  /// One try of [place], by the pump alone: over the box, the only way
  /// (decision 15). True when a device of the friend took it. Else its row says
  /// that it waits, or is red when nothing makes it go later
  /// ([_sendNeverGoes]).
  Future<bool> _encryptAndSend(_Place place) async {
    final _Place(:tempId, :own, :friend, record: said!) = place;
    final type = said['type'] as String;
    final content = said['content'] as String;
    e2eFlowLog('SEND_START', {
      'recipientId': friend,
      'messageType': type,
      'tempId': tempId,
    });
    // Exactly once per tempId: a second attempt for the same message must not
    // even ENCRYPT (each encrypt advances the Double Ratchet and hands the
    // recipient a duplicate they may fail on). Released by
    // [_markMessageFailed].
    if (!_emittedSendTempIds.add(tempId)) {
      e2eFlowLog('SEND_DUPLICATE_BLOCKED', {
        'recipientId': friend,
        'tempId': tempId,
      });
      return false;
    }
    // This attempt has not been refused yet: a retry that fails for a different
    // reason (or succeeds) stops claiming the peer's keys changed.
    _identityRefusedSendTempIds.remove(tempId);
    final noted = _noteRunningSend(tempId, place.chat);
    var routed = false;
    try {
      // Nobody waits for a page while this tab has the turn.
      final linkPreview = await _previewOf(tempId, type, content);

      Future<bool> overBox() async {
        switch (await _elsewhere(tempId)) {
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
        if (_abandoned(tempId)) return false;
        // The route starts no lookup, but it spends the one try a full device
        // gets: not without a connection.
        if (!_mayGo(place)) {
          _markMessageFailed(tempId, 'Could not send. Try again.');
          return false;
        }
        final outbox = _boxLinks.outbox;
        // Numbered BEFORE the addresses are read: a handoff stored later than
        // this number may not have reached this send's route, so the re-send
        // keeps it (`_boxResendDue`); a number taken after the read could
        // exclude a row that was sealed for the old address.
        final sendNumber = ++_boxSendSeq;
        final addresses = outbox?.addressesFor(friend) ?? const {};
        // A reply whose quote cannot be named would go without it.
        if (said['replyId'] is int && _boxQuoteOf(_quoteIn(said)) == null) {
          _sendNeverGoes.add(tempId);
        } else if (outbox != null && addresses.isNotEmpty) {
          final route = await _frames.route(friend, outbox, addresses);
          if (route != null) {
            routed = true;
            final ok = await _sendOverBox(
              route,
              place,
              linkPreview: linkPreview,
              seq: sendNumber,
            );
            // Written while this tab has the turn: the next one would send it
            // once more.
            if (!ok && _sendNeverGoes.contains(tempId)) {
              await _kept.setWaiting(own, tempId, waiting: false);
            }
            return ok;
          }
        }
        e2eFlowLog('BOX_RETRY_NO_ROUTE', {'tempId': tempId});
        _markMessageFailed(tempId, 'Could not send. Try again.');
        return false;
      }

      // Awaited: a throw must reach this try's failure handling.
      return await _inTurn(own, friend, overBox);
    } catch (e) {
      // A sign-out fails what the send waited for. The log is kept over a
      // sign-out, and must not name this account's friend after it.
      if (_abandoned(tempId)) return false;
      _signal.clearPendingPreKeyFetch(friend);
      debugPrint('[E2E] Encryption failed: $e');
      E2ePersistentDiag.record('SEND_FAIL', {
        'recipientId': friend,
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
      // A list that was not looked up comes, and kicks. Nothing says when a
      // seal that failed would do better, or a refused key fit: it is red.
      if (routed) _sendNeverGoes.add(tempId);
      _markMessageFailed(tempId, 'Cannot send encrypted message.');
      return false;
    } finally {
      if (noted) _runningSends.remove(tempId);
    }
  }

  /// The link preview of unsent text [tempId], null when it has no link, or the
  /// page gives none within [kLineWaits]. It is asked for once, whatever comes:
  /// every try of a message that waits would tell our server the same address
  /// again, and hold up the ones behind it.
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
        preview = await _api
            .fetchLinkPreview(
              _account.token!,
              LinkPreviewService.stripFragment(firstUrl),
            )
            .timeout(kLineWaits, onTimeout: () => null);
        // Preview is for the link as written: restore the full URL so
        // the preview-card tap keeps the fragment (note key).
        if (preview != null) preview['url'] = firstUrl;
        if (preview != null) {
          preview = await LinkPreviewThumb.fromBackend(preview);
        }
      } else {
        preview = await LinkPreviewService.fetchPreview(
          content,
        ).timeout(kLineWaits, onTimeout: () => null);
      }
    } catch (e) {
      debugPrint('[E2E] Link preview fetch failed (non-fatal): $e');
    }
    if (!_abandoned(tempId)) _previews[tempId] = preview;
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
    final waits =
        _pumpOwned.contains(tempId) && !_sendNeverGoes.contains(tempId);
    if (waits) _places[tempId]?.waits = true;
    final told = _setRow(
      tempId,
      status: MessageDeliveryStatus.failed,
      waiting: waits,
    );
    if (!told) changed.raise();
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
    BoxRoute route,
    _Place place, {
    required int seq,
    Map<String, String?>? linkPreview,
  }) async {
    final _Place(:tempId, :friend, record: said!) = place;
    // After the last wait before the seal, the route's: the account signed in
    // at that moment is the one that seals.
    if (_abandoned(tempId)) return false;
    // One from the line waited for a page and for its turn: the connection may
    // be a new one by now, or gone.
    if (!_mayGo(place)) {
      _markMessageFailed(tempId, 'Could not send. Try again.');
      return false;
    }
    _boxInFlight.add(tempId);
    try {
      if (_peersAllPaused(route, friend, tempId)) return false;
      final content = said['content'] as String;
      final messageType = said['type'] as String;
      final sendToken = said['w'] as String;
      final ttl = said['ttl'] as int?;
      final mediaUrl = said['mediaUrl'] as String?;
      final mediaKey = said['mediaKey'] as String?;
      final mediaIv = said['mediaIv'] as String?;
      final mediaDuration = said['mediaDuration'] as int?;
      final mediaWidth = said['mediaWidth'] as int?;
      final mediaHeight = said['mediaHeight'] as int?;
      final mediaThumbHash = said['mediaThumbHash'] as String?;
      final replyTo = _quoteIn(said);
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
        sentTo: friend,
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
        peer: friend,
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
          e2eFlowLog('BOX_SEND_WAITS', {'tempId': tempId, 'peer': friend});
          _markMessageFailed(tempId, 'Could not send. Try again.');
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
          sealed.permit?.identity ?? _signal.accountAnchorSync(friend);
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
        friend,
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
        // Tried often enough: nobody says why it has no answer.
        if (theirs.contains(BoxSendOutcome.unknown) &&
                ++place.silent >= kTriesWithoutAnswer ||
            place.busy >= kTriesAtBusyBox - 1 && _line == BoxLine.open) {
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
        _signalSender.flushOwed(onlyPeer: friend, includeWaiting: true),
      );
      // Deleted, or its chat cleared, while the answer was on its way: the
      // friend has it, here nothing of it comes back.
      if (_userDeletedTempIds.contains(tempId)) return true;
      if (owedPeers.isNotEmpty || owedSiblings.isNotEmpty) {
        _owed.owe(
          'msg|${route.conversationId}|$sendToken',
          seq: _owed.nextSeq(),
          peer: friend,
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

  /// Lets the file of [place] go up (item 3 / media wiring, E17a), outside the
  /// turn: its message is in the line all the while, and takes its place when
  /// the file is there. A file that could not go up now stays; one that never
  /// can is red, and the words under it with it.
  Future<void> _putUp(_Place place) async {
    final _Place(:tempId, :own, :friend) = place;
    final file = place.file!;
    final recording = file.recording;
    final connection = _connection;
    bool? up;
    try {
      up = await _uploadOf(place, file);
    } on Object catch (e) {
      e2eFlowLog('BOX_MEDIA_SEND_FAILED', {
        'tempId': tempId,
        'error': e.runtimeType.toString(),
      });
      // Not for want of a connection: it would go up again at every wake-up,
      // and the ones behind it wait (C5).
      up = _line == BoxLine.down ? null : false;
    }
    place
      ..upload = null
      ..holds?.cancel()
      ..holds = null;
    if (_leftLine(place)) {
      // Nobody will try this one again: its plaintext does not stay.
      if (up != true) await _deleteRecording(tempId, recording);
      return;
    }
    if (up == false) await _endWaiting(place);
    if (up != null) {
      _look(own, friend);
    } else if (_connection != connection) {
      // The upload has a connection of its own and may hear late of the break:
      // the wake-ups of the next one met a file on its way, and are used up.
      _startPump(own, friend);
    } else {
      // No connection, the gate shut, no way to him known: the end of that wakes
      // the line.
      _wait(_placesOf(own, friend));
    }
  }

  /// Puts [file] on the box for [place]: the route is decided before anything
  /// is uploaded, then the file is encrypted whole, padded to a ladder rung and
  /// uploaded ONCE, against the FIRST live peer device's queue, whose daily
  /// budget pays (decision 44). True once it is there and the place says all its
  /// message carries; every later try sends frames alone (E17b). False when it
  /// can not go: no way to him, every queue of his full, a quote that can not be
  /// named, a refusal or no answer over a connection that stands (decisions 19,
  /// 31). Null: later.
  Future<bool?> _uploadOf(_Place place, _File file) async {
    final _Place(:tempId, :friend) = place;
    final outbox = _boxLinks.outbox;
    if (outbox == null) return null;
    final named = file.replyToId == null || _boxQuoteOf(file.replyTo) != null;
    if (!named) e2eFlowLog('BOX_MEDIA_NO_QUOTE', {'tempId': tempId});
    final way = named ? await _wayTo(friend, outbox) : false;
    if (way == null) return null;
    // Held before it turns red as well: Retry has nothing else to send.
    final body = await _bodyOf(place, file);
    if (!way) return false;
    final route = await _frames.route(
      friend,
      outbox,
      outbox.addressesFor(friend),
      look: true,
    );
    if (_leftLine(place) || route == null) return null;
    if (route.targets.isEmpty) return false;
    // The upload is a write to the friend's queue: it takes its own permit, in
    // the step before it. A gate shut now takes no file for the old key either.
    final to = route.targets.first;
    final permit = _frames.permitFor(friend, to: [to]);
    if (permit == null) return null;
    _goOn(_placesOf(place.own, friend));
    final framed = frameMediaToRung(body.ciphertext);
    final connection = _connection;
    final answer = switch (outbox) {
      final BoxFriendGateOutbox gate => await gate.uploadMediaFriend(
        to,
        framed,
        permit: permit,
      ),
      _ => await outbox.uploadMedia(to, framed),
    };
    // The copy of the file below is filed under the account signed in now.
    if (_leftLine(place)) return null;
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
        return false;
      case BoxUnknown(:final reason):
        e2eFlowLog('BOX_MEDIA_UPLOAD_UNKNOWN', {
          'tempId': tempId,
          'reason': reason.name,
        });
        if (reason == BoxUnknownReason.offline && _line != BoxLine.down) {
          await Future<void>.delayed(kBreakToldLate);
        }
        final stands = _line != BoxLine.down && _connection == connection;
        return stands ? false : null;
    }
    _boxMediaBodies.remove(tempId);
    final url = boxMediaUrl(boxB64(id));
    // A copy that fails to write is downloaded like anyone's at a restore.
    _boxLinks.media?.keep(place.own, id, body.ciphertext).ignore();
    // Plan D3: the secret stays on this device, beside the copy; it is not
    // in the record and never in an envelope.
    if (secret != null) {
      _boxLinks.media?.keepDeleteSecret(place.own, id, secret).ignore();
    }
    if (_change(
      tempId,
      (m) => m.copyWith(
        mediaUrl: url,
        mediaKey: body.key,
        mediaIv: body.iv,
        mediaDuration: file.duration,
        mediaWidth: file.width,
        mediaHeight: file.height,
        mediaThumbHash: file.thumbHash,
      ),
    )) {
      changed.raise();
    }
    place
      ..file = null
      ..record = {
        ..._recordOf(
          tempId,
          chat: place.chat,
          at: file.at,
          type: file.type,
          content: file.content,
          ttl: file.ttl,
          triedAt: file.triedAt,
          replyToId: file.replyToId,
          replyTo: file.replyTo,
          media: {
            'mediaUrl': url,
            'mediaKey': body.key,
            'mediaIv': body.iv,
            'mediaDuration': ?file.duration,
            'mediaWidth': ?file.width,
            'mediaHeight': ?file.height,
            'mediaThumbHash': ?file.thumbHash,
          },
        ),
        // Tapped on Retry: its place is not where it was written.
        if (place.order != file.at.millisecondsSinceEpoch)
          EncryptionService.boxUnsentQueuedAtKey: place.order,
      }
      ..kept = _keep(place);
    // The words written under it are kept as waiting from now on: without it
    // they would have gone alone after a restart.
    for (final words in _wordsUnder(tempId)) {
      words.kept = _keep(words);
    }
    await _deleteRecording(tempId, body.recording);
    return true;
  }

  /// The encrypted file of [place]: the one every try before it took, or [file]
  /// encrypted now.
  Future<_BoxMediaBody> _bodyOf(_Place place, _File file) async {
    if (_boxMediaBodies[place.tempId] case final held?) return held;
    final recording = file.recording;
    var bytes = file.bytes;
    if (bytes == null) {
      if (recording == null) throw StateError('no held attachment');
      bytes = Uint8List.fromList(await file_utils.readFileBytes(recording));
      if (bytes.length > MediaCryptoService.maxBytes) {
        throw StateError('voice file too large');
      }
    }
    final body = await _holdBoxMedia(place, bytes, recording);
    file.bytes = null;
    return body;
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

  /// Encrypts [bytes] once for the box and holds them for [place] and
  /// every attempt to come (E17b), with the voice note's [recording]; a send
  /// that outlived its sign-out has none, and is not held.
  Future<_BoxMediaBody> _holdBoxMedia(
    _Place place,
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
    if (!_leftLine(place)) _boxMediaBodies[place.tempId] = body;
    return body;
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
    if (!_look(own, friend)) _pumpAgain.add((own, friend));
  }

  /// [friend]'s line has something new: a pump that runs sees it before its
  /// end, without another try of what it had. False when one runs.
  bool _look(int own, int friend) {
    final key = (own, friend);
    if (!_pumping.add(key)) {
      _joined.add(key);
      return false;
    }
    unawaited(_runPump(own, friend));
    return true;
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
      for (final place in _places.values)
        if (place.own == own) place.friend,
      for (final (o, f) in [..._timerOwed, ..._confirmed.keys])
        if (o == own) f,
      // A re-send whose gate or route was not ready waits for such a kick.
      ..._boxResendDue.keys,
    }.forEach(kick);
  }

  // ---------- The pump ----------

  Future<void> _runPump(int own, int friend) async {
    final key = (own, friend);
    var stands = true;
    try {
      do {
        _pumpAgain.remove(key);
        _joined.remove(key);
        stands = await _pumpOnce(own, friend);
      } while (_account.isLive(own) &&
          (_pumpAgain.contains(key) || !stands && _joined.contains(key)));
    } on Object catch (e) {
      stands = true;
      e2eFlowLog('BOX_PUMP_ERROR', {
        'peer': friend,
        'error': e.runtimeType.toString(),
      });
    } finally {
      _pumping.remove(key);
      _pumpAgain.remove(key);
      _joined.remove(key);
      if (stands) _wait(_placesOf(own, friend));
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

  /// The box connection there is, or was last ([BoxLineOutbox.connection]).
  int? get _connection => switch (_boxLinks.outbox) {
    BoxLineOutbox(:final connection) => connection,
    _ => null,
  };

  /// Whether [place] may go over the connection as it is now: nothing without
  /// one, and nothing that stood in the line when it came up before what the box
  /// held then is read (C1). His new key may lie there, and what goes under the
  /// old one is lost under one tick; or his receipt for what would go twice. A
  /// look that comes too early is made good then ([caughtUp]).
  bool _mayGo(_Place place) {
    switch (_line) {
      case BoxLine.down:
        return false;
      case BoxLine.reading:
        _tooEarly.add((place.own, place.friend));
        return place.tapped != null && place.tapped == _connection;
      case BoxLine.open:
        return true;
    }
  }

  /// `while the gate is open for the friend and a message is in his line: send
  /// the oldest`, re-checking the account after every await. True when what is
  /// left in the line has to wait.
  Future<bool> _pumpOnce(int own, int friend) async {
    final files = <String>{};
    while (_account.isLive(own)) {
      final outbox = _boxLinks.outbox;
      final line = _line;
      final gate = _gateFor(friend);
      // What was to go now goes once the inbox is read, whatever stops it here.
      if (line == BoxLine.reading) _tooEarly.add((own, friend));
      if (!_signal.isE2EReady ||
          outbox == null ||
          line == BoxLine.down ||
          gate == false) {
        return true;
      }
      final open = line == BoxLine.open && (gate ?? false);
      if (open) {
        await _sendOwedTimer(own, friend);
        await _oweOthers(own, friend);
        if (!_account.isLive(own)) return false;
      }
      final places = await _lineOf(own, friend);
      if (!_account.isLive(own)) return false;
      _putUpNext(places, files);
      final next = _nextOf(places);
      if (next == null) {
        if (places.isNotEmpty) {
          // The end of a file, or of the wait for it, looks again.
          if (places.any((place) => place.onItsWay)) return false;
          _noteInbox(places);
          return true;
        }
        // Nothing waits, so nothing can be overtaken: the rows the friend
        // never confirmed go again, once per address change.
        final since = open ? _boxResendDue.remove(friend) : null;
        if (since != null) {
          await _resendUnconfirmed(own, friend, since: since);
        }
        return false;
      }
      if (!_mayGo(next)) {
        _noteInbox(places);
        return true;
      }
      final way = await _wayTo(friend, outbox);
      if (!_account.isLive(own)) return false;
      if (way == null) return true;
      if (_leftLine(next)) continue;
      final result = way ? await _sendPlace(next) : _WaiterResult.never;
      if (!_account.isLive(own)) return false;
      switch (result) {
        case _WaiterResult.sent:
          _leave(next, taken: true);
        case _WaiterResult.never:
          await _endWaiting(next);
        case _WaiterResult.passing:
          // Without a connection the next one wakes the line, and a shut gate
          // does when it opens. A box that stands and takes none does not.
          if (_line == BoxLine.open) _askAgain(next);
          return true;
      }
    }
    return false;
  }

  /// The gate is open and [places] do not go: while the inbox is read, nothing
  /// else holds them up.
  void _noteInbox(List<_Place> places) {
    if (_line != BoxLine.reading) return;
    for (final place in places) {
      place.heldByInbox = true;
    }
  }

  /// The box is asked for [place] again after [kBoxBusyWait], then after twice
  /// as long each time, up to 8 times as long.
  void _askAgain(_Place place) {
    final wait = kBoxBusyWait * (1 << place.busy.clamp(0, 3));
    place
      ..busy += 1
      ..again?.cancel()
      ..again = Timer(wait, () => _startPump(place.own, place.friend));
  }

  /// The oldest of [places] that can go, null when there is none or a file
  /// before it holds it up: that does for a while, then the ones behind it pass.
  /// Never the words under a picture that did not go.
  _Place? _nextOf(List<_Place> places) {
    for (final place in places) {
      if (_places.containsKey(place.behind)) continue;
      if (place.record != null) return place;
      if (place.holds != null) return null;
    }
    return null;
  }

  /// The ones behind [place] wait for its file from now on, for a while.
  void _hold(_Place place) {
    if (place.holds != null || place.late) return;
    place.holds = Timer(kLineWaits, () {
      place
        ..holds = null
        ..late = true;
      _look(place.own, place.friend);
    });
  }

  /// [places] do not go now: what shows the clock says that it waits.
  void _wait(Iterable<_Place> places) {
    var said = false;
    for (final place in places) {
      if (place.onItsWay || _pumpOwned.contains(place.tempId)) continue;
      place.answered(taken: null);
      _endInTime(place);
      if (place.file != null) {
        // Those behind it wait for it from when it may go up, not from the tap.
        place.holds?.cancel();
        place
          ..holds = null
          ..late = false;
      }
      if (place.waits) continue;
      place.waits = true;
      said |= _change(
        place.tempId,
        (m) => m.copyWith(
          deliveryStatus: MessageDeliveryStatus.failed,
          waitingToSend: true,
        ),
      );
    }
    if (said) changed.raise();
  }

  /// The oldest file in [line] goes up, if none of them does: one at a time to
  /// a friend, so pictures keep their order. One that could not now, being in
  /// [had], is not asked twice in a pass, and the next one waits with it.
  void _putUpNext(List<_Place> line, Set<String> had) {
    if (line.any((place) => place.upload != null)) return;
    final place = line.where((place) => place.file != null).firstOrNull;
    if (place == null || !_mayGo(place) || !had.add(place.tempId)) return;
    _hold(place);
    place.upload = _putUp(place);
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

  List<_Place> _placesOf(int own, int friend) => [
    for (final place in _places.values)
      if (place.own == own && place.friend == friend) place,
  ];

  /// [friend]'s line, oldest first: the time each was written (or tapped again
  /// on Retry), then its tempId. What the storage has and this process does not
  /// yet joins it: written before the app was closed, or in another tab. What
  /// it had and has no more leaves: another tab sent it, gave it up or deleted
  /// it, or its own timer ran out while it said that it waits.
  Future<List<_Place>> _lineOf(int own, int friend) async {
    await Future.wait([for (final place in _placesOf(own, friend)) place.kept]);
    if (!_account.isLive(own)) return const [];
    final stored = _rows.isWired
        ? await _kept.waiting(own)
        : const <String, Map<String, dynamic>>{};
    if (!_account.isLive(own)) return const [];
    for (final MapEntry(key: tempId, value: said) in stored.entries) {
      if (_chats.peerOf(said['c'] as int, own: own) != friend) continue;
      final place = _places[tempId];
      if (place == null) {
        _placeStored(own, friend, tempId, said);
      } else if (place.record != null) {
        place.record = said;
      }
    }
    final line = <_Place>[];
    for (final place in _placesOf(own, friend)) {
      if (_leftLine(place)) continue;
      if (_isOver(place)) {
        _runsOut(place);
        continue;
      }
      if (stored.containsKey(place.tempId) ||
          place.record == null ||
          _places.containsKey(place.behind) ||
          !(_keptIn[place.tempId]?.seen ?? false) ||
          // The storage destroyed its copy in time.
          place.timeIsUp) {
        line.add(place);
        continue;
      }
      switch (await _elsewhere(place.tempId)) {
        case null:
          // Its copy can not be read now: nobody knows what became of it.
          _wait([place]);
        case _Elsewhere.deleted:
          break;
        case _Elsewhere.sent:
          _leave(place, taken: true);
        case _Elsewhere.givenUp:
          _leave(place, taken: false);
          _setRowWaiting(place.tempId, waiting: false);
      }
      if (!_account.isLive(own)) return const [];
    }
    return line..sort((a, b) {
      final c = a.order.compareTo(b.order);
      return c != 0 ? c : compareTempIds(a.tempId, b.tempId);
    });
  }

  /// The place of a message the storage keeps as waiting.
  void _placeStored(
    int own,
    int friend,
    String tempId,
    Map<String, dynamic> said,
  ) {
    if (_userDeletedTempIds.contains(tempId)) {
      _kept.drop(own, tempId).ignore();
      return;
    }
    if (_leftHere.contains(tempId)) return;
    final chat = said['c'] as int;
    if (said['w'] case final String wire) _sendTokenByTempId[tempId] = wire;
    _boxTempIds.add(tempId);
    _keptIn[tempId] = _keptOf(chat, said, seen: true);
    final place = _places[tempId] = _Place(
      tempId: tempId,
      own: own,
      friend: friend,
      chat: chat,
      order:
          (said[EncryptionService.boxUnsentQueuedAtKey] as int?) ??
          (said['at'] as int),
      behind: said[KeptSends.under] as String?,
      record: said,
      stored: true,
      waits: true,
    );
    _endInTime(place);
  }

  /// Whether the own timer of [place] ended it. Not one that shows the clock,
  /// for the ones before it take their time, nor one that nothing but the inbox
  /// held up, as long as that may take: the connection works (C8). Words under a
  /// picture end with that.
  bool _isOver(_Place place) =>
      place.waits &&
      place.timeIsUp &&
      !_places.containsKey(place.behind) &&
      _inboxMayTake(place, place.endsAt!) <= 0;

  /// How long (ms) [place], ended at [endsAt], is still kept for the inbox.
  static int _inboxMayTake(_Place place, int endsAt) => place.heldByInbox
      ? endsAt +
            kBoxCatchUpLimit.inMilliseconds -
            clock.now().millisecondsSinceEpoch
      : 0;

  /// [place] says that it waits from now on, and stops in the moment its own
  /// timer runs out, or the time an inbox may take after that, not at the next
  /// look.
  void _endInTime(_Place place) {
    final endsAt = place.endsAt;
    if (endsAt == null ||
        place.ends != null ||
        _places.containsKey(place.behind)) {
      return;
    }
    final left = endsAt - clock.now().millisecondsSinceEpoch;
    // A browser fires a timer of more than 24 days at once.
    final wait = (left > 0 ? left : _inboxMayTake(place, endsAt)).clamp(
      0,
      Duration.millisecondsPerDay,
    );
    place.ends = Timer(Duration(milliseconds: wait), () {
      place.ends = null;
      if (_leftLine(place) || !place.waits) return;
      if (_isOver(place)) {
        _runsOut(place);
      } else {
        _endInTime(place);
      }
    });
  }

  /// The own timer of [place] ended it. One that was tapped on "Retry" after its
  /// time is red again, with its file: that tap was for one try.
  void _runsOut(_Place place) {
    final holdsUp = place.holdsUp;
    if (place.tappedLate) {
      _endWaiting(place).ignore();
    } else {
      _endsUnsent(place);
    }
    if (holdsUp) _look(place.own, place.friend);
  }

  /// [place] waited until its own timer ran out: it is never sent, with the
  /// words under it. Nothing of it stays but the row on screen, which says so
  /// until its chat is left.
  void _endsUnsent(_Place place) {
    final ended = [
      place.tempId,
      for (final words in _wordsUnder(place.tempId)) words.tempId,
    ];
    _forgetKept(ended);
    final now = clock.now();
    for (final tempId in ended) {
      _kept.drop(place.own, tempId).ignore();
      _change(tempId, (m) => m.copyWith(ranOut: true, standsAt: now));
    }
    changed.raise();
  }

  /// One look at [place], the oldest that can go, and one try.
  Future<_WaiterResult> _sendPlace(_Place place) async {
    final _Place(:tempId, :own, :friend, :chat, record: said!) = place;
    final contact = _boxLinks.friends?.contactOf(friend);
    if (contact != null && contact.state != ContactState.friend) {
      return _WaiterResult.never;
    }
    final wire = said['w'];
    if (wire is! String ||
        said['type'] is! String ||
        said['content'] is! String) {
      return _WaiterResult.never;
    }
    // Stored already (the app died between the store and the drop): the record
    // goes, the message is not sent again. One written here and never tried can
    // not be.
    if (chat != null &&
        (place.stored || said[KeptSends.triedAt] is int) &&
        await _wentAlready(own, tempId, chat, wire)) {
      return _WaiterResult.sent;
    }
    if (!_account.isLive(own)) return _WaiterResult.passing;
    // It left the line after the pump read it: deleted, or red with the picture
    // above it. The line goes on without it.
    if (_leftLine(place)) return _WaiterResult.sent;
    // The one synchronous step: from here on nobody else may seal it. Not
    // while a confirmation is filing it, which kicks at its end.
    if (!_claim(place)) return _WaiterResult.passing;
    try {
      final ok = await _encryptAndSend(place);
      if (!_account.isLive(own)) return _WaiterResult.passing;
      // Deleted while it was being sent: the line goes on without it.
      if (ok || _userDeletedTempIds.contains(tempId)) return _WaiterResult.sent;
      return _sendNeverGoes.remove(tempId)
          ? _WaiterResult.never
          : _WaiterResult.passing;
    } finally {
      _pumpOwned.remove(tempId);
      _boxInFlight.remove(tempId);
      _tryEnded(tempId);
    }
  }

  /// Takes [place] for its try in ONE synchronous step: its row shows the
  /// clock, so a tap on Retry (which needs a failed row) stands aside.
  bool _claim(_Place place) {
    final tempId = place.tempId;
    if (_boxInFlight.contains(tempId) ||
        _emittedSendTempIds.contains(tempId)) {
      return false;
    }
    _pumpOwned.add(tempId);
    _boxInFlight.add(tempId);
    _goOn([place, ..._wordsUnder(tempId)]);
    return true;
  }

  /// [places] are on their way: each shows the clock, and its own timer does not
  /// end it (C8).
  void _goOn(Iterable<_Place> places) {
    for (final place in places) {
      if (!place.waits) continue;
      place
        ..waits = false
        ..ends?.cancel()
        ..ends = null;
      _setRow(
        place.tempId,
        status: MessageDeliveryStatus.sending,
        waiting: false,
      );
    }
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

  // ---------- Joining the line ----------

  /// [place] stands in the line from this step on, the tap's: it is kept on the
  /// device as waiting (decision 104), so a closed app loses nothing, and the
  /// pump looks. The answer is the place's.
  Future<bool?> _join(_Place place) {
    final tempId = place.tempId;
    if (!identical(_places[tempId] ?? place, place) ||
        _emittedSendTempIds.contains(tempId)) {
      e2eFlowLog('SEND_DUPLICATE_BLOCKED', {
        'recipientId': place.friend,
        'tempId': tempId,
      });
      return Future.value(false);
    }
    _sendNeverGoes.remove(tempId);
    _identityRefusedSendTempIds.remove(tempId);
    _leftHere.remove(tempId);
    _places[tempId] = place;
    // Its chat may be left before its copy is written.
    if (_rowOf(tempId) case final row?) _rowsHeld[tempId] = row;
    if (place.record != null) place.kept = _keep(place);
    _look(place.own, place.friend);
    return place.answer;
  }

  /// The box connection a message to [friend] is tapped on. Behind an older one
  /// it waits with that one.
  int? _tappedOn(int own, int friend) {
    _Place? last;
    for (final place in _placesOf(own, friend)) {
      if (last == null || place.order >= last.order) last = place;
    }
    return last == null ? _connection : last.tapped;
  }

  /// The chat with [friend], null when it is not known here.
  int? _chatWith(int friend, int own) => _chats.all
      .where((c) => conv_helpers.getOtherUserId(c, own) == friend)
      .firstOrNull
      ?.id;

  /// Whether [place] is no place any more: deleted, or its account signed out.
  bool _leftLine(_Place place) =>
      !identical(_places[place.tempId], place) || !_account.isLive(place.own);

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
    var says = true;
    final held = _change(tempId, (m) {
      turnsRed = red && m.isOnItsWay;
      says = m.deliveryStatus != status || m.waitingToSend != waiting;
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
    if (held && says) changed.raise();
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

  /// [place] leaves the line and is an ordinary failed row from now on, which
  /// stands at this time, also in a chat that was not opened yet. The words
  /// written under a picture are red with it, in the same step: they do not go
  /// alone.
  Future<void> _endWaiting(_Place place) async {
    final ended = [place, ..._wordsUnder(place.tempId)];
    for (final _Place(:tempId) in ended) {
      if (_places[tempId] case final place?) _leave(place, taken: false);
      _setRowWaiting(tempId, waiting: false);
    }
    for (final _Place(:tempId, :own) in ended) {
      await _kept.setWaiting(own, tempId, waiting: false);
    }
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
    final ended = <String>{};
    for (final place in [..._places.values]) {
      if (place.own != own ||
          place.friend != friend && !ids.contains(place.chat)) {
        continue;
      }
      _leave(place, taken: false);
      ended.add(place.tempId);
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
  /// refused by [_claim], and a file still going up leaves no kept copy
  /// ([_keep]).
  Future<void> _dropKeptOfChats(Set<int> conversationIds) async {
    final own = _account.userId;
    if (own == null || conversationIds.isEmpty) return;
    final gone = <String>{};
    for (final place in _places.values) {
      if (conversationIds.contains(place.chat)) gone.add(place.tempId);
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
      if (_places[tempId] case final place?) _gone(place);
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
            // A row that went already is dropped there by its wire id.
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
    if (answers.contains(BoxSendOutcome.taken)) return _ResendResult.sent;
    return answers.contains(BoxSendOutcome.notSent)
        ? _ResendResult.notNow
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

  /// What the kept copy of a message says of it (decision 104), and all that a
  /// try needs: its words, time, timer, quote and uploaded attachment ([media]),
  /// with the wire id every try seals under. Never the words of a quoted message
  /// that itself disappears (E18a). [ttl] is the chat's setting, taken into E2E
  /// per message at its send (decision 42); one outside the timer sheet's range
  /// is no timer (E18b).
  Map<String, dynamic> _recordOf(
    String tempId, {
    required int? chat,
    required DateTime at,
    required String type,
    required String content,
    required int? ttl,
    required DateTime? triedAt,
    required int? replyToId,
    required ReplyToPreview? replyTo,
    String? behind,
    Map<String, Object?> media = const {},
  }) {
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
    return {
      'c': ?chat,
      'at': at.millisecondsSinceEpoch,
      if (ttl != null &&
          ttl >= kDisappearingMinSeconds &&
          ttl <= kDisappearingMaxSeconds)
        'ttl': ttl,
      KeptSends.triedAt: ?triedAt?.millisecondsSinceEpoch,
      KeptSends.under: ?behind,
      'w': _sendTokenFor(tempId),
      'type': type,
      'content': content,
      'replyId': ?replyToId,
      'reply': ?quote,
      ...media,
    };
  }

  static ReplyToPreview? _quoteIn(Map<String, dynamic> said) =>
      switch (said['reply']) {
        final Map<String, dynamic> reply => ReplyToPreview.fromJson(reply),
        _ => null,
      };

  /// Keeps the message of [place] on the device until it goes out or the person
  /// deletes it (decision 104), as one that waits: it goes by itself after a
  /// restart too. The words under a picture wait only once that is up: without
  /// it they must not go alone. Called in the step in which [place] was seen in
  /// the line: the words of one that left it must not come back after a sign-out
  /// or a purge (#380), nor land with the next account.
  Future<void> _keep(_Place place) async {
    final _Place(:tempId, :own, :chat, :record, :behind) = place;
    if (chat == null || record == null) return;
    final before = _places[behind];
    final waits = before == null || before.record != null;
    _keptIn[tempId] = _keptOf(chat, record, seen: false);
    place.keeping = true;
    final stored = await _kept.save(own, tempId, {
      ...record,
      if (waits) EncryptionService.boxUnsentWaitingKey: 1,
    });
    place.keeping = false;
    if (stored) {
      if (_keptIn.containsKey(tempId)) {
        _keptIn[tempId] = _keptOf(chat, record, seen: true);
      }
    } else if (place.waits) {
      // Its row says from now on that it is gone with the app.
      changed.raise();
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
      under: entry[KeptSends.under] as String?,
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
      _runningSends.containsKey(tempId) ||
      _places[tempId]?.upload != null;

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
    // A red one that only this process has ends by its own timer as well, once
    // it is off the screen: until then "Retry" needs its file.
    final now = DateTime.now();
    final over = [
      for (final MapEntry(key: tempId, value: row) in _rowsHeld.entries)
        if (isUnsentOver(row, now) &&
            _timeline.rowWhere((m) => m.tempId == tempId) == null)
          tempId,
    ];
    for (final tempId in over) {
      final recording = _boxMediaBodies[tempId]?.recording;
      _deleteRecording(tempId, recording).ignore();
    }
    _forgetKept(over);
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
      final friend = _chats.peerOf(conversationId, own: own);
      // What it shows as waiting here another tab may send: the pump sees it.
      if (friend != null &&
          EncryptionService.boxUnsentWaits(e) &&
          !_places.containsKey(tempId)) {
        _placeStored(own, friend, tempId, e);
      }
      // In the line of this process it shows the clock until it has to wait.
      final place = _places[tempId];
      final clock = _isRunning(tempId) || place != null && !place.waits;
      return _keptSendModel(
        own,
        conversationId,
        tempId,
        e,
        id: _timeline.nextRowId(),
        status: clock
            ? MessageDeliveryStatus.sending
            : MessageDeliveryStatus.failed,
        waiting: !clock && (place != null || EncryptionService.boxUnsentWaits(e)),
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
      if (_places[tempId] case final place?) _leave(place, taken: true);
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
    final place = _places[tempId];
    final holdsUp = place?.holdsUp ?? false;
    final recording =
        _boxMediaBodies[tempId]?.recording ?? place?.file?.recording;
    // A running send deletes its own recording when it stops.
    if (!_isRunning(tempId)) _deleteRecording(tempId, recording).ignore();
    _forgetKept([tempId]);
    // The words under a deleted picture do not go without it.
    for (final words in _wordsUnder(tempId)) {
      _endWaiting(words).ignore();
    }
    _timeline.removeUnsent(tempId);
    _kept.drop(own, tempId).ignore();
    withdrawn?.call((
      tempId: tempId,
      conversationId: conversationId,
      wire: wire == null ? null : (senderId: own, wireId: wire),
    ));
    changed.raise();
    if (holdsUp) _look(place!.own, place.friend);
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
