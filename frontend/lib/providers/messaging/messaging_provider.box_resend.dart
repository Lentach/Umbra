part of '../messaging_provider.dart';

/// At most this many rows go again per address change: the NEWEST that
/// qualify, still sent oldest first. Well under the box's per-device queue
/// cap (128): a re-send must never fill the queue of a device that is not
/// reading yet, or the next real message to it is refused (E93a).
const int kBoxResendCap = 64;

/// One own row to send again: its record id, the record as it is now, and
/// the friend devices whose address changed after it was sealed.
typedef _ResendRow = ({int id, Map<String, dynamic> record, Set<int> devices});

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
    final tick = r[_boxTickKey];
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
        r[_boxTickKey] != null ||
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

/// The automatic re-send of unconfirmed own rows (honest ticks, C3): after
/// an address of the friend changed under his UNCHANGED pinned identity,
/// what his app never confirmed is sealed again for the CURRENT address of
/// the device that changed it and sent through the same gate and route as
/// any friend frame. Nothing here looks anything up.
extension MessagingBoxResend on MessagingProvider {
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
    final enc = _encryptionProvider;
    final outbox = _boxLinks.outbox;
    if (enc == null || outbox == null) return;
    final conversationId = _conversationsProvider?.conversations
        .where((c) => conv_helpers.getOtherUserId(c, own) == friend)
        .firstOrNull
        ?.id;
    if (conversationId == null) return;
    final records = await enc.localMessageRecords(conversationId);
    if (!_accountView.isLive(own)) return;
    final pick = _pickBoxResend(
      records: records,
      own: own,
      deviceId: enc.ownDeviceId,
      sealedFor: enc.accountAnchorSync(friend),
      now: DateTime.now(),
      since: since,
      sentSeq: _boxSentSeq,
    );
    var sent = 0;
    var failed = 0;
    try {
      for (final (:id, :record, :devices) in pick.rows) {
        if (!_accountView.isLive(own)) return;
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
    final enc = _encryptionProvider;
    final addresses = outbox.addressesFor(friend);
    if (enc == null || addresses.isEmpty) return _ResendResult.notNow;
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
    if (enc.accountAnchorSync(friend) != sealedFor) {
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
}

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
