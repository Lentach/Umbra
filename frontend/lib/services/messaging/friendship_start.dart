import 'dart:async';
import 'dart:convert';

import '../../models/profile_photo.dart';
import '../../utils/e2e_envelope.dart';
import '../../utils/e2e_persistent_diag.dart';
import '../box/box_first_contact.dart';
import '../box/box_frame.dart';
import '../box/box_wire.dart' show boxQueueName;
import '../contacts/contact_record.dart';
import '../contacts/contact_store.dart';
import '../device_list/device_list_cache.dart';
import '../encryption/prekey_identity.dart'
    show FriendFrameIdentity, friendFrameIdentity, preKeyIdentityOf;
import 'account_scope.dart';
import 'box_link_slot.dart';
import 'chat_directory.dart';
import 'device_lists.dart';
import 'flow_log.dart';
import 'friendship_news.dart';
import 'message_outbox.dart';
import 'profile_sync.dart';
import 'read_chains.dart';
import 'shell_notice.dart';
import 'signal_port.dart';

/// A friendship over the box begins on this device (owner decisions 52 to 55):
/// a stranger's request kept, our accept or decline, both asking at once, the
/// word of one of our own devices, and the handoff that accepts the request
/// `FriendRequests` sent. The records live in `BoxFirstContact`, the box half
/// in `BoxSession`.
///
/// * A stranger's request is KEPT undecrypted (E15c): a PreKey decrypt pins
///   whatever identity key the frame brings. The accept looks the handle up
///   once (decision 53), checks the kept frame's key against the one the
///   server serves, and only then decrypts it (E15d). A friend's waits for the
///   goodbye that explains it; a blocked or a former contact's is refused.
/// * Both asking at once is an accept (E15f). It is noted ([crossing]) before
///   the first await: a request of ours that fails meanwhile waits for it. That
///   note is the only state here, cleared by the read that made it, by no
///   reset.
/// * A decline tells nobody but our own devices (decision 54); the request and
///   the accept carry each side's profile (decision 55).
final class FriendshipStart {
  FriendshipStart({
    required FirstContactPort keys,
    required SignalPort signal,
    required AccountView account,
    required BoxLinkSource box,
    required DeviceLists lists,
    required ReadChains chains,
    required ProfileSync profile,
    required FriendshipNews news,
    required MessageOutbox outbox,
    required ChatDirectory chats,
  }) : _keys = keys,
       _signal = signal,
       _account = account,
       _box = box,
       _lists = lists,
       _chains = chains,
       _profile = profile,
       _news = news,
       _outbox = outbox,
       _chats = chats;

  final FirstContactPort _keys;
  final SignalPort _signal;
  final AccountView _account;
  final BoxLinkSource _box;
  final DeviceLists _lists;
  final ReadChains _chains;
  final ProfileSync _profile;
  final FriendshipNews _news;
  final MessageOutbox _outbox;
  final ChatDirectory _chats;

  /// A record made over the box changed: the friends lists re-read the store.
  final ShellNotice contactsChanged = ShellNotice();

  /// A friendship began: raised last, after the lists and [onMade], so that
  /// the shell notifies.
  final ShellNotice changed = ShellNotice();

  /// A friendship over the box began, `outgoing` when this account asked.
  /// `ConnectionProvider` wires `FriendsProvider.onBoxFriendshipMade`.
  void Function(int user, {required bool outgoing})? onMade;

  /// Peers whose crossing request is being taken as an accept right now
  /// ([_takeCrossedRequest]), until it finished.
  final Map<int, Future<void>> _crossings = {};

  /// The end of the crossing request of [user] being taken now; null when none
  /// is.
  Future<void>? crossing(int user) => _crossings[user];

  // ---------- Accept (E15d, decision 53), decline (decision 54) ----------

  /// Accepts [userId]'s request kept over the box: one `searchUsers` of the
  /// handle it claims (decision 53), whose answer must name that account
  /// and serve the very key the kept frame carries; only then is the frame
  /// decrypted. [FirstContactAccept.unverified] drops the request. [served]:
  /// the account as an answer in hand names it, so none is looked up.
  Future<FirstContactAccept> accept(
    int userId, {
    FirstContactPeer? served,
  }) async {
    final link = _box.firstContact;
    final friends = _box.friends;
    if (link == null || friends == null || !_signal.isE2EReady) {
      return FirstContactAccept.failed;
    }
    final record = friends.contactOf(userId);
    if (record == null || !record.isBoxRequest(ContactState.pendingIn)) {
      return FirstContactAccept.failed;
    }
    // Our own profile rides the accept (decision 55): without it nothing is
    // decrypted, since a decrypt spends the frame's one-time pre-key.
    await _profile.refreshIfStale();
    if (link.firstContact.ownProfile == null) return FirstContactAccept.failed;
    var peer = served;
    FirstContactClaim? asked;
    if (peer == null) {
      final lookup = _lists.lookupHandle;
      if (lookup == null) return FirstContactAccept.failed;
      // ONE search per accept (decision 53), of the name the request shows.
      asked = (username: record.username, tag: record.tag);
      final answer = await lookup('${asked.username}#${asked.tag}');
      // No answer, or an empty one — the handle may be gone, or the answer
      // was another search's (the server correlates none): nothing is
      // decided, the request stays until it expires.
      if (answer == null || answer.isEmpty) return FirstContactAccept.failed;
      peer = FirstContactPeer.fromSearchEntry(answer.first);
    }
    final looked = asked;
    Future<FirstContactAccept> unverified(String why) async {
      friendFlowLog('BOX_REQUEST_UNVERIFIED', userId, {'why': why});
      E2ePersistentDiag.record('BOX_REQUEST_UNVERIFIED', {
        'peer': userId,
        'why': why,
      });
      // Frame and claim are unauthenticated: only the frames under the
      // name just looked up go, and a request other frames still claim
      // stays, shown under their name, for another accept.
      if (looked == null ||
          !await link.firstContact.dropClaim(userId, looked)) {
        await _dropBoxRequest(link, userId);
      }
      contactsChanged.raise();
      return FirstContactAccept.unverified;
    }

    if (peer == null || peer.userId != userId) return unverified('lookup');
    final identity = peer.identityKey;
    if (identity == null) return unverified('identity');
    final VerifiedDeviceList list;
    try {
      list = await _keys.adoptServedAccount(
        userId,
        identityKey: identity,
        authorization: peer.authorization,
        // A pendingIn record is no friendship (decision 112): a key pinned
        // for the account is a leftover, replaced only when a kept frame
        // carries the very key served, so the request vouches for it.
        replaceStaleAnchor: _keptCarries(record, identity),
      );
    } on DeviceListVerificationException {
      // The answer does not vouch for itself, or another key is pinned.
      return unverified('served_list');
    } on Object {
      // Storage or readiness: nothing about the request was decided.
      return FirstContactAccept.failed;
    }
    final opened = await _openKept(record, list);
    if (opened.offered.isEmpty) {
      // A frame that would not decrypt may heal (the store, the session);
      // only when every kept frame is under another key or device is the
      // request somebody else's.
      return opened.failed ? FirstContactAccept.failed : unverified('no_frame');
    }
    final made = await _befriendServed(link, peer, opened.offered);
    if (!made) return FirstContactAccept.failed;
    await _dropKeptReplays(record);
    await _news.friendMade(userId, served: peer);
    _afterBoxFriendship(userId, outgoing: false);
    return FirstContactAccept.accepted;
  }

  /// The replay rows of [record]'s kept requests hold their plaintext (a
  /// queue and a profile); once the friendship is stored they are done with.
  Future<void> _dropKeptReplays(ContactRecord record) async {
    for (final kept in record.boxOrigin?.kept ?? const <KeptRequest>[]) {
      // Local ids restart per account: the next one could be another's.
      if (_chains.stale) return;
      final id = kept.localId;
      if (id != null) await _keys.removeRawReplay(id);
    }
  }

  /// Whether one of [record]'s kept request frames is sealed under
  /// [identity] — the served key the accept would pin in place of a stale
  /// one (decision 112). A key no kept frame carries vouches for nothing.
  bool _keptCarries(ContactRecord record, String identity) {
    final String key;
    try {
      key = base64Encode(base64Decode(base64.normalize(identity)));
    } on FormatException {
      return false;
    }
    return (record.boxOrigin?.kept ?? const <KeptRequest>[]).any(
      (kept) =>
          friendFrameIdentity(kept.signal, key) == FriendFrameIdentity.matches,
    );
  }

  /// Decrypts [record]'s kept requests that the served account vouches for:
  /// from a device its verified [list] names live, and carrying the account
  /// anchor [FirstContactPort.adoptServedAccount] just pinned (a frame
  /// under another key is somebody else's and stays unread). By device: the
  /// queue each offers and the profile it carries; `failed` when a vouched
  /// frame's decrypt threw.
  Future<({Map<int, _OfferedQueue> offered, bool failed})> _openKept(
    ContactRecord record,
    VerifiedDeviceList list,
  ) async {
    final userId = record.userId;
    final offered = <int, _OfferedQueue>{};
    var failed = false;
    for (final kept in record.boxOrigin?.kept ?? const <KeptRequest>[]) {
      if (!list.isLiveDevice(kept.deviceId) ||
          await _keys.friendFrameIdentity(userId, kept.signal) !=
              FriendFrameIdentity.matches) {
        friendFlowLog('BOX_REQUEST_FRAME_SKIPPED', userId, {
          'device': kept.deviceId,
        });
        continue;
      }
      // The next frame would be opened under the account signed in now.
      if (_chains.stale) return (offered: offered, failed: true);
      try {
        // Replayed under the delivery's local id: an accept that fails after
        // this point reads the same plaintext again.
        final plaintext = await _chains.run(
          userId,
          () => _keys.decrypt(
            userId,
            kept.signal,
            messageId: kept.localId,
            deviceId: kept.deviceId,
          ),
        );
        final request = E2eEnvelope.parseFriendRequest(plaintext);
        if (request != null) offered[kept.deviceId] = request;
      } on Object catch (e) {
        failed = true;
        friendFlowLog('BOX_REQUEST_FRAME_SKIPPED', userId, {
          'device': kept.deviceId,
          'error': e.runtimeType.toString(),
        });
      }
    }
    return (offered: offered, failed: failed);
  }

  /// [peer] is a friend over the box now: the record as the server's answer
  /// has it (name, addresses, bundles; the photo as the request's
  /// authenticated profile states it, decision 55), and each device's
  /// [offered] queue is taken — stored, acked, ours handed back with our
  /// profile — before the pass covers its other devices. False too for a
  /// sibling's copy whose session ended meanwhile ([ReadChains.stale]; a user's
  /// accept runs in no read, so it never is).
  Future<bool> _befriendServed(
    BoxFirstContactLink link,
    FirstContactPeer peer,
    Map<int, _OfferedQueue> offered,
  ) async {
    await _profile.refreshIfStale();
    if (_chains.stale) return false;
    final me = link.firstContact.ownProfile;
    if (me == null) return false;
    final theirs = _newestPhoto(offered.values.map((o) => o.profile?.avatar));
    if (!await link.firstContact.befriend(
      peer.userId,
      profile: peer.profile,
      avatar: theirs,
      addresses: peer.addresses,
      bundles: peer.servedBundles,
    )) {
      return false;
    }
    if (_chains.stale) return false;
    if (theirs != null) _box.profilePhotos?.fetch(theirs);
    for (final MapEntry(key: device, value: queue) in offered.entries) {
      await link.acceptFirstContact(
        peer.userId,
        device,
        sid: queue.sid,
        sealPub: queue.sealPub,
        profile: me,
        // The identity the accept just pinned and the kept request frame
        // carries (`_openKept` read only frames under it).
        learnedUnder: peer.identityKey,
      );
      if (_chains.stale) return false;
    }
    link.firstContactFriend(peer.userId);
    return true;
  }

  /// Declines [userId]'s request kept over the box: gone here, and on our
  /// siblings; the requester is told nothing (decision 54).
  Future<void> decline(int userId) async {
    final link = _box.firstContact;
    final record = link?.firstContact.contactOf(userId);
    if (link == null ||
        record == null ||
        !record.isBoxRequest(ContactState.pendingIn)) {
      return;
    }
    if (!await _dropBoxRequest(link, userId)) return;
    contactsChanged.raise();
    await _news.toAllSiblings(
      jsonEncode(E2eEnvelope.buildFriendDeclined(userId)),
      peer: userId,
    );
  }

  /// Ends [userId]'s box request here. A record still holding a queue of
  /// ours — our own earlier request lapsed into theirs — is hidden at once
  /// and its queue deleted now, or owed when the box did not confirm it.
  /// An unverified one counts as taken out, like a declined one: an older copy
  /// of the contacts holds no kept frame, so it could only bring back a
  /// request nobody can ever accept.
  Future<bool> _dropBoxRequest(BoxFirstContactLink link, int userId) async {
    final record = link.firstContact.contactOf(userId);
    if (!await link.firstContact.decline(userId)) return false;
    if (record != null) await _dropKeptReplays(record);
    // The contact below may be another account's by now, its queue in use.
    if (_chains.stale) return false;
    if (link.firstContact.contactOf(userId)?.queues.isNotEmpty ?? false) {
      await link.retireFirstContact(userId);
    }
    return true;
  }

  /// A friendship over the box began here: the friends lists, [onMade], the chat
  /// list and the device lists, then what waited to go out, and the screen last.
  void _afterBoxFriendship(int userId, {required bool outgoing}) {
    friendFlowLog('BOX_FRIENDSHIP_MADE', userId, {'outgoing': outgoing});
    contactsChanged.raise();
    onMade?.call(userId, outgoing: outgoing);
    _chats.refreshChats();
    _lists.refresh();
    // A device of theirs may have handed us its queue before the yes was known
    // here; the way to it is read now (`InboundReader`).
    _box.firstContact?.offerAgain(userId);
    _outbox.kick(userId);
    changed.raise();
  }

  /// Whether the `queue_handoff` [plaintext], from our public request queue,
  /// names the queue another device of ours offered [userId] in its request:
  /// who knows that one has opened the request, by accepting.
  bool acceptsSiblings(int userId, String plaintext) =>
      _siblingsOffer(userId, plaintext) != null;

  /// The queue our other device offered [userId], when [plaintext] names it.
  String? _siblingsOffer(int userId, String plaintext) {
    final offered = _box.friends?.contactOf(userId)?.boxOrigin?.offered;
    return E2eEnvelope.tookQueues(plaintext).contains(offered) ? offered : null;
  }

  /// The queue this device offers in its own request to [userId], by name.
  String? _ownOffer(int userId) {
    final queue = _box.friends?.contactOf(userId)?.queues.firstOrNull;
    return queue == null ? null : boxQueueName(queue.sid);
  }

  /// Whether a sibling's `friend_accepted` answers, by the name [offered], a
  /// request to [userId] that a removal here has gone past since (#381): the
  /// sibling was off for a while and read that yes late. Only a request of ours
  /// that stands here and has this name is answered by it then.
  ///
  /// Of somebody not taken out here every word counts: they accepted something
  /// of ours, a request this device never heard of or one of two. No [offered]
  /// says nothing: the sibling accepted THEIR request, or it is a build that
  /// names none; nor does a request here whose name nobody told.
  bool _answersAnother(int userId, String? offered) {
    final contacts = _box.firstContact?.firstContact;
    if (offered == null || contacts == null || !contacts.tookOut(userId)) {
      return false;
    }
    final record = contacts.contactOf(userId);
    if (record == null || !record.isBoxRequest(ContactState.pendingOut)) {
      return true;
    }
    final standing = {?record.boxOrigin?.offered, ?_ownOffer(userId)};
    return standing.isNotEmpty && !standing.contains(offered);
  }

  /// Our request to [userId] is accepted: the `queue_handoff` [plaintext] came
  /// on the queue it offered (E15d), and only who opened it, by accepting,
  /// knows that queue, or it names the one our other device offered
  /// ([acceptsSiblings]). The record becomes a friend before the handoff is
  /// taken. False: the store could not take it yet.
  ///
  /// The queue is the caller's to check: whoever still lists us as a friend
  /// hands us queues too, and that is nobody's yes.
  Future<bool> takeAccept(int userId, String plaintext) async {
    final link = _box.firstContact;
    if (link == null) return false;
    final theirs = E2eEnvelope.profileOf(plaintext);
    final offered = _siblingsOffer(userId, plaintext) ?? _ownOffer(userId);
    if (!await link.firstContact.befriend(
      userId,
      avatar: theirs?.avatar,
    )) {
      return false;
    }
    final photo = theirs?.avatar;
    if (photo != null) _box.profilePhotos?.fetch(photo);
    link.firstContactFriend(userId);
    await _news.friendMade(userId, offered: offered);
    _afterBoxFriendship(userId, outgoing: true);
    return true;
  }

  // ---------- Receive a request (E15c, E15f) ----------

  /// A claim-bearing frame from our request queue: a first contact's
  /// request. True: finished, as everything refused is; false: the frame is
  /// offered again.
  Future<bool> readRequest(BoxInboxEntry entry, String signal) async {
    final link = _box.firstContact;
    if (link == null || !_signal.isE2EReady) return false;
    final user = entry.peerUserId;
    final device = entry.senderDeviceId;
    void refused(String why) => friendFlowLog(
      'BOX_FIRST_CONTACT_REFUSED',
      user,
      {'device': device, 'why': why},
    );
    final claim = BoxFirstContact.parseClaim(entry.carriedClaim);
    if (claim == null) {
      refused('claim');
      return true;
    }
    if (!signal.startsWith('${BoxFrameKind.preKey.byte}:')) {
      refused('not_prekey');
      return true;
    }
    // Our own request still shown to us (decision 54): theirs is its accept
    // (E15f). One that lapsed is not an ask any more: theirs is a new
    // request, kept like any other.
    // The record as it is NOW: another read may have ended the friendship since
    // this one was queued.
    final standing = link.firstContact.contactOf(user);
    final asked =
        standing != null &&
        standing.isBoxRequest(ContactState.pendingOut) &&
        BoxFirstContact.shownPending(standing, DateTime.now().toUtc());
    // Only the device that asked can tell it from an old request that came
    // late, for the friendship it began was here: what waited was sorted when
    // that ended ([dropAnswered]). Another device of ours, which offered no
    // queue, hears of the accept from the one that asked, or from them
    // ([acceptsSiblings]).
    if (asked && standing.queues.isNotEmpty) {
      return _takeCrossedRequest(link, entry, signal);
    }
    if (asked ||
        standing != null &&
            !standing.isBoxRequest(ContactState.pendingIn) &&
            !standing.isBoxRequest(ContactState.pendingOut)) {
      if (await link.firstContact.waits(entry)) return false;
      // A friend, a blocked account, a request the server carries — or a
      // `former` contact, whose queues an unauthenticated frame must never
      // turn into a request (E15c: no record here, or one we asked).
      refused(standing.state.name);
      return true;
    }
    final kept = await link.firstContact.keep(
      userId: user,
      deviceId: device,
      signal: signal,
      claim: claim,
      localId: entry.localId,
      receivedAt: entry.receivedAt,
    );
    friendFlowLog('BOX_FIRST_CONTACT_KEPT', user, {
      'device': device,
      'kept': kept,
    });
    if (kept) contactsChanged.raise();
    return true;
  }

  /// The friendship with [user] is about to end, and requests of theirs wait
  /// ([BoxFirstContact.waits]), for both had asked at once. One that came before
  /// the friendship began here, or that offers the queue it has, was answered
  /// by it long ago and goes. Left there it would show an invitation nobody
  /// sent once the friendship is over, or pass for their yes to one of ours.
  ///
  /// So one that came later is opened, under the key pinned for them alone. What
  /// it says stays for the accept ([keptRequest]). The queue alone would not do:
  /// theirs may be another by now. Done BEFORE the end, while the record still
  /// names those queues: a kill in between leaves a friendship whose end is read
  /// again. [ofTheirs]: this runs in a read of theirs, which would wait for
  /// itself in their chain.
  Future<void> dropAnswered(int user, {required bool ofTheirs}) async {
    final contacts = _box.firstContact?.firstContact;
    if (contacts == null || !_signal.isE2EReady) return;
    for (final entry in contacts.waiting(user)) {
      final signal = entry.signal!;
      if (await _keys.friendFrameIdentity(user, signal) !=
          FriendFrameIdentity.matches) {
        continue;
      }
      Future<void> goes() async {
        friendFlowLog('BOX_FIRST_CONTACT_REFUSED', user, {
          'device': entry.senderDeviceId,
          'why': 'accepted_before',
        });
        await contacts.dismiss(entry);
        if (!_chains.stale) await _keys.removeRawReplay(entry.localId);
      }

      if (contacts.cameBefore(entry)) {
        await goes();
        continue;
      }
      Future<ReadStep<String>> open() => _chains.step(
        () => _keys.decrypt(
          user,
          signal,
          messageId: entry.localId,
          deviceId: entry.senderDeviceId,
        ),
      );
      switch (await (ofTheirs ? open() : _chains.run(user, open))) {
        case ReadOutlived():
          return;
        case StepFailed():
          // The accept opens it again, and tells what is wrong with it.
          break;
        case StepDone(:final value):
          final offered = E2eEnvelope.parseFriendRequest(value)?.sid;
          final ours = contacts.contactOf(user)?.outbound ?? const [];
          if (ours.any((o) => o.sid == offered)) await goes();
      }
    }
  }

  /// Whether the request delivered under [localId] is one [user]'s record
  /// keeps: its replay row is then the accept's.
  bool keptRequest(int user, int localId) =>
      _box.firstContact?.firstContact
          .contactOf(user)
          ?.boxOrigin
          ?.kept
          .any((k) => k.localId == localId) ??
      false;

  /// E15f: a request from an account we asked over the box is its accept. Its
  /// PreKey identity must be the anchor our own search pinned, so it is
  /// decrypted at once — the session our request built counts as asked, so a
  /// crossing PreKey replaces it (decision 49).
  Future<bool> _takeCrossedRequest(
    BoxFirstContactLink link,
    BoxInboxEntry entry,
    String signal,
  ) async {
    // Registered before the first await: a send of ours failing meanwhile
    // waits for this accept instead of retiring the queue it is making.
    final user = entry.peerUserId;
    final done = Completer<void>();
    _crossings[user] = done.future;
    try {
      return await _finishCrossedRequest(link, entry, signal);
    } finally {
      if (identical(_crossings[user], done.future)) {
        _crossings.remove(user)?.ignore();
      }
      done.complete();
    }
  }

  Future<bool> _finishCrossedRequest(
    BoxFirstContactLink link,
    BoxInboxEntry entry,
    String signal,
  ) async {
    final user = entry.peerUserId;
    final device = entry.senderDeviceId;
    void refused(String why) => friendFlowLog(
      'BOX_FIRST_CONTACT_REFUSED',
      user,
      {'device': device, 'why': why},
    );
    if (await _keys.friendFrameIdentity(user, signal) !=
        FriendFrameIdentity.matches) {
      refused('foreign_identity');
      return true;
    }
    if (!await _lists.friendDeviceIsLive(user, device)) {
      refused('not_live');
      return true;
    }
    final String plaintext;
    String? sessionIdentity;
    switch (await _chains.step(
      () => _keys.decrypt(
        user,
        signal,
        messageId: entry.localId,
        deviceId: device,
        onIdentity: (identity) => sessionIdentity = identity,
      ),
    )) {
      case ReadOutlived():
        return false;
      case StepFailed(:final error):
        refused('decrypt_${error.runtimeType}');
        return true;
      case StepDone(:final value):
        plaintext = value;
    }
    final offered = E2eEnvelope.parseFriendRequest(plaintext);
    await _profile.refreshIfStale();
    final me = link.firstContact.ownProfile;
    if (offered == null || me == null) {
      refused('not_a_request');
      return true;
    }
    final theirs = offered.profile?.avatar;
    final asked = _ownOffer(user);
    if (!await link.firstContact.befriend(
      user,
      avatar: theirs,
    )) {
      return false;
    }
    if (theirs != null) _box.profilePhotos?.fetch(theirs);
    await link.acceptFirstContact(
      user,
      device,
      sid: offered.sid,
      sealPub: offered.sealPub,
      profile: me,
      learnedUnder: preKeyIdentityOf(signal) ?? sessionIdentity,
    );
    link.firstContactFriend(user);
    await _news.friendMade(user, offered: asked);
    _afterBoxFriendship(user, outgoing: true);
    return true;
  }

  // ---------- Sibling copies (E15e) ----------

  /// A sibling's copy of a first contact, read from our self-queue:
  /// `friend_request_sent` (we asked), `friend_accepted` (we accepted),
  /// `friend_declined` (we declined).
  ///
  /// The link and the contacts below answer for the account signed in at
  /// that moment, so a read that outlived its session ([ReadChains.stale])
  /// stops before each thing it would write. What it answers does not count:
  /// the reader never finishes such a read.
  Future<bool> takeCopy(String type, String plaintext) async {
    if (_chains.stale) return false;
    final link = _box.firstContact;
    final own = _account.userId;
    if (link == null || !_signal.isWired || own == null) return false;
    if (type == E2eEnvelope.typeFriendDeclined) {
      final to = E2eEnvelope.parse(plaintext).sentTo;
      if (to != null && await _dropBoxRequest(link, to)) {
        contactsChanged.raise();
      }
      return true;
    }
    final peer = FirstContactPeer.fromSearchEntry(
      E2eEnvelope.relayedPeer(plaintext),
    );
    final identity = peer?.identityKey;
    if (peer == null || identity == null || peer.userId == own) {
      e2eFlowLog('BOX_SIBLING_UNREADABLE', {'t': type});
      return true;
    }
    final userId = peer.userId;
    final record = link.firstContact.contactOf(userId);
    if (record?.state == ContactState.friend) return true;
    // Before anything it carries is taken, their key and sessions too.
    if (type == E2eEnvelope.typeFriendAccepted &&
        _answersAnother(userId, E2eEnvelope.offeredQueue(plaintext))) {
      friendFlowLog('BOX_SIBLING_COPY_REFUSED', userId, {
        'why': 'answers_another',
      });
      return true;
    }
    final VerifiedDeviceList list;
    try {
      // An own device relays the server's answer: the anchor is staged
      // from it, so the account's first PreKey frame can be judged here.
      list = await _keys.adoptServedAccount(
        userId,
        identityKey: identity,
        authorization: peer.authorization,
        // The word follows the rule of what it tells (decision 112): [accept]'s
        // for an invitation that waits here, else asking's, no contact any more.
        replaceStaleAnchor:
            record == null ||
            record.state == ContactState.former ||
            (record.isBoxRequest(ContactState.pendingIn) &&
                _keptCarries(record, identity)),
      );
      await _renewSessions(peer, list);
    } on DeviceListVerificationException catch (e) {
      friendFlowLog('BOX_SIBLING_COPY_REFUSED', userId, {
        'why': 'served_list',
        'reason': e.reason,
      });
      return true;
    } on Object {
      // Nothing decided: the copy is offered again (self-queue only).
      return false;
    }
    if (_chains.stale) return false;
    if (type == E2eEnvelope.typeFriendRequestSent) {
      if (await link.firstContact.asked(
        userId: userId,
        profile: peer.profile,
        addresses: peer.addresses,
        bundles: peer.servedBundles,
        offered: E2eEnvelope.offeredQueue(plaintext),
      )) {
        contactsChanged.raise();
      }
      return true;
    }
    // We accepted on another device. A request this device kept too is
    // opened as there; with none, the pass covers the account's devices.
    final asksUs =
        record != null && record.isBoxRequest(ContactState.pendingIn);
    final offered = asksUs
        ? (await _openKept(record, list)).offered
        : const <int, _OfferedQueue>{};
    if (!asksUs &&
        !await link.firstContact.asked(
          userId: userId,
          profile: peer.profile,
          addresses: peer.addresses,
          bundles: peer.servedBundles,
        )) {
      // A request the server carries, a blocked account: not ours to make.
      return true;
    }
    if (!await _befriendServed(link, peer, offered)) return false;
    if (record != null) await _dropKeptReplays(record);
    if (_chains.stale) return false;
    _afterBoxFriendship(userId, outgoing: false);
    return true;
  }

  /// A session left of a friendship that ended may stand under the key that
  /// went: nothing can be sealed on it. Then a new one with that device of
  /// [peer], from the bundle the word carries, as our own request builds it.
  Future<void> _renewSessions(
    FirstContactPeer peer,
    VerifiedDeviceList list,
  ) async {
    final user = peer.userId;
    for (final FirstContactDevice(:deviceId, :bundle) in peer.devices) {
      final under = await _keys.sessionIdentity(user, deviceId);
      if (_chains.stale) return;
      if (under == null ||
          under == _signal.accountAnchorSync(user) ||
          !list.isLiveDevice(deviceId)) {
        continue;
      }
      await _keys.buildSessionFromServedBundle(user, deviceId, bundle);
      if (_chains.stale) return;
      _box.friends?.friendSessionStarted(user, deviceId);
    }
  }
}

/// The queue one device offers in its request, and the profile it carries.
typedef _OfferedQueue = ({String sid, String sealPub, E2eProfile? profile});

/// The newest of [refs] (highest counter), or null for none.
ProfilePhotoRef? _newestPhoto(Iterable<ProfilePhotoRef?> refs) {
  ProfilePhotoRef? best;
  for (final ref in refs) {
    if (ref != null && (best == null || ref.rev > best.rev)) best = ref;
  }
  return best;
}
