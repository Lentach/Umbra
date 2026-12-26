// A2-AUTH-08 + A2-AUTH-01: MainShell's lifecycle wiring around the passcode
// lock.
//
// Android's lock is only a cover: the socket and the open chat keep running
// under it. So while the lock is up the app must not count as visible (no read
// receipt, no disappearing-message countdown), and the moment the code is
// accepted the open chat is shown as on any foreground.

import 'dart:async';

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/friends_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/providers/passcode_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/screens/main_shell.dart';
import 'package:fireplace/services/backup/history_backup_service.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/passcode_fakes.dart';

class _Auth extends AuthProvider {
  /// The shell's own screen parks on this first; once released, the resume
  /// path's wait returns at once.
  bool released = false;

  @override
  bool get isLoggedIn => true;

  @override
  bool get isRestoringSession => false;

  @override
  String? get token => 'tok';

  @override
  UserModel? get currentUser => UserModel(id: 7, username: 'qa', tag: '0001');

  @override
  Future<void> ensureSessionReady() =>
      released ? Future<void>.value() : Completer<void>().future;
}

class _Encryption extends EncryptionProvider {
  IdentityRestoreStage stage = IdentityRestoreStage.idle;

  @override
  IdentityRestoreStage get restoreStage => stage;
}

class _Messaging extends MessagingProvider {
  bool busy = false;

  @override
  bool get hasUnfinishedWork => busy;
}

/// Records what the shell tells the lock and lets the test flip its verdict.
class _Passcode extends PasscodeProvider {
  _Passcode() : super(store: MemoryPasscodeStore(), kdf: FakePasscodeKdf());

  final List<String> calls = [];
  PasscodeLockState _fake = PasscodeLockState.unlocked;

  @override
  PasscodeLockState get state => _fake;

  @override
  bool get isLocked => _fake == PasscodeLockState.locked;

  @override
  bool get isEnabled => _fake != PasscodeLockState.disabled;

  @override
  Future<void> noteBackgrounded() async => calls.add('noteBackgrounded');

  /// What the verdict does after it was asked for: the real one reads the
  /// Keystore first and locks only afterwards.
  Future<void> Function()? onEvaluate;

  @override
  Future<void> evaluateOnForeground() async {
    calls.add('evaluateOnForeground');
    await onEvaluate?.call();
  }

  void setLock(PasscodeLockState next) {
    _fake = next;
    notifyListeners();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Auth auth;
  late _Passcode passcode;
  late ConversationsProvider conversations;
  late int shownCalls;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({
      'e2e_7_identity_record_v1': '{}',
    });
    SharedPreferences.setMockInitialValues({});
    shownCalls = 0;
  });

  Future<void> pumpShell(
    WidgetTester tester, {
    PasscodeLockState initial = PasscodeLockState.unlocked,
    MessagingProvider? messaging,
    EncryptionProvider? encryption,
  }) async {
    auth = _Auth();
    passcode = _Passcode().._fake = initial;
    conversations = ConversationsProvider();
    addTearDown(auth.dispose);
    addTearDown(passcode.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>.value(value: auth),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
          ChangeNotifierProvider(
            create: (_) => encryption ?? EncryptionProvider(),
          ),
          ChangeNotifierProvider(create: (_) => FriendsProvider()),
          ChangeNotifierProvider<ConversationsProvider>.value(
            value: conversations,
          ),
          ChangeNotifierProvider(
            create: (_) => messaging ?? MessagingProvider(),
          ),
          ChangeNotifierProvider(create: (_) => ConnectionProvider()),
          ChangeNotifierProvider<PasscodeProvider>.value(value: passcode),
        ],
        child: MaterialApp(
          theme: RpgTheme.themeDataLight,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const MainShell(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    // The wiring (`onClientVisible` -> report the shown chat read) is what a
    // real show triggers; count it.
    conversations.onClientVisible = () => shownCalls++;
    auth.released = true;
  }

  Future<void> lifecycle(WidgetTester tester, AppLifecycleState s) async {
    tester.binding.handleAppLifecycleStateChanged(s);
    await tester.pump();
    await tester.pump();
  }

  testWidgets('coming back asks the passcode lock for its verdict; that the '
      'app is left, the lock hears from its own gate', (tester) async {
    await pumpShell(tester);
    await lifecycle(tester, AppLifecycleState.paused);
    expect(passcode.calls, isEmpty);
    await lifecycle(tester, AppLifecycleState.resumed);
    expect(passcode.calls, ['evaluateOnForeground']);
  });

  testWidgets('the lock can ask whether a send, an action, a copy of the '
      'history or a restore still runs', (tester) async {
    final messaging = _Messaging();
    final encryption = _Encryption();
    await pumpShell(tester, messaging: messaging, encryption: encryption);
    final running = passcode.unfinishedWork!;
    expect(running(), isFalse);

    messaging.busy = true;
    expect(running(), isTrue);
    messaging.busy = false;

    final opening = Completer<ContentKv>();
    final copy = HistoryBackupService(
      open: () => opening.future,
    ).exportAndShare(userId: 7, passphrase: 'a pass phrase');
    expect(running(), isTrue);
    opening.completeError(StateError('no store'));
    await expectLater(copy, throwsStateError);
    expect(running(), isFalse);

    for (final stage in IdentityRestoreStage.values) {
      encryption.stage = stage;
      expect(
        running(),
        !const {
          IdentityRestoreStage.idle,
          IdentityRestoreStage.done,
          IdentityRestoreStage.failed,
        }.contains(stage),
        reason: stage.name,
      );
    }
  });

  testWidgets('no passcode: a resume counts the app as visible, as before', (
    tester,
  ) async {
    await pumpShell(tester, initial: PasscodeLockState.disabled);
    await lifecycle(tester, AppLifecycleState.paused);
    expect(conversations.isClientVisible, isFalse);
    await lifecycle(tester, AppLifecycleState.resumed);
    expect(conversations.isClientVisible, isTrue);
    expect(shownCalls, 1);
  });

  testWidgets('a resume onto the lock screen does not count as visible; the '
      'unlock does, and shows the open chat', (tester) async {
    await pumpShell(tester);
    await lifecycle(tester, AppLifecycleState.paused);
    passcode.setLock(PasscodeLockState.locked);
    await lifecycle(tester, AppLifecycleState.resumed);

    expect(conversations.isClientVisible, isFalse);
    expect(shownCalls, 0);

    passcode.setLock(PasscodeLockState.unlocked);
    await tester.pump();
    await tester.pump();

    expect(conversations.isClientVisible, isTrue);
    expect(shownCalls, 1);
  });

  testWidgets('the lock engaging under a foreground app (auto-lock, another '
      'tab) stops counting it as visible until the unlock', (tester) async {
    await pumpShell(tester);
    expect(conversations.isClientVisible, isTrue);

    passcode.setLock(PasscodeLockState.locked);
    await tester.pump();
    expect(conversations.isClientVisible, isFalse);

    passcode.setLock(PasscodeLockState.unlocked);
    await tester.pump();
    await tester.pump();
    expect(conversations.isClientVisible, isTrue);
    expect(shownCalls, 1);
  });

  testWidgets('an unlock while the app is in the background does not count '
      'it as visible', (tester) async {
    await pumpShell(tester);
    passcode.setLock(PasscodeLockState.locked);
    await tester.pump();
    await lifecycle(tester, AppLifecycleState.paused);

    passcode.setLock(PasscodeLockState.unlocked);
    await tester.pump();
    await tester.pump();

    expect(conversations.isClientVisible, isFalse);
    expect(shownCalls, 0);
  });

  // B1: the verdict is asynchronous (a store read), the session check is not.
  testWidgets('a resume whose lock lands a moment later (the store read) does '
      'not count as visible in between; the unlock does', (tester) async {
    await pumpShell(tester);
    await lifecycle(tester, AppLifecycleState.paused);
    passcode.onEvaluate = () async {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      passcode.setLock(PasscodeLockState.locked);
    };
    await lifecycle(tester, AppLifecycleState.resumed);

    expect(shownCalls, 0, reason: 'shown before the lock verdict');
    expect(conversations.isClientVisible, isFalse);

    await tester.pump(const Duration(milliseconds: 10));
    await tester.pump();
    expect(passcode.isLocked, isTrue);
    expect(conversations.isClientVisible, isFalse);
    expect(shownCalls, 0);

    passcode.setLock(PasscodeLockState.unlocked);
    await tester.pump();
    await tester.pump();
    expect(conversations.isClientVisible, isTrue);
    expect(shownCalls, 1);
  });

  testWidgets('a resume whose verdict is "stay open" counts as visible once '
      'the verdict is in', (tester) async {
    await pumpShell(tester);
    await lifecycle(tester, AppLifecycleState.paused);
    passcode.onEvaluate = () =>
        Future<void>.delayed(const Duration(milliseconds: 5));
    await lifecycle(tester, AppLifecycleState.resumed);
    expect(shownCalls, 0);

    await tester.pump(const Duration(milliseconds: 10));
    await tester.pump();
    expect(conversations.isClientVisible, isTrue);
    expect(shownCalls, 1);
  });

  testWidgets('a lock verdict that fails does not leave the app hidden', (
    tester,
  ) async {
    await pumpShell(tester);
    await lifecycle(tester, AppLifecycleState.paused);
    passcode.onEvaluate = () async {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      throw StateError('store unreadable');
    };
    await lifecycle(tester, AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(conversations.isClientVisible, isTrue);
    expect(shownCalls, 1);
  });

  // B2: visibility at mount and after a connect, under the lock.
  testWidgets('a shell mounted under the lock is not visible, and a first '
      'connect does not make it so', (tester) async {
    await pumpShell(tester, initial: PasscodeLockState.locked);
    expect(conversations.isClientVisible, isFalse);

    conversations.onConnect(false);
    expect(conversations.isClientVisible, isFalse);
    expect(shownCalls, 0);
  });

  testWidgets('a shell mounted before the lock has answered (unknown) is not '
      'visible', (tester) async {
    await pumpShell(tester, initial: PasscodeLockState.unknown);
    expect(conversations.isClientVisible, isFalse);
    conversations.onConnect(false);
    expect(conversations.isClientVisible, isFalse);
  });

  testWidgets('the unlock of a shell mounted under the lock shows the app '
      'and the held-back show fires', (tester) async {
    await pumpShell(tester, initial: PasscodeLockState.locked);
    conversations.onConnect(false);
    expect(shownCalls, 0);

    passcode.setLock(PasscodeLockState.unlocked);
    await tester.pump();
    await tester.pump();
    expect(conversations.isClientVisible, isTrue);
    expect(shownCalls, 1);
  });

  testWidgets('the lock answering "no passcode" after mount shows the app', (
    tester,
  ) async {
    await pumpShell(tester, initial: PasscodeLockState.unknown);
    passcode.setLock(PasscodeLockState.disabled);
    await tester.pump();
    await tester.pump();
    expect(conversations.isClientVisible, isTrue);
    expect(shownCalls, 1);
  });

  testWidgets('a device with no passcode is visible at mount and after a '
      'connect', (tester) async {
    await pumpShell(tester, initial: PasscodeLockState.disabled);
    expect(conversations.isClientVisible, isTrue);
    conversations.onConnect(false);
    expect(conversations.isClientVisible, isTrue);
    expect(shownCalls, 0);
  });
}
