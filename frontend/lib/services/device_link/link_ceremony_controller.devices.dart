part of 'link_ceremony_controller.dart';

/// The devices surface: the verified own list, DAK presence, enabling
/// linking, revoking and renaming a device.
extension LinkCeremonyDevices on LinkCeremonyController {
  void refreshDeviceList() {
    _emit('getDeviceList', {'userId': userId});
    unawaited(_resolveDakPresence());
  }

  /// Re-reads the own list and completes with whether the DAK this install
  /// HOLDS is the one the account is enrolled with: true, false (another
  /// install's row, or no DAK here), or null when no verified enrolled list
  /// that can tell came within [wait]. True also clears an enrolment error
  /// left by a lost answer. Lock by default: "locked" is only reported as
  /// armed from here when this is true.
  Future<bool?> confirmHeldDakEnrolled(Duration wait) {
    final waiter = Completer<bool?>();
    _dakConfirmWaiters.add(waiter);
    final limit = Timer(wait, () {
      if (_dakConfirmWaiters.remove(waiter)) waiter.complete(null);
    });
    refreshDeviceList();
    return waiter.future.whenComplete(limit.cancel);
  }

  void _answerDakConfirm(bool? held) {
    if (_dakConfirmWaiters.isEmpty) return;
    final waiters = List<Completer<bool?>>.of(_dakConfirmWaiters);
    _dakConfirmWaiters.clear();
    for (final waiter in waiters) {
      waiter.complete(held);
    }
  }

  /// Compares the held DAK with the one in a VERIFIED own list. A DAK that
  /// cannot be read is unknown (null), never "not held".
  Future<bool?> _heldDakIsEnrolled(Map<String, dynamic> authorization) async {
    try {
      final record = await _readDakOrThrow();
      if (record == null) return false;
      return listEquals(
        base64Decode(record.dakPub),
        base64Decode(authorization['dakPub'] as String),
      );
    } on Object catch (_) {
      return null;
    }
  }

  /// Promotes the PENDING DAK when the VERIFIED own list [authorization] names
  /// it and the live DAK is not the one named. The §6.2 reset re-enrols over a
  /// pending candidate and promotes it only on the server's answer; when that
  /// answer is lost (socket drop, timeout, a kill right behind the accept) the
  /// server has pinned the pending DAK and stops offering, so without this the
  /// live DAK stays the orphaned old one and every list this device signs is
  /// refused. The list is signature-verified against this device's own
  /// identity, so a pending DAK it names is the one the server accepted; any
  /// other pending DAK is left alone.
  ///
  /// The promotion itself is [DakStore.promotePendingNamed], shared with the
  /// reset pass. A link started before this list verified may have armed the
  /// engine with the old DAK, and the reset pass may have promoted since, so
  /// whenever the live record is the one the list names it re-arms the engine
  /// here: the stage signs after this point, and revoke and rename re-read the
  /// store.
  Future<void> _promotePendingDakNamedBy(
    Map<String, dynamic> authorization,
  ) async {
    try {
      final result = await _dakStore.promotePendingNamed(
        userId: userId,
        dakPub: authorization['dakPub'] as String,
      );
      if (result == null) return;
      _engine.restoreDak(
        dakPubBase64: result.record.dakPub,
        dakPrivBase64: result.record.dakPriv,
      );
      if (!result.promoted) return;
      E2ePersistentDiag.record('RESET_REENROLL_PROMOTED', {
        'via': 'verified_list',
        'version': '${authorization['listVersion']}',
      });
    } on Object catch (e) {
      E2ePersistentDiag.record('PENDING_DAK_PROMOTE_FAILED', {
        'error': e.runtimeType.toString(),
      });
    }
  }

  /// Runs after a list verified, when someone asked ([confirmHeldDakEnrolled])
  /// or an `already_enrolled` answer left the question open.
  Future<void> _settleDakVerdict(Map<String, dynamic> authorization) async {
    final held = await _heldDakIsEnrolled(authorization);
    if (_disposed) return;
    if (held == true && enrollError != null) {
      // The row is this install's own: the "error" was only a lost answer.
      enrollError = null;
    }
    if (_dakVerdictOwed && held != null) {
      _dakVerdictOwed = false;
      if (!held) {
        // Another install holds the authority: the DAK persisted here
        // authorizes nothing, and keeping it invites signing lists the
        // server never pinned an E for.
        await _dakStore.clear(userId: userId);
        if (_disposed) return;
        holdsDak = false;
      }
    }
    _answerDakConfirm(held);
  }

  Future<void> _resolveDakPresence() async {
    DakRecord? record;
    var readFailed = false;
    try {
      record = await _readDakOrThrow();
    } on Object catch (_) {
      readFailed = true;
    }
    // The screen may have popped during the Keystore read.
    if (_disposed) return;
    if (readFailed) {
      // A glitch is not an answer: leave `holdsDak` as it was and say so, so
      // the screen keeps the actions and a later refresh can settle it.
      if (dakReadFailed) return;
      dakReadFailed = true;
      notifyListeners();
      return;
    }
    final present = record != null;
    if (holdsDak == present && !dakReadFailed) return;
    holdsDak = present;
    dakReadFailed = false;
    notifyListeners();
  }

  /// A staging that waited for the list ((lxx) clause 3) cannot proceed
  /// without one: every exit of the list answer that does not end in a
  /// VERIFIED list — absent, malformed, keyless, chain-invalid — fails the
  /// ceremony with a reason rather than leaving it in `staging` forever.
  /// One place, so a new exit cannot forget it.
  void _failWaitingStage() {
    if (!_resignPending) return;
    _resignPending = false;
    primaryError = 'list_unavailable';
    primaryStep = PrimaryLinkStep.failed;
  }

  Future<void> _verifyOwnList(Map<String, dynamic> authorization) async {
    // The own list is verified with the SAME I7 chain semantics a peer uses,
    // against this device's own TOFU'd identity — the server's word alone is
    // never trusted for list content.
    final tofu = await _identity.ownIdentityPublicKeyBase64();
    // A `deviceList` answer can land as the screen pops.
    if (_disposed) return;
    if (tofu == null) {
      // Keyless device (new-device flow candidate): render the list fields
      // unverified is NOT an option — mark the chain unverifiable.
      listState = DeviceListState.chainInvalid;
      listFailureReason = 'no_local_identity';
      _authorization = null;
      _failWaitingStage();
      _answerDakConfirm(null);
      notifyListeners();
      return;
    }
    final result = DeviceAuthorityEngine.verifyPeerDeviceList(
      authorization: authorization,
      tofuIdentityKeyBase64: tofu,
      expectedUserId: userId,
    );
    if (!result.ok) {
      listState = DeviceListState.chainInvalid;
      listFailureReason = result.reason;
      _authorization = null;
      // The screen shows one generic line for every reason; the reason
      // itself is what a field report needs (first seen on a cold-boot
      // deep link, 2026-09-03).
      E2ePersistentDiag.record('OWN_DEVICE_LIST_UNVERIFIED', {
        'userId': userId,
        'reason': result.reason,
      });
      _failWaitingStage();
      _answerDakConfirm(null);
    } else {
      // Before anything reads the DAK on the strength of this list: the
      // reset's replacement enrolment may have been accepted with its answer
      // lost, leaving the DAK the list names in the pending slot (#384).
      await _promotePendingDakNamedBy(authorization);
      if (_disposed) return;
      listState = DeviceListState.enrolled;
      verifiedList = result.deviceList;
      listFailureReason = null;
      _authorization = authorization;
      if (primaryStep == PrimaryLinkStep.waitingForDevice &&
          assignedDeviceId != null &&
          result.deviceList!.devices.any(
            (d) => d.deviceId == assignedDeviceId,
          )) {
        primaryStep = PrimaryLinkStep.done;
      }
      if (_resignPending) {
        _resignPending = false;
        unawaited(_stageProvisionDevice());
      }
      if (_dakVerdictOwed || _dakConfirmWaiters.isNotEmpty) {
        await _settleDakVerdict(authorization);
        if (_disposed) return;
      }
    }
    notifyListeners();
  }

  /// (lxxviii) clause 4: the DAK must exist BEFORE the recovery backup blob
  /// is sealed (the blob carries it) and BEFORE any enrolment. Mint + armed
  /// persist only — NO server call. Idempotent: a persisted DAK is restored
  /// into the engine and kept, never re-minted (re-minting would orphan a
  /// blob already sealed over the old pair).
  Future<void> mintDak() async {
    if (await _readDak() != null) return;
    try {
      _engine.mintDak();
      final exported = _engine.exportDakForPersistence();
      await _dakStore.persistArmed(
        DakRecord(
          userId: userId,
          dakPub: exported['dakPub']!,
          dakPriv: exported['dakPriv']!,
          createdAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    } catch (_) {
      // The caller aborts, so without this the user taps "enable" and sees
      // NOTHING happen — the pre-(lxxviii) order at least rendered the enroll
      // error. Rethrown: an unpersisted DAK must not reach the phrase screen.
      enrollError = 'enroll_failed';
      enrolling = false;
      notifyListeners();
      rethrow;
    }
  }

  /// Rider order (T3 + (lxxviii) clause 4): mint → persist DAK armed → ONLY
  /// THEN emit enroll, over the SAME held pair ([mintDak] is a no-op when
  /// the backup flow already minted one).
  Future<void> enableLinking({
    required String platform,
    int deviceId = 1,
    int version = 1,
  }) async {
    if (enrolling) return;
    enrolling = true;
    enrollError = null;
    notifyListeners();
    try {
      await mintDak();
      final identity = await _identity.ownIdentityKeyPair();
      final payload = _engine.mintEnrollment(
        userId: userId,
        // The gateway returns the service's IdentityKeyPair; the engine's
        // parameter type enforces it.
        identity: identity,
        createdAtMs: DateTime.now().millisecondsSinceEpoch,
        platform: platform,
        reuseHeldDak: true,
        deviceId: deviceId,
        version: version,
      );
      _emit('enrollDeviceAuthority', payload);
      _awaitingAnswer.add('enroll');
    } catch (e) {
      enrollError = 'enroll_failed';
      enrolling = false;
      notifyListeners();
    }
  }

  /// No answer to the enrolment came in time: free the in-flight marker so
  /// the person can try again (an `enableLinking` while `enrolling` is a
  /// no-op). The same effect [onSessionLost] has on a lost socket.
  void abandonEnrolWait() {
    if (!_awaitingAnswer.remove('enroll') || !enrolling) return;
    enrolling = false;
    enrollError = 'enroll_failed';
    notifyListeners();
  }

  /// The stored DAK, or null when none is held. A read that THROWS is treated
  /// as null by the action paths (a revoke or rename then fails closed with
  /// `no_dak`); the presence check uses [_readDakOrThrow] so it can tell the
  /// two apart.
  Future<DakRecord?> _readDak() async {
    try {
      return await _readDakOrThrow();
    } on Object catch (_) {
      return null;
    }
  }

  Future<DakRecord?> _readDakOrThrow() async {
    final record = await _dakStore.read(userId: userId);
    if (record != null) {
      _engine.restoreDak(
        dakPubBase64: record.dakPub,
        dakPrivBase64: record.dakPriv,
      );
    }
    return record;
  }

  /// Revokes one of this account's OTHER devices (spec §5.5).
  ///
  /// The client signs the mutation because only the primary holds the DAK: the
  /// staged list is the current one with `revokedAt` stamped on that entry and
  /// the version advanced, and the server refuses the request outright unless
  /// those signed bytes really do revoke the device named in it (amendment
  /// (xxi), `list_device_mismatch`).
  ///
  /// Revoked entries STAY on the list — they are what tells every peer to stop
  /// addressing envelopes to that device, and what lets a receiver refuse its
  /// ciphertext at decrypt time (amendment (e)).
  Future<void> revokeDevice(int deviceId) async {
    final list = verifiedList;
    if (list == null || revokingDeviceId != null) return;
    final target = list.devices
        .where((d) => d.deviceId == deviceId)
        .firstOrNull;
    if (target == null || target.revokedAtMs != null) return;
    revokingDeviceId = deviceId;
    revokeError = null;
    notifyListeners();
    // Arm the engine from the Keystore FIRST. The controller is rebuilt every
    // time the devices screen opens, so its engine holds no DAK until this
    // runs — signing without it throws and the request never leaves the
    // device. `startPrimaryFlow` does the same thing for the same reason; the
    // app-proof caught this path missing it.
    if (await _readDak() == null) {
      revokingDeviceId = null;
      revokeError = 'no_dak';
      notifyListeners();
      return;
    }
    try {
      final staged = DeviceList(
        userId: userId,
        version: list.version + 1,
        devices: [
          for (final d in list.devices)
            if (d.deviceId == deviceId)
              DeviceListEntry(
                deviceId: d.deviceId,
                platform: d.platform,
                addedAtMs: d.addedAtMs,
                name: d.name,
                revokedAtMs: DateTime.now().millisecondsSinceEpoch,
              )
            else
              d,
        ],
      );
      final signed = _engine.signList(staged);
      _emit('revokeDevice', {
        'deviceId': deviceId,
        'listCanonical': signed['listCanonical'],
        'listSignature': signed['listSignature'],
      });
      _awaitingAnswer.add('revoke');
    } catch (e) {
      revokingDeviceId = null;
      revokeError = 'sign_failed';
      notifyListeners();
    }
  }

  /// Gives one row of the account's signed list a human [name] — or CLEARS
  /// it when [name] is empty/whitespace only.
  ///
  /// Exactly the [revokeDevice] shape with `name` set instead of
  /// `revokedAt`: only a DAK holder may sign a list version, so the engine is
  /// armed from the Keystore FIRST, and the mutation rides the EXISTING
  /// `updateDeviceList` request — the server constrains only the userId, the
  /// signature and version monotonicity, so no new wire and no server change
  /// is needed.
  ///
  /// A REVOKED row is refused: it is a tombstone, and mutating it would spend
  /// a list version to no effect. Clearing passes `null` rather than `""`, so
  /// the canonical bytes match a list that was never named (the encoder omits
  /// an absent name).
  Future<void> renameDevice(int deviceId, String name) async {
    final list = verifiedList;
    if (list == null || renamingDeviceId != null || revokingDeviceId != null) {
      return;
    }
    final target = list.devices
        .where((d) => d.deviceId == deviceId)
        .firstOrNull;
    if (target == null || target.revokedAtMs != null) return;
    final trimmed = name.trim();
    final String? nextName = trimmed.isEmpty
        ? null
        : (trimmed.length > kDeviceNameMaxLength
              ? trimmed.substring(0, kDeviceNameMaxLength)
              : trimmed);
    // (lxxx) clause 1: refuse a name the STORAGE GATE would reject for NFC
    // reasons BEFORE spending a list version on it. Signing first burns
    // version+1, comes back as `invalid_canonical`, and tells the user only
    // "could not rename".
    if (nextName != null && !isSignableDeviceName(nextName)) {
      renameError = 'not_storable';
      notifyListeners();
      return;
    }
    renamingDeviceId = deviceId;
    renameError = null;
    notifyListeners();
    // Arm the engine from the Keystore FIRST — same reason as
    // [revokeDevice]: a controller rebuilt with the screen holds no DAK, and
    // signing without one throws so nothing ever leaves the device.
    if (await _readDak() == null) {
      renamingDeviceId = null;
      renameError = 'no_dak';
      notifyListeners();
      return;
    }
    try {
      final staged = DeviceList(
        userId: userId,
        version: list.version + 1,
        devices: [
          for (final d in list.devices)
            if (d.deviceId == deviceId)
              DeviceListEntry(
                deviceId: d.deviceId,
                platform: d.platform,
                addedAtMs: d.addedAtMs,
                name: nextName,
                revokedAtMs: d.revokedAtMs,
              )
            else
              d,
        ],
      );
      final signed = _engine.signList(staged);
      _emit('updateDeviceList', {
        'listCanonical': signed['listCanonical'],
        'listSignature': signed['listSignature'],
      });
      _awaitingAnswer.add('rename');
    } catch (e) {
      renamingDeviceId = null;
      renameError = 'sign_failed';
      notifyListeners();
    }
  }
}
