part of '../encryption_provider.dart';

/// How a [EncryptionKeepKeys.restoreKeptKeys] run ended. Everything but the
/// two `restored` outcomes leaves this install keyless and the decision open
/// (the screen stays up, "continue without" still mints as before).
enum KeepKeysResult {
  /// The identity in the sealed copy is adopted and published with the
  /// restore proof (the server answered `restored:true` with no `deviceId`).
  restored,

  /// Same, but an OLD server ran its roster teardown: the session was
  /// rebound and an enrolment is OFFERED ([EncryptionProvider.owedEnrolment]).
  /// Nothing was enrolled.
  restoredOldServer,

  /// The typed words are not twelve valid words. Nothing was sent.
  malformed,

  /// The typed words do not open the copy. Nothing was sent but the fetch.
  wrongWords,

  /// The server has no copy (or one that cannot be read).
  noCopy,

  /// The copy or the published identity could not be fetched: UNKNOWN, never
  /// a mint.
  fetchFailed,

  /// The copy opens but holds an OLDER identity than the account publishes:
  /// uploading it would replace the live keys loudly. Never uploaded.
  staleCopy,

  /// The server refused the proof (`restore_refused`) or the identity.
  refused,

  /// Any other failure (adopt, nonce, sign, no answer).
  failed,

  /// Another run is going, or no decision is pending.
  busy,
}

/// Lock by default (0.2.114), items 10 and 13: the keep-keys decision of a
/// fresh install of a NOT-locked account whose keys the server holds sealed
/// under the 12 words.
extension EncryptionKeepKeys on EncryptionProvider {
  /// "Kontynuuj bez słów (nowe klucze)": exactly today's silent mint. The same
  /// guard record, the same mint, the same upload; the item-5 lock offer
  /// follows on a lock platform.
  Future<void> continueWithoutWords() async {
    if (!_keepKeysPending || _keepKeysBusy) return;
    _mintWithoutWords = true;
    _keepKeysPending = false;
    notifyListeners();
    await retryE2EInit();
    // Kept until the mint landed: an init that could not ask the server must
    // not ask the person the same question again.
    if (_e2eInitialized) _mintWithoutWords = false;
  }

  /// Ends the decision once the screen is done with the restored install
  /// (after the arming on a lock platform, or at once in a plain tab).
  void finishKeepKeys() {
    if (!_keepKeysPending) return;
    _keepKeysPending = false;
    notifyListeners();
    if (!_e2eInitialized) unawaited(retryE2EInit());
  }

  /// Item 13: an enrolment is offered for an account that is NOT locked (a
  /// restore on an OLD server tore the roster down). Returns true when the
  /// offer was HELD (the account is not known to be locked, or a keep-keys
  /// decision is in hand): the caller must NOT enrol from it, because a DAK
  /// minted there is in no sealed copy (H1) and a plain tab never arms (H4).
  /// Only the arming sequence spends it, with the words in hand. Only an
  /// account KNOWN locked (the §6.2 reset recovery) falls through to the
  /// re-enrolment; the caller asks for the status first when it is unknown,
  /// so "unknown" here means the server did not answer.
  bool holdOwedEnrolmentOffer(int deviceId, int version) {
    if (_accountLocked == true && !_keepKeysPending) return false;
    _owedEnrolment = (deviceId: deviceId, version: version);
    E2ePersistentDiag.record('OWED_ENROLMENT_HELD', {
      'deviceId': '$deviceId',
      'version': '$version',
    });
    notifyListeners();
    return true;
  }

  /// Item 10: with the typed words, adopt the identity in the account's sealed
  /// copy and publish it with the restore proof.
  ///
  /// Order, and why: the copy is fetched and unsealed locally (wrong words =
  /// nothing sent); BEFORE any upload the identity in the copy is compared
  /// with the one the server publishes for this install's device, read from
  /// the account's own pre-key bundle (`fetchPreKeyBundle` for ourselves: the
  /// only existing answer that carries the published identity key, and the
  /// restore upload purges that device's one-time pre-keys right after, so
  /// the one it spends costs nothing). A copy holding another identity is
  /// never uploaded. Only then adopt, nonce, proof, publish.
  ///
  /// A refusal or a missing answer undoes the adopt, so the install is
  /// keyless again and "continue without" mints exactly as it would have.
  Future<KeepKeysResult> restoreKeptKeys(
    String typedWords, {
    Duration ackWait = const Duration(seconds: 45),
  }) async {
    if (!_keepKeysPending || _keepKeysBusy) return KeepKeysResult.busy;
    final userId = _currentUserId;
    if (userId == null || _emit == null) return KeepKeysResult.failed;
    final phrase = RecoveryPhrase.normalize(typedWords);
    if (!RecoveryPhrase.isValid(phrase)) return KeepKeysResult.malformed;
    _keepKeysBusy = true;
    notifyListeners();
    try {
      return await _restoreKeptKeys(userId, phrase, ackWait);
    } finally {
      // Settle and discard free the link lock themselves; this covers a run
      // that left by an exception.
      _encryptionService.releaseRestoreHold();
      _keepKeysBusy = false;
      notifyListeners();
    }
  }

  Future<KeepKeysResult> _restoreKeptKeys(
    int userId,
    String phrase,
    Duration ackWait,
  ) async {
    KeepKeysResult fail(KeepKeysResult result, String why) {
      E2ePersistentDiag.record('KEEP_KEYS_FAILED', {'why': why});
      EncryptionProvider._e2eFlowLog('KEEP_KEYS_FAILED', {'why': why});
      return result;
    }

    final answer = await requestIdentityBackup();
    if (answer == null) return fail(KeepKeysResult.fetchFailed, 'backup_fetch');
    if (answer['exists'] != true) {
      // `exists:false` with an error rider is the fail-closed UNKNOWN.
      return fail(
        answer['error'] == null
            ? KeepKeysResult.noCopy
            : KeepKeysResult.fetchFailed,
        'no_backup',
      );
    }
    final blob = answer['blob'];
    final salt = answer['salt'];
    final iterations = answer['iterations'];
    if (blob is! String || salt is! String || iterations is! int) {
      return fail(KeepKeysResult.fetchFailed, 'backup_shape');
    }
    final IdentityBackupPayload payload;
    try {
      payload = await _backupCodec.unseal(
        blob: blob,
        salt: salt,
        iterations: iterations,
        version: answer['version'] is int ? answer['version'] as int : 1,
        phrase: phrase,
      );
    } on IdentityBackupWrongPhrase {
      return fail(KeepKeysResult.wrongWords, 'wrong_phrase');
    } on Object catch (_) {
      return fail(KeepKeysResult.noCopy, 'backup_corrupt');
    }

    // BEFORE any upload: is the identity in the copy the one the server
    // publishes for this account's device?
    final copyIdentity = _encryptionService.backupIdentityPublicKey(payload);
    if (copyIdentity == null) {
      return fail(KeepKeysResult.noCopy, 'identity_record');
    }
    final String publishedIdentity;
    try {
      final bundle = await _fetchBundleAnswer(
        userId,
        _ownDeviceId,
        const Duration(seconds: 15),
      );
      final published = bundle['identityPublicKey'];
      if (published is! String || published.isEmpty) {
        return fail(KeepKeysResult.fetchFailed, 'published_identity_shape');
      }
      publishedIdentity = published;
    } on Object catch (_) {
      return fail(KeepKeysResult.fetchFailed, 'published_identity');
    }
    if (publishedIdentity != copyIdentity) {
      return fail(KeepKeysResult.staleCopy, 'stale_copy');
    }

    // From here the install holds an identity the server has not been told it
    // restored: every failure undoes the adopt, so the decision stays open.
    // The undo leaves the provider NOT ready (an init that slipped in, or the
    // adopt's own flag, must not survive the wipe) with nothing stashed.
    Future<KeepKeysResult> undo(KeepKeysResult result, String why) async {
      _e2eInitialized = false;
      _pendingRestoreUploadAck = null;
      // The adopt's one-time pre-keys wait for this upload's ack: a success
      // that arrives after the undo must not publish keys whose private
      // halves are deleted here.
      _dropStashedOneTimePreKeyUpload('keep_keys_undo');
      try {
        await _encryptionService.discardRestoredIdentity(userId);
      } on Object catch (_) {
        // Not proven wiped: the unsettled marker stays, so the next init of
        // this install (a "continue without", or the next launch) discards
        // the adopted identity before anything is read or uploaded.
      }
      notifyListeners();
      return fail(result, why);
    }

    try {
      await _encryptionService.adoptRestoredIdentity(
        userId: userId,
        payload: payload,
      );
    } on Object catch (e) {
      return fail(KeepKeysResult.failed, 'adopt:${e.runtimeType}');
    }
    // The adopt is UNSETTLED until the server's `restored:true` answer (the
    // A3-SVC-B-1 marker): a death before it is undone by the next start,
    // which shows this screen again instead of loading an identity whose
    // one-time pre-key pool on the server is the old phone's.
    try {
      await _encryptionService.markRestoreUnsettled(userId);
    } on Object catch (_) {
      return undo(KeepKeysResult.failed, 'marker');
    }

    final nonce = await _requestLockNonce();
    if (nonce == null) return undo(KeepKeysResult.failed, 'nonce');
    final String proof;
    try {
      proof = await _encryptionService.signRestoreProof(nonce);
    } on Object catch (_) {
      return undo(KeepKeysResult.failed, 'sign');
    }
    final keys = _encryptionService.getKeysForUpload();
    final keyBundle = keys?['keyBundle'];
    final identity = keyBundle is Map<String, dynamic>
        ? keyBundle['identityPublicKey']
        : null;
    if (keys == null || identity is! String || identity.isEmpty) {
      return undo(KeepKeysResult.failed, 'no_keys');
    }
    final ack = Completer<Map<String, dynamic>>();
    _pendingRestoreUploadAck = ack;
    _publishKeyBundle(
      keys,
      identity,
      proof: {'restoreSignature': proof, 'nonce': nonce},
    );
    final Map<String, dynamic> uploaded;
    try {
      uploaded = await ack.future.timeout(ackWait);
    } on TimeoutException {
      return undo(KeepKeysResult.failed, 'ack_timeout');
    }
    if (uploaded['success'] != true || uploaded['restored'] != true) {
      return undo(
        uploaded['error'] == 'restore_refused'
            ? KeepKeysResult.refused
            : KeepKeysResult.failed,
        'upload:${uploaded['error']}',
      );
    }

    // The server acknowledged the restore: only now is the adopted identity
    // this install's own. A failed settle undoes the adopt (the restore is
    // idempotent for the same identity, so the person simply runs it again).
    try {
      await _encryptionService.settleRestoredIdentity(userId);
    } on Object catch (_) {
      return undo(KeepKeysResult.failed, 'settle');
    }
    _encryptionService.markKeysPublished();
    // New server: `restored:true` and NO deviceId, nothing rebound, no list to
    // publish, nothing to enrol. Old server: the teardown ran and the session
    // was rebound by the connection; the enrolment it owes is only HELD.
    final offeredDevice = uploaded['deviceId'];
    final offeredVersion = uploaded['nextListVersion'];
    var oldServer = false;
    if (offeredDevice is int && offeredVersion is int) {
      oldServer = true;
      E2ePersistentDiag.record('KEEP_KEYS_OLD_SERVER_TEARDOWN', {
        'deviceId': '$offeredDevice',
        'version': '$offeredVersion',
      });
      _owedEnrolment = (deviceId: offeredDevice, version: offeredVersion);
    }
    await _requestSessionRebuilds();
    _identityIncomplete = false;
    E2ePersistentDiag.record('KEEP_KEYS_RESTORED', {'oldServer': '$oldServer'});
    // The run no longer holds the store: its own final init may run.
    _keepKeysBusy = false;
    if (!_e2eInitialized) await retryE2EInit();
    return oldServer
        ? KeepKeysResult.restoredOldServer
        : KeepKeysResult.restored;
  }
}
