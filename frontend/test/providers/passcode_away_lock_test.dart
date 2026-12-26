import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:fireplace/providers/passcode_provider.dart';
import 'package:fireplace/services/e2e_lock_revoker.dart';
import 'package:fireplace/services/encryption/content_key_wrap.dart';
import 'package:fireplace/services/passcode_kdf.dart';
import 'package:fireplace/services/passcode_store.dart';
import 'package:fireplace/services/passcode_unlock_gate.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/passcode_fakes.dart';

/// The lock's time counts in a hidden tab as well (web): when it is up, the
/// keys leave the memory and the page starts anew, as at 0 s.
void main() {
  const code = '123456';

  late MemoryPasscodeStore store;
  late MemorySecureKv vaultStore;

  setUp(() {
    store = MemoryPasscodeStore();
    vaultStore = MemorySecureKv();
  });

  T settle<T>(FakeAsync async, Future<T> work) {
    late T out;
    var done = false;
    unawaited(
      work.then((value) {
        out = value;
        done = true;
      }),
    );
    async.flushMicrotasks();
    expect(done, isTrue, reason: 'the call should be through by now');
    return out;
  }

  test('left for longer than the time: it locks while away, starts anew, '
      'and does so once', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)..withPasscode();
      settle(async, tab.lock.noteBackgrounded());

      async.elapse(const Duration(seconds: 59));
      expect(tab.lock.state, PasscodeLockState.unlocked);

      async.elapse(const Duration(seconds: 2));
      expect(tab.lock.state, PasscodeLockState.locked);
      expect(tab.vault.isLocked, isTrue);
      expect(tab.revoked, 1);
      expect(tab.restarts, 1);

      async.elapse(const Duration(hours: 2));
      expect(tab.restarts, 1);
    });
  });

  test('back before the time is up: nothing locks later', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)..withPasscode();
      settle(async, tab.lock.noteBackgrounded());
      async.elapse(const Duration(seconds: 30));
      settle(async, tab.lock.evaluateOnForeground());

      async.elapse(const Duration(hours: 2));

      expect(tab.lock.state, PasscodeLockState.unlocked);
      expect(tab.restarts, 0);
    });
  });

  test('left a second time: the time counts from there', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)..withPasscode();
      settle(async, tab.lock.noteBackgrounded());
      async.elapse(const Duration(seconds: 40));
      settle(async, tab.lock.evaluateOnForeground());
      settle(async, tab.lock.noteBackgrounded());

      async.elapse(const Duration(seconds: 40));
      expect(tab.lock.state, PasscodeLockState.unlocked);

      async.elapse(const Duration(seconds: 21));
      expect(tab.lock.state, PasscodeLockState.locked);
    });
  });

  test('the computer slept and no timer rang: the return locks all the same, '
      'and only the return', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)..withPasscode();
      settle(async, tab.lock.noteBackgrounded());
      tab.slept = const Duration(minutes: 10);

      settle(async, tab.lock.evaluateOnForeground());
      expect(tab.lock.state, PasscodeLockState.locked);
      expect(tab.restarts, 1);

      async.elapse(const Duration(hours: 1));
      expect(tab.restarts, 1);
    });
  });

  test('something is still being sent: it waits for that, then it locks', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)..withPasscode();
      var sending = true;
      tab.lock.unfinishedWork = () => sending;
      settle(async, tab.lock.noteBackgrounded());

      async.elapse(const Duration(minutes: 10));
      expect(tab.lock.state, PasscodeLockState.unlocked);
      expect(tab.restarts, 0);

      sending = false;
      async.elapse(const Duration(seconds: 5));
      expect(tab.lock.state, PasscodeLockState.locked);
      expect(tab.restarts, 1);
    });
  });

  test('something is still being sent and the person comes back late: '
      'the return locks, as ever', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)..withPasscode();
      tab.lock.unfinishedWork = () => true;
      settle(async, tab.lock.noteBackgrounded());
      async.elapse(const Duration(minutes: 2));

      settle(async, tab.lock.evaluateOnForeground());

      expect(tab.lock.state, PasscodeLockState.locked);
    });
  });

  for (final what in ['the file picker', 'the linking of a device']) {
    test('$what is no leaving: nothing locks until it is over', () {
      fakeAsync((async) {
        final tab = _Tab(async, store, vaultStore)..withPasscode();
        void set({required bool on}) =>
            what == 'the file picker' ? tab.picking = on : tab.linking = on;
        set(on: true);
        settle(async, tab.lock.noteBackgrounded());
        async.elapse(const Duration(minutes: 9));
        expect(tab.lock.state, PasscodeLockState.unlocked);

        set(on: false);
        async.elapse(const Duration(seconds: 5));
        expect(tab.lock.state, PasscodeLockState.locked);
      });
    });
  }

  test('no line: it locks and forgets the keys at once, and starts anew only '
      'when the site answers', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)
        ..withPasscode()
        ..site = () async => false;
      settle(async, tab.lock.noteBackgrounded());

      async.elapse(const Duration(minutes: 5));
      expect(tab.lock.state, PasscodeLockState.locked);
      expect(tab.vault.isLocked, isTrue);
      expect(tab.revoked, 1);
      expect(tab.restarts, 0);

      tab.site = () async => true;
      async.elapse(const Duration(minutes: 1));
      expect(tab.restarts, 1);

      async.elapse(const Duration(hours: 1));
      expect(tab.restarts, 1);
    });
  });

  test('no line and the person comes back: the code screen stands there, the '
      'code opens it in place, and nothing starts anew afterwards', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)
        ..withPasscode()
        ..site = () async => false;
      settle(async, tab.lock.noteBackgrounded());
      async.elapse(const Duration(seconds: 61));

      settle(async, tab.lock.evaluateOnForeground());
      expect(tab.lock.state, PasscodeLockState.locked);
      expect(settle(async, tab.lock.unlock(code)), PasscodeUnlockResult.ok);
      expect(tab.lock.state, PasscodeLockState.unlocked);
      expect(tab.restored, 1);

      tab.site = () async => true;
      async.elapse(const Duration(hours: 1));
      expect(tab.restarts, 0);
      expect(tab.lock.state, PasscodeLockState.unlocked);
    });
  });

  test('the site answers only after the code was entered: the open app does '
      'not start anew', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)..withPasscode();
      final answer = Completer<bool>();
      tab.site = () => answer.future;
      settle(async, tab.lock.noteBackgrounded());
      async.elapse(const Duration(seconds: 61));
      settle(async, tab.lock.evaluateOnForeground());
      settle(async, tab.lock.unlock(code));

      answer.complete(true);
      async.flushMicrotasks();

      expect(tab.restarts, 0);
      expect(tab.lock.state, PasscodeLockState.unlocked);
    });
  });

  test('two tabs: each counts its own time, and one that locked and started '
      'anew does not lengthen the time of the other', () {
    fakeAsync((async) {
      final a = _Tab(async, store, vaultStore)..withPasscode();
      final b = _Tab(async, store, vaultStore)..unlocks(code);
      settle(async, a.lock.noteBackgrounded());
      async.elapse(const Duration(seconds: 50));
      settle(async, b.lock.noteBackgrounded());
      final left = store.record.lastActiveAtMs;

      async.elapse(const Duration(seconds: 15));
      expect(a.lock.state, PasscodeLockState.locked);
      expect(b.lock.state, PasscodeLockState.unlocked);
      // Tab A starts anew, still hidden.
      final again = _Tab(async, store, vaultStore)..boots();
      settle(async, again.lock.noteBackgrounded());
      expect(store.record.lastActiveAtMs, left);

      async.elapse(const Duration(seconds: 46));
      expect(b.lock.state, PasscodeLockState.locked);
    });
  });

  test('locked by the padlock while away: the time that is up later does not '
      'start it anew once more', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)..withPasscode();
      settle(async, tab.lock.noteBackgrounded());
      settle(async, tab.lock.lockNow());
      expect(tab.restarts, 1);

      async.elapse(const Duration(minutes: 5));

      expect(tab.restarts, 1);
      expect(tab.revoked, 1);
    });
  });

  test('the store answers late, and the person is back and may stay (another '
      'tab was left later): nothing locks under their eyes', () {
    fakeAsync((async) {
      final slow = _SlowStore();
      final tab = _Tab(async, slow, vaultStore)..withPasscode();
      settle(async, tab.lock.noteBackgrounded());
      async.elapse(const Duration(seconds: 59));
      settle(async, slow.saveLastActiveAt(tab.now() - 1000));
      final reading = slow.hold();
      async.elapse(const Duration(seconds: 2));

      unawaited(tab.lock.evaluateOnForeground());
      reading.complete();
      async.flushMicrotasks();

      expect(tab.lock.state, PasscodeLockState.unlocked);
      expect(tab.restarts, 0);
    });
  });

  test('the store fails when the time is up: it looks again and locks', () {
    fakeAsync((async) {
      final slow = _SlowStore();
      final tab = _Tab(async, slow, vaultStore)..withPasscode();
      settle(async, tab.lock.noteBackgrounded());
      final reading = slow.hold();
      async.elapse(const Duration(seconds: 61));
      reading.completeError(StateError('the store is busy'));
      async.flushMicrotasks();
      expect(tab.lock.state, PasscodeLockState.unlocked);

      slow.release();
      async.elapse(const Duration(seconds: 5));

      expect(tab.lock.state, PasscodeLockState.locked);
      expect(tab.restarts, 1);
    });
  });

  test('back at the code screen after a lock without a line: nothing starts '
      'anew under the fingers, but it does when they leave again', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)
        ..withPasscode()
        ..site = () async => false;
      settle(async, tab.lock.noteBackgrounded());
      async.elapse(const Duration(seconds: 61));
      settle(async, tab.lock.evaluateOnForeground());

      tab.site = () async => true;
      async.elapse(const Duration(minutes: 10));

      expect(tab.restarts, 0);
      expect(tab.lock.state, PasscodeLockState.locked);

      settle(async, tab.lock.noteBackgrounded());
      expect(tab.restarts, 1);
    });
  });

  test('back while our site is still being asked: nothing starts anew under '
      'the fingers, nor later once the code opened the app', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)..withPasscode();
      final answer = Completer<bool>();
      tab.site = () => answer.future;
      settle(async, tab.lock.noteBackgrounded());
      async.elapse(const Duration(seconds: 61));
      expect(tab.lock.state, PasscodeLockState.locked);

      settle(async, tab.lock.evaluateOnForeground());
      answer.complete(true);
      async.elapse(const Duration(seconds: 1));
      expect(tab.restarts, 0);

      settle(async, tab.lock.unlock('123456'));
      expect(tab.lock.state, PasscodeLockState.unlocked);
      settle(async, tab.lock.noteBackgrounded());
      async.elapse(const Duration(seconds: 30));
      expect(tab.restarts, 0);
    });
  });

  test('turned off and on again from the code screen: the restart that was '
      'owed is not', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)
        ..withPasscode()
        ..site = () async => false;
      settle(async, tab.lock.noteBackgrounded());
      async.elapse(const Duration(seconds: 61));
      settle(async, tab.lock.evaluateOnForeground());
      expect(tab.lock.state, PasscodeLockState.locked);
      settle(async, tab.lock.disable(passcode: '123456'));
      settle(
        async,
        tab.lock.enable(passcode: '123456', mode: PasscodeMode.digits6),
      );
      expect(tab.lock.state, PasscodeLockState.unlocked);

      tab.site = () async => true;
      settle(async, tab.lock.noteBackgrounded());
      async.elapse(const Duration(seconds: 30));
      expect(tab.restarts, 0);
    });
  });

  test('gone from the code screen to a window beside it: the page that is '
      'still seen does not start anew; once hidden, it does', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)
        ..withPasscode()
        ..site = () async => false;
      settle(async, tab.lock.noteBackgrounded());
      async.elapse(const Duration(seconds: 61));
      settle(async, tab.lock.evaluateOnForeground());

      tab
        ..site = (() async => true)
        ..hidden = false;
      settle(async, tab.lock.noteBackgrounded());
      async.elapse(const Duration(minutes: 5));
      expect(tab.restarts, 0);

      tab.hidden = true;
      async.elapse(const Duration(minutes: 1));
      expect(tab.restarts, 1);
    });
  });

  test('a window that is seen beside another one stays as it is; once it is '
      'hidden, it locks', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)
        ..withPasscode()
        ..hidden = false;
      settle(async, tab.lock.noteBackgrounded());
      async.elapse(const Duration(minutes: 20));
      expect(tab.lock.state, PasscodeLockState.unlocked);
      expect(tab.restarts, 0);

      tab.hidden = true;
      async.elapse(const Duration(seconds: 5));
      expect(tab.lock.state, PasscodeLockState.locked);
      expect(tab.restarts, 1);
    });
  });

  test('work that never ends holds the lock back for ten minutes, not '
      'longer', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)..withPasscode();
      tab.lock.unfinishedWork = () => true;
      settle(async, tab.lock.noteBackgrounded());
      async.elapse(const Duration(minutes: 10, seconds: 50));
      expect(tab.lock.state, PasscodeLockState.unlocked);

      async.elapse(const Duration(seconds: 15));
      expect(tab.lock.state, PasscodeLockState.locked);
      expect(tab.restarts, 1);
    });
  });

  test('the clock was set back while away: it locks, as on a return', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)..withPasscode();
      settle(async, tab.lock.noteBackgrounded());
      tab.slept = -const Duration(days: 30);
      async.elapse(const Duration(seconds: 61));

      expect(tab.lock.state, PasscodeLockState.locked);
      expect(tab.restarts, 1);
    });
  });

  test("a new code that is just taking the old one's place, and a lock that "
      'is being turned off, are finished first', () {
    for (final (String what, Future<bool> Function(PasscodeProvider) start)
        in <(String, Future<bool> Function(PasscodeProvider))>[
          (
            'a new code',
            (lock) => lock.change(
              current: '123456',
              next: '654321',
              mode: PasscodeMode.digits6,
            ),
          ),
          ('the lock off', (lock) => lock.disable(passcode: '123456')),
        ]) {
      fakeAsync((async) {
        final kdf = _HeldKdf();
        final tab = _Tab(
          async,
          MemoryPasscodeStore(),
          MemorySecureKv(),
          kdf: kdf,
        )..withPasscode();
        final held = kdf.hold = Completer<void>();
        bool? done;
        unawaited(start(tab.lock).then((ok) => done = ok));
        settle(async, tab.lock.noteBackgrounded());
        async.elapse(const Duration(minutes: 3));
        expect(tab.lock.state, PasscodeLockState.unlocked, reason: what);
        expect(done, isNull, reason: what);

        kdf.hold = null;
        held.complete();
        async.elapse(const Duration(seconds: 5));

        expect(done, isTrue, reason: what);
        final off = tab.lock.state == PasscodeLockState.disabled;
        expect(off, what == 'the lock off');
        expect(tab.restarts, off ? 0 : 1, reason: what);
      });
    }
  });

  test('"immediately" stays as it was: one lock at once, and none after the '
      'file picker', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)..withPasscode();
      settle(async, tab.lock.setAutoLockSeconds(0));
      tab.picking = true;
      settle(async, tab.lock.noteBackgrounded());
      tab.picking = false;
      async.elapse(const Duration(minutes: 5));
      expect(tab.lock.state, PasscodeLockState.unlocked);
      tab.picking = true;
      settle(async, tab.lock.evaluateOnForeground());
      tab.picking = false;

      settle(async, tab.lock.noteBackgrounded());
      async.elapse(const Duration(minutes: 5));
      expect(tab.lock.state, PasscodeLockState.locked);
      expect(tab.restarts, 1);
    });
  });

  test('a longer time chosen in another tab counts', () {
    fakeAsync((async) {
      final tab = _Tab(async, store, vaultStore)..withPasscode();
      settle(async, tab.lock.noteBackgrounded());
      settle(async, store.saveAutoLockSeconds(300));

      async.elapse(const Duration(seconds: 299));
      expect(tab.lock.state, PasscodeLockState.unlocked);

      async.elapse(const Duration(seconds: 2));
      expect(tab.lock.state, PasscodeLockState.locked);
    });
  });

  /// Each tab keeps its own copy of what lies on the disk, and nothing tells
  /// it that another one has changed the lock. Keys sealed with a salt that is
  /// gone from the disk can never be opened again: every chat is lost.
  group('the lock is changed in another tab', () {
    const next = '654321';

    void freshDisk() {
      store = MemoryPasscodeStore();
      vaultStore = MemorySecureKv()
        ..store.addAll({
          'fp_content_key_k1': 'ab' * 32,
          'fp_sig_key_k1': 'cd' * 32,
        });
    }

    setUp(freshDisk);

    _Tab tab(FakeAsync async, {PasscodeKdf? kdf}) =>
        _Tab(async, TabPasscodeStore(store), vaultStore, kdf: kdf);

    /// [act] on a page that is being replaced: nobody gets an answer.
    void expectStartsAnew(
      FakeAsync async,
      _Tab tab,
      Future<void> Function() act,
    ) {
      final before = tab.restarts;
      var answered = false;
      unawaited(act().then((_) => answered = true));
      async.flushMicrotasks();
      expect(tab.restarts, before + 1);
      expect(answered, isFalse);
    }

    /// The app is opened again, with [code] when it asks for one, and can open
    /// its keys: without them it has no chats.
    void expectReadableNextTime(FakeAsync async, {String? code}) {
      final again = tab(async)..boots();
      expect(
        again.lock.state,
        code == null ? PasscodeLockState.disabled : PasscodeLockState.locked,
      );
      if (code != null) {
        expect(settle(async, again.lock.unlock(code)), PasscodeUnlockResult.ok);
      }
      for (final MapEntry(key: name, value: stored)
          in vaultStore.store.entries) {
        if (!WrappedContentKey.isEnvelope(stored)) continue;
        expect(
          settle(async, again.vault.unwrapKey(stored)),
          isNotNull,
          reason: '$name can not be opened any more',
        );
      }
    }

    /// The tab `here` is asked for the code while `other` stands open.
    final waysToTheCodeScreen =
        <String, _Tab Function(FakeAsync async, _Tab other)>{
          'its time was up in the background': (async, other) {
            final left = tab(async)..unlocks(code);
            settle(async, left.lock.noteBackgrounded());
            async.elapse(const Duration(seconds: 61));
            expect(left.restarts, 1);
            return tab(async)..boots();
          },
          'it locks "immediately"': (async, other) {
            settle(async, other.lock.setAutoLockSeconds(0));
            final left = tab(async)..unlocks(code);
            settle(async, left.lock.noteBackgrounded());
            expect(left.restarts, 1);
            return tab(async)..boots();
          },
          'the padlock had locked both': (async, other) {
            settle(async, other.lock.lockNow());
            expect(
              settle(async, other.lock.unlock(code)),
              PasscodeUnlockResult.ok,
            );
            return tab(async)..boots();
          },
          'the browser had opened both again': (async, other) =>
              tab(async)..boots(),
          'its time was up without a line, so it stayed': (async, other) {
            final left = tab(async)
              ..unlocks(code)
              ..site = () async => false;
            settle(async, left.lock.noteBackgrounded());
            async.elapse(const Duration(seconds: 61));
            settle(async, left.lock.evaluateOnForeground());
            left.site = () async => true;
            return left;
          },
        };

    for (final MapEntry(key: way, value: atTheCodeScreen)
        in waysToTheCodeScreen.entries) {
      test('turned off there, the old code here ($way)', () {
        fakeAsync((async) {
          final other = tab(async)..withPasscode();
          final here = atTheCodeScreen(async, other);
          expect(here.lock.state, PasscodeLockState.locked);
          expect(settle(async, other.lock.disable(passcode: code)), isTrue);

          expectStartsAnew(async, here, () => here.lock.unlock(code));

          expectReadableNextTime(async);
        });
      });

      test('another code there, the old and the new one here ($way)', () {
        for (final typed in [code, next]) {
          freshDisk();
          fakeAsync((async) {
            final other = tab(async)..withPasscode();
            final here = atTheCodeScreen(async, other);
            expect(
              settle(
                async,
                other.lock.change(
                  current: code,
                  next: next,
                  mode: PasscodeMode.digits6,
                ),
              ),
              isTrue,
            );

            expectStartsAnew(async, here, () => here.lock.unlock(typed));

            expect(store.record.failedAttempts, 0);
            expectReadableNextTime(async, code: next);
          });
        }
      });
    }

    test('turned on there, and here as well, where the settings still say '
        '"off"', () {
      fakeAsync((async) {
        final here = tab(async)..boots();
        tab(async).withPasscode();

        expectStartsAnew(
          async,
          here,
          () => here.lock.enable(passcode: code, mode: PasscodeMode.digits6),
        );

        expectReadableNextTime(async, code: code);
      });
    });

    test('turned off there while the key is being worked out here', () {
      fakeAsync((async) {
        final kdf = _HeldKdf();
        final other = tab(async)..withPasscode();
        final here = tab(async, kdf: kdf)..boots();
        final held = kdf.hold = Completer<void>();
        unawaited(here.lock.unlock(code));
        async.flushMicrotasks();
        settle(async, other.lock.disable(passcode: code));

        kdf.hold = null;
        held.complete();
        async.flushMicrotasks();

        expect(here.lock.state, PasscodeLockState.locked);
        expectReadableNextTime(async);
      });
    });

    test('the other tab was killed while it turned the lock off: the keys lie '
        'open, the vault has no salt any more, the code still stands', () {
      fakeAsync((async) {
        final other = tab(async)..withPasscode();
        final here = tab(async)..boots();
        settle(async, other.vault.unwrapAllKeys(kPasscodeWrappedKeyPrefixes));
        settle(async, other.vault.disableWrapping());

        expectStartsAnew(async, here, () => here.lock.unlock(code));

        expectReadableNextTime(async, code: code);
      });
    });

    test('turned off there, and an open tab here takes keys over from the 12 '
        'words', () {
      fakeAsync((async) {
        final here = tab(async)..withPasscode();
        final other = tab(async)..unlocks(code);
        settle(async, other.lock.disable(passcode: code));

        settle(async, here.lock.wrapRawKeysNow());

        expectReadableNextTime(async);
      });
    });

    test('turned on there while the code is being worked out here (a page that '
        'was put to sleep)', () {
      fakeAsync((async) {
        final kdf = _HeldKdf();
        final here = tab(async, kdf: kdf)..boots();
        final held = kdf.hold = Completer<void>();
        bool? done;
        unawaited(
          here.lock
              .enable(passcode: next, mode: PasscodeMode.digits6)
              .then((ok) => done = ok),
        );
        async.flushMicrotasks();
        tab(async).withPasscode();

        kdf.hold = null;
        held.complete();
        async.flushMicrotasks();

        expect(done, isFalse);
        expectReadableNextTime(async, code: code);
      });
    });

    test('everything is erased in another tab while there is no line: this one '
        'forgets its keys at once and starts anew when the line is back', () {
      fakeAsync((async) {
        final browser = FakeLockSignalHub();
        final other = _Tab(async, store, vaultStore, browser: browser)..boots();
        final here = _Tab(async, store, vaultStore, browser: browser)
          ..boots()
          ..site = () async => false;

        settle(async, other.lock.forgetKeysForErase());
        async.elapse(const Duration(minutes: 1));
        expect((here.revoked, here.restarts), (1, 0));

        here.site = () async => true;
        async.elapse(const Duration(seconds: 6));
        expect(here.restarts, 1);
        // A second call would cut off the page that is on its way.
        async.elapse(const Duration(minutes: 1));
        expect((here.revoked, here.restarts), (1, 1));
      });
    });

    test('the browser does not replace the page: after ten seconds it says so '
        'and takes the next try', () {
      fakeAsync((async) {
        final other = tab(async)..withPasscode();
        final here = tab(async)..boots();
        settle(async, other.lock.disable(passcode: code));
        PasscodeUnlockResult? result;
        unawaited(here.lock.unlock(code).then((r) => result = r));

        async.elapse(const Duration(seconds: 11));

        expect(result, PasscodeUnlockResult.needsConnection);
        expectStartsAnew(async, here, () => here.lock.unlock(code));
      });
    });

    test('no line: the page stays and says so, and the next try with a line '
        'starts it anew', () {
      fakeAsync((async) {
        final other = tab(async)..withPasscode();
        final here = tab(async)
          ..boots()
          ..site = () async => false;
        settle(async, other.lock.disable(passcode: code));

        expect(
          settle(async, here.lock.unlock(code)),
          PasscodeUnlockResult.needsConnection,
        );
        expect(here.restarts, 0);
        expectReadableNextTime(async);

        here.site = () async => true;
        expectStartsAnew(async, here, () => here.lock.unlock(code));
      });
    });

    test('nothing was changed there: the code opens, and no tab starts '
        'anew', () {
      fakeAsync((async) {
        tab(async).withPasscode();
        final here = tab(async)..boots();

        expect(settle(async, here.lock.unlock(code)), PasscodeUnlockResult.ok);

        expect(here.restarts, 0);
        expectReadableNextTime(async, code: code);
      });
    });
  });

  test('where a lock does not restart the app (Android), the return alone '
      'judges', () {
    fakeAsync((async) {
      final phone = _Tab(async, store, vaultStore, web: false)..withPasscode();
      settle(async, phone.lock.noteBackgrounded());

      async.elapse(const Duration(hours: 1));
      expect(phone.lock.state, PasscodeLockState.unlocked);

      settle(async, phone.lock.evaluateOnForeground());
      expect(phone.lock.state, PasscodeLockState.locked);
    });
  });
}

/// Derives nothing while [hold] stands.
class _HeldKdf extends FakePasscodeKdf {
  Completer<void>? hold;

  @override
  Future<Uint8List> derive({
    required String passcode,
    required Uint8List salt,
    required int iterations,
    int lengthBytes = 32,
  }) async {
    await hold?.future;
    return super.derive(
      passcode: passcode,
      salt: salt,
      iterations: iterations,
      lengthBytes: lengthBytes,
    );
  }
}

/// Answers [load] only when the test lets it.
class _SlowStore extends MemoryPasscodeStore {
  Completer<void>? _reading;

  Completer<void> hold() => _reading = Completer<void>();

  void release() => _reading = null;

  @override
  Future<PasscodeRecord> load() async {
    await _reading?.future;
    return super.load();
  }
}

/// One tab: its own provider, keys and page; what lies on the disk is shared,
/// as localStorage is.
class _Tab {
  _Tab(
    this._async,
    this._store,
    MemorySecureKv keys, {
    PasscodeKdf? kdf,
    FakeLockSignalHub? browser,
    bool web = true,
  }) : vault = ContentKeyWrap(sealer: FakeContentSealer(), meta: keys) {
    lock = PasscodeProvider(
      store: _store,
      kdf: kdf ?? FakePasscodeKdf(),
      nowMs: now,
      vault: vault,
      gate: PasscodeUnlockGate(),
      revoker: E2eLockRevoker()
        ..onRevoke = () async {
          revoked++;
        }
        ..onRestore = () async {
          restored++;
        },
      openLockSignalFn: browser?.open,
      wrapKeys: web,
      canRelaunch: () => web,
      relaunch: () => restarts++,
      vaultRecordOnDisk: () => ContentKeyWrap(meta: keys).readMeta(),
      siteAnswers: () => site(),
      pageHidden: () => hidden,
      nativePickerActive: () => picking,
      ceremonyActive: () => linking,
    );
  }

  final FakeAsync _async;
  final PasscodeStore _store;
  final ContentKeyWrap vault;
  late final PasscodeProvider lock;

  int now() => 1757000000000 + (_async.elapsed + slept).inMilliseconds;

  /// Time that passed without any timer ringing.
  Duration slept = Duration.zero;

  /// Left for another tab; false = left for another window beside it.
  bool hidden = true;
  bool picking = false;
  bool linking = false;
  Future<bool> Function() site = () async => true;
  int revoked = 0;
  int restored = 0;
  int restarts = 0;

  void boots() {
    unawaited(lock.initialize());
    _async.flushMicrotasks();
  }

  void withPasscode() {
    boots();
    unawaited(
      lock.enable(passcode: '123456', mode: PasscodeMode.digits6),
    );
    _async.flushMicrotasks();
    expect(lock.state, PasscodeLockState.unlocked);
  }

  void unlocks(String code) {
    boots();
    unawaited(lock.unlock(code));
    _async.flushMicrotasks();
    expect(lock.state, PasscodeLockState.unlocked);
  }
}
