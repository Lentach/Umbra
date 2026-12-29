import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/e2e_persistent_diag.dart';
import '../utils/passcode_autolock.dart';
import 'lock_clock.dart';
import 'passcode_kdf.dart';
import 'secure_kv.dart';

/// Passcode shape the user picked (Zangi parity, owner ruling 2026-09-03).
enum PasscodeMode {
  digits4,
  digits6,
  alphanumeric;

  /// Fixed length for the numeric modes; null means variable length, which is
  /// what makes the alphanumeric mode need an explicit submit action.
  int? get fixedLength => switch (this) {
    PasscodeMode.digits4 => 4,
    PasscodeMode.digits6 => 6,
    PasscodeMode.alphanumeric => null,
  };

  bool get isNumeric => fixedLength != null;

  static PasscodeMode fromStorage(String? raw) => switch (raw) {
    'digits4' => PasscodeMode.digits4,
    'alphanumeric' => PasscodeMode.alphanumeric,
    _ => PasscodeMode.digits6,
  };

  String get storageValue => name;
}

/// Everything the lock needs, as one immutable snapshot read in a single pass.
@immutable
class PasscodeRecord {
  const PasscodeRecord({
    required this.enabled,
    required this.mode,
    required this.salt,
    required this.verifier,
    required this.iterations,
    required this.autoLockSeconds,
    required this.lastActiveAtMs,
    required this.failedAttempts,
    required this.lockoutUntilMs,
    this.credentialDamaged = false,
    this.credentialUnavailable = false,
  });

  static const PasscodeRecord disabled = PasscodeRecord(
    enabled: false,
    mode: PasscodeMode.digits6,
    salt: null,
    verifier: null,
    iterations: kPasscodeKdfIterations,
    autoLockSeconds: kPasscodeAutoLockDefaultSeconds,
    lastActiveAtMs: null,
    failedAttempts: 0,
    lockoutUntilMs: null,
  );

  final bool enabled;

  /// The enabled flag is set and a SUCCESSFUL read found no salt/verifier: a
  /// passcode exists and its credential is gone (a wiped or tampered Keystore
  /// entry). Terminal — the gate stays closed and the only way through is the
  /// erase. Never treat this as "no passcode".
  final bool credentialDamaged;

  /// The enabled flag is set and the credential read did not ANSWER — every
  /// attempt threw or timed out. Also a closed gate, but emphatically NOT
  /// terminal: an Android Keystore's first read after a cold boot can take
  /// seconds on a loaded device (observed on the emulator 2026-09-04: three
  /// consecutive 250 ms attempts timing out on every launch), and branding
  /// that as damaged pushed the user toward erasing their history to get back
  /// into an app whose credential was fine. The caller must stay locked and
  /// RETRY.
  final bool credentialUnavailable;

  final PasscodeMode mode;
  final Uint8List? salt;
  final Uint8List? verifier;
  final int iterations;
  final int autoLockSeconds;

  /// When the app was left, on the store's clock ([PasscodeStore.nowMs]). Null
  /// when that is not known; on the phones also when the phone was started anew
  /// since.
  final int? lastActiveAtMs;
  final int failedAttempts;

  /// When the pause after wrong codes ends, on the same clock.
  final int? lockoutUntilMs;
}

/// Durable home of the passcode credential and lock bookkeeping.
///
/// Abstract so the provider's state machine is testable without any platform
/// channel — the same reason `ContentSealer` and `SecureKv` are seams.
abstract class PasscodeStore {
  /// Now, on the clock the moments below are kept by ([LockClock.nowMs]).
  int nowMs();

  Future<PasscodeRecord> load();

  /// [load], past the copy this page keeps: in the browser that copy does not
  /// hear what another tab has written since.
  Future<PasscodeRecord> loadFresh();

  /// The enabled flag ALONE, from the cheap non-secret store.
  ///
  /// Exists so the caller can answer "does a passcode exist?" without waiting
  /// on the secret half. Without it, a [load] that overruns the caller's
  /// ceiling is indistinguishable from "no passcode was ever set", and the
  /// caller's fail-open branch would silently unlock a flagged device — a
  /// full bypass of the lock, reachable by nothing more than a slow Keystore.
  Future<bool> readEnabledFlag();

  Future<void> saveCredential({
    required PasscodeMode mode,
    required Uint8List salt,
    required Uint8List verifier,
    required int iterations,
  });

  /// Disables the lock and destroys the credential AND the attempt state.
  Future<void> clearCredential();

  Future<void> saveAutoLockSeconds(int seconds);

  /// [atMs] is a moment of [nowMs]. null clears the stamp, which
  /// [shouldLockOnForeground] treats as "lock".
  Future<void> saveLastActiveAt(int? atMs);

  /// [lockoutUntilMs] is a moment of [nowMs].
  Future<void> saveAttemptState({
    required int failedAttempts,
    required int? lockoutUntilMs,
  });
}

/// Production store. Non-secret bookkeeping always lives in SharedPreferences;
/// the salt and verifier go to `flutter_secure_storage` on the phones only.
///
/// Same platform rule and the same reasoning as [AuthTokenStore]: a phone's
/// secure storage is genuinely backed by its Keystore or Keychain, while on
/// web `flutter_secure_storage_web` keeps its own
/// master key in the very localStorage it encrypts (see
/// `services/encryption/signal_stores.dart` class doc) — so there it would be
/// obfuscation with extra failure modes, not protection. That is exactly why
/// v1 is scoped as a UI gate: on web the verifier is readable, and the honest
/// claim is "stops a person holding your phone", not "stops forensics".
class DevicePasscodeStore implements PasscodeStore {
  DevicePasscodeStore({
    SecureKv? secure,
    bool? useSecureStorage,
    LockClock? clock,
  }) : _secure = secure ?? const FlutterSecureStorageKv(FlutterSecureStorage()),
       _useSecure = useSecureStorage ?? keepsSecretsInSecureStorage,
       _clock = clock ?? lockClock;

  final SecureKv _secure;
  final bool _useSecure;
  final LockClock _clock;

  static const String enabledKey = 'passcode_enabled';
  static const String modeKey = 'passcode_mode';
  static const String autoLockKey = 'passcode_auto_lock_seconds';
  static const String lastActiveKey = 'passcode_last_active_at';
  static const String failedAttemptsKey = 'passcode_failed_attempts';
  static const String lockoutUntilKey = 'passcode_lockout_until';

  /// [lastActiveKey] and [lockoutUntilKey] hold dates. Where the clock counts
  /// since the phone was started, the same moment on that clock stands beside
  /// each, under its name and this ending ([_writeMoment]), and that is what
  /// counts. Older releases read the dates.
  static const String sinceStartSuffix = '_since_start';

  /// Secret half. Names carry the `fp_` prefix of the other secure-storage
  /// families so an inventory of the Keystore namespace stays readable.
  static const String saltKey = 'fp_passcode_salt_v1';
  static const String verifierKey = 'fp_passcode_verifier_v1';
  static const String iterationsKey = 'fp_passcode_iterations_v1';

  /// Retry cadence for the SECRET half, mirroring `AuthTokenStore.read`:
  /// Android Keystore reads fail transiently (after OS updates, backup
  /// restores, early-boot contention). A hiccup must not be mistaken for a
  /// damaged credential, because that costs the user a lock screen no code
  /// can open.
  ///
  /// **Raised 2026-09-04 from 3 × 250 ms after a device run.** On a loaded
  /// Pixel emulator EVERY cold boot lost all three 250 ms attempts and landed
  /// on `credentialDamaged` — a correct 4-digit code refused with "could not
  /// secure the code on this device" and the destructive erase as the only way
  /// forward. A first Keystore read after process start unwraps a key and is
  /// simply not a 250 ms operation on a cold or busy device.
  ///
  /// The budget stays BOUNDED, and `kPasscodeStoreReadTimeout` stays above it,
  /// because a read that never answers must not park the app on a blank
  /// surface. It can no longer cause a bypass either way: the caller reads the
  /// enabled flag separately ([readEnabledFlag]) and a flagged device can
  /// never resolve to "no passcode".
  static const List<Duration> _secretRetryDelays = [
    Duration(milliseconds: 100),
    Duration(milliseconds: 200),
  ];

  /// Per-attempt ceiling, so a HANGING read (not just a throwing one) still
  /// consumes a bounded slice of the budget.
  static const Duration _secretAttemptTimeout = Duration(milliseconds: 1500);

  /// Worst-case time [load]'s secret half can take
  /// (3 × [_secretAttemptTimeout] + 300 ms of delays). Kept public so the
  /// provider's own ceiling can be asserted against it in a test.
  static const Duration secretReadBudget = Duration(milliseconds: 4800);

  @override
  int nowMs() => _clock.nowMs();

  @override
  Future<bool> readEnabledFlag() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(enabledKey) ?? false;
  }

  @override
  Future<PasscodeRecord> loadFresh() async {
    await (await SharedPreferences.getInstance()).reload();
    return load();
  }

  @override
  Future<PasscodeRecord> load() async {
    final prefs = await SharedPreferences.getInstance();
    // The FLAG is read first and from prefs, which cannot throw here: every
    // later decision needs to know whether a passcode exists at all, and a
    // secret read that throws must not be able to hide that fact (it used to
    // propagate out of load() and land in the provider's fail-OPEN branch —
    // a throwing Keystore silently unlocking the app).
    final flagged = prefs.getBool(enabledKey) ?? false;
    final autoLock =
        prefs.getInt(autoLockKey) ?? kPasscodeAutoLockDefaultSeconds;

    final running = _clock.run();
    final secrets = await _readSecrets(prefs);
    final run = await running;

    // Missing and UNANSWERED are different verdicts, and conflating them is
    // what turned a slow Keystore into a data-destroying lockout: a read that
    // completed and found nothing is terminal damage, a read that never
    // answered is retryable. Both keep the gate closed.
    final enabled = flagged && secrets.salt != null && secrets.verifier != null;
    final unavailable = flagged && !enabled && secrets.readFailed;
    final damaged = flagged && !enabled && !secrets.readFailed;

    final lastActiveAtMs = _leftAt(prefs, run);
    final failedAttempts = prefs.getInt(failedAttemptsKey) ?? 0;

    return PasscodeRecord(
      enabled: enabled,
      credentialDamaged: damaged,
      credentialUnavailable: unavailable,
      mode: PasscodeMode.fromStorage(prefs.getString(modeKey)),
      salt: enabled ? secrets.salt : null,
      verifier: enabled ? secrets.verifier : null,
      iterations: secrets.iterations,
      autoLockSeconds: autoLock,
      lastActiveAtMs: lastActiveAtMs,
      failedAttempts: failedAttempts,
      lockoutUntilMs: await _pauseUntil(prefs, failedAttempts),
    );
  }

  /// When the app was left. Null, which locks, unless it was written on this
  /// clock since the phone was last started ([run]).
  int? _leftAt(SharedPreferences prefs, String run) {
    final date = prefs.getInt(lastActiveKey);
    if (date == null || !_clock.sinceStart) return date;
    final left = _momentBeside(prefs, lastActiveKey, date);
    return left?.run == run ? left?.atMs : null;
  }

  /// When the pause after [failedAttempts] wrong codes ends.
  ///
  /// It lasts its step, in time that has passed. One that was under way when
  /// the phone was started anew lasts its step from that start on; one that an
  /// older release has stored, its step from now on. Either is written down at
  /// once and goes on from there, and one that is over is forgotten: neither
  /// closing the app nor starting the phone brings it back. So nobody has more
  /// than one step before them.
  Future<int?> _pauseUntil(SharedPreferences prefs, int failedAttempts) async {
    final date = prefs.getInt(lockoutUntilKey);
    if (date == null || !_clock.sinceStart) return date;
    final now = _clock.nowMs();
    final step = passcodeBackoffFor(failedAttempts).inMilliseconds;
    final kept = _momentBeside(prefs, lockoutUntilKey, date)?.atMs;
    if (kept != null && kept > now && kept <= now + step) return kept;
    final int? until;
    if (kept == null) {
      until = now + step;
    } else {
      // Later than a step from now: the phone was started anew, [now] ago.
      until = kept > now && step > now ? step : null;
    }
    try {
      await (until == null
          ? _removeMoment(prefs, lockoutUntilKey)
          : _writeMoment(prefs, lockoutUntilKey, until));
    } on Object catch (e) {
      // The lock screen has to come up all the same.
      E2ePersistentDiag.record('PASSCODE_PAUSE_NOT_STORED', {
        'errorType': e.runtimeType.toString(),
      });
    }
    return until;
  }

  /// Stores [atMs], a moment of [nowMs], under [key]: as a date, and beside it,
  /// where the clock counts since the phone was started, as it is.
  Future<void> _writeMoment(
    SharedPreferences prefs,
    String key,
    int atMs,
  ) async {
    if (!_clock.sinceStart) {
      await prefs.setInt(key, atMs);
      return;
    }
    final run = await _clock.run();
    final date = DateTime.now().millisecondsSinceEpoch + atMs - _clock.nowMs();
    // In one go: a [load] in between would find a date with nothing beside it.
    await Future.wait([
      prefs.setInt(key, date),
      prefs.setString('$key$sinceStartSuffix', '$date|$atMs|$run'),
    ]);
  }

  /// The moment that was stored together with [date] under [key]. Null when
  /// there is none, or when an older release has written the date since: what
  /// stands beside it is then not about this date.
  ({int atMs, String run})? _momentBeside(
    SharedPreferences prefs,
    String key,
    int date,
  ) {
    final parts = prefs.getString('$key$sinceStartSuffix')?.split('|');
    if (parts == null || parts.length != 3 || parts[0] != '$date') return null;
    final atMs = int.tryParse(parts[1]);
    return atMs == null ? null : (atMs: atMs, run: parts[2]);
  }

  /// False when the date stays; without it, what stands beside it says nothing.
  /// In one go as well, or it could take away what is stored next.
  Future<bool> _removeMoment(SharedPreferences prefs, String key) async {
    final [gone, ...] = await Future.wait([
      prefs.remove(key),
      if (_clock.sinceStart) prefs.remove('$key$sinceStartSuffix'),
    ]);
    return gone;
  }

  /// Reads salt/verifier/iterations, retrying the whole triple on any error.
  /// Never throws — the caller's flag-based verdict always gets taken — and
  /// reports WHY the secrets are missing: `readFailed` means no attempt ever
  /// answered, which is retryable; `readFailed == false` with null secrets
  /// means storage answered and there is nothing there.
  Future<
    ({Uint8List? salt, Uint8List? verifier, int iterations, bool readFailed})
  >
  _readSecrets(SharedPreferences prefs) async {
    Object? lastError;
    for (var attempt = 0; attempt <= _secretRetryDelays.length; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(_secretRetryDelays[attempt - 1]);
      }
      try {
        final read = await (() async => (
          salt: _decode(await _readSecret(prefs, saltKey)),
          verifier: _decode(await _readSecret(prefs, verifierKey)),
          iterations:
              int.tryParse(await _readSecret(prefs, iterationsKey) ?? '') ??
              kPasscodeKdfIterations,
        ))().timeout(_secretAttemptTimeout);
        return (
          salt: read.salt,
          verifier: read.verifier,
          iterations: read.iterations,
          readFailed: false,
        );
      } catch (e) {
        lastError = e;
      }
    }
    E2ePersistentDiag.record('PASSCODE_SECRET_UNREADABLE', {
      'errorType': lastError.runtimeType.toString(),
    });
    return (
      salt: null,
      verifier: null,
      iterations: kPasscodeKdfIterations,
      readFailed: true,
    );
  }

  @override
  Future<void> saveCredential({
    required PasscodeMode mode,
    required Uint8List salt,
    required Uint8List verifier,
    required int iterations,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    // Secret first: a failed secret write must not leave a flag claiming a
    // credential that does not exist.
    await _writeSecret(prefs, saltKey, base64Encode(salt));
    await _writeSecret(prefs, verifierKey, base64Encode(verifier));
    await _writeSecret(prefs, iterationsKey, '$iterations');
    await prefs.setString(modeKey, mode.storageValue);
    await prefs.setBool(enabledKey, true);
    await _resetAttempts(prefs);
  }

  @override
  Future<void> clearCredential() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(enabledKey, false);
    await _deleteSecret(prefs, saltKey);
    await _deleteSecret(prefs, verifierKey);
    await _deleteSecret(prefs, iterationsKey);
    await _resetAttempts(prefs);
  }

  @override
  Future<void> saveAutoLockSeconds(int seconds) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(autoLockKey, seconds);
  }

  @override
  Future<void> saveLastActiveAt(int? atMs) async {
    final prefs = await SharedPreferences.getInstance();
    if (atMs == null) {
      // A stamp that stays opens the next start, so a refusal is an error.
      if (!await _removeMoment(prefs, lastActiveKey)) {
        throw StateError('the stamp was not removed');
      }
      return;
    }
    await _writeMoment(prefs, lastActiveKey, atMs);
  }

  @override
  Future<void> saveAttemptState({
    required int failedAttempts,
    required int? lockoutUntilMs,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(failedAttemptsKey, failedAttempts);
    if (lockoutUntilMs == null) {
      await _removeMoment(prefs, lockoutUntilKey);
      return;
    }
    await _writeMoment(prefs, lockoutUntilKey, lockoutUntilMs);
  }

  Future<void> _resetAttempts(SharedPreferences prefs) async {
    await prefs.remove(failedAttemptsKey);
    await _removeMoment(prefs, lockoutUntilKey);
  }

  Future<String?> _readSecret(SharedPreferences prefs, String key) async {
    if (!_useSecure) return prefs.getString(key);
    return _secure.read(key);
  }

  Future<void> _writeSecret(
    SharedPreferences prefs,
    String key,
    String value,
  ) async {
    if (!_useSecure) {
      await prefs.setString(key, value);
      return;
    }
    await _secure.write(key, value);
  }

  Future<void> _deleteSecret(SharedPreferences prefs, String key) async {
    if (!_useSecure) {
      await prefs.remove(key);
      return;
    }
    await _secure.delete(key);
  }

  Uint8List? _decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      return base64Decode(raw);
    } catch (_) {
      return null;
    }
  }
}
