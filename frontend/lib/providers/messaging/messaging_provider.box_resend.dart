part of '../messaging_provider.dart';

/// At most this many rows go again per address change: the NEWEST that
/// qualify, still sent oldest first (a friend on an old app never confirms,
/// so every row to him is "unconfirmed" and the box send limit is finite).
const int kBoxResendCap = 200;

/// With no proof the friend's app was ever alive, nothing older than this
/// goes again.
const Duration kBoxResendNoProofSpan = Duration(days: 30);

/// One own row to send again: its record id and the record as it is now.
typedef _ResendRow = ({int id, Map<String, dynamic> record});

/// The own rows of one chat that go again after [friend]'s address changed,
/// oldest first, and how many were passed over because they cannot go
/// (a media row whose blob is gone).
///
/// A row qualifies when it is still at `sent` (the record holds no
/// `delivered`/`read` tick), THIS device wrote it ([deviceId] is the writer
/// the record names: a sibling's sent copy and every older record name none),
/// it has no disappearing timer, and it is newer than the last proof the
/// friend's app was alive: the newest own row that reached `delivered` or
/// `read`, else the newest message received from him, else [now] minus
/// [kBoxResendNoProofSpan]. A row sealed after the address change was noted
/// ([sentSeq] above [since]) went to the new addresses already: it is left
/// alone.
({List<_ResendRow> rows, int skipped}) _pickBoxResend({
  required Map<int, Map<String, dynamic>> records,
  required int own,
  required int friend,
  required int deviceId,
  required DateTime now,
  required int since,
  required Map<String, int> sentSeq,
}) {
  int? createdOf(Map<String, dynamic> r) =>
      r[PlaintextRecordCodec.createdAtKey] as int?;

  int? ownAlive;
  int? friendAlive;
  for (final r in records.values) {
    final created = createdOf(r);
    if (created == null) continue;
    final tick = r[_boxTickKey];
    if (r['senderId'] == own && (tick == 'delivered' || tick == 'read')) {
      if (ownAlive == null || created > ownAlive) ownAlive = created;
    } else if (r['senderId'] == friend) {
      if (friendAlive == null || created > friendAlive) friendAlive = created;
    }
  }
  final newerThan =
      ownAlive ??
      friendAlive ??
      now.subtract(kBoxResendNoProofSpan).millisecondsSinceEpoch;

  final picked = <_ResendRow>[];
  var skipped = 0;
  for (final MapEntry(key: id, value: r) in records.entries) {
    final created = createdOf(r);
    if (created == null || created <= newerThan) continue;
    final wire = r[PlaintextRecordCodec.wireIdKey];
    if (wire is String && (sentSeq[wire] ?? 0) > since) continue;
    if (r['senderId'] != own ||
        r[_boxTickKey] != null ||
        r[PlaintextRecordCodec.writtenHereKey] != deviceId ||
        r[PlaintextRecordCodec.disappearAfterKey] != null ||
        r[PlaintextRecordCodec.wireIdKey] is! String ||
        r[PlaintextRecordCodec.wireSenderKey] != own) {
      continue;
    }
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
    picked.add((id: id, record: r));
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
/// the friend's address changed, what his app never confirmed is sealed
/// again for his CURRENT addresses and sent through the same gate and route
/// as any friend frame. Nothing here looks anything up.
extension MessagingBoxResend on MessagingProvider {
  /// Sends [friend]'s unconfirmed rows again, oldest first, from the pump
  /// (its gate is open and nothing waits). Same wire id, same send time,
  /// content as the record holds it now (an edit included, though the
  /// envelope has no field to say "edited"), peer devices only (no new sent
  /// copy for our siblings). A row's status, place and look never change: it
  /// stays `sent` until a receipt moves it. A failure stops the pass and
  /// changes nothing; the next address change tries again. A refusal of the
  /// gate, or a route that is not ready, keeps the mark so the next kick
  /// that may open it tries again.
  Future<void> _resendUnconfirmed(
    int own,
    int friend, {
    required int since,
  }) async {
    final enc = _encryptionProvider;
    final outbox = boxOutbox;
    if (enc == null || outbox == null) return;
    final conversationId = _conversationsProvider?.conversations
        .where((c) => conv_helpers.getOtherUserId(c, own) == friend)
        .firstOrNull
        ?.id;
    if (conversationId == null) return;
    final records = await enc.localMessageRecords(conversationId);
    if (!_pumpLive(own)) return;
    final pick = _pickBoxResend(
      records: records,
      own: own,
      friend: friend,
      deviceId: enc.ownDeviceId,
      now: DateTime.now(),
      since: since,
      sentSeq: _boxSentSeq,
    );
    var sent = 0;
    var failed = 0;
    try {
      for (final (:id, :record) in pick.rows) {
        if (!_pumpLive(own)) return;
        if (_deletedMessageIds.contains(id)) continue;
        switch (await _resendOne(outbox, friend, record)) {
          case _ResendResult.sent:
            sent++;
          case _ResendResult.failed:
            failed++;
          case _ResendResult.notNow:
            // Nothing was sealed: the gate or the route may open later.
            _boxResendDue.putIfAbsent(friend, () => since);
            failed++;
        }
        if (failed > 0) break;
      }
    } on Object catch (e) {
      failed++;
      _boxResendDue.putIfAbsent(friend, () => since);
      _e2eFlowLog('BOX_RESEND_ERROR', {'error': e.runtimeType.toString()});
    }
    if (pick.rows.isNotEmpty || pick.skipped > 0) {
      _e2eFlowLog('BOX_RESEND', {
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
  ) async {
    final addresses = outbox.addressesFor(friend);
    if (addresses.isEmpty) return _ResendResult.notNow;
    // Peer devices only: the sent copies our siblings hold are theirs.
    final route = await _boxRoute(friend, outbox, addresses, peerOnly: true);
    if (route == null || route.targets.isEmpty) return _ResendResult.notNow;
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
    final sealed = await _sealBoxFrames(
      route,
      recipientId: friend,
      json: envelope.json,
      copyJson: envelope.copyJson,
    );
    switch (sealed.failure) {
      case _BoxSealFailure.calmHeld:
        return _ResendResult.notNow;
      case _BoxSealFailure.noSession || _BoxSealFailure.tooLong:
        return _ResendResult.failed;
      case null:
        break;
    }
    final answers = await _deliverBoxFrames(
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
