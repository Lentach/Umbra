import 'package:fireplace/providers/passcode_provider.dart';
import 'package:fireplace/services/e2e_lock_revoker.dart';
import 'package:fireplace/services/encryption/content_key_wrap.dart';
import 'package:fireplace/services/passcode_store.dart';
import 'package:fireplace/services/passcode_unlock_gate.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../support/passcode_fakes.dart';
import '../support/phone_lock_clock.dart';

/// The app lock on a phone goes by the time that has passed. The provider with
/// its real store, over what is on the disk: every start of the app reads it
/// anew.
void main() {
  const right = '1234';
  const wrong = '9999';
  const lastActive = DevicePasscodeStore.lastActiveKey;
  const lockoutUntil = DevicePasscodeStore.lockoutUntilKey;

  late FakePhoneLockClock clock;
  late MemorySecureKv secure;

  /// A new process of the app, before its lock has judged.
  PasscodeProvider process() {
    SharedPreferences.resetStatic();
    return PasscodeProvider(
      store: DevicePasscodeStore(
        secure: secure,
        useSecureStorage: true,
        clock: clock,
      ),
      kdf: FakePasscodeKdf(),
      vault: ContentKeyWrap(
        sealer: FakeContentSealer(),
        meta: MemorySecureKv(),
      ),
      gate: PasscodeUnlockGate(),
      revoker: E2eLockRevoker(),
      wrapKeys: false,
      canRelaunch: () => false,
    );
  }

  Future<PasscodeProvider> start() async {
    final app = process();
    await app.initialize();
    return app;
  }

  Future<PasscodeProvider> startWithLock() async {
    final app = await start();
    expect(
      await app.enable(passcode: right, mode: PasscodeMode.digits4),
      isTrue,
    );
    return app;
  }

  Future<void> wrongCodes(PasscodeProvider app, int times) async {
    for (var i = 0; i < times; i++) {
      expect(await app.unlock(wrong), PasscodeUnlockResult.wrong);
    }
  }

  /// What an older release does: it writes and removes the dates alone.
  Future<void> olderReleaseWrites(String key, DateTime? date) async {
    final disk = SharedPreferencesStorePlatform.instance;
    if (date == null) {
      await disk.remove('flutter.$key');
    } else {
      await disk.setValue('Int', 'flutter.$key', date.millisecondsSinceEpoch);
    }
  }

  Future<int?> dateOnDisk(String key) async {
    final all = await SharedPreferencesStorePlatform.instance.getAll();
    return all['flutter.$key'] as int?;
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    clock = FakePhoneLockClock();
    secure = MemorySecureKv();
  });

  group('away', () {
    test('shorter than the chosen time stays open, longer asks', () async {
      final app = await startWithLock();

      await app.noteBackgrounded();
      clock.pass(const Duration(seconds: 59));
      await app.evaluateOnForeground();
      expect(app.state, PasscodeLockState.unlocked);

      await app.noteBackgrounded();
      clock.pass(const Duration(seconds: 60));
      await app.evaluateOnForeground();
      expect(app.state, PasscodeLockState.locked);
    });

    test('a start of the app judges the same absence', () async {
      final app = await startWithLock();
      await app.noteBackgrounded();

      clock.pass(const Duration(seconds: 30));
      expect((await start()).state, PasscodeLockState.unlocked);

      clock.pass(const Duration(seconds: 30));
      expect((await start()).state, PasscodeLockState.locked);
    });

    test('a phone that was started anew asks, however long it runs', () async {
      for (final running in [
        const Duration(seconds: 40),
        // As long as when the app was left, and a little more.
        const Duration(days: 3, seconds: 10),
      ]) {
        SharedPreferences.setMockInitialValues({});
        clock = FakePhoneLockClock();
        final app = await startWithLock();
        await app.noteBackgrounded();

        clock.restart(running: running);
        expect((await start()).state, PasscodeLockState.locked);
      }
    });

    test('what the release before has stored asks once', () async {
      await startWithLock();
      await olderReleaseWrites(
        lastActive,
        DateTime.now().subtract(const Duration(seconds: 5)),
      );

      final app = await start();
      expect(app.state, PasscodeLockState.locked);
      expect(await app.unlock(right), PasscodeUnlockResult.ok);

      await app.noteBackgrounded();
      clock.pass(const Duration(seconds: 5));
      expect((await start()).state, PasscodeLockState.unlocked);
    });

    test('an older release in between is not passed over', () async {
      // It locks, which removes the date, or it is left and writes its own.
      for (final date in [
        null,
        DateTime.now().add(const Duration(seconds: 2)),
      ]) {
        SharedPreferences.setMockInitialValues({});
        final app = await startWithLock();
        await app.noteBackgrounded();
        await olderReleaseWrites(lastActive, date);
        clock.pass(const Duration(seconds: 1));
        expect((await start()).state, PasscodeLockState.locked);
      }
    });

    test(
      'a read while the moment is being stored finds it or the one before',
      () async {
        await startWithLock();
        final store = DevicePasscodeStore(
          secure: secure,
          useSecureStorage: true,
          clock: clock,
        );
        await store.saveLastActiveAt(0);

        // Stored at every point of a read that is under way.
        for (var point = 1; point <= 60; point++) {
          final read = store.load();
          for (var i = 0; i < point; i++) {
            await Future<void>.microtask(() {});
          }
          final stored = store.saveLastActiveAt(point);
          expect((await read).lastActiveAtMs, isIn([point - 1, point]));
          await stored;
        }
      },
    );

    test('a moment stored right after one was cleared stays', () async {
      await startWithLock();
      final store = DevicePasscodeStore(
        secure: secure,
        useSecureStorage: true,
        clock: clock,
      );
      await store.saveLastActiveAt(1);
      final disk = SharedPreferencesStorePlatform.instance;
      SharedPreferencesStorePlatform.instance = _SlowDisk(await disk.getAll());
      addTearDown(() => SharedPreferencesStorePlatform.instance = disk);

      final cleared = store.saveLastActiveAt(null);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await store.saveLastActiveAt(2);
      await cleared;
      expect((await store.load()).lastActiveAtMs, 2);
    });

    test('the release before finds the date it knows', () async {
      final app = await startWithLock();
      clock.pass(const Duration(minutes: 1));
      await app.noteBackgrounded();

      expect(
        await dateOnDisk(lastActive),
        closeTo(DateTime.now().millisecondsSinceEpoch, 2000),
      );
    });
  });

  group('the pause after wrong codes', () {
    test(
      'lasts its step of time that has passed, then the code opens',
      () async {
        final app = await startWithLock();
        await app.lockNow();
        await wrongCodes(app, 5);
        expect(app.lockoutRemaining, const Duration(seconds: 30));

        clock.pass(const Duration(seconds: 29));
        expect(
          await app.unlock(right),
          PasscodeUnlockResult.temporarilyBlocked,
        );
        clock.pass(const Duration(seconds: 1));
        expect(app.lockoutRemaining, isNull);
        expect(await app.unlock(right), PasscodeUnlockResult.ok);
      },
    );

    test('goes on over every start of the app', () async {
      final app = await startWithLock();
      await app.lockNow();
      await wrongCodes(app, 5);

      for (var i = 1; i <= 5; i++) {
        clock.pass(const Duration(seconds: 5));
        expect(
          (await start()).lockoutRemaining,
          Duration(seconds: 30 - 5 * i),
        );
      }
      clock.pass(const Duration(seconds: 5));
      final last = await start();
      expect(last.lockoutRemaining, isNull);
      expect(await last.unlock(right), PasscodeUnlockResult.ok);
    });

    test('one from before the phone was started anew lasts its step from that '
        'start on', () async {
      final app = await startWithLock();
      await app.lockNow();
      await wrongCodes(app, 5);

      clock.restart(running: const Duration(seconds: 10));
      expect((await start()).lockoutRemaining, const Duration(seconds: 20));
      clock.pass(const Duration(seconds: 15));
      expect((await start()).lockoutRemaining, const Duration(seconds: 5));
      clock.pass(const Duration(seconds: 5));
      expect((await start()).lockoutRemaining, isNull);
      // It is over for good, also once the phone runs as long as it did when
      // the pause began.
      clock.pass(const Duration(days: 3));
      expect((await start()).lockoutRemaining, isNull);
    });

    test(
      'one that is over stays over when the phone is started anew',
      () async {
        final app = await startWithLock();
        await app.lockNow();
        await wrongCodes(app, 5);
        clock.pass(const Duration(seconds: 30));
        await app.noteBackgrounded();

        clock.restart(running: Duration.zero);
        final again = await start();
        expect(again.lockoutRemaining, isNull);
        // The next wrong code goes on where the last one was.
        await wrongCodes(again, 1);
        expect(again.lockoutRemaining, const Duration(minutes: 1));
      },
    );

    test(
      'one whose step has passed since that start is over as well',
      () async {
        final app = await startWithLock();
        await app.lockNow();
        await wrongCodes(app, 5);

        clock.restart(running: const Duration(seconds: 30));
        expect((await start()).lockoutRemaining, isNull);
        clock.restart(running: Duration.zero);
        expect((await start()).lockoutRemaining, isNull);
      },
    );

    test('holds when the disk takes no new value', () async {
      final app = await startWithLock();
      await app.lockNow();
      await wrongCodes(app, 5);
      await olderReleaseWrites(
        lockoutUntil,
        DateTime.now().add(const Duration(seconds: 12)),
      );
      final disk = SharedPreferencesStorePlatform.instance;
      SharedPreferencesStorePlatform.instance = _FullDisk(await disk.getAll());
      addTearDown(() => SharedPreferencesStorePlatform.instance = disk);

      final again = await start();
      expect(again.state, PasscodeLockState.locked);
      expect(again.lockoutRemaining, const Duration(seconds: 30));
      clock.pass(const Duration(seconds: 30));
      expect(again.lockoutRemaining, isNull);
    });

    test(
      'never lasts longer than one step, however long the phone runs',
      () async {
        for (final running in [
          Duration.zero,
          const Duration(days: 2, hours: 23, minutes: 59, seconds: 50),
          const Duration(days: 3, seconds: 5),
          const Duration(days: 9),
        ]) {
          SharedPreferences.setMockInitialValues({});
          clock = FakePhoneLockClock();
          final app = await startWithLock();
          await app.lockNow();
          await wrongCodes(app, 5);

          clock.restart(running: running);
          final again = await start();
          expect(
            again.lockoutRemaining ?? Duration.zero,
            lessThanOrEqualTo(const Duration(seconds: 30)),
          );
          clock.pass(const Duration(seconds: 30));
          expect(await again.unlock(right), PasscodeUnlockResult.ok);
        }
      },
    );

    test('one that the release before has stored lasts its step once more, and '
        'no start of the app begins it anew', () async {
      for (final date in [
        DateTime.now().add(const Duration(seconds: 12)),
        DateTime.now().subtract(const Duration(seconds: 12)),
      ]) {
        SharedPreferences.setMockInitialValues({});
        final app = await startWithLock();
        await app.lockNow();
        await wrongCodes(app, 5);
        clock.pass(const Duration(seconds: 10));
        await olderReleaseWrites(lockoutUntil, date);

        expect((await start()).lockoutRemaining, const Duration(seconds: 30));
        clock.pass(const Duration(seconds: 12));
        expect((await start()).lockoutRemaining, const Duration(seconds: 18));
        clock.pass(const Duration(seconds: 18));
        expect(
          await (await start()).unlock(right),
          PasscodeUnlockResult.ok,
        );
      }
    });

    test('the release before finds the date it knows', () async {
      final app = await startWithLock();
      await app.lockNow();
      await wrongCodes(app, 5);
      clock.pass(const Duration(seconds: 30));
      await wrongCodes(app, 1);

      expect(
        await dateOnDisk(lockoutUntil),
        closeTo(
          DateTime.now().add(const Duration(minutes: 1)).millisecondsSinceEpoch,
          2000,
        ),
      );
    });

    test('the right code leaves nothing of it', () async {
      final app = await startWithLock();
      await app.lockNow();
      await wrongCodes(app, 5);
      clock.pass(const Duration(seconds: 30));
      expect(await app.unlock(right), PasscodeUnlockResult.ok);

      final kept = await SharedPreferencesStorePlatform.instance.getAll();
      expect(kept.keys.where((key) => key.contains('lockout')), isEmpty);
    });
  });
}

/// Takes its time to remove a value.
class _SlowDisk extends InMemorySharedPreferencesStore {
  _SlowDisk(super.data) : super.withData();

  @override
  Future<bool> remove(String key) async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    return super.remove(key);
  }
}

/// Reads what is there and refuses every write.
class _FullDisk extends InMemorySharedPreferencesStore {
  _FullDisk(super.data) : super.withData();

  @override
  Future<bool> setValue(String valueType, String key, Object value) =>
      throw StateError('the disk is full');
}
