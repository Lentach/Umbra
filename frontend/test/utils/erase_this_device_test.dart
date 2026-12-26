import 'dart:async';

import 'package:fireplace/providers/passcode_provider.dart';
import 'package:fireplace/services/e2e_lock_revoker.dart';
import 'package:fireplace/services/encryption/content_key_manager.dart';
import 'package:fireplace/services/encryption/content_key_wrap.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/services/encryption/sealed_web_content_kv.dart';
import 'package:fireplace/services/encryption/signal_stores.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/local_data_eraser.dart';
import 'package:fireplace/services/passcode_store.dart';
import 'package:fireplace/services/passcode_unlock_gate.dart';
import 'package:fireplace/services/secure_kv.dart';
import 'package:fireplace/utils/erase_this_device.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import '../support/passcode_fakes.dart';

/// Everything is erased in the browser, and somebody signs in without loading
/// the page again. The encryption service and its two stores are the real ones:
/// they keep their keys in memory, and what is written with a key that is gone
/// from the disk is lost at the next start.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const erased = 1;
  const next = 2;

  late MemoryPasscodeStore passcodes;
  late FakeLockSignalHub browser;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    passcodes = MemoryPasscodeStore();
    browser = FakeLockSignalHub();
  });

  Future<_Page> open() async {
    final page = _Page(passcodes, browser);
    await page.lock.initialize();
    return page;
  }

  /// [before] runs right before the first wipe, [after] right after each one.
  Future<void> erase(
    _Page page, {
    Future<void> Function()? before,
    Future<void> Function(int round)? after,
  }) => eraseThisDevice(
    signOut: () async => true,
    disconnect: () {},
    forgetKeys: page.lock.forgetKeysForErase,
    eraser: _Eraser(passcodes, before: before, after: after),
    reportPartial: () {},
    rereadPasscode: page.lock.initialize,
  );

  for (final locked in [false, true]) {
    final how = locked ? 'with the app lock on' : 'without an app lock';

    test('what the next person writes on the same page can be read after a '
        'restart ($how)', () async {
      final page = await open();
      if (locked) await page.turnTheLockOn();
      await page.signIn(erased);

      await erase(page);
      final identity = await page.signIn(next);
      await page.write(next, 'a message of the next person');

      final again = await open();
      expect(again.lock.state, PasscodeLockState.disabled);
      expect(await again.signIn(next), identity);
      expect(await again.read(next), 'a message of the next person');
    });

    test('another open tab writes nothing more of the erased person, and '
        'starts anew ($how)', () async {
      final here = await open();
      if (locked) await here.turnTheLockOn();
      await here.signIn(erased);
      final other = await open();
      if (locked) await other.lock.unlock(_code);
      await other.signIn(erased);
      final itsStore = await other.messages;

      await erase(here);
      await pumpEventQueue();
      try {
        await itsStore.setString('e2e_${erased}_decrypted_2', 'one more');
      } on Object catch (_) {
        // A store that has forgotten its keys refuses.
      }

      expect(other.restarts, isPositive);
      expect(other.gate.isOpen, isFalse, reason: 'its encryption stays down');
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getKeys().where((k) => k.startsWith('e2e_$erased')),
        isEmpty,
      );
    });
  }

  test('a store that opens again right before the wipe, and a row that lands '
      'right after it, do not stand in the way of the next person', () async {
    final page = await open();
    await page.signIn(erased);

    late ContentKv messages;
    await erase(
      page,
      before: () async {
        messages = await page.messages;
        await page.keys.read(key: 'e2e_${erased}_any');
      },
      after: (round) async {
        await messages
            .setString('e2e_${erased}_decrypted_2', 'one more')
            .catchError((Object _) => false); // it has forgotten its keys
        if (round > 1) return;
        await page.keys.write(
          key: 'e2e_${erased}_session_2',
          value: 'one more',
        );
      },
    );
    final identity = await page.signIn(next);
    await page.write(next, 'a message of the next person');

    final again = await open();
    expect(await again.signIn(next), identity);
    expect(await again.read(next), 'a message of the next person');
  });

  test(
    'a tab that starts while everything is being erased starts once more',
    () async {
      final here = await open();
      late _Page started;

      await erase(here, before: () async => started = await open());
      await pumpEventQueue();

      expect(started.restarts, 1);
    },
  );

  for (final (what, revoke) in <(String, Future<void> Function())>[
    ('fails', () => Future.error(StateError('it does not close'))),
    ('never answers', () => Completer<void>().future),
  ]) {
    testWidgets('a store that $what does not hold the erase up', (
      tester,
    ) async {
      final page = _Page(passcodes, browser)..revoke = revoke;
      await page.lock.initialize();

      var done = false;
      unawaited(erase(page).then((_) => done = true));
      await tester.pump(const Duration(seconds: 6)); // before the first wipe
      await tester.pump(const Duration(seconds: 6)); // before the second one

      expect(done, isTrue);
      expect(page.lock.state, PasscodeLockState.disabled);
    });
  }
}

const _code = '123456';
const _secure = FlutterSecureStorageKv(FlutterSecureStorage());

/// One page of the browser: its own lock and vault, and the encryption service
/// over the two sealed stores the web app opens.
class _Page {
  _Page(MemoryPasscodeStore passcodes, FakeLockSignalHub browser) {
    revoke = _service.revokeForPasscodeLock;
    lock = PasscodeProvider(
      store: TabPasscodeStore(passcodes),
      kdf: FakePasscodeKdf(),
      vault: _vault,
      gate: gate,
      revoker: E2eLockRevoker()..onRevoke = () => revoke(),
      openLockSignalFn: browser.open,
      wrapKeys: true,
      canRelaunch: () => true,
      relaunch: () => restarts++,
      vaultRecordOnDisk: () => ContentKeyWrap(meta: _secure).readMeta(),
      siteAnswers: () async => true,
    );
    _service
      ..debugSetDualStorage(keys)
      ..debugSetContentKvOpener(
        () async => SealedWebContentKv.open(
          prefs: await SharedPreferences.getInstance(),
          keys: ContentKeyManager(_secure, wrap: _vault),
          sealer: FakeContentSealer(),
          lock: <T>(name, action) => action(),
        ),
      );
  }

  final ContentKeyWrap _vault = ContentKeyWrap(
    sealer: FakeContentSealer(),
    meta: _secure,
  );
  final EncryptionService _service = EncryptionService();

  /// The store of the Signal keys and sessions.
  late final DualStorage keys = DualStorage(
    const FlutterSecureStorage(),
    sigKeys: ContentKeyManager(
      _secure,
      keyPrefix: ContentKeyManager.sigKeyPrefix,
      wrap: _vault,
    ),
    sigSealer: FakeContentSealer(),
    sigLock: <T>(name, action) => action(),
    debugForceSealedWeb: true,
  );
  final PasscodeUnlockGate gate = PasscodeUnlockGate();
  late final PasscodeProvider lock;
  late Future<void> Function() revoke;
  int restarts = 0;

  Future<void> turnTheLockOn() async => expect(
    await lock.enable(passcode: _code, mode: PasscodeMode.digits6),
    isTrue,
  );

  /// Starts the encryption for [user]; the answer is their identity here.
  Future<String?> signIn(int user) async {
    await _service.initialize(
      user,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    return _service.getIdentityFingerprint();
  }

  Future<ContentKv> get messages => _service.contentKv;

  Future<void> write(int user, String text) async =>
      expect(await (await messages).setString(_row(user), text), isTrue);

  Future<String?> read(int user) async =>
      (await messages).getString(_row(user));

  static String _row(int user) => 'e2e_${user}_decrypted_1';
}

/// Empties the disk, as the real one does in the browser.
class _Eraser implements LocalDataEraser {
  _Eraser(this._passcodes, {this.before, this.after});

  final MemoryPasscodeStore _passcodes;
  final Future<void> Function()? before;
  final Future<void> Function(int round)? after;
  int _round = 0;

  @override
  Future<LocalDataEraseReport> eraseEverything() async {
    if (++_round == 1) await before?.call();
    await (await SharedPreferences.getInstance()).clear();
    await SharedPreferencesAsync().clear();
    await const FlutterSecureStorage().deleteAll();
    _passcodes.record = PasscodeRecord.disabled;
    await after?.call(_round);
    return const LocalDataEraseReport(failed: []);
  }
}
